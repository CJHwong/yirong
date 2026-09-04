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

        public var description: String {
            switch self {
            case .unreadable(let path): return "cannot parse \(path) as ONNX"
            case .noInputs(let path): return "\(path) declares no graph inputs"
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

        var changed = false
        for index in model.graph.input.indices {
            let name = model.graph.input[index].name
            guard case .tensorType = model.graph.input[index].type.value else { continue }

            var dimensions = model.graph.input[index].type.tensorType.shape.dim
            if let shape = inputShapes[name] {
                for position in dimensions.indices where position < shape.count {
                    if dimensions[position].dimValue != shape[position] {
                        dimensions[position].dimValue = shape[position]
                        changed = true
                    }
                }
            } else if pinBatchToOne, !dimensions.isEmpty {
                // A symbolic dimension carries dim_param instead of dim_value;
                // assigning dim_value replaces it, since they share a oneof.
                if case .dimParam = dimensions[0].value {
                    dimensions[0].dimValue = 1
                    changed = true
                }
            }
            model.graph.input[index].type.tensorType.shape.dim = dimensions
        }

        guard changed || source != destination else { return false }
        try model.serializedData().write(to: destination)
        return changed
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
            values = tensor.rawData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        } else {
            values = tensor.floatData
        }
        guard values.count == 512 * 512 else { throw ExtractError.notFound(source.path) }

        try values.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: destination)
        return values.count
    }
}
