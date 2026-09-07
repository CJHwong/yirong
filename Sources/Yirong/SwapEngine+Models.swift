import FaceSwapKit
import Foundation

/// The model switch and the deferred model loads. Kept out of the engine
/// class so its body stays small.
extension SwapEngine {
func selectModel(_ id: String) {
    guard let spec = SwapModelSpec.all.first(where: { $0.id == id }) else { return }
    work.async { [state] in
        do {
            try state.pipeline?.use(spec: spec)
            let note = spec.licenceNote.map { " (\($0))" } ?? ""
            let message = String(format: String(localized: "status.model"), spec.displayName) + note
            Task { @MainActor in self.status = message }
        } catch {
            let message = String(format: String(localized: "status.modelSwitchFailed"), "\(error)")
            Task { @MainActor in self.status = message }
        }
    }
}

func setDetectionInterval(_ interval: Int) {
    work.async { [state] in state.pipeline?.detectionInterval = interval }
}

func loadModels(from directory: URL) {
    let began = Date()
    let settings = (occlusion: occlusionMask, skipPoor: skipPoorFaces,
                    mouth: mouthMask, mouthSize: Float(mouthMaskSize),
                    opacity: Float(opacity), sharpness: Float(sharpness),
                    interval: fastDetect ? 3 : 1, colour: Float(colourMatch))
    work.async { [state] in
        do {
            let pipeline = try FaceSwapPipeline(modelsDirectory: directory)
            pipeline.occlusionMaskEnabled = settings.occlusion
            pipeline.skipsPoorFaces = settings.skipPoor
            pipeline.mouthMaskEnabled = settings.mouth
            pipeline.mouthMaskSize = settings.mouthSize
            pipeline.opacity = settings.opacity
            pipeline.sharpness = settings.sharpness
            pipeline.detectionInterval = settings.interval
            pipeline.colourMatch = settings.colour
            state.pipeline = pipeline
            if Self.tracing {
                FileHandle.standardError.write(String(
                    format: "trace-core models ready in %.2fs\n",
                    Date().timeIntervalSince(began)).data(using: .utf8)!)
            }
            Task { @MainActor in self.status = String(localized: "status.ready") }
            self.loadDeferredModels(for: pipeline)
        } catch {
            Task { @MainActor in self.status = String(format: String(localized: "status.modelLoadFailed"), "\(error)") }
        }
    }
}

/// A new source face invalidates whatever was being held.
private func clearHeldFrame() {
    lastGoodImage = nil
    holdingFrame = false
}

/// Loads the models a first swap does not need, off the frame path.
///
/// The occluder alone costs about 1.7 seconds to compile even from cache,
/// which is most of the wait before anything appears on screen. Building
/// them here and handing them to the pipeline afterwards means the preview
/// starts immediately and gains occlusion a moment later.
private nonisolated func loadDeferredModels(for pipeline: FaceSwapPipeline) {
    let paths = pipeline.deferredModelPaths()
    deferredLoading.async { [state, work] in
        if let landmarks = try? LandmarkDetector(modelPath: paths.landmarks) {
            work.async { state.pipeline?.attach(landmarkDetector: landmarks) }
        }
        let occluderStart = Date()
        if let occluder = try? FaceOccluder(modelPath: paths.occluder) {
            if Self.tracing {
                FileHandle.standardError.write(String(
                    format: "trace-occl occluder ready %.2fs after core\n",
                    Date().timeIntervalSince(occluderStart)).data(using: .utf8)!)
            }
            work.async {
                state.pipeline?.attach(occluder: occluder)
                Task { @MainActor in self.occluderReady = true }
            }
        }
    }
}

func setSource(url: URL) {
    clearHeldFrame()
    work.async { [state] in
        guard let pipeline = state.pipeline else {
            Task { @MainActor in self.status = String(localized: "status.stillLoading") }
            return
        }
        guard let image = ImageIOHelper.load(url) else {
            Task { @MainActor in
                self.status = String(
                    format: String(localized: "status.cannotRead"), url.lastPathComponent)
            }
            return
        }
        do {
            let found = try pipeline.setSource(image)
            state.update(sourceLoaded: found)
            Task { @MainActor in
                self.sourceLoaded = found
                self.lastSourceHadFace = found
                self.status = String(
                    format: String(localized: found ? "status.source" : "status.noFaceInImage"),
                    url.lastPathComponent)
            }
        } catch {
            Task { @MainActor in self.status = String(format: String(localized: "status.sourceFailed"), "\(error)") }
        }
    }
}

/// The current frame, oriented as the preview shows it.
///
/// Mirrored when the preview is, so the photograph matches what was on
/// screen when it was taken rather than arriving flipped. The caller says
/// so, because a window capture is never mirrored even when the camera's
/// own setting is on.
}
