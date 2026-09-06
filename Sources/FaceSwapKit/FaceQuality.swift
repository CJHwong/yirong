import Foundation
import simd

/// How well a detected face suits swapping.
///
/// Detection succeeding is not the same as the swap being any good. A face
/// turned far from the camera, or partly behind a hand, still detects; the
/// swapper then produces something twisted, because it was trained on faces
/// near the ArcFace template.
///
/// The signal is nearly free. Alignment already fits a similarity transform
/// from the five landmarks onto that template, and a similarity transform has
/// only rotation, uniform scale and translation. It cannot represent the
/// perspective change of a turned head or a displaced landmark, so whatever it
/// fails to fit shows up as residual.
public struct FaceQuality {
    /// RMS landmark error after alignment, as a fraction of the crop size.
    public let residual: Float
    /// The detector's own confidence.
    public let detectionScore: Float
    /// Roll in degrees, from the eye line.
    public let roll: Float
    /// Sideways offset of the nose between the eyes, 0 frontal, ±1 extreme.
    public let yaw: Float

    public init(residual: Float, detectionScore: Float, roll: Float, yaw: Float) {
        self.residual = residual
        self.detectionScore = detectionScore
        self.roll = roll
        self.yaw = yaw
    }

    public static func measure(face: Face, template: [SIMD2<Float>], cropSize: Int) -> FaceQuality {
        guard face.landmarks.count >= 5 else {
            return FaceQuality(residual: 1, detectionScore: face.score, roll: 0, yaw: 0)
        }
        let transform = similarityTransform(from: face.landmarks, to: template)

        var squaredError: Float = 0
        for index in 0..<5 {
            let fitted = transform.apply(face.landmarks[index])
            squaredError += simd_length_squared(fitted - template[index])
        }
        let residual = (squaredError / 5).squareRoot() / Float(cropSize)

        let leftEye = face.landmarks[0], rightEye = face.landmarks[1], nose = face.landmarks[2]
        let eyeVector = rightEye - leftEye
        let roll = atan2(eyeVector.y, eyeVector.x) * 180 / .pi
        let eyeCentre = (leftEye + rightEye) / 2
        let interocular = max(simd_length(eyeVector), 1)
        // Project the nose offset onto the eye axis: positive means turned one
        // way, negative the other.
        let axis = eyeVector / interocular
        let yaw = simd_dot(nose - eyeCentre, axis) / (interocular / 2)

        return FaceQuality(residual: residual, detectionScore: face.score, roll: roll, yaw: yaw)
    }

    /// 1 when the face suits swapping, 0 when it plainly does not.
    ///
    /// The bounds come from measurements on real faces rather than from taste.
    /// Frontal faces sit near yaw 0.1 and residual 0.016; a profile reached yaw
    /// 0.94 and residual 0.071. A partly covered face dropped the detector's
    /// own score from about 0.87 to 0.70, and covering more of it stopped
    /// detection entirely, which the caller already handles.
    ///
    /// The yaw ramp also carries a measured upper end: the turned sample face
    /// (yaw 0.78, residual 0.040) swaps well, so the gate must not stop there.
    /// The old bound (good 0.40) held the last frame whenever the user turned
    /// away for a moment, while the swap itself was still clean.
    ///
    /// The weakest signal decides, since any one of these alone ruins a swap.
    public var confidence: Float {
        func ramp(_ value: Float, good: Float, bad: Float) -> Float {
            let t = (value - bad) / (good - bad)
            return min(max(t, 0), 1)
        }
        return min(
            ramp(abs(yaw), good: 0.65, bad: 0.90),
            ramp(detectionScore, good: 0.80, bad: 0.62),
            ramp(residual, good: 0.045, bad: 0.090))
    }
}

/// Decides whether to swap, with separate thresholds for stopping and starting.
///
/// One threshold would chatter: a face hovering at the limit would flip between
/// swapped and held every frame. Requiring a clearly better score to resume than
/// to stop keeps the decision stable.
public struct QualityGate {
    public var stopBelow: Float = 0.25
    public var resumeAbove: Float = 0.55
    /// Smooths the score, so one bad detection does not drop the swap.
    public var smoothing: Float = 0.6

    private var score: Float = 1
    private var passing = true

    public init() {}

    public mutating func reset() { score = 1; passing = true }

    public mutating func accept(_ confidence: Float) -> Bool {
        score = smoothing * score + (1 - smoothing) * confidence
        if passing, score < stopBelow { passing = false }
        else if !passing, score > resumeAbove { passing = true }
        return passing
    }

    public var smoothedScore: Float { score }
}
