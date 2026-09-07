import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Wires detection, recognition, swapping and compositing into one object.
/// The source identity is embedded once and reused for every frame.
public final class FaceSwapPipeline {
    public let detector: FaceDetector
    public let recognizer: FaceRecognizer
    /// The model doing the swap. Replaced only by `use(spec:)`, under the
    /// settings lock.
    public var swapper: FaceSwapper {
        settingsLock.withLock { settings.swapper }
    }
    private let modelsDirectory: URL

    /// Every setting the render path reads and every setter writes. One lock
    /// covers the whole struct, so a setter called from another queue can
    /// never race a frame that the render queue is building. `swapStage`
    /// snapshots the struct once at the top, so a frame is judged with one
    /// consistent view of the settings.
    struct Tunables {
        var swapper: FaceSwapper
        var compositor: Compositor
        var occluder: FaceOccluder?
        var landmarkDetector: LandmarkDetector?
        var mouthMask = MouthMask()
        var mouthMaskEnabled = false
        var opacity: Float = 1.0
        var enhancer: FaceEnhancer?
        var enhancerCompositor: Compositor?
        var enhancerBlend: Float = 0.8
        var occlusionMaskEnabled = false
        var skipsPoorFaces = true
        var maximumDeformation: Float = 0.15
        var maximumScaleChange: Float = 0.12
        var detectionInterval = 1
        var colourMatch: Float = 0
        var sharpness: Float = 0.6
        var sourceEmbedding: [Float]?
        /// Frame counter for the detection interval. Reset from whatever
        /// queue sets `detectionInterval`, so it rides the same lock.
        var frameIndex = 0
    }

    private var settings: Tunables
    private let settingsLock = NSLock()

    /// Set once per frame by the render queue and read by the interface.
    private var lastTimingsStorage = Timings()
    private let timingsLock = NSLock()

    /// Kept so the two cross-queue state changes below (`use`, `attach`) can
    /// see what they are replacing. The tracker, the quality gate and the
    /// frame index stay outside the lock: they are meaningful only when the
    /// render path itself is serial, which is the caller's contract.
    /// The occluder runs beside the swap on its own queue.
    let occlusionQueue = DispatchQueue(label: "faceswap.occlusion", qos: .userInitiated)
    private let tracker = FaceTracker()
    private var qualityGate = QualityGate()

    /// Optional 106-point landmarks, needed only by the mouth mask.
    public var landmarkDetector: LandmarkDetector? {
        settingsLock.withLock { settings.landmarkDetector }
    }

    /// Keeps the target's own mouth instead of the source's, so speech looks
    /// right. Costs the landmark model plus the blend, about 3ms.
    public var mouthMaskEnabled: Bool {
        get { settingsLock.withLock { settings.mouthMaskEnabled } }
        set { settingsLock.withLock { settings.mouthMaskEnabled = newValue } }
    }

    /// How far the mouth region extends.
    public var mouthMaskSize: Float {
        get { settingsLock.withLock { settings.mouthMask.size } }
        set { settingsLock.withLock { settings.mouthMask.size = newValue } }
    }

    /// How strongly the swapped face replaces the original. 1 is a full swap.
    public var opacity: Float {
        get { settingsLock.withLock { settings.opacity } }
        set { settingsLock.withLock { settings.opacity = newValue } }
    }

    /// Optional face restoration. Far too slow for live preview at about 623ms
    /// a frame; intended for stills and file export.
    public var enhancer: FaceEnhancer? {
        settingsLock.withLock { settings.enhancer }
    }

    /// How strongly the restored face replaces the swapped one. facefusion
    /// defaults to 80%, since full strength tends to look plastic.
    public var enhancerBlend: Float {
        get { settingsLock.withLock { settings.enhancerBlend } }
        set { settingsLock.withLock { settings.enhancerBlend = newValue } }
    }

    public var occluder: FaceOccluder? {
        settingsLock.withLock { settings.occluder }
    }

    /// Excludes whatever is in front of the face from the paste, so a raised
    /// hand stays in front instead of being painted over. Costs about 28ms.
    ///
    /// Setting this does not load anything. The occluder arrives through
    /// `attach(occluder:)` and the flag takes effect once it has, so enabling
    /// it never stalls a frame.
    public var occlusionMaskEnabled: Bool {
        get { settingsLock.withLock { settings.occlusionMaskEnabled } }
        set { settingsLock.withLock { settings.occlusionMaskEnabled = newValue } }
    }

    public var isOccluderReady: Bool { occluder != nil }
    public var isLandmarkDetectorReady: Bool { landmarkDetector != nil }

    public func attach(occluder: FaceOccluder) {
        settingsLock.withLock { settings.occluder = occluder }
    }

    public func attach(landmarkDetector: LandmarkDetector) {
        settingsLock.withLock { settings.landmarkDetector = landmarkDetector }
    }

    /// Paths for the models that are not needed to render the first swap.
    public func deferredModelPaths() -> (occluder: String, landmarks: String) {
        (modelsDirectory.appendingPathComponent(ModelCatalog.occluderFile).path,
         modelsDirectory.appendingPathComponent(ModelCatalog.landmarksFile).path)
    }

    /// Skips the swap when the face is turned too far, partly covered, or has
    /// changed shape abruptly, so the caller can hold a good frame instead.
    public var skipsPoorFaces: Bool {
        get { settingsLock.withLock { settings.skipsPoorFaces } }
        set { settingsLock.withLock { settings.skipsPoorFaces = newValue } }
    }

    /// Non-rigid landmark change, relative to eye spacing, past which the frame
    /// is not trusted. Measured over live camera: normal movement sits at 0.011
    /// median and 0.074 at the 90th percentile, with the tail above 0.23 being
    /// the frames where landmarks disagree with themselves.
    ///
    /// Checked immediately rather than through the smoothed quality gate. A
    /// leak is a single frame: by the time an average reacts, the real face has
    /// already been shown.
    public var maximumDeformation: Float {
        get { settingsLock.withLock { settings.maximumDeformation } }
        set { settingsLock.withLock { settings.maximumDeformation = newValue } }
    }

    /// Frame-to-frame size jump, as |log| of the ratio. A patch that shrinks
    /// abruptly uncovers whatever it was hiding.
    public var maximumScaleChange: Float {
        get { settingsLock.withLock { settings.maximumScaleChange } }
        set { settingsLock.withLock { settings.maximumScaleChange = newValue } }
    }

    /// Run detection on one frame in this many. The tracked landmarks stand in
    /// on the frames that are skipped. 1 detects every frame.
    ///
    /// Detection is 16ms of a 91ms frame, so skipping two frames in three saves
    /// about 11ms. The cost is that a moving face is aligned from landmarks up
    /// to two frames old, which shows as the swap trailing quick movement.
    public var detectionInterval: Int {
        get { settingsLock.withLock { settings.detectionInterval } }
        set {
            settingsLock.withLock {
                settings.detectionInterval = newValue
                settings.frameIndex = 0
            }
        }
    }

    /// How strongly the swapped face is matched to the lighting of the face it
    /// replaces.
    ///
    /// Off by default, because it barely does anything. The swapper already
    /// takes the target crop as input, so its output carries that lighting;
    /// measured against a heavy warm cast, matching closed the gap to
    /// neighbouring skin from 11.6 to 11.0. What mismatch remains is against
    /// the skin outside the crop, which this cannot see.
    public var colourMatch: Float {
        get { settingsLock.withLock { settings.colourMatch } }
        set { settingsLock.withLock { settings.colourMatch = newValue } }
    }

    /// Unsharp strength applied to the swapped patch before it is pasted.
    /// 0 disables it. Around 0.6 counteracts the softening from magnifying a
    /// 256px patch onto a larger face without looking crunchy.
    public var sharpness: Float {
        get { settingsLock.withLock { settings.sharpness } }
        set { settingsLock.withLock { settings.sharpness = newValue } }
    }

    /// Weight given to each new detection when smoothing landmarks.
    public var trackerResponsiveness: Float {
        get { tracker.responsiveness }
        set { tracker.responsiveness = newValue }
    }

    public typealias Timings = PipelineTimings

    public var lastTimings: Timings {
        timingsLock.withLock { lastTimingsStorage }
    }

    public init(modelsDirectory: URL, spec: SwapModelSpec = .inswapper128) throws {
        self.modelsDirectory = modelsDirectory
        detector = try FaceDetector(
            modelPath: modelsDirectory.appendingPathComponent("det_10g_640.onnx").path)
        recognizer = try FaceRecognizer(
            modelPath: modelsDirectory.appendingPathComponent("w600k_r50_112.onnx").path)
        let swapper = try FaceSwapper(spec: spec, modelsDirectory: modelsDirectory)
        settings = Tunables(swapper: swapper, compositor: Compositor(patchSize: spec.cropSize))

        // Detection, recognition and the swapper are all a first swap needs.
        // The landmark model and the occluder are attached later, so their
        // compilation does not sit between launch and the first frame.
    }

    /// Loads the restoration model. Call once; it costs a couple of seconds.
    public func enableEnhancer(spec: FaceEnhancer.Spec = .gfpgan14) throws {
        let existing = settingsLock.withLock { settings.enhancer }
        guard existing == nil else { return }
        let model = try FaceEnhancer(spec: spec, modelsDirectory: modelsDirectory)
        let compositor = Compositor(patchSize: spec.size)
        settingsLock.withLock {
            guard settings.enhancer == nil else { return }
            settings.enhancer = model
            settings.enhancerCompositor = compositor
        }
    }

    public func disableEnhancer() {
        settingsLock.withLock {
            settings.enhancer = nil
            settings.enhancerCompositor = nil
        }
    }

    /// Swaps in a different swapper model. The source embedding is kept, since
    /// it is a plain ArcFace vector; only its conversion differs per model.
    public func use(spec: SwapModelSpec) throws {
        let current = settingsLock.withLock { settings.swapper }
        guard spec.id != current.spec.id else { return }
        let swapper = try FaceSwapper(spec: spec, modelsDirectory: modelsDirectory)
        let compositor = Compositor(patchSize: spec.cropSize)
        settingsLock.withLock {
            settings.swapper = swapper
            settings.compositor = compositor
        }
    }

    public var hasSource: Bool {
        settingsLock.withLock { settings.sourceEmbedding != nil }
    }

    /// Picks the largest face in `image` as the identity to paint onto targets.
    @discardableResult
    public func setSource(_ image: ImageBuffer) throws -> Bool {
        // A still source image gets its own detection, never the tracked one.
        let faces = try detector.detect(in: image)
        guard let face = faces.max(by: { $0.box.area < $1.box.area }) else { return false }
        let embedding = try recognizer.embed(face: face, in: image)
        settingsLock.withLock { settings.sourceEmbedding = embedding }
        return true
    }

    /// Swaps every detected face in `frame`. Returns the frame untouched when
    /// no source has been set or no face is found.
    public func process(_ frame: ImageBuffer, allFaces: Bool = false) throws -> ImageBuffer {
        let swapped = try swapStage(frame, allFaces: allFaces)
        let result = try swapped.composite(into: frame)
        timingsLock.withLock { lastTimingsStorage = result.timings }
        return result.image
    }

    /// Stage one: everything up to the paste. Detects, judges, swaps and
    /// masks, and returns what the paste needs. Live use runs this on one
    /// queue and `SwappedFrame.composite` on another, so the GPU starts the
    /// next frame while the CPU is still painting this one.
    public func swapStage(_ frame: ImageBuffer, allFaces: Bool = false) throws -> SwappedFrame {
        var timings = Timings()
        // One snapshot per frame: the settings a frame is judged with cannot
        // change underneath it.
        let setting = settingsLock.withLock { settings }
        guard let sourceEmbedding = setting.sourceEmbedding else {
            return handoff(setting, faces: [], timings: timings)
        }

        let shouldDetect = settingsLock.withLock { () -> Bool in
            let should = setting.detectionInterval <= 1
                || settings.frameIndex % setting.detectionInterval == 0
            settings.frameIndex &+= 1
            return should
        }

        var clock = Date()
        let faces: [Face]
        if shouldDetect {
            faces = tracker.update(with: try detector.detect(in: frame))
        } else {
            faces = tracker.faces
        }
        timings.detectMilliseconds = Date().timeIntervalSince(clock) * 1000
        guard !faces.isEmpty else { return handoff(setting, faces: [], timings: timings) }

        let targets = allFaces ? faces : [faces.max(by: { $0.box.area < $1.box.area })!]

        // Judged on the primary face; with several faces the largest governs.
        timings.deformation = tracker.deformation
        timings.scaleChange = tracker.scaleChange

        // An abrupt change means the patch is about to land somewhere different
        // from last frame, uncovering pixels it used to hide.
        if setting.skipsPoorFaces,
           tracker.deformation > setting.maximumDeformation
                || tracker.scaleChange > setting.maximumScaleChange {
            return handoff(setting, faces: [], timings: timings)
        }

        if let primary = targets.first {
            let quality = FaceQuality.measure(
                face: primary, template: setting.swapper.spec.template,
                cropSize: setting.swapper.cropSize)
            let usable = qualityGate.accept(quality.confidence)
            timings.faceQuality = qualityGate.smoothedScore
            if setting.skipsPoorFaces && !usable {
                return handoff(setting, faces: [], timings: timings)
            }
        }

        var swapped: [SwappedFrame.SwappedFace] = []
        for target in targets {
            swapped.append(try swappedFace(
                setting: setting, sourceEmbedding: sourceEmbedding,
                target: target, frame: frame, timings: &timings))
        }
        timings.facesSwapped = swapped.count
        return handoff(setting, faces: swapped, timings: timings)
    }
}
