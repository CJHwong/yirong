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
