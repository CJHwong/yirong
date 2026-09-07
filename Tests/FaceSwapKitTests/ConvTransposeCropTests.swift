import XCTest
@testable import FaceSwapKit

/// The ConvTranspose padding rewrite that keeps the XSeg graph whole.
final class ConvTransposeCropTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("YirongTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeModel(inputName: String = "input.1",
                           dimensions: [Any]) -> Onnx_ModelProto {
        var shape = Onnx_TensorShapeProto()
        shape.dim = dimensions.map { value in
            var dimension = Onnx_TensorShapeProto.Dimension()
            if let symbolic = value as? String { dimension.dimParam = symbolic }
            if let fixed = value as? Int { dimension.dimValue = Int64(fixed) }
            return dimension
        }

        var tensor = Onnx_TypeProto.Tensor()
        tensor.elemType = 1
        tensor.shape = shape
        var type = Onnx_TypeProto()
        type.tensorType = tensor

        var input = Onnx_ValueInfoProto()
        input.name = inputName
        input.type = type

        var graph = Onnx_GraphProto()
        graph.name = "test"
        graph.input = [input]

        var model = Onnx_ModelProto()
        model.irVersion = 8
        model.producerName = "YirongTests"
        model.graph = graph
        return model
    }

    // MARK: Hand-encoded protobuf
    //
    // The schema models a node's name, operator and padding, but nothing else
    // on it. Encoding the bytes by hand is the only way to put a field the
    // schema has never heard of into a model and check it survives a round
    // trip, which is the assumption the whole approach rests on.

    private func write(_ model: Onnx_ModelProto, named name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        try model.serializedData().write(to: url)
        return url
    }

    private func dimensions(of url: URL) throws -> [Onnx_TensorShapeProto.Dimension] {
        let model = try Onnx_ModelProto(serializedBytes: try Data(contentsOf: url))
        return model.graph.input[0].type.tensorType.shape.dim
    }

    // MARK: Pinning

    func testReplacesTrailingPaddingWithASlice() throws {
        let (count, graph) = try rewritten(makeTransposeModel(pads: [0, 0, 1, 1]), named: "xseg.onnx")

        XCTAssertEqual(count, 1)
        XCTAssertEqual(graph.node.map(\.opType), ["ConvTranspose", "Slice", "Sigmoid"],
                       "the crop belongs directly after the node it crops")

        // The rewritten node must no longer be one CoreML would reject.
        let pads = graph.node[0].attribute.first { $0.name == "pads" }?.ints
        XCTAssertEqual(pads, [0, 0, 0, 0])

        // Whatever consumed the output has to keep consuming the same name, so
        // the crop takes the old name and the node produces a new one.
        XCTAssertEqual(graph.node[1].output, ["up0"])
        XCTAssertEqual(graph.node[2].input, ["up0"])
        XCTAssertNotEqual(graph.node[0].output, ["up0"])
        XCTAssertEqual(graph.node[1].input.first, graph.node[0].output.first)
    }

    func testCropsExactlyTheRowsThePaddingUsedToRemove() throws {
        let (_, graph) = try rewritten(makeTransposeModel(pads: [0, 0, 1, 2]), named: "pads12.onnx")

        func bounds(_ name: String) -> [Int64]? {
            graph.initializer.first { $0.name == name }.map { tensor in
                tensor.rawData.withUnsafeBytes { Array($0.bindMemory(to: Int64.self)) }
            }
        }
        XCTAssertEqual(bounds("up0_start"), [0, 0])
        // Negative bounds count back from the end, which is what padding did.
        XCTAssertEqual(bounds("up0_end"), [-1, -2])
        XCTAssertEqual(bounds("up0_axes"), [2, 3], "spatial axes, past batch and channel")
    }

    func testLeavesPaddingCoreMLAlreadyAccepts() throws {
        let (count, _) = try rewritten(makeTransposeModel(pads: [1, 1, 1, 1]), named: "even.onnx")
        XCTAssertEqual(count, 0, "matching pads compile as they are")
    }

    func testLeavesLeadingPaddingAlone() throws {
        // The crop would have to start at an offset, which this does not do.
        let (count, _) = try rewritten(makeTransposeModel(pads: [1, 0, 2, 0]), named: "leading.onnx")
        XCTAssertEqual(count, 0)
    }

    func testRewritesEveryTransposeInTheGraph() throws {
        var model = makeTransposeModel(pads: [0, 0, 1, 1], output: "up0")
        var second = model.graph.node[0]
        second.name = "conv2d_transpose_1"
        second.output = ["up1"]
        model.graph.node.append(second)

        let (count, graph) = try rewritten(model, named: "two.onnx")

        XCTAssertEqual(count, 2)
        XCTAssertEqual(graph.node.map(\.opType),
                       ["ConvTranspose", "Slice", "Sigmoid", "ConvTranspose", "Slice"])
        XCTAssertEqual(graph.node[4].output, ["up1"])
    }

    func testRejectsSomethingThatIsNotAModel() throws {
        let source = scratch.appendingPathComponent("rubbish.onnx")
        try Data(repeating: 0xFF, count: 4096).write(to: source)

        XCTAssertThrowsError(
            try ModelShapePinner.pin(modelAt: source,
                                     to: scratch.appendingPathComponent("out.onnx"),
                                     pinBatchToOne: true))
    }

    // MARK: Embedding map
    private func makeTransposeModel(pads: [Int64], output: String = "up0") -> Onnx_ModelProto {
        var attribute = Onnx_AttributeProto()
        attribute.name = "pads"
        attribute.ints = pads

        var node = Onnx_NodeProto()
        node.name = "conv2d_transpose"
        node.opType = "ConvTranspose"
        node.input = ["x", "weight"]
        node.output = [output]
        node.attribute = [attribute]

        var consumer = Onnx_NodeProto()
        consumer.name = "sigmoid"
        consumer.opType = "Sigmoid"
        consumer.input = [output]
        consumer.output = ["result"]

        var model = makeModel(dimensions: [1, 3, 256, 256])
        model.graph.node = [node, consumer]
        return model
    }

    private func rewritten(_ model: Onnx_ModelProto, named name: String) throws
        -> (count: Int, graph: Onnx_GraphProto) {
        let source = try write(model, named: name)
        let destination = scratch.appendingPathComponent("rewritten-" + name)
        let count = try ConvTransposeCropRewriter.rewrite(modelAt: source, to: destination)
        guard count > 0 else { return (count, model.graph) }
        return (count, try Onnx_ModelProto(serializedBytes: try Data(contentsOf: destination)).graph)
    }
}
