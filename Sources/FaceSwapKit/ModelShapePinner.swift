import Foundation
import SwiftProtobuf

/// Rewrites a model's graph inputs so every dimension is concrete.
///
/// CoreML refuses a graph with an unbounded dimension and runs it on the CPU
/// instead, which costs det_10g about six times its runtime. Pinning the inputs
/// is enough on its own: onnxruntime infers the rest, and a file pinned this way
/// measures identically to one put through onnx's full shape inference.
///
/// Only the path from the model down to a dimension is modelled. Weights, nodes
/// and everything else arrive as unknown protobuf fields and are written back
/// untouched.
public enum ModelShapePinner {
    public enum PinError: Error, CustomStringConvertible {
        case unreadable(String)
        case noInputs(String)
        case unknownInput(String, String)

        public var description: String {
            switch self {
            case .unreadable(let path): return "cannot parse \(path) as ONNX"
            case .noInputs(let path): return "\(path) declares no graph inputs"
            case .unknownInput(let name, let path):
                return "no graph input named \(name) in \(path)"
            }
        }
    }

    /// Pins the named input to `shape`, or every input's leading dimension to 1
    /// when `shape` is nil.
    ///
    /// Returns false when nothing needed changing, so a caller can skip writing.
    @discardableResult
    public static func pin(modelAt source: URL,
                           to destination: URL,
                           inputShapes: [String: [Int64]] = [:],
                           pinBatchToOne: Bool = false) throws -> Bool {
        let data = try Data(contentsOf: source)
        var model: Onnx_ModelProto
        do {
            model = try Onnx_ModelProto(serializedBytes: data)
        } catch {
            throw PinError.unreadable(source.path)
        }
        guard !model.graph.input.isEmpty else { throw PinError.noInputs(source.path) }

        // A requested shape whose name matches nothing pins nothing and used
        // to pass silently, so a typo'd input name read as success.
        let known = Set(model.graph.input.map(\.name))
        if let unknown = inputShapes.keys.first(where: { !known.contains($0) }) {
            throw PinError.unknownInput(unknown, source.path)
        }

        var changed = false
        for index in model.graph.input.indices {
            guard case .tensorType = model.graph.input[index].type.value else { continue }
            let name = model.graph.input[index].name
            let dimensions = model.graph.input[index].type.tensorType.shape.dim
            let pinned = pin(dimensions: dimensions, shape: inputShapes[name],
                             pinBatchToOne: pinBatchToOne)
            if pinned != dimensions {
                model.graph.input[index].type.tensorType.shape.dim = pinned
                changed = true
            }
        }

        guard changed || source != destination else { return false }
        try model.serializedData().write(to: destination)
        return changed
    }

    /// Pins one input's dimensions. `shape` sets them element by element;
    /// without it, `pinBatchToOne` replaces a symbolic leading dimension with 1.
    /// A symbolic dimension carries dim_param instead of dim_value; assigning
    /// dim_value replaces it, since they share a oneof.
    private static func pin(dimensions: [Onnx_TensorShapeProto.Dimension],
                            shape: [Int64]?, pinBatchToOne: Bool) -> [Onnx_TensorShapeProto.Dimension] {
        var dimensions = dimensions
        if let shape {
            for position in dimensions.indices where position < shape.count {
                if dimensions[position].dimValue != shape[position] {
                    dimensions[position].dimValue = shape[position]
                }
            }
        } else if pinBatchToOne, !dimensions.isEmpty,
                  case .dimParam = dimensions[0].value {
            dimensions[0].dimValue = 1
        }
        return dimensions
    }
}

/// Lifts inswapper's projection matrix out of its own initialisers.
///
/// The model needs a 512x512 matrix to turn an ArcFace embedding into its
/// latent, but does not take it as an input, so it has to be read out of the
/// file and kept alongside.
public enum EmbeddingMapExtractor {
    public enum ExtractError: Error, CustomStringConvertible {
        case notFound(String)

        public var description: String {
            switch self {
            case .notFound(let path): return "no 512x512 matrix in \(path)"
            }
        }
    }

    @discardableResult
    public static func extract(from source: URL, to destination: URL) throws -> Int {
        let model = try Onnx_ModelProto(serializedBytes: try Data(contentsOf: source))

        // It is the last initialiser in the graph, but search by shape rather
        // than position so a re-exported model does not silently give the wrong
        // tensor.
        guard let tensor = model.graph.initializer.last(where: { $0.dims == [512, 512] })
        else { throw ExtractError.notFound(source.path) }

        var values: [Float]
        if !tensor.rawData.isEmpty {
            // The raw block holds whatever the tensor declares, so its byte
            // count decides the element type. Rebinding fp16 bytes as Float
            // would read past the buffer and write a matrix of noise.
            let elements = 512 * 512
            let raw = tensor.rawData
            switch raw.count {
            case elements * 4:
                values = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            case elements * 2:
                // ONNX raw data is little endian.
                values = raw.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Float] in
                    let halves = bytes.bindMemory(to: UInt16.self)
                    return (0..<elements).map { Self.float(fromHalf: halves[$0]) }
                }
            default:
                throw ExtractError.notFound(
                    "\(source.path): 512x512 tensor holds \(raw.count) bytes of raw data")
            }
        } else {
            values = tensor.floatData
        }
        guard values.count == 512 * 512 else { throw ExtractError.notFound(source.path) }

        try values.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: destination)
        return values.count
    }

    /// IEEE 754 binary16 to Float. The SDK has no `Float(half:)`, so the
    /// decode is spelled out.
    private static func float(fromHalf half: UInt16) -> Float {
        let sign: Float = (half & 0x8000) != 0 ? -1 : 1
        let exponent = Int((half >> 10) & 0x1F)
        let fraction = Float(half & 0x03FF)
        switch exponent {
        case 0:
            // Subnormal, including zero.
            return sign * fraction * powf(2, -14)
        case 31:
            return fraction == 0 ? sign * Float.infinity : Float.nan
        default:
            return sign * (1 + fraction / 1024) * powf(2, Float(exponent - 15))
        }
    }
}

/// Turns a ConvTranspose's asymmetric padding into an explicit crop.
///
/// CoreML refuses a ConvTranspose whose pad values differ, so XSeg's six
/// `[0, 0, 1, 1]` nodes cut its graph into seven partitions. Six of 386 nodes
/// land on the CPU and every boundary copies tensors across, which costs three
/// times the model's own runtime: 36ms against 12ms once the graph is whole.
///
/// Padding on a ConvTranspose crops the output rather than growing it, so
/// dropping the pads and slicing the same rows and columns away afterwards is
/// the same arithmetic. Verified bit-identical on the CPU provider, and to
/// 1.6e-6 through CoreML, which is fp16 rounding.
public enum ConvTransposeCropRewriter {
    /// Rewrites every ConvTranspose that CoreML would reject. Returns how many
    /// were changed, so a caller can tell a rewritten model from an untouched
    /// one.
    ///
    /// Only trailing padding is handled. A node that pads its leading edge
    /// would need the crop to start at an offset, and no model here does that,
    /// so such a node is left alone and merely stays slow.
    @discardableResult
    public static func rewrite(modelAt source: URL, to destination: URL) throws -> Int {
        var model: Onnx_ModelProto
        do {
            model = try Onnx_ModelProto(serializedBytes: try Data(contentsOf: source))
        } catch {
            throw ModelShapePinner.PinError.unreadable(source.path)
        }

        var rewritten: [(position: Int, crop: Onnx_NodeProto)] = []
        for index in model.graph.node.indices {
            guard model.graph.node[index].opType == "ConvTranspose",
                  let attribute = model.graph.node[index].attribute
                    .firstIndex(where: { $0.name == "pads" })
            else { continue }

            let pads = model.graph.node[index].attribute[attribute].ints
            guard let trailing = cropTrailingPads(pads) else { continue }

            // The node keeps its name and its output name. What it produces
            // before the crop gets a new name, which the crop consumes.
            let produced = model.graph.node[index].output[0]
            let full = produced + "_uncropped"
            model.graph.node[index].output[0] = full
            model.graph.node[index].attribute[attribute].ints =
                [Int64](repeating: 0, count: pads.count)

            // Negative bounds count back from the end, so the crop needs no
            // knowledge of the tensor's size. Inferring that size here would
            // mean propagating shapes through the whole graph.
            let axes = (0..<trailing.count).map { Int64($0) + 2 }
            let bounds = [
                constant(named: produced + "_start", values: [Int64](repeating: 0, count: trailing.count)),
                constant(named: produced + "_end", values: trailing.map { -$0 }),
                constant(named: produced + "_axes", values: axes)
            ]
            model.graph.initializer.append(contentsOf: bounds)

            var crop = Onnx_NodeProto()
            crop.name = produced + "_crop"
            crop.opType = "Slice"
            crop.input = [full] + bounds.map(\.name)
            crop.output = [produced]
            rewritten.append((index, crop))
        }

        guard !rewritten.isEmpty else { return 0 }
        // Inserting shifts everything after it, so the later positions go first.
        for (position, crop) in rewritten.reversed() {
            model.graph.node.insert(crop, at: position + 1)
        }
        try model.serializedData().write(to: destination)
        return rewritten.count
    }

    /// The trailing pads of a node worth rewriting, or nil to leave it alone.
    ///
    /// `pads` is every leading edge and then every trailing one, so a 2D node
    /// reads `[top, left, bottom, right]`.
    private static func cropTrailingPads(_ pads: [Int64]) -> [Int64]? {
        guard pads.count >= 2, pads.count % 2 == 0 else { return nil }
        let half = pads.count / 2
        let leading = Array(pads[..<half])
        let trailing = Array(pads[half...])

        // CoreML accepts a node whose pads all match, so there is nothing to win.
        guard Set(pads).count > 1 else { return nil }
        // A leading pad would shift where the crop starts, and a zero trailing
        // pad would make a negative bound select nothing.
        guard leading.allSatisfy({ $0 == 0 }), trailing.allSatisfy({ $0 > 0 }) else { return nil }
        return trailing
    }

    private static func constant(named name: String, values: [Int64]) -> Onnx_TensorProto {
        var tensor = Onnx_TensorProto()
        tensor.name = name
        tensor.dims = [Int64(values.count)]
        tensor.dataType = 7  // INT64
        tensor.rawData = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return tensor
    }
}
