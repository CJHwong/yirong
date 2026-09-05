import Foundation

/// What the app needs, where it comes from, and under what terms.
///
/// Nothing is redistributed. Each file is fetched from whoever published it, so
/// the terms a user accepts are that publisher's. Several are non-commercial or
/// research-only, which is exactly why they cannot be shipped inside the app.
public enum ModelCatalog {
    /// How a file is obtained. insightface publishes its three models as one
    /// archive, so they are fetched together rather than three times.
    public enum Source: Sendable {
        case file(URL)
        case archiveMember(archive: URL, member: String)
    }

    /// What to do with a file once it has arrived.
    public enum Preparation: Sendable {
        case none
        case pinInputs([String: [Int64]])
        case pinBatch
        /// Pin the batch, then rewrite the ConvTranspose padding CoreML rejects.
        case pinBatchThenCropPads
        /// Read inswapper's projection matrix out of another installed model.
        case embeddingMap(from: String)
    }

    public struct Entry: Identifiable, Sendable {
        public let id: String
        /// Name once installed.
        public let fileName: String
        public let source: Source
        public let preparation: Preparation
        public let purpose: String
        public let licence: String
        /// Needed before the first swap can be rendered.
        public let required: Bool
    }

    /// Download sizes, keyed by the URL each one covers, for showing progress
    /// before any bytes arrive.
    public static let megabytes: [String: Int] = [
        buffaloArchive.absoluteString: 275,
        facefusion("models-3.0.0", "inswapper_128_fp16.onnx").absoluteString: 265,
        facefusion("models-3.1.0", "xseg_1.onnx").absoluteString: 67,
        facefusion("models-3.3.0", "hyperswap_1c_256.onnx").absoluteString: 384,
        facefusion("models-3.0.0", "gfpgan_1.4.onnx").absoluteString: 325,
    ]

    static func facefusion(_ repo: String, _ file: String) -> URL {
        URL(string: "https://huggingface.co/facefusion/\(repo)/resolve/main/\(file)")!
    }

    /// insightface's own release. Their copies elsewhere are re-exports and are
    /// not byte-identical, so this is the one to trust.
    static let buffaloArchive = URL(
        string: "https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip")!

    /// Installed names that other code has to reach by hand. A name repeated at
    /// the call sites goes stale the moment a preparation changes, so the
    /// catalogue owns it and everyone else asks.
    public static let occluderFile = "xseg_1_b1_coreml.onnx"
    public static let landmarksFile = "2d106det_192.onnx"

    public static let entries: [Entry] = [
        Entry(id: "detector", fileName: "det_10g_640.onnx",
              source: .archiveMember(archive: buffaloArchive, member: "det_10g.onnx"),
              preparation: .pinInputs(["input.1": [1, 3, 640, 640]]),
              purpose: "Finds faces and their five landmarks",
              licence: "InsightFace · non-commercial", required: true),

        Entry(id: "recognizer", fileName: "w600k_r50_112.onnx",
              source: .archiveMember(archive: buffaloArchive, member: "w600k_r50.onnx"),
              preparation: .pinBatch,
              purpose: "Turns a face into the identity the swapper needs",
              licence: "InsightFace · non-commercial", required: true),

        Entry(id: "landmarks", fileName: landmarksFile,
              source: .archiveMember(archive: buffaloArchive, member: "2d106det.onnx"),
              preparation: .pinBatch,
              purpose: "Dense landmarks, for the mouth mask",
              licence: "InsightFace · non-commercial", required: false),

        Entry(id: "swapper", fileName: "inswapper_128_fp16.onnx",
              source: .file(facefusion("models-3.0.0", "inswapper_128_fp16.onnx")),
              preparation: .none,
              purpose: "Performs the swap",
              licence: "InsightFace · non-commercial", required: true),

        Entry(id: "embeddingMap", fileName: "emap.bin",
              source: .file(facefusion("models-3.0.0", "inswapper_128_fp16.onnx")),
              preparation: .embeddingMap(from: "inswapper_128_fp16.onnx"),
              purpose: "The swapper's own projection matrix",
              licence: "InsightFace · non-commercial", required: true),

        // The name records both preparations: batch pinned to one, and the
        // padding rewritten so CoreML compiles the graph in a single piece
        // rather than seven. See ConvTransposeCropRewriter.
        Entry(id: "occluder", fileName: occluderFile,
              source: .file(facefusion("models-3.1.0", "xseg_1.onnx")),
              preparation: .pinBatchThenCropPads,
              purpose: "Finds what is in front of the face",
              licence: "DeepFaceLab · GPL-3.0", required: false),

        Entry(id: "hyperswap", fileName: "hyperswap_1c_256.onnx",
              source: .file(facefusion("models-3.3.0", "hyperswap_1c_256.onnx")),
              preparation: .none,
              purpose: "Alternative swapper, faster and 256px",
              licence: "Research only", required: false),

        Entry(id: "enhancer", fileName: "gfpgan_1.4.onnx",
              source: .file(facefusion("models-3.0.0", "gfpgan_1.4.onnx")),
              preparation: .none,
              purpose: "Restores detail when exporting a file",
              licence: "TencentARC · Apache-2.0", required: false),
    ]

    /// Files an older version installed that nothing reads any more.
    ///
    /// A superseded model is not small, and leaving it behind means every
    /// upgrade adds another one. The name is the whole record of what a file
    /// was prepared for, so a changed preparation always means a changed name.
    public static let superseded = ["xseg_1_b1.onnx"]

    /// Deletes superseded files. Returns what it removed.
    @discardableResult
    public static func removeSuperseded(in directory: URL) -> [String] {
        superseded.filter { name in
            let path = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: path.path) else { return false }
            return (try? FileManager.default.removeItem(at: path)) != nil
        }
    }

    public static func missing(in directory: URL, requiredOnly: Bool = false) -> [Entry] {
        entries.filter { entry in
            if requiredOnly && !entry.required { return false }
            return !FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(entry.fileName).path)
        }
    }

    /// Distinct downloads behind a set of entries, so one archive serving three
    /// models is counted and fetched once.
    public static func downloads(for entries: [Entry]) -> [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for entry in entries {
            let url: URL
            switch entry.source {
            case .file(let fileURL): url = fileURL
            case .archiveMember(let archive, _): url = archive
            }
            // A derived file needs no download of its own.
            if case .embeddingMap = entry.preparation { continue }
            if seen.insert(url.absoluteString).inserted { urls.append(url) }
        }
        return urls
    }
}
