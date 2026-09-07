import Foundation

/// Fetches and prepares the models.
///
/// Required files come first, so the preview can start while the optional ones
/// are still arriving. Each download lands in a temporary file and is only
/// moved into place once it has been prepared, so an interrupted run leaves
/// nothing half-installed to be mistaken for a working model.
public final class ModelInstaller: NSObject, @unchecked Sendable {
    public struct Progress: Sendable {
        public let entry: String
        public let licence: String
        public let completed: Int
        public let total: Int
        /// 0...1 within the file currently downloading, or nil while preparing.
        public let fraction: Double?
        public let megabytes: Int
    }

    public enum InstallError: Error, CustomStringConvertible {
        case download(String, Int)
        case extraction(String)
        case missingMember(String, String)

        public var description: String {
            switch self {
            case .download(let name, let code): return "\(name) failed to download (HTTP \(code))"
            case .extraction(let name): return "could not unpack \(name)"
            case .missingMember(let member, let archive): return "\(archive) does not contain \(member)"
            }
        }
    }

    private let directory: URL
    private let scratch: URL

    public init(directory: URL) {
        self.directory = directory
        self.scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("YirongDownloads", isDirectory: true)
        super.init()
    }

    /// Installs everything missing. `onProgress` is called on an arbitrary queue.
    public func install(requiredOnly: Bool = false,
                        onProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let missing = ModelCatalog.missing(in: directory, requiredOnly: requiredOnly)
        guard !missing.isEmpty else { return }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let downloads = ModelCatalog.downloads(for: missing)
        var fetched: [String: URL] = [:]

        for (index, url) in downloads.enumerated() {
            let name = url.lastPathComponent
            let size = ModelCatalog.megabytes[url.absoluteString] ?? 0
            let entry = missing.first { entryUses($0, url: url) }
            onProgress(Progress(entry: entry?.purpose ?? name,
                                licence: entry?.licence ?? "",
                                completed: index, total: downloads.count,
                                fraction: 0, megabytes: size))

            let destination = scratch.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try await download(url, to: destination) { fraction in
                    onProgress(Progress(entry: entry?.purpose ?? name,
                                        licence: entry?.licence ?? "",
                                        completed: index, total: downloads.count,
                                        fraction: fraction, megabytes: size))
                }
            }
            fetched[url.absoluteString] = destination
        }

        // Preparing is quick next to downloading, so it runs afterwards in one go.
        onProgress(Progress(entry: "Preparing", licence: "",
                            completed: downloads.count, total: downloads.count,
                            fraction: nil, megabytes: 0))
        for entry in missing {
            try prepare(entry, fetched: fetched)
        }
        try? FileManager.default.removeItem(at: scratch)
    }

    private func entryUses(_ entry: ModelCatalog.Entry, url: URL) -> Bool {
        switch entry.source {
        case .file(let fileURL): return fileURL == url
        case .archiveMember(let archive, _): return archive == url
        }
    }

    private func prepare(_ entry: ModelCatalog.Entry, fetched: [String: URL]) throws {
        let installed = directory.appendingPathComponent(entry.fileName)
        guard !FileManager.default.fileExists(atPath: installed.path) else { return }

        // A derived file reads from something already installed.
        if case .embeddingMap(let sourceName) = entry.preparation {
            try EmbeddingMapExtractor.extract(
                from: directory.appendingPathComponent(sourceName), to: installed)
            return
        }

        let raw: URL
        switch entry.source {
        case .file(let url):
            guard let downloaded = fetched[url.absoluteString] else { return }
            raw = downloaded
        case .archiveMember(let archive, let member):
            guard let downloaded = fetched[archive.absoluteString] else { return }
            let unpacked = scratch.appendingPathComponent(archive.deletingPathExtension().lastPathComponent)
            if !FileManager.default.fileExists(atPath: unpacked.appendingPathComponent(member).path) {
                try unzip(downloaded, into: unpacked)
            }
            raw = unpacked.appendingPathComponent(member)
            guard FileManager.default.fileExists(atPath: raw.path) else {
                throw InstallError.missingMember(member, archive.lastPathComponent)
            }
        }

        try apply(entry.preparation, to: raw, installed: installed, entry: entry)
    }

    /// Runs a downloaded model's preparation steps into the models directory.
    private func apply(_ preparation: ModelCatalog.Preparation,
                       to raw: URL, installed: URL, entry: ModelCatalog.Entry) throws {
        switch preparation {
        case .none:
            try FileManager.default.copyItem(at: raw, to: installed)
        case .pinInputs(let shapes):
            try ModelShapePinner.pin(modelAt: raw, to: installed, inputShapes: shapes)
        case .pinBatch:
            try ModelShapePinner.pin(modelAt: raw, to: installed, pinBatchToOne: true)
        case .pinBatchThenCropPads:
            // Two edits, so the pinned form lands beside the download rather
            // than in the models directory, where a half-prepared file would
            // read as installed.
            let pinned = scratch.appendingPathComponent("pinned-" + entry.fileName)
            try? FileManager.default.removeItem(at: pinned)
            try ModelShapePinner.pin(modelAt: raw, to: pinned, pinBatchToOne: true)
            try ConvTransposeCropRewriter.rewrite(modelAt: pinned, to: installed)
        case .embeddingMap:
            break
        }
    }

    private func unzip(_ archive: URL, into directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-oq", archive.path, "-d", directory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallError.extraction(archive.lastPathComponent)
        }
    }

    /// Downloads through the delegate rather than a completion handler.
    ///
    /// A task created with a completion handler does not call the delegate's
    /// progress methods at all: the handler replaces them. That is why the bar
    /// sat empty and then jumped to full. Driving completion from the delegate
    /// as well keeps progress reporting alive.
    private func download(_ url: URL, to destination: URL,
                          onFraction: @escaping @Sendable (Double) -> Void) async throws {
        let reporter = DownloadReporter(destination: destination, onFraction: onFraction)
        let session = URLSession(configuration: .default, delegate: reporter, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            reporter.setContinuation(continuation)
            session.downloadTask(with: url).resume()
        }
        onFraction(1)
    }
}

/// Reports progress and completes the download.
///
/// The temporary file must be moved before didFinishDownloadingTo returns, or
/// the system deletes it.
private final class DownloadReporter: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onFraction: @Sendable (Double) -> Void

    // Delegate callbacks and the awaiting task touch these from different
    // threads, so the resume-once state goes through a lock.
    private let lock = NSLock()
    private var lastReport = Date.distantPast
    private var finished = false
    private var continuation: CheckedContinuation<Void, Error>?

    init(destination: URL, onFraction: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.onFraction = onFraction
    }

    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func finish(_ result: Result<Void, Error>) {
        let pending: CheckedContinuation<Void, Error>?
        lock.lock()
        if finished {
            pending = nil
        } else {
            finished = true
            pending = continuation
            continuation = nil
        }
        lock.unlock()
        switch result {
        case .success: pending?.resume()
        case .failure(let error): pending?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        // Ten reports a second is plenty for a progress bar.
        lock.lock()
        guard Date().timeIntervalSince(lastReport) > 0.1 else {
            lock.unlock()
            return
        }
        lastReport = Date()
        lock.unlock()
        onFraction(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(.failure(ModelInstaller.InstallError.download(
                destination.lastPathComponent, http.statusCode)))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
}
