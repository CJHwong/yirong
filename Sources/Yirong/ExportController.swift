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

    var isRunning: Bool {
        switch state {
        case .preparing, .running: return true
        default: return false
        }
    }

    func cancel() {
        exporter?.isCancelled = true
    }

    func run(source: URL, destination: URL, modelsDirectory: URL, sourceFace: URL?) {
        state = .preparing
        let settings = self.settings

        // `self` is captured once here rather than inside each hop, which the
        // Swift 6 concurrency rules require.
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let spec = SwapModelSpec.all.first { $0.id == settings.modelID }
                    ?? SwapModelSpec.inswapper128
                let pipeline = try FaceSwapPipeline(modelsDirectory: modelsDirectory, spec: spec)
                pipeline.mouthMaskEnabled = settings.mouthMask
                pipeline.occlusionMaskEnabled = settings.occlusion
                if settings.occlusion {
                    if let occluder = try? FaceOccluder(
                        modelPath: modelsDirectory.appendingPathComponent(ModelCatalog.occluderFile).path) {
                        pipeline.attach(occluder: occluder)
                    }
                }
                if settings.mouthMask {
                    if let landmarks = try? LandmarkDetector(
                        modelPath: modelsDirectory.appendingPathComponent("2d106det_192.onnx").path) {
                        pipeline.attach(landmarkDetector: landmarks)
                    }
                }
                if settings.enhance { try pipeline.enableEnhancer() }

                guard let sourceFace, let faceImage = ImageIOHelper.load(sourceFace),
                      try pipeline.setSource(faceImage) else {
                    await MainActor.run { self.state = .failed(String(localized: "export.noSourceFace")) }
                    return
                }

                let exporter = VideoExporter(pipeline: pipeline)
                await MainActor.run { self.exporter = exporter }

                try await exporter.export(source: source, to: destination,
                                          allFaces: settings.allFaces) { progress in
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
        }
    }
}
