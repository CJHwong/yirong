import Foundation
import simd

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

    /// What mouth restoration needs, kept together so a frame carries one
    /// reference to it.
    struct MouthStage {
        var mask: MouthMask
        var detector: LandmarkDetector
    }

    /// What restoration needs.
    struct RestorationStage {
        var enhancer: FaceEnhancer
        var compositor: Compositor
        var blend: Float
    }

    public var faces: [SwappedFace]
    public var timings: FaceSwapPipeline.Timings
    var compositor: Compositor
    var opacity: Float
    var mouth: MouthStage?
    var restoration: RestorationStage?

    /// Stage two. Paints every face onto `frame`, which must be the frame they
    /// were swapped from, and returns it with the timings completed.
    public func composite(into frame: ImageBuffer) throws
        -> (image: ImageBuffer, timings: FaceSwapPipeline.Timings) {
        var output = frame
        var timings = self.timings
        for face in faces {
            var clock = Date()
            compositor.paste(patch: face.patch, transform: face.transform, into: &output,
                             blend: max(min(opacity, 1), 0),
                             occlusion: face.occlusion,
                             occlusionSize: face.occlusion == nil ? 0 : FaceOccluder.size)
            restoreMouth(of: face, from: frame, into: &output, timings: &timings)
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
                              into output: inout ImageBuffer,
                              timings: inout FaceSwapPipeline.Timings) {
        guard let mouth else { return }
        do {
            let points = try mouth.detector.landmarks(for: face.target, in: frame)
            mouth.mask.restore(from: frame, into: &output, landmarks: points)
        } catch {
            timings.mouthRestoreFailed = true
        }
    }
}
