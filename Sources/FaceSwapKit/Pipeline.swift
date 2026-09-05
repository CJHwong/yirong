import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Wires detection, recognition, swapping and compositing into one object.
/// The source identity is embedded once and reused for every frame.
public final class FaceSwapPipeline {
    public let detector: FaceDetector
    public let recognizer: FaceRecognizer
    public private(set) var swapper: FaceSwapper
    private var compositor: Compositor
    private var enhancerCompositor: Compositor?
    private let modelsDirectory: URL

    /// Optional 106-point landmarks, needed only by the mouth mask.
    public private(set) var landmarkDetector: LandmarkDetector?
    private var mouthMask = MouthMask()

    /// Keeps the target's own mouth instead of the source's, so speech looks
    /// right. Costs the landmark model plus the blend, about 3ms.
    public var mouthMaskEnabled = false

    /// How far the mouth region extends.
    public var mouthMaskSize: Float {
        get { mouthMask.size }
        set { mouthMask.size = newValue }
    }

    /// How strongly the swapped face replaces the original. 1 is a full swap.
    public var opacity: Float = 1.0

    /// Optional face restoration. Far too slow for live preview at about 623ms
    /// a frame; intended for stills and file export.
    public private(set) var enhancer: FaceEnhancer?

    /// How strongly the restored face replaces the swapped one. facefusion
    /// defaults to 80%, since full strength tends to look plastic.
    public var enhancerBlend: Float = 0.8
    private let tracker = FaceTracker()
    private var qualityGate = QualityGate()
    public private(set) var occluder: FaceOccluder?

    /// Runs the occluder beside the swap. The mask needs only the alignment,
    /// which is known before the swap starts, so nothing makes it wait.
    private let occlusionQueue = DispatchQueue(label: "faceswap.occlusion", qos: .userInitiated)

    /// Excludes whatever is in front of the face from the paste, so a raised
    /// hand stays in front instead of being painted over. Costs about 28ms.
    ///
    /// Setting this does not load anything. The occluder arrives through
    /// `attach(occluder:)` and the flag takes effect once it has, so enabling
    /// it never stalls a frame.
    public var occlusionMaskEnabled = false

    public var isOccluderReady: Bool { occluder != nil }
    public var isLandmarkDetectorReady: Bool { landmarkDetector != nil }

    public func attach(occluder: FaceOccluder) { self.occluder = occluder }
    public func attach(landmarkDetector: LandmarkDetector) { self.landmarkDetector = landmarkDetector }

    /// Paths for the models that are not needed to render the first swap.
    public func deferredModelPaths() -> (occluder: String, landmarks: String) {
        (modelsDirectory.appendingPathComponent(ModelCatalog.occluderFile).path,
         modelsDirectory.appendingPathComponent(ModelCatalog.landmarksFile).path)
    }

    /// Skips the swap when the face is turned too far, partly covered, or has
    /// changed shape abruptly, so the caller can hold a good frame instead.
    public var skipsPoorFaces = true

    /// Non-rigid landmark change, relative to eye spacing, past which the frame
    /// is not trusted. Measured over live camera: normal movement sits at 0.011
    /// median and 0.074 at the 90th percentile, with the tail above 0.23 being
    /// the frames where landmarks disagree with themselves.
    ///
    /// Checked immediately rather than through the smoothed quality gate. A
    /// leak is a single frame: by the time an average reacts, the real face has
    /// already been shown.
    public var maximumDeformation: Float = 0.15

    /// Frame-to-frame size jump, as |log| of the ratio. A patch that shrinks
    /// abruptly uncovers whatever it was hiding.
    public var maximumScaleChange: Float = 0.12

    private var sourceEmbedding: [Float]?
    private var frameIndex = 0

    /// Run detection on one frame in this many. The tracked landmarks stand in
    /// on the frames that are skipped. 1 detects every frame.
    ///
    /// Detection is 16ms of a 91ms frame, so skipping two frames in three saves
    /// about 11ms. The cost is that a moving face is aligned from landmarks up
    /// to two frames old, which shows as the swap trailing quick movement.
    public var detectionInterval = 1 {
        didSet { frameIndex = 0 }
    }

    /// How strongly the swapped face is matched to the lighting of the face it
    /// replaces.
    ///
    /// Off by default, because it barely does anything. The swapper already
    /// takes the target crop as input, so its output carries that lighting;
    /// measured against a heavy warm cast, matching closed the gap to
    /// neighbouring skin from 11.6 to 11.0. What mismatch remains is against
    /// the skin outside the crop, which this cannot see.
    public var colourMatch: Float = 0

    /// Unsharp strength applied to the swapped patch before it is pasted.
    /// 0 disables it. Around 0.6 counteracts the softening from magnifying a
    /// 256px patch onto a larger face without looking crunchy.
    public var sharpness: Float = 0.6

    /// Weight given to each new detection when smoothing landmarks.
    public var trackerResponsiveness: Float {
        get { tracker.responsiveness }
        set { tracker.responsiveness = newValue }
    }

    public struct Timings {
        public init() {}
        public var detectMilliseconds: Double = 0
        public var swapMilliseconds: Double = 0
        public var compositeMilliseconds: Double = 0
        public var enhanceMilliseconds: Double = 0
        /// How many faces were actually swapped. Zero means the frame came
        /// through untouched, so a caller can hold the previous one rather than
        /// flash the real face.
        public var facesSwapped: Int = 0
        /// Smoothed quality of the chosen face, 1 good and 0 unusable.
        public var faceQuality: Float = 1
        /// What the frame waited for the mask once the swap was done. This is
        /// the occluder's cost to the frame; near zero when it ran hidden.
        public var occlusionMilliseconds: Double = 0
        /// How long the occluder itself ran, beside the swap.
        public var occlusionRunMilliseconds: Double = 0
        /// Non-rigid landmark change since the last frame, relative to eye spacing.
        public var deformation: Float = 0
        /// |log| of the frame-to-frame size ratio.
        public var scaleChange: Float = 0
        public var totalMilliseconds: Double {
            detectMilliseconds + swapMilliseconds + compositeMilliseconds
                + enhanceMilliseconds + occlusionMilliseconds
        }
    }

    public private(set) var lastTimings = Timings()

    public init(modelsDirectory: URL, spec: SwapModelSpec = .inswapper128) throws {
        self.modelsDirectory = modelsDirectory
        detector = try FaceDetector(
            modelPath: modelsDirectory.appendingPathComponent("det_10g_640.onnx").path)
        recognizer = try FaceRecognizer(
            modelPath: modelsDirectory.appendingPathComponent("w600k_r50_112.onnx").path)
        swapper = try FaceSwapper(spec: spec, modelsDirectory: modelsDirectory)
        compositor = Compositor(patchSize: spec.cropSize)

        // Detection, recognition and the swapper are all a first swap needs.
        // The landmark model and the occluder are attached later, so their
        // compilation does not sit between launch and the first frame.
    }

    /// Loads the restoration model. Call once; it costs a couple of seconds.
    public func enableEnhancer(spec: FaceEnhancer.Spec = .gfpgan14) throws {
        guard enhancer == nil else { return }
        enhancer = try FaceEnhancer(spec: spec, modelsDirectory: modelsDirectory)
        enhancerCompositor = Compositor(patchSize: spec.size)
    }

    public func disableEnhancer() {
        enhancer = nil
        enhancerCompositor = nil
    }

    /// Swaps in a different swapper model. The source embedding is kept, since
    /// it is a plain ArcFace vector; only its conversion differs per model.
    public func use(spec: SwapModelSpec) throws {
        guard spec.id != swapper.spec.id else { return }
        swapper = try FaceSwapper(spec: spec, modelsDirectory: modelsDirectory)
        compositor = Compositor(patchSize: spec.cropSize)

        // Detection, recognition and the swapper are all a first swap needs.
        // The landmark model and the occluder are attached later, so their
        // compilation does not sit between launch and the first frame.
    }

    public var hasSource: Bool { sourceEmbedding != nil }

    /// Picks the largest face in `image` as the identity to paint onto targets.
    @discardableResult
    public func setSource(_ image: ImageBuffer) throws -> Bool {
        // A still source image gets its own detection, never the tracked one.
        let faces = try detector.detect(in: image)
        guard let face = faces.max(by: { $0.box.area < $1.box.area }) else { return false }
        sourceEmbedding = try recognizer.embed(face: face, in: image)
        return true
    }

    /// Swaps every detected face in `frame`. Returns the frame untouched when
    /// no source has been set or no face is found.
    public func process(_ frame: ImageBuffer, allFaces: Bool = false) throws -> ImageBuffer {
        let swapped = try swapStage(frame, allFaces: allFaces)
        let result = try swapped.composite(into: frame)
        lastTimings = result.timings
        return result.image
    }

    /// Stage one: everything up to the paste. Detects, judges, swaps and
    /// masks, and returns what the paste needs. Live use runs this on one
    /// queue and `SwappedFrame.composite` on another, so the GPU starts the
    /// next frame while the CPU is still painting this one.
    public func swapStage(_ frame: ImageBuffer, allFaces: Bool = false) throws -> SwappedFrame {
        var timings = Timings()
        guard let sourceEmbedding else { return handoff(faces: [], timings: timings) }

        let shouldDetect = detectionInterval <= 1 || frameIndex % detectionInterval == 0
        frameIndex &+= 1

        var clock = Date()
        let faces: [Face]
        if shouldDetect {
            faces = tracker.update(with: try detector.detect(in: frame))
        } else {
            faces = tracker.faces
        }
        timings.detectMilliseconds = Date().timeIntervalSince(clock) * 1000
        guard !faces.isEmpty else { return handoff(faces: [], timings: timings) }

        let targets = allFaces ? faces : [faces.max(by: { $0.box.area < $1.box.area })!]

        // Judged on the primary face; with several faces the largest governs.
        timings.deformation = tracker.deformation
        timings.scaleChange = tracker.scaleChange

        // An abrupt change means the patch is about to land somewhere different
        // from last frame, uncovering pixels it used to hide.
        if skipsPoorFaces,
           tracker.deformation > maximumDeformation || tracker.scaleChange > maximumScaleChange {
            return handoff(faces: [], timings: timings)
        }

        if let primary = targets.first {
            let quality = FaceQuality.measure(
                face: primary, template: swapper.spec.template, cropSize: swapper.cropSize)
            let usable = qualityGate.accept(quality.confidence)
            timings.faceQuality = qualityGate.smoothedScore
            if skipsPoorFaces && !usable {
                return handoff(faces: [], timings: timings)
            }
        }

        var swapped: [SwappedFrame.SwappedFace] = []
        for target in targets {
            // Measured on the original frame: the swapped one has the face
            // already painted over whatever was in front of it. The swap
            // recomputes this same alignment; it costs microseconds.
            let transform = similarityTransform(from: target.landmarks, to: swapper.spec.template)
            let pendingMask = startOcclusionMask(for: frame, transform: transform)

            clock = Date()
            var (patch, _) = try swapper.swap(
                target: target, in: frame, sourceEmbedding: sourceEmbedding)
            if colourMatch > 0 {
                // Compared against the face being replaced, at the same crop,
                // so the two are aligned pixel for pixel.
                let original = frame.warped(by: transform,
                                            width: patch.width, height: patch.height)
                ColourMatch.apply(to: &patch, matching: original, strength: colourMatch)
            }
            if sharpness > 0 {
                patch = patch.sharpened(amount: sharpness)
            }
            timings.swapMilliseconds += Date().timeIntervalSince(clock) * 1000

            clock = Date()
            let occlusionMask = pendingMask?.wait()
            timings.occlusionMilliseconds += Date().timeIntervalSince(clock) * 1000
            timings.occlusionRunMilliseconds += pendingMask?.runMilliseconds ?? 0

            swapped.append(SwappedFrame.SwappedFace(
                patch: patch, transform: transform, occlusion: occlusionMask, target: target))
        }
        timings.facesSwapped = swapped.count
        return handoff(faces: swapped, timings: timings)
    }

    /// Snapshots what the paste reads. Settings are written on the queue that
    /// runs stage one, so this is the one moment reading them cannot race.
    private func handoff(faces: [SwappedFrame.SwappedFace], timings: Timings) -> SwappedFrame {
        SwappedFrame(
            faces: faces, timings: timings, compositor: compositor, opacity: opacity,
            mouth: mouthMaskEnabled ? landmarkDetector.map { (mask: mouthMask, detector: $0) } : nil,
            restoration: enhancer.flatMap { model in
                enhancerCompositor.map { (enhancer: model, compositor: $0, blend: enhancerBlend) }
            })
    }

    /// A mask being computed on the occlusion queue.
    private final class PendingMask {
        let group = DispatchGroup()
        var mask: [Float]?
        var runMilliseconds: Double = 0

        func wait() -> [Float]? {
            group.wait()
            return mask
        }
    }

    /// Starts the occluder for one face, or returns nil when there is nothing
    /// to run. A failed mask reads as no mask, as it always has.
    private func startOcclusionMask(for frame: ImageBuffer, transform: Affine) -> PendingMask? {
        guard occlusionMaskEnabled, let occluder else { return nil }
        let cropSize = swapper.cropSize
        let pending = PendingMask()
        pending.group.enter()
        occlusionQueue.async {
            let clock = Date()
            pending.mask = try? occluder.mask(for: frame, transform: transform, cropSize: cropSize)
            pending.runMilliseconds = Date().timeIntervalSince(clock) * 1000
            pending.group.leave()
        }
        return pending
    }
}

/// What stage one hands to stage two: the swapped faces and a snapshot of
/// the settings the paste reads. It holds no reference back to the pipeline,
/// which by the time this is painted is already on the next frame.
public struct SwappedFrame {
    public struct SwappedFace {
        public var patch: ImageBuffer
        public var transform: Affine
        public var occlusion: [Float]?
        public var target: Face

        public init(patch: ImageBuffer, transform: Affine, occlusion: [Float]?, target: Face) {
            self.patch = patch
            self.transform = transform
            self.occlusion = occlusion
            self.target = target
        }
    }

    public var faces: [SwappedFace]
    public var timings: FaceSwapPipeline.Timings
    var compositor: Compositor
    var opacity: Float
    var mouth: (mask: MouthMask, detector: LandmarkDetector)?
    var restoration: (enhancer: FaceEnhancer, compositor: Compositor, blend: Float)?

    /// Stage two. Paints every face onto `frame`, which must be the frame they
    /// were swapped from, and returns it with the timings completed.
    public func composite(into frame: ImageBuffer) throws
        -> (image: ImageBuffer, timings: FaceSwapPipeline.Timings)
    {
        var output = frame
        var timings = self.timings
        for face in faces {
            var clock = Date()
            compositor.paste(patch: face.patch, transform: face.transform, into: &output,
                             blend: max(min(opacity, 1), 0),
                             occlusion: face.occlusion,
                             occlusionSize: face.occlusion == nil ? 0 : FaceOccluder.size)
            restoreMouth(of: face, from: frame, into: &output)
            timings.compositeMilliseconds += Date().timeIntervalSince(clock) * 1000

            guard let restoration else { continue }
            clock = Date()
            // Restore from the composited frame, not the raw patch, so the
            // model sees what is actually on screen at its own 512 crop.
            let (restored, restoreTransform) = try restoration.enhancer.enhance(
                face: face.target, in: output)
            restoration.compositor.paste(patch: restored, transform: restoreTransform,
                                         into: &output, blend: restoration.blend)
            timings.enhanceMilliseconds += Date().timeIntervalSince(clock) * 1000
        }
        return (output, timings)
    }

    /// Landmarks come from the original frame: the swapped face has the
    /// source's mouth, which is the thing being replaced.
    private func restoreMouth(of face: SwappedFace, from frame: ImageBuffer,
                              into output: inout ImageBuffer) {
        guard let mouth,
              let points = try? mouth.detector.landmarks(for: face.target, in: frame)
        else { return }
        mouth.mask.restore(from: frame, into: &output, landmarks: points)
    }
}

public enum ImageIOHelper {
    /// Writes a JPEG. Photographs taken from the camera are far smaller this
    /// way than as PNG, and the gallery holds a lot of them over time.
    @discardableResult
    public static func saveJPEG(_ image: ImageBuffer, to url: URL, quality: Double = 0.9) -> Bool {
        guard let cgImage = image.makeCGImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage,
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    public static func load(_ url: URL) -> ImageBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return ImageBuffer(cgImage: cgImage)
    }

    @discardableResult
    public static func save(_ image: ImageBuffer, to url: URL) -> Bool {
        guard let cgImage = image.makeCGImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination)
    }
}
