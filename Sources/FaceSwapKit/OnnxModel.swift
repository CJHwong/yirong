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

public final class OnnxModel {
    private let runtime = OnnxRuntime.shared
    private let session: OpaquePointer
    private let memoryInfo: OpaquePointer

    public let inputNames: [String]
    public let outputNames: [String]
    /// Declared input shapes. A dimension of -1 means the graph left it dynamic,
    /// which CoreML cannot compile; see `pinmodel --batch1`.
    public let inputShapes: [String: [Int64]]

    private let inputNameBuffers: [UnsafeMutablePointer<CChar>]
    private let outputNameBuffers: [UnsafeMutablePointer<CChar>]

    /// `freeDimensions` pins named dynamic dimensions at session creation.
    ///
    /// CoreML will not compile an unbounded dimension and drops such a model to
    /// the CPU. A shipped app has no way to rewrite the ONNX offline, so the
    /// models are pinned here instead and can be used exactly as downloaded.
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
            cacheDirectory = try Self.appendCoreMLProvider(
                options: options, computeUnits: computeUnits, tuning: tuning, modelPath: path)
        }

        for (name, value) in freeDimensions {
            try runtime.check(
                api.pointee.AddFreeDimensionOverrideByName(options, name, value),
                "AddFreeDimensionOverrideByName(\(name))")
        }

        let handles = try Self.openSession(
            api: api, env: runtime.env, path: path, options: options,
            cacheDirectory: cacheDirectory)
        self.session = handles.session
        self.memoryInfo = handles.memoryInfo
        self.inputNameBuffers = handles.inputBuffers
        self.outputNameBuffers = handles.outputBuffers
        self.inputNames = handles.inputBuffers.map { String(cString: $0) }
        self.outputNames = handles.outputBuffers.map { String(cString: $0) }
        self.inputShapes = handles.inputShapes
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
            results[name] = try readTensor(value)
        }
        return results
    }

    /// Copies one output value's data out of onnxruntime.
    private func readTensor(_ value: OpaquePointer) throws -> Tensor {
        let api = runtime.api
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
        return Tensor(shape: shape, data: Array(UnsafeBufferPointer(start: floats, count: elementCount)))
    }

    /// Appends the CoreML provider and returns the cache directory it was given.
    ///
    /// CoreML compiles the graph on first load, and without somewhere to keep
    /// the result it recompiles on every launch. xseg costs about seven seconds
    /// of that, since it splits into several partitions and each is compiled
    /// separately.
    private static func appendCoreMLProvider(options: OpaquePointer?,
                                             computeUnits: ComputeUnits,
                                             tuning: CoreMLTuning,
                                             modelPath: String) throws -> String? {
        let runtime = OnnxRuntime.shared
        let api = runtime.api
        var keys = ["ModelFormat", "MLComputeUnits"]
        var values = ["MLProgram", computeUnits.rawValue]
        let cacheDirectory = Self.cacheDirectory(for: modelPath, tuning: tuning)
        if let cacheDirectory {
            keys.append("ModelCacheDirectory")
            values.append(cacheDirectory)
        }
        for (key, value) in tuning.providerOptions {
            keys.append(key)
            values.append(value)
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
        return cacheDirectory
    }
}
