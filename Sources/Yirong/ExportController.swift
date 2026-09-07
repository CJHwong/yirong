import Foundation
import Combine
import FaceSwapKit

/// Runs a file export without disturbing the live preview.
///
/// Builds its own pipeline rather than borrowing the preview's: export settings
/// differ, restoration is far too slow to have running live, and the preview
/// keeps working while a file renders.
@MainActor
final class ExportController: ObservableObject {
    struct Settings {
        var enhance = false
        var mouthMask = false
        var occlusion = true
        var allFaces = false
        var modelID = SwapModelSpec.all.first?.id ?? ""
    }

    enum State: Equatable {
        case idle
        case preparing
        case running(frames: Int, total: Int, millisecondsPerFrame: Double)
        case finished(URL)
        case failed(String)
    }

    @Published var state: State = .idle
    @Published var settings = Settings()
    @Published var isPresented = false

    private var exporter: VideoExporter?
    /// Set when the user cancels before the exporter exists, then handed to
    /// the exporter the moment one is created.
    private var cancelledWhilePreparing = false

    var isRunning: Bool {
        switch state {
        case .preparing, .running: return true
        default: return false
        }
    }

    func cancel() {
        if let exporter {
            exporter.isCancelled = true
        } else {
            cancelledWhilePreparing = true
        }
    }

    func run(source: URL, destination: URL, modelsDirectory: URL, sourceFace: URL?) {
        state = .preparing
        cancelledWhilePreparing = false
        let settings = self.settings

        // `self` is captured once here rather than inside each hop, which the
        // Swift 6 concurrency rules require.
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let prepared = try await prepare(
                    settings: settings, modelsDirectory: modelsDirectory)
                try cancelled(prepared.exporter)
                guard let sourceFace, let faceImage = ImageIOHelper.load(sourceFace),
                      try prepared.pipeline.setSource(faceImage) else {
                    await MainActor.run { self.state = .failed(String(localized: "export.noSourceFace")) }
                    return
                }
                try cancelled(prepared.exporter)

                try await prepared.exporter.export(
                    source: source, to: destination, allFaces: settings.allFaces
                ) { progress in
                    Task { @MainActor in
                        self.state = .running(frames: progress.framesWritten,
                                               total: progress.totalFrames,
                                               millisecondsPerFrame: progress.millisecondsPerFrame)
                    }
                }
                await MainActor.run { self.state = .finished(destination) }
            } catch {
                await MainActor.run { self.state = .failed("\(error)") }
            }
            await MainActor.run { self.exporter = nil }
        }
    }

    /// The pipeline and exporter a prepared export carries.
    private struct Prepared {
        let pipeline: FaceSwapPipeline
        let exporter: VideoExporter
    }

    /// Builds the pipeline and its optional models, checking the cancel flag
    /// between every expensive step. The pipeline's three model loads are the
    /// one stretch cancel cannot reach; everything after them is checked.
    @MainActor
    private func prepare(settings: Settings, modelsDirectory: URL) async throws -> Prepared {
        let spec = SwapModelSpec.all.first { $0.id == settings.modelID }
            ?? SwapModelSpec.inswapper128
        let pipeline = try FaceSwapPipeline(modelsDirectory: modelsDirectory, spec: spec)
        let exporter = VideoExporter(pipeline: pipeline)
        self.exporter = exporter
        if cancelledWhilePreparing {
            exporter.isCancelled = true
            cancelledWhilePreparing = false
        }

        pipeline.mouthMaskEnabled = settings.mouthMask
        pipeline.occlusionMaskEnabled = settings.occlusion
        try cancelled(exporter)
        if settings.occlusion {
            if let occluder = try? FaceOccluder(
                modelPath: modelsDirectory.appendingPathComponent(ModelCatalog.occluderFile).path) {
                pipeline.attach(occluder: occluder)
            }
        }
        try cancelled(exporter)
        if settings.mouthMask {
            if let landmarks = try? LandmarkDetector(
                modelPath: modelsDirectory.appendingPathComponent("2d106det_192.onnx").path) {
                pipeline.attach(landmarkDetector: landmarks)
            }
        }
        try cancelled(exporter)
        if settings.enhance {
            try pipeline.enableEnhancer()
            try cancelled(exporter)
        }
        return Prepared(pipeline: pipeline, exporter: exporter)
    }

    private nonisolated func cancelled(_ exporter: VideoExporter) throws {
        if exporter.isCancelled { throw VideoExporter.ExportError.cancelled }
    }
}
