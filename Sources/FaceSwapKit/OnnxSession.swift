import COnnxRuntime
import Foundation

/// Opening a session: the handles, the CoreML cache and its maintenance.
/// Kept out of the model class so its body stays small.
extension OnnxModel {
/// The raw handles a session opening acquires. The opener owns them until
/// it returns successfully; on a throw it releases whatever it gathered,
/// because a Swift init that throws never runs `deinit`.
struct Opened {
    let session: OpaquePointer
    let memoryInfo: OpaquePointer
    let inputBuffers: [UnsafeMutablePointer<CChar>]
    let outputBuffers: [UnsafeMutablePointer<CChar>]
    let inputShapes: [String: [Int64]]
}

static func openSession(api: UnsafePointer<OrtApi>, env: OpaquePointer,
                        path: String, options: OpaquePointer?,
                        cacheDirectory: String?) throws -> Opened {
    let runtime = OnnxRuntime.shared

    var session: OpaquePointer?
    try runtime.check(api.pointee.CreateSession(env, path, options, &session), "CreateSession(\(path))")
    guard let session else { throw OnnxError.runtime("CreateSession(\(path)) returned no session") }

    if let cacheDirectory { discardUncompiledCopies(in: cacheDirectory) }

    var memoryInfo: OpaquePointer?
    var inputBuffers: [UnsafeMutablePointer<CChar>] = []
    var outputBuffers: [UnsafeMutablePointer<CChar>] = []
    do {
        var allocator: UnsafeMutablePointer<OrtAllocator>?
        try runtime.check(api.pointee.GetAllocatorWithDefaultOptions(&allocator), "GetAllocator")
        guard let allocator else { throw OnnxError.runtime("GetAllocator returned no allocator") }
        try runtime.check(
            api.pointee.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memoryInfo),
            "CreateCpuMemoryInfo")
        guard let memoryInfo else {
            throw OnnxError.runtime("CreateCpuMemoryInfo returned no memory info")
        }

        var inputCount = 0
        try runtime.check(api.pointee.SessionGetInputCount(session, &inputCount), "SessionGetInputCount")
        var outputCount = 0
        try runtime.check(api.pointee.SessionGetOutputCount(session, &outputCount), "SessionGetOutputCount")

        for index in 0..<inputCount {
            var name: UnsafeMutablePointer<CChar>?
            try runtime.check(
                api.pointee.SessionGetInputName(session, index, allocator, &name),
                "SessionGetInputName(\(index))")
            inputBuffers.append(strdup(name!)!)
            _ = api.pointee.AllocatorFree(allocator, name)
        }
        for index in 0..<outputCount {
            var name: UnsafeMutablePointer<CChar>?
            try runtime.check(
                api.pointee.SessionGetOutputName(session, index, allocator, &name),
                "SessionGetOutputName(\(index))")
            outputBuffers.append(strdup(name!)!)
            _ = api.pointee.AllocatorFree(allocator, name)
        }

        let shapes = try readDeclaredShapes(api: api, session: session,
                                            inputBuffers: inputBuffers)
        return Opened(
            session: session, memoryInfo: memoryInfo, inputBuffers: inputBuffers,
            outputBuffers: outputBuffers, inputShapes: shapes)
    } catch {
        api.pointee.ReleaseSession(session)
        inputBuffers.forEach { free($0) }
        outputBuffers.forEach { free($0) }
        if let memoryInfo { api.pointee.ReleaseMemoryInfo(memoryInfo) }
        throw error
    }
}

    /// Reads each graph input's declared shape.
    private static func readDeclaredShapes(api: UnsafePointer<OrtApi>, session: OpaquePointer,
                                           inputBuffers: [UnsafeMutablePointer<CChar>]) throws -> [String: [Int64]] {
        let runtime = OnnxRuntime.shared
        var shapes: [String: [Int64]] = [:]
        for (index, buffer) in inputBuffers.enumerated() {
            var typeInfo: OpaquePointer?
            try runtime.check(
                api.pointee.SessionGetInputTypeInfo(session, index, &typeInfo),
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
            shapes[String(cString: buffer)] = dims
        }
        return shapes
    }

/// Guards the cache maintenance. Two sessions of the same model loading at
/// once (for example the same swapper under two CoreML tunings) would
/// otherwise delete each other's entries mid-compile.
static let cacheLock = NSLock()

/// Maintenance only deletes entries this old. A compile can run for
/// seconds to minutes, and its directory is being written throughout, so
/// anything younger may belong to a load that is still in flight.
static let cacheEntryQuietPeriod: TimeInterval = 15 * 60

/// Where CoreML keeps the compiled form of this model.
///
/// onnxruntime does not check whether the ONNX file still matches what it
/// cached, so the key carries the file's size and modification date. A
/// replaced or regenerated model then lands on a different path instead of
/// loading a compilation of something else.
static func cacheDirectory(for modelPath: String, tuning: CoreMLTuning) -> String? {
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
    cacheLock.lock()
    defer { cacheLock.unlock() }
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
    cacheLock.lock()
    defer { cacheLock.unlock() }
    for key in keys {
        let model = key.appendingPathComponent("0_dynamic_mlprogram/model")
        let compiled = model.appendingPathComponent("compiled_model.mlmodelc")
        let uncompiled = model.appendingPathComponent("Data")
        // Only once the compiled form is definitely there, and only once
        // the entry has settled: a fresh entry may belong to a load that
        // is still reading it.
        guard FileManager.default.fileExists(atPath: compiled.path),
              FileManager.default.fileExists(atPath: uncompiled.path),
              Self.isQuietlyOld(key) else { continue }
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
        guard candidate != key, candidate.hasPrefix(name + "-"),
              Self.isQuietlyOld(entry) else { continue }
        try? FileManager.default.removeItem(at: entry)
    }
}

/// True when the entry's last write is older than the quiet period.
private static func isQuietlyOld(_ entry: URL) -> Bool {
    let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate
    guard let modified else { return false }
    return modified.timeIntervalSinceNow < -cacheEntryQuietPeriod
}
}
