import Foundation

/// The paste handoff and the occlusion queue. Kept beside the pipeline so the
/// class body stays small.
extension FaceSwapPipeline {
/// Snapshots what the paste reads. Settings are copied out under the lock,
/// so this is the one moment reading them cannot race.
func handoff(_ setting: Tunables,
             faces: [SwappedFrame.SwappedFace],
             timings: Timings) -> SwappedFrame {
    let mouth = setting.mouthMaskEnabled
        ? setting.landmarkDetector.map {
            SwappedFrame.MouthStage(mask: setting.mouthMask, detector: $0)
        }
        : nil
    let restoration = setting.enhancer.flatMap { model in
        setting.enhancerCompositor.map {
            SwappedFrame.RestorationStage(
                enhancer: model, compositor: $0, blend: setting.enhancerBlend)
        }
    }
    return SwappedFrame(
        faces: faces, timings: timings, compositor: setting.compositor,
        opacity: setting.opacity, mouth: mouth, restoration: restoration)
}

/// A mask being computed on the occlusion queue.
final class PendingMask {
    let group = DispatchGroup()
    var mask: [Float]?
    var error: Error?
    var runMilliseconds: Double = 0

    func wait() -> [Float]? {
        group.wait()
        return mask
    }
}

/// Starts the occluder for one face, or returns nil when there is nothing
/// to run. A failed mask reads as no mask, as it always has, and the
/// failure lands in the timings so the caller is not left guessing.
func startOcclusionMask(setting: Tunables, for frame: ImageBuffer,
                        transform: Affine) -> PendingMask? {
    guard setting.occlusionMaskEnabled, let occluder = setting.occluder else { return nil }
    let cropSize = setting.swapper.cropSize
    let pending = PendingMask()
    pending.group.enter()
    occlusionQueue.async {
        let clock = Date()
        do {
            pending.mask = try occluder.mask(for: frame, transform: transform, cropSize: cropSize)
        } catch {
            pending.error = error
        }
        pending.runMilliseconds = Date().timeIntervalSince(clock) * 1000
        pending.group.leave()
    }
    return pending
}

    /// Swaps one target face, applies the colour match and the sharpen, and
    /// collects the occlusion mask. Measured on the original frame: the
    /// swapped one has the face already painted over whatever was in front of
    /// it. The swap recomputes this same alignment; it costs microseconds.
    func swappedFace(setting: Tunables, sourceEmbedding: [Float], target: Face,
                     frame: ImageBuffer, timings: inout Timings) throws -> SwappedFrame.SwappedFace {
        let transform = similarityTransform(from: target.landmarks,
                                            to: setting.swapper.spec.template)
        let pendingMask = startOcclusionMask(setting: setting, for: frame, transform: transform)

        var clock = Date()
        var (patch, _) = try setting.swapper.swap(
            target: target, in: frame, sourceEmbedding: sourceEmbedding)
        if setting.colourMatch > 0 {
            // Compared against the face being replaced, at the same crop, so
            // the two are aligned pixel for pixel.
            let original = frame.warped(by: transform,
                                        width: patch.width, height: patch.height)
            ColourMatch.apply(to: &patch, matching: original, strength: setting.colourMatch)
        }
        if setting.sharpness > 0 {
            patch = patch.sharpened(amount: setting.sharpness)
        }
        timings.swapMilliseconds += Date().timeIntervalSince(clock) * 1000

        clock = Date()
        let occlusionMask = pendingMask?.wait()
        if pendingMask?.error != nil && occlusionMask == nil {
            timings.occlusionFailed = true
        }
        timings.occlusionMilliseconds += Date().timeIntervalSince(clock) * 1000
        timings.occlusionRunMilliseconds += pendingMask?.runMilliseconds ?? 0

        return SwappedFrame.SwappedFace(
            patch: patch, transform: transform, occlusion: occlusionMask, target: target)
    }
}
