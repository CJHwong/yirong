import Foundation
import COnnxRuntime

public enum OnnxError: Error, CustomStringConvertible {
    case runtime(String)

    public var description: String {
        switch self {
        case .runtime(let message): return message
        }
    }
}

/// Process-wide onnxruntime handle. Creating an environment is expensive and
/// onnxruntime expects it to outlive every session made from it.
public final class OnnxRuntime {
    public static let shared = OnnxRuntime()

    let api: UnsafePointer<OrtApi>
    let env: OpaquePointer

    private init() {
        guard let api = OrtGetApiBase().pointee.GetApi(UInt32(ORT_API_VERSION)) else {
            fatalError("onnxruntime returned no API for version \(ORT_API_VERSION)")
        }
        self.api = api
        var env: OpaquePointer?
        // Raising this prints the provider's partition report, which is the
        // only way to see how much of a graph CoreML actually took.
        let level: OrtLoggingLevel
        switch ProcessInfo.processInfo.environment["YR_ORT_LOG"] {
        case "verbose": level = ORT_LOGGING_LEVEL_VERBOSE
        case "info": level = ORT_LOGGING_LEVEL_INFO
        case "warning": level = ORT_LOGGING_LEVEL_WARNING
        default: level = ORT_LOGGING_LEVEL_ERROR
        }
        if let status = api.pointee.CreateEnv(level, "FaceSwapKit", &env) {
            let message = String(cString: api.pointee.GetErrorMessage(status)!)
            api.pointee.ReleaseStatus(status)
            fatalError("CreateEnv failed: \(message)")
        }
        self.env = env!
    }

    func check(_ status: OpaquePointer?, _ context: @autoclosure () -> String) throws {
        guard let status else { return }
        let message = String(cString: api.pointee.GetErrorMessage(status)!)
        api.pointee.ReleaseStatus(status)
        throw OnnxError.runtime("\(context()): \(message)")
    }
}

/// A dense float tensor. Everything in this pipeline is float32 at the graph
/// boundary, even where the weights are fp16.
public struct Tensor {
    public var shape: [Int64]
    public var data: [Float]

    public init(shape: [Int64], data: [Float]) {
        self.shape = shape
        self.data = data
    }

    public init(shape: [Int64], repeating value: Float = 0) {
        self.shape = shape
        self.data = [Float](repeating: value, count: Int(shape.reduce(1, *)))
    }

    public var count: Int { data.count }
}

/// Compute unit selection for the CoreML provider.
///
/// `CPUAndGPU` is deliberate. `ALL` lets CoreML schedule onto the Neural
/// Engine, which is slower for these convolution graphs: 96ms against 63ms for
/// inswapper on an M1 Pro. `MLProgram` is likewise not optional. The older
/// NeuralNetwork format rejects fp16 Cast nodes and drops the whole graph to
/// the CPU, which costs about 1050ms per swap.
public enum ComputeUnits: String {
    case cpuAndGPU = "CPUAndGPU"
    case all = "ALL"
    /// The Neural Engine takes fp16 only. An fp32 model under this setting
    /// runs entirely on the CPU, and CoreML says nothing about it: the only
    /// evidence is the compute plan, which lists every op on the CPU device.
    case cpuAndNeuralEngine = "CPUAndNeuralEngine"
    /// CoreML's own CPU path. Slower than the GPU for every model here, but
    /// it runs beside the GPU instead of queueing behind it: xseg measures
    /// 44.6ms alone and adds 2.1ms to a swap running at the same time.
    case coreMLCPU = "CPUOnly"
    /// onnxruntime's CPU provider with no CoreML at all: the fp32 reference a
    /// graph rewrite is checked against.
    case cpuOnly = "OnnxRuntimeCPU"
}

/// CoreML settings that change how a compiled graph runs, rather than what it
/// computes. Each one is off by default: they are only worth turning on where a
/// measurement says so, and `AllowLowPrecisionAccumulationOnGPU` in particular
/// trades accuracy for speed.
public struct CoreMLTuning: Sendable, Hashable {
    /// Accumulate in fp16 on the GPU instead of fp32.
    public var lowPrecisionAccumulation = false
    /// Ask CoreML to specialise for prediction latency rather than load time.
    public var fastPrediction = false
    /// Log the hardware CoreML picked for each operator, and its estimated cost.
    public var profileComputePlan = false

    public init(lowPrecisionAccumulation: Bool = false,
                fastPrediction: Bool = false,
                profileComputePlan: Bool = false) {
        self.lowPrecisionAccumulation = lowPrecisionAccumulation
        self.fastPrediction = fastPrediction
        self.profileComputePlan = profileComputePlan
    }

    /// Provider options for whatever is switched on.
    public var providerOptions: [(String, String)] {
        var options: [(String, String)] = []
        if lowPrecisionAccumulation { options.append(("AllowLowPrecisionAccumulationOnGPU", "1")) }
        if fastPrediction { options.append(("SpecializationStrategy", "FastPrediction")) }
        if profileComputePlan { options.append(("ProfileComputePlan", "1")) }
        return options
    }

    /// Part of the cache key. onnxruntime keys its compiled form on the model
    /// alone, so without this a run would load a graph compiled under different
    /// settings and report its time as this one's.
    var cacheKey: String {
        providerOptions.isEmpty ? "" : "-" + providerOptions.map { $0.0 }.joined(separator: "-")
    }
}

public final class OnnxModel {
    private let runtime = OnnxRuntime.shared
    private let session: OpaquePointer
    private let allocator: UnsafeMutablePointer<OrtAllocator>
    private let memoryInfo: OpaquePointer

    public let inputNames: [String]
    public let outputNames: [String]
    /// Declared input shapes. A dimension of -1 means the graph left it dynamic,
    /// which CoreML cannot compile; see Scripts/the model preparation.
    public let inputShapes: [String: [Int64]]

    private let inputNameBuffers: [UnsafeMutablePointer<CChar>]
    private let outputNameBuffers: [UnsafeMutablePointer<CChar>]

    /// `freeDimensions` pins named dynamic dimensions at session creation.
    ///
    /// CoreML will not compile an unbounded dimension and drops such a model to
    /// the CPU. Rewriting the ONNX offline works but needs a script, which a
    /// shipped app has no way to run, so the models are pinned here instead and
    /// can be used exactly as downloaded.
    public init(path rawPath: String,
                computeUnits: ComputeUnits = .cpuAndGPU,
                freeDimensions: [String: Int64] = [:],
                tuning: CoreMLTuning = CoreMLTuning()) throws {
        let api = runtime.api
        var cacheDirectory: String?

        guard FileManager.default.fileExists(atPath: rawPath) else {
            throw OnnxError.runtime("model not found at \(rawPath)")
        }

        // onnxruntime keys its CoreML cache on a hash of the path string it was
        // given, so the same file reached by a relative path, an absolute one,
        // or through a symlink caches separately. Each copy is twice the size
        // of the model. Canonicalising first means one entry per model.
        let path = URL(fileURLWithPath: rawPath)
            .resolvingSymlinksInPath().standardized.path

        var options: OpaquePointer?
        try runtime.check(api.pointee.CreateSessionOptions(&options), "CreateSessionOptions")
        defer { api.pointee.ReleaseSessionOptions(options) }

        if let level = ProcessInfo.processInfo.environment["YR_ORT_LOG"] {
            let severity: Int32 = level == "verbose" ? 0 : level == "info" ? 1 : 2
            try runtime.check(api.pointee.SetSessionLogSeverityLevel(options, severity),
                              "SetSessionLogSeverityLevel")
        }

        if computeUnits != .cpuOnly {
            var keys = ["ModelFormat", "MLComputeUnits"]
            var values = ["MLProgram", computeUnits.rawValue]
            for (key, value) in tuning.providerOptions {
                keys.append(key)
                values.append(value)
            }
            // CoreML compiles the graph on first load, and without somewhere to
            // keep the result it recompiles on every launch. xseg costs about
            // seven seconds of that, since it splits into several partitions
            // and each is compiled separately.
            cacheDirectory = Self.cacheDirectory(for: path, tuning: tuning)
            if let cacheDirectory {
                keys.append("ModelCacheDirectory")
                values.append(cacheDirectory)
            }
            let keyBuffers = keys.map { strdup($0)! }
            let valueBuffers = values.map { strdup($0)! }
            defer {
                keyBuffers.forEach { free($0) }
                valueBuffers.forEach { free($0) }
            }
            var keyPointers: [UnsafePointer<CChar>?] = keyBuffers.map { UnsafePointer($0) }
            var valuePointers: [UnsafePointer<CChar>?] = valueBuffers.map { UnsafePointer($0) }
            try runtime.check(
                api.pointee.SessionOptionsAppendExecutionProvider(
                    options, "CoreML", &keyPointers, &valuePointers, keys.count),
                "AppendExecutionProvider(CoreML)")
        }

        for (name, value) in freeDimensions {
            try runtime.check(
                api.pointee.AddFreeDimensionOverrideByName(options, name, value),
                "AddFreeDimensionOverrideByName(\(name))")
        }

        var session: OpaquePointer?
        try runtime.check(api.pointee.CreateSession(runtime.env, path, options, &session), "CreateSession(\(path))")
        self.session = session!

        if let cache = cacheDirectory { Self.discardUncompiledCopies(in: cache) }

        var allocator: UnsafeMutablePointer<OrtAllocator>?
        try runtime.check(api.pointee.GetAllocatorWithDefaultOptions(&allocator), "GetAllocator")
        self.allocator = allocator!

        var memoryInfo: OpaquePointer?
        try runtime.check(
            api.pointee.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memoryInfo),
            "CreateCpuMemoryInfo")
        self.memoryInfo = memoryInfo!

        var inputCount = 0
        try runtime.check(api.pointee.SessionGetInputCount(self.session, &inputCount), "SessionGetInputCount")
        var outputCount = 0
        try runtime.check(api.pointee.SessionGetOutputCount(self.session, &outputCount), "SessionGetOutputCount")

        var inputBuffers: [UnsafeMutablePointer<CChar>] = []
        for index in 0..<inputCount {
            var name: UnsafeMutablePointer<CChar>?
            try runtime.check(
                api.pointee.SessionGetInputName(self.session, index, self.allocator, &name),
                "SessionGetInputName(\(index))")
            inputBuffers.append(strdup(name!)!)
            _ = api.pointee.AllocatorFree(self.allocator, name)
        }
        var outputBuffers: [UnsafeMutablePointer<CChar>] = []
        for index in 0..<outputCount {
            var name: UnsafeMutablePointer<CChar>?
            try runtime.check(
                api.pointee.SessionGetOutputName(self.session, index, self.allocator, &name),
                "SessionGetOutputName(\(index))")
            outputBuffers.append(strdup(name!)!)
            _ = api.pointee.AllocatorFree(self.allocator, name)
        }

        self.inputNameBuffers = inputBuffers
        self.outputNameBuffers = outputBuffers
        self.inputNames = inputBuffers.map { String(cString: $0) }
        self.outputNames = outputBuffers.map { String(cString: $0) }

        var shapes: [String: [Int64]] = [:]
        for (index, name) in self.inputNames.enumerated() {
            var typeInfo: OpaquePointer?
            try runtime.check(
                api.pointee.SessionGetInputTypeInfo(self.session, index, &typeInfo),
                "SessionGetInputTypeInfo(\(index))")
            defer { api.pointee.ReleaseTypeInfo(typeInfo) }
            var tensorInfo: OpaquePointer?
            try runtime.check(
                api.pointee.CastTypeInfoToTensorInfo(typeInfo, &tensorInfo),
                "CastTypeInfoToTensorInfo")
            guard let tensorInfo else { continue }
            var dimensionCount = 0
            try runtime.check(api.pointee.GetDimensionsCount(tensorInfo, &dimensionCount), "GetDimensionsCount")
            var dims = [Int64](repeating: 0, count: dimensionCount)
            try runtime.check(api.pointee.GetDimensions(tensorInfo, &dims, dimensionCount), "GetDimensions")
            shapes[name] = dims
        }
        self.inputShapes = shapes
    }

    /// Where CoreML keeps the compiled form of this model.
    ///
    /// onnxruntime does not check whether the ONNX file still matches what it
    /// cached, so the key carries the file's size and modification date. A
    /// replaced or regenerated model then lands on a different path instead of
    /// loading a compilation of something else.
    private static func cacheDirectory(for modelPath: String, tuning: CoreMLTuning) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: modelPath),
              let size = attributes[.size] as? Int,
              let modified = attributes[.modificationDate] as? Date,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }

        let name = (modelPath as NSString).lastPathComponent
        let key = "\(name)-\(size)-\(Int(modified.timeIntervalSince1970))\(tuning.cacheKey)"
        let root = caches.appendingPathComponent("Yirong/CoreML")
        let directory = root.appendingPathComponent(key)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        pruneStaleEntries(in: root, keeping: key, forModelNamed: name)
        return directory.path
    }

    /// Drops the uncompiled MLProgram that CoreML leaves beside the compiled
    /// one. Each holds a full copy of the weights, so keeping both doubles the
    /// cache, and reloading needs only the compiled form: warm load is 0.18s
    /// either way for inswapper.
    private static func discardUncompiledCopies(in cacheDirectory: String) {
        let root = URL(fileURLWithPath: cacheDirectory)
        guard let keys = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return }
        for key in keys {
            let model = key.appendingPathComponent("0_dynamic_mlprogram/model")
            let compiled = model.appendingPathComponent("compiled_model.mlmodelc")
            let uncompiled = model.appendingPathComponent("Data")
            // Only once the compiled form is definitely there.
            guard FileManager.default.fileExists(atPath: compiled.path),
                  FileManager.default.fileExists(atPath: uncompiled.path) else { continue }
            try? FileManager.default.removeItem(at: uncompiled)
        }
    }

    /// Removes cached compilations of earlier versions of the same model.
    ///
    /// The key carries the file's size and date, so regenerating a model leaves
    /// its previous compilation orphaned. These run to hundreds of megabytes
    /// each, so they cannot be left to accumulate.
    private static func pruneStaleEntries(in root: URL, keeping key: String, forModelNamed name: String) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let candidate = entry.lastPathComponent
            guard candidate != key, candidate.hasPrefix(name + "-") else { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    deinit {
        runtime.api.pointee.ReleaseSession(session)
        runtime.api.pointee.ReleaseMemoryInfo(memoryInfo)
        inputNameBuffers.forEach { free($0) }
        outputNameBuffers.forEach { free($0) }
    }

    /// Runs the model. `inputs` is keyed by the graph's own input names.
    public func run(_ inputs: [String: Tensor]) throws -> [String: Tensor] {
        let api = runtime.api

        // onnxruntime borrows the input buffers for the duration of Run, so the
        // storage has to stay put. Copying into manually managed memory keeps
        // Swift's array machinery from moving it underneath the call.
        var backingStores: [UnsafeMutableBufferPointer<Float>] = []
        var values: [OpaquePointer?] = []
        defer {
            for value in values where value != nil { api.pointee.ReleaseValue(value) }
            for store in backingStores { store.deallocate() }
        }

        for name in inputNames {
            guard let tensor = inputs[name] else {
                throw OnnxError.runtime("missing input '\(name)'; model expects \(inputNames)")
            }
            let store = UnsafeMutableBufferPointer<Float>.allocate(capacity: tensor.data.count)
            _ = store.initialize(from: tensor.data)
            backingStores.append(store)

            var shape = tensor.shape
            var value: OpaquePointer?
            try runtime.check(
                api.pointee.CreateTensorWithDataAsOrtValue(
                    memoryInfo, store.baseAddress, store.count * MemoryLayout<Float>.size,
                    &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &value),
                "CreateTensorWithDataAsOrtValue(\(name))")
            values.append(value)
        }

        var inputPointers: [UnsafePointer<CChar>?] = inputNameBuffers.map { UnsafePointer($0) }
        var outputPointers: [UnsafePointer<CChar>?] = outputNameBuffers.map { UnsafePointer($0) }
        var outputValues = [OpaquePointer?](repeating: nil, count: outputNames.count)

        try runtime.check(
            api.pointee.Run(
                session, nil,
                &inputPointers, &values, inputNames.count,
                &outputPointers, outputNames.count,
                &outputValues),
            "Run")

        defer {
            for value in outputValues where value != nil { api.pointee.ReleaseValue(value) }
        }

        var results: [String: Tensor] = [:]
        for (index, name) in outputNames.enumerated() {
            guard let value = outputValues[index] else { continue }

            var typeInfo: OpaquePointer?
            try runtime.check(api.pointee.GetTensorTypeAndShape(value, &typeInfo), "GetTensorTypeAndShape")
            defer { api.pointee.ReleaseTensorTypeAndShapeInfo(typeInfo) }

            var dimensionCount = 0
            try runtime.check(api.pointee.GetDimensionsCount(typeInfo, &dimensionCount), "GetDimensionsCount")
            var shape = [Int64](repeating: 0, count: dimensionCount)
            try runtime.check(api.pointee.GetDimensions(typeInfo, &shape, dimensionCount), "GetDimensions")

            var elementCount = 0
            try runtime.check(
                api.pointee.GetTensorShapeElementCount(typeInfo, &elementCount),
                "GetTensorShapeElementCount")

            var raw: UnsafeMutableRawPointer?
            try runtime.check(api.pointee.GetTensorMutableData(value, &raw), "GetTensorMutableData")
            let floats = raw!.bindMemory(to: Float.self, capacity: elementCount)
            results[name] = Tensor(shape: shape, data: Array(UnsafeBufferPointer(start: floats, count: elementCount)))
        }
        return results
    }
}
