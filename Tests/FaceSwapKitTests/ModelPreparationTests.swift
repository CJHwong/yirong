import XCTest
import SwiftProtobuf
@testable import FaceSwapKit

/// Covers the code that prepares a downloaded model.
///
/// This runs on a user's machine at first launch, on files this project has
/// never seen, and a mistake here looks like the app being broken rather than a
/// model being mis-prepared. The models themselves are gigabytes, so the
/// fixtures are built here instead: small ONNX files carrying the same
/// structure, including fields the partial schema does not model, which is what
/// must survive a round trip.
final class ModelPreparationTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("YirongTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Fixtures

    /// A model whose single input has the given dimensions, where a string
    /// means a symbolic dimension and an integer a fixed one.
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

    private func varint(_ value: Int) -> Data {
        var value = UInt64(value)
        var out = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            out.append(byte)
        } while value != 0
        return out
    }

    private func field(_ number: Int, bytes: Data) -> Data {
        var out = varint(number << 3 | 2)   // wire type 2, length-delimited
        out.append(varint(bytes.count))
        out.append(bytes)
        return out
    }

    private func field(_ number: Int, varint value: Int) -> Data {
        var out = self.varint(number << 3 | 0)
        out.append(self.varint(value))
        return out
    }

    /// A minimal model with one symbolic input dimension and one node.
    private func handEncodedModel(nodeName: String, dimensionParam: String) -> Data {
        let dimension = field(2, bytes: Data(dimensionParam.utf8))          // dim_param
        let shape = field(1, bytes: dimension)                              // TensorShapeProto.dim
        var tensor = field(1, varint: 1)                                    // elem_type
        tensor.append(field(2, bytes: shape))                               // shape
        let type = field(1, bytes: tensor)                                  // TypeProto.tensor_type
        var input = field(1, bytes: Data("input.1".utf8))                   // ValueInfoProto.name
        input.append(field(2, bytes: type))                                 // .type

        var node = field(3, bytes: Data(nodeName.utf8))                     // NodeProto.name
        node.append(field(6, bytes: Data("unmodelled".utf8)))               // .doc_string
        var graph = field(1, bytes: node)                                   // GraphProto.node
        graph.append(field(2, bytes: Data("test".utf8)))                    // .name
        graph.append(field(11, bytes: input))                               // .input

        var model = field(1, varint: 8)                                     // ir_version
        model.append(field(7, bytes: graph))                                // graph
        return model
    }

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

    func testPinsNamedInputToAShape() throws {
        let source = try write(makeModel(dimensions: [1, 3, "?", "?"]), named: "detector.onnx")
        let destination = scratch.appendingPathComponent("detector-pinned.onnx")

        let changed = try ModelShapePinner.pin(
            modelAt: source, to: destination,
            inputShapes: ["input.1": [1, 3, 640, 640]])

        XCTAssertTrue(changed)
        XCTAssertEqual(try dimensions(of: destination).map(\.dimValue), [1, 3, 640, 640])
    }

    func testPinsOnlyTheLeadingDimensionForBatch() throws {
        let source = try write(makeModel(dimensions: ["None", 3, 112, 112]), named: "recogniser.onnx")
        let destination = scratch.appendingPathComponent("recogniser-pinned.onnx")

        try ModelShapePinner.pin(modelAt: source, to: destination, pinBatchToOne: true)

        let dims = try dimensions(of: destination)
        XCTAssertEqual(dims.map(\.dimValue), [1, 3, 112, 112])
        // Assigning dim_value must clear dim_param: they share a oneof, and a
        // leftover symbolic name would keep CoreML from compiling the graph.
        XCTAssertTrue(dims[0].dimParam.isEmpty)
    }

    func testLeavesAConcreteBatchAlone() throws {
        let source = try write(makeModel(dimensions: [1, 3, 128, 128]), named: "swapper.onnx")
        let destination = scratch.appendingPathComponent("swapper-pinned.onnx")

        let changed = try ModelShapePinner.pin(modelAt: source, to: destination, pinBatchToOne: true)

        XCTAssertFalse(changed, "a model with no symbolic dimensions needs no rewriting")
    }

    /// The whole approach rests on this: the schema models a handful of fields
    /// and everything else, weights included, has to survive untouched.
    func testPreservesFieldsTheSchemaDoesNotModel() throws {
        let source = scratch.appendingPathComponent("withNodes.onnx")
        try handEncodedModel(nodeName: "conv_1", dimensionParam: "batch").write(to: source)
        let destination = scratch.appendingPathComponent("withNodes-pinned.onnx")

        let changed = try ModelShapePinner.pin(modelAt: source, to: destination, pinBatchToOne: true)

        XCTAssertTrue(changed)
        let written = try Data(contentsOf: destination)
        XCTAssertNotNil(written.range(of: Data("unmodelled".utf8)),
                        "a field outside the schema was dropped in the round trip")
        XCTAssertEqual(try dimensions(of: destination)[0].dimValue, 1)
    }

    // MARK: Rewriting ConvTranspose padding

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

    func testExtractsTheEmbeddingMap() throws {
        var model = makeModel(dimensions: [1, 512])
        var tensor = Onnx_TensorProto()
        tensor.name = "emap"
        tensor.dims = [512, 512]
        tensor.dataType = 1
        let values = (0..<(512 * 512)).map { Float($0 % 97) * 0.25 }
        tensor.rawData = values.withUnsafeBufferPointer { Data(buffer: $0) }
        model.graph.initializer = [tensor]

        let source = try write(model, named: "withEmap.onnx")
        let destination = scratch.appendingPathComponent("emap.bin")

        let count = try EmbeddingMapExtractor.extract(from: source, to: destination)

        XCTAssertEqual(count, 512 * 512)
        let written = try Data(contentsOf: destination)
        XCTAssertEqual(written.count, 512 * 512 * MemoryLayout<Float>.size)
        let recovered = written.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(recovered.first, values.first)
        XCTAssertEqual(recovered.last, values.last)
    }

    /// Chosen by shape rather than position, so a re-exported model with extra
    /// initialisers cannot hand back the wrong tensor.
    func testIgnoresInitialisersOfTheWrongShape() throws {
        var model = makeModel(dimensions: [1, 512])
        var decoy = Onnx_TensorProto()
        decoy.name = "decoy"
        decoy.dims = [64, 64]
        decoy.dataType = 1
        decoy.rawData = Data(repeating: 0, count: 64 * 64 * 4)

        var wanted = Onnx_TensorProto()
        wanted.name = "emap"
        wanted.dims = [512, 512]
        wanted.dataType = 1
        wanted.rawData = [Float](repeating: 7, count: 512 * 512)
            .withUnsafeBufferPointer { Data(buffer: $0) }

        // The wanted tensor is not last, which position-based lookup would miss.
        model.graph.initializer = [wanted, decoy]

        let source = try write(model, named: "decoyed.onnx")
        let destination = scratch.appendingPathComponent("emap2.bin")
        XCTAssertEqual(try EmbeddingMapExtractor.extract(from: source, to: destination), 512 * 512)

        let recovered = try Data(contentsOf: destination)
            .withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(recovered.first, 7)
    }

    func testReportsAMissingEmbeddingMap() throws {
        let source = try write(makeModel(dimensions: [1, 512]), named: "noEmap.onnx")
        XCTAssertThrowsError(
            try EmbeddingMapExtractor.extract(
                from: source, to: scratch.appendingPathComponent("none.bin")))
    }

    // MARK: Catalogue

    func testCountsMissingModels() throws {
        let all = ModelCatalog.missing(in: scratch)
        XCTAssertEqual(all.count, ModelCatalog.entries.count, "an empty directory is missing everything")

        let required = ModelCatalog.missing(in: scratch, requiredOnly: true)
        XCTAssertFalse(required.isEmpty)
        XCTAssertTrue(required.allSatisfy(\.required))
        XCTAssertLessThan(required.count, all.count)
    }

    func testSeesAnInstalledModel() throws {
        let entry = ModelCatalog.entries[0]
        try Data("x".utf8).write(to: scratch.appendingPathComponent(entry.fileName))
        XCTAssertFalse(ModelCatalog.missing(in: scratch).contains { $0.id == entry.id })
    }

    /// Three of the models come from one archive, which must be fetched once.
    func testCountsOneDownloadPerArchive() {
        let fromArchive = ModelCatalog.entries.filter {
            if case .archiveMember = $0.source { return true }
            return false
        }
        XCTAssertGreaterThan(fromArchive.count, 1)
        XCTAssertEqual(ModelCatalog.downloads(for: fromArchive).count, 1)
    }

    /// A derived file has no download of its own.
    func testDerivedFilesAreNotDownloaded() {
        let derived = ModelCatalog.entries.filter {
            if case .embeddingMap = $0.preparation { return true }
            return false
        }
        XCTAssertFalse(derived.isEmpty)
        XCTAssertTrue(ModelCatalog.downloads(for: derived).isEmpty)
    }

    /// Every download has a size, or the setting screen shows "0 MB".
    func testEveryDownloadHasAKnownSize() {
        for url in ModelCatalog.downloads(for: ModelCatalog.entries) {
            XCTAssertNotNil(ModelCatalog.megabytes[url.absoluteString],
                            "no size recorded for \(url.lastPathComponent)")
        }
    }
}
