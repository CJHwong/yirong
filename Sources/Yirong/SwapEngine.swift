import Foundation
import CoreGraphics
import Combine
import FaceSwapKit

/// Pipeline plus the flags the capture queue needs, kept off the main actor.
///
/// The camera delivers 30 frames a second while a swap takes about 100ms, so
/// most frames must be discarded. The discard decision has to happen on the
/// capture queue before the pixel buffer is copied: converting a 3.7MB frame
/// and hopping it to the main actor only to drop it there wastes most of the
/// budget, which is what limited an earlier version to 3.6 fps.
private final class EngineState: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false

    var pipeline: FaceSwapPipeline?

    private var latest: ImageBuffer?
    /// The most recent camera frame, before any swapping. Kept under the same
    /// lock as the busy flag, since the capture queue writes it while the main
    /// actor may be reading it.
    func remember(frame: ImageBuffer) {
        lock.lock(); latest = frame; lock.unlock()
    }
    func latestFrame() -> ImageBuffer? {
        lock.lock(); defer { lock.unlock() }
        return latest
    }
    private var _swapEnabled = true
    private var _sourceLoaded = false
    private var _allFaces = false

    /// Claims the pipeline for one frame. False means a frame is still running.
    func beginFrame() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if busy { return false }
        busy = true
        return true
    }

    func endFrame() {
        lock.lock(); busy = false; lock.unlock()
    }

    var settings: (swap: Bool, allFaces: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (_swapEnabled && _sourceLoaded, _allFaces)
    }

    func update(swapEnabled: Bool? = nil, sourceLoaded: Bool? = nil, allFaces: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let swapEnabled { _swapEnabled = swapEnabled }
        if let sourceLoaded { _sourceLoaded = sourceLoaded }
        if let allFaces { _allFaces = allFaces }
    }
}

@MainActor
final class SwapEngine: ObservableObject {
    @Published var previewImage: CGImage?
    @Published var status = String(localized: "status.loading")
    @Published var framesPerSecond: Double = 0
    @Published var lastTimings = FaceSwapPipeline.Timings()
    /// True while the preview is showing a held frame rather than a live one.
    @Published var holdingFrame = false
    /// The occluder finishes loading after the preview has started.
    @Published var occluderReady = false

    /// Webcam previews are normally mirrored, so what you see moves the way you
    /// do. Applied only to the displayed image: the pipeline and any export
    /// keep the camera's own orientation.
    @Published var mirrorPreview = true {
        didSet { UserDefaults.standard.set(mirrorPreview, forKey: "MirrorPreview") }
    }

    /// Shown while a frame is held. One message whatever the cause: which
    /// heuristic stopped the swap is of no use to whoever is looking at it.
    var holdReason: String { String(localized: "hold.lost") }

    /// Repeats the last successfully swapped frame when detection drops out,
    /// instead of falling through to the untouched camera image. Without it a
    /// lost face shows the real one, which is both jarring and the opposite of
    /// what the app is for.
    @Published var holdOnLostFace = true
    /// Stops swapping a face turned too far or partly covered, rather than
    /// producing a twisted result. Pairs with holdOnLostFace.
    /// Keeps whatever is in front of the face in front of it, instead of
    /// painting the swap over a raised hand. Runs beside the swap, so it costs
    /// the frame about nothing and the CPU about one core.
    @Published var occlusionMask = true {
        didSet {
            let enabled = occlusionMask
            work.async { [state] in state.pipeline?.occlusionMaskEnabled = enabled }
        }
    }
    @Published var skipPoorFaces = true {
        didSet {
            let enabled = skipPoorFaces
            work.async { [state] in state.pipeline?.skipsPoorFaces = enabled }
        }
    }

    /// Held for as long as the face is missing, with no time limit.
    ///
    /// A limit meant the real face appeared once it expired, which is the one
    /// outcome this exists to prevent. A frozen preview is obvious, and says so
    /// on screen; a frame of the real face is not obvious and cannot be undone.
    /// Turn the setting off to see the camera as it is.
    private var lastGoodImage: CGImage?
    @Published var sourceLoaded = false
    /// False when the last image chosen carried no detectable face, so the UI
    /// can put the previous one back instead of leaving the swap silently off.
    @Published var lastSourceHadFace = true

    @Published var swapEnabled = true {
        didSet { state.update(swapEnabled: swapEnabled) }
    }
    @Published var allFaces = false {
        didSet { state.update(allFaces: allFaces) }
    }
    /// Detects on one frame in three instead of every frame. Saves about 11ms
    /// but aligns from landmarks up to two frames old, so quick movement trails.
    @Published var fastDetect = true {
        didSet { setDetectionInterval(fastDetect ? 3 : 1) }
    }
    /// Swapper model. The source embedding survives a switch, since it is a
    /// plain ArcFace vector and only its conversion is model specific.
    @Published var modelID: String = SwapModelSpec.inswapper128.id {
        didSet { selectModel(modelID) }
    }
    /// Unsharp strength on the swapped patch. The patch is 128 or 256 pixels
    /// while a close-up face is often 400+, so it is magnified on paste.
    /// Keeps the target's own mouth so speech looks right. Costs about 7ms.
    @Published var mouthMask = false {
        didSet {
            let enabled = mouthMask
            work.async { [state] in state.pipeline?.mouthMaskEnabled = enabled }
        }
    }
    @Published var mouthMaskSize: Double = 1.0 {
        didSet {
            let value = Float(mouthMaskSize)
            work.async { [state] in state.pipeline?.mouthMaskSize = value }
        }
    }
    /// How strongly the swapped face replaces the original.
    @Published var opacity: Double = 1.0 {
        didSet {
            let value = Float(opacity)
            work.async { [state] in state.pipeline?.opacity = value }
        }
    }
    /// How strongly the swapped face is matched to the lighting of the face it
    /// replaces. Measured effect is small, since the swapper already sees the
    /// target crop, but it is exposed so it can be judged on real footage.
    @Published var colourMatch: Double = 0 {
        didSet {
            let amount = Float(colourMatch)
            work.async { [state] in state.pipeline?.colourMatch = amount }
        }
    }
    @Published var sharpness: Double = 0.6 {
        didSet {
            // Capture the value here, on the main actor. Reading it from the
            // work queue is what crashed an earlier version of this file.
            let amount = Float(sharpness)
            work.async { [state] in state.pipeline?.sharpness = amount }
        }
    }

    /// Set YR_TRACE=1 to print a per-stage breakdown to stderr. Set
    /// YR_SOURCE=<path> to preload a source face without using the panel.
    private nonisolated static let tracing = ProcessInfo.processInfo.environment["YR_TRACE"] == "1"
    init() {
        if UserDefaults.standard.object(forKey: "MirrorPreview") != nil {
            mirrorPreview = UserDefaults.standard.bool(forKey: "MirrorPreview")
        }
    }

    private nonisolated let state = EngineState()
    private nonisolated let work = DispatchQueue(label: "swap.pipeline", qos: .userInitiated)
    /// Separate from `work` so compiling the optional models does not sit in
    /// front of a frame waiting to be processed.
    private nonisolated let deferredLoading = DispatchQueue(label: "swap.deferred", qos: .utility)
    private var recentFrameTimes: [Double] = []

    private func selectModel(_ id: String) {
        guard let spec = SwapModelSpec.all.first(where: { $0.id == id }) else { return }
        work.async { [state] in
            do {
                try state.pipeline?.use(spec: spec)
                Task { @MainActor in
                    self.status = String(format: String(localized: "status.model"), spec.displayName)
                        + (spec.licenceNote.map { " · \($0)" } ?? "")
                }
            } catch {
                Task { @MainActor in self.status = "Model switch failed: \(error)" }
            }
        }
    }

    private func setDetectionInterval(_ interval: Int) {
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
                Task { @MainActor in self.status = String(format: String(localized: "status.cannotRead"), url.lastPathComponent) }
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
    func capturePhoto(mirrored: Bool) -> ImageBuffer? {
        guard var frame = state.latestFrame() else { return nil }
        if mirrored { frame = frame.mirroredHorizontally() }
        return frame
    }

    /// Called from the capture queue before any pixel copying happens.
    nonisolated func beginFrameIfIdle() -> Bool { state.beginFrame() }

    /// Gives back a claim taken by `beginFrameIfIdle` for a frame that never
    /// reached `process`.
    nonisolated func discardFrame() { state.endFrame() }

    /// Called from the capture queue with a claimed frame.
    nonisolated func process(frame: ImageBuffer) {
        // Kept unswapped: a photograph of yourself is the point, and the
        // swapped image would make a nonsense source.
        state.remember(frame: frame)
        let (shouldSwap, everyFace) = state.settings
        let started = Date()

        work.async { [state] in
            let queuedMs = Date().timeIntervalSince(started) * 1000
            var output = frame
            var timings = FaceSwapPipeline.Timings()
            var failure: String?

            if shouldSwap, let pipeline = state.pipeline {
                do {
                    output = try pipeline.process(frame, allFaces: everyFace)
                    timings = pipeline.lastTimings
                } catch {
                    failure = String(format: String(localized: "status.frameFailed"), "\(error)")
                }
            }
            let renderStart = Date()
            let image = output.makeCGImage()
            let renderMs = Date().timeIntervalSince(renderStart) * 1000
            let elapsed = Date().timeIntervalSince(started) * 1000
            state.endFrame()

            if Self.tracing {
                FileHandle.standardError.write(String(
                    format: "trace queue %5.1f detect %6.1f swap %6.1f occl %5.1f ran %5.1f blend %6.1f render %5.1f | q %.3f deform %.4f | total %6.1f (%.1f fps)\n",
                    queuedMs, timings.detectMilliseconds, timings.swapMilliseconds,
                    timings.occlusionMilliseconds, timings.occlusionRunMilliseconds,
                    timings.compositeMilliseconds, renderMs,
                    timings.faceQuality, timings.deformation,
                    elapsed, 1000 / max(elapsed, 0.001)
                ).data(using: .utf8)!)
            }

            Task { @MainActor in
                self.present(image: image, swapped: timings.facesSwapped > 0, wanted: shouldSwap)
                self.lastTimings = timings
                self.recordFrame(milliseconds: elapsed)
                if let failure {
                    self.status = failure
                } else if shouldSwap, timings.totalMilliseconds > 0 {
                    self.status = String(
                        format: "detect %.0f ms · swap %.0f ms · blend %.0f ms",
                        timings.detectMilliseconds, timings.swapMilliseconds,
                        timings.compositeMilliseconds)
                }
            }
        }
    }

    /// Chooses between the frame just produced and the last good one.
    private func present(image: CGImage?, swapped: Bool, wanted: Bool) {
        guard let image else { return }

        if swapped {
            lastGoodImage = image
            holdingFrame = false
            previewImage = image
            return
        }

        // Nothing was swapped. Hold only if a swap was expected at all.
        guard wanted, holdOnLostFace, let held = lastGoodImage else {
            holdingFrame = false
            previewImage = image
            return
        }
        holdingFrame = true
        previewImage = held
    }

    private func recordFrame(milliseconds: Double) {
        recentFrameTimes.append(milliseconds)
        if recentFrameTimes.count > 20 { recentFrameTimes.removeFirst() }
        let mean = recentFrameTimes.reduce(0, +) / Double(recentFrameTimes.count)
        framesPerSecond = mean > 0 ? 1000 / mean : 0
    }
}
