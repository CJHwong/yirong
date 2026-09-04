import Foundation
import simd

/// Smooths detections across frames and holds the last result so detection can
/// be skipped on some frames.
///
/// SCRFD's landmarks move by a pixel or two between frames even on a still
/// face. That is invisible in the boxes but the alignment transform is built
/// from those five points, so the swapped face shimmers. Averaging them with
/// the previous frame removes the shimmer at the cost of a little lag.
public final class FaceTracker {
    /// Weight given to the newest detection. 1 disables smoothing; lower values
    /// are steadier but lag behind real movement.
    public var responsiveness: Float = 0.5

    /// Movement beyond this many pixels is treated as real motion rather than
    /// jitter, and bypasses smoothing so the face does not drag behind.
    public var snapDistance: Float = 45

    /// Two detections whose centres are further apart than this are treated as
    /// different faces.
    public var matchDistance: Float = 120

    private(set) public var faces: [Face] = []

    /// How much the tracked face deformed since the last frame, as a fraction
    /// of the distance between the eyes.
    ///
    /// Deliberately blind to translation, rotation and uniform scale: moving
    /// your head does all three and is perfectly normal. What it measures is
    /// what a similarity transform from the previous landmarks to the current
    /// ones cannot explain. A real face is close to rigid over 80ms, so a large
    /// residual means the landmarks disagree with themselves, which is when the
    /// patch jumps and uncovers the real face beneath it.
    private(set) public var deformation: Float = 0

    /// Sudden change in face size, as |log| of the scale ratio. A patch that
    /// shrinks between frames exposes whatever it covered.
    private(set) public var scaleChange: Float = 0

    public init() {}

    public func reset() { faces = [] }

    /// Merges a fresh detection into the tracked set and returns the smoothed
    /// faces.
    @discardableResult
    public func update(with detections: [Face]) -> [Face] {
        guard !detections.isEmpty else {
            faces = []
            return faces
        }
        guard !faces.isEmpty else {
            faces = detections
            deformation = 0
            scaleChange = 0
            return faces
        }

        var previous = faces
        var merged: [Face] = []
        merged.reserveCapacity(detections.count)

        var worstDeformation: Float = 0
        var worstScaleChange: Float = 0

        for detection in detections {
            guard let matchIndex = nearestIndex(to: detection, in: previous) else {
                merged.append(detection)
                continue
            }
            let old = previous.remove(at: matchIndex)
            measureInstability(previous: old.landmarks, current: detection.landmarks)
            worstDeformation = max(worstDeformation, deformation)
            worstScaleChange = max(worstScaleChange, scaleChange)
            merged.append(blend(old: old, new: detection))
        }

        deformation = worstDeformation
        scaleChange = worstScaleChange

        faces = merged
        return faces
    }

    /// Compares two landmark sets after taking out the rigid part.
    private func measureInstability(previous: [SIMD2<Float>], current: [SIMD2<Float>]) {
        guard previous.count == current.count, previous.count >= 3 else {
            deformation = 0; scaleChange = 0; return
        }
        let transform = similarityTransform(from: previous, to: current)

        var squaredError: Float = 0
        for index in previous.indices {
            squaredError += simd_length_squared(transform.apply(previous[index]) - current[index])
        }
        let interocular = max(simd_distance(current[0], current[1]), 1)
        deformation = (squaredError / Float(previous.count)).squareRoot() / interocular

        // The similarity transform's uniform scale falls out of its linear part.
        let scale = (transform.m.0 * transform.m.0 + transform.m.3 * transform.m.3).squareRoot()
        scaleChange = scale > 0 ? abs(log(scale)) : 0
    }

    private func centre(_ face: Face) -> SIMD2<Float> {
        SIMD2((face.box.x0 + face.box.x1) / 2, (face.box.y0 + face.box.y1) / 2)
    }

    private func nearestIndex(to face: Face, in candidates: [Face]) -> Int? {
        let target = centre(face)
        var bestIndex: Int?
        var bestDistance = matchDistance
        for (index, candidate) in candidates.enumerated() {
            let distance = simd_distance(target, centre(candidate))
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func blend(old: Face, new: Face) -> Face {
        guard old.landmarks.count == new.landmarks.count else { return new }

        // A large jump is the face actually moving, so take it verbatim.
        let travelled = simd_distance(centre(old), centre(new))
        if travelled > snapDistance { return new }

        let alpha = min(max(responsiveness, 0), 1)
        let beta = 1 - alpha

        var landmarks: [SIMD2<Float>] = []
        landmarks.reserveCapacity(new.landmarks.count)
        for index in 0..<new.landmarks.count {
            landmarks.append(new.landmarks[index] * alpha + old.landmarks[index] * beta)
        }

        let box = Rect(
            x0: new.box.x0 * alpha + old.box.x0 * beta,
            y0: new.box.y0 * alpha + old.box.y0 * beta,
            x1: new.box.x1 * alpha + old.box.x1 * beta,
            y1: new.box.y1 * alpha + old.box.y1 * beta)

        return Face(box: box, score: new.score, landmarks: landmarks, embedding: new.embedding)
    }
}
