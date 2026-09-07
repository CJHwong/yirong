import Foundation
import simd

public struct Rect {
    public var x0: Float, y0: Float, x1: Float, y1: Float
    public var width: Float { x1 - x0 }
    public var height: Float { y1 - y0 }
    public var area: Float { max(0, width) * max(0, height) }

    public init(x0: Float, y0: Float, x1: Float, y1: Float) {
        self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1
    }

    public func intersectionOverUnion(_ other: Rect) -> Float {
        let ix0 = max(x0, other.x0), iy0 = max(y0, other.y0)
        let ix1 = min(x1, other.x1), iy1 = min(y1, other.y1)
        let intersection = max(0, ix1 - ix0) * max(0, iy1 - iy0)
        let union = area + other.area - intersection
        return union > 0 ? intersection / union : 0
    }
}

/// A detected face. `landmarks` holds the five points SCRFD emits, in the order
/// ArcFace's alignment template expects: left eye, right eye, nose, left mouth
/// corner, right mouth corner.
public struct Face {
    public var box: Rect
    public var score: Float
    public var landmarks: [SIMD2<Float>]
    public var embedding: [Float]?

    public init(box: Rect, score: Float, landmarks: [SIMD2<Float>], embedding: [Float]? = nil) {
        self.box = box; self.score = score; self.landmarks = landmarks; self.embedding = embedding
    }
}

/// Greedy non-maximum suppression, highest score first.
public func nonMaximumSuppression(_ faces: [Face], threshold: Float = 0.4) -> [Face] {
    let ordered = faces.sorted { $0.score > $1.score }
    var keep: [Face] = []
    var suppressed = [Bool](repeating: false, count: ordered.count)

    for position in ordered.indices where !suppressed[position] {
        let candidate = ordered[position]
        keep.append(candidate)
        for other in (position + 1)..<ordered.count where !suppressed[other] {
            if candidate.box.intersectionOverUnion(ordered[other].box) > threshold {
                suppressed[other] = true
            }
        }
    }
    return keep
}

/// A 2x3 affine transform, laid out like OpenCV's: [[a, b, tx], [c, d, ty]].
public struct Affine {
    public struct Matrix {
        public var a: Float, b: Float, tx: Float
        public var c: Float, d: Float, ty: Float
    }

    public var m: Matrix

    public init(_ a: Float, _ b: Float, _ tx: Float, _ c: Float, _ d: Float, _ ty: Float) {
        m = Matrix(a: a, b: b, tx: tx, c: c, d: d, ty: ty)
    }

    public func apply(_ point: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(m.a * point.x + m.b * point.y + m.tx,
              m.c * point.x + m.d * point.y + m.ty)
    }

    /// Inverse of the affine, matching cv2.invertAffineTransform.
    public func inverted() -> Affine {
        let determinant = m.a * m.d - m.b * m.c
        guard abs(determinant) > 1e-12 else { return Affine(1, 0, 0, 0, 1, 0) }
        let inverseDeterminant = 1 / determinant
        let a =  m.d * inverseDeterminant
        let b = -m.b * inverseDeterminant
        let c = -m.c * inverseDeterminant
        let d =  m.a * inverseDeterminant
        return Affine(a, b, -(a * m.tx + b * m.ty),
                      c, d, -(c * m.tx + d * m.ty))
    }
}

/// ArcFace's canonical five-point template, defined for a 112x112 crop.
/// inswapper was trained on crops produced by this template, so the numbers are
/// not adjustable: changing them degrades the swap.
public let arcFaceTemplate: [SIMD2<Float>] = [
    SIMD2(38.2946, 51.6963),
    SIMD2(73.5318, 51.5014),
    SIMD2(56.0252, 71.7366),
    SIMD2(41.5493, 92.3655),
    SIMD2(70.7299, 92.2041)
]

/// Least-squares similarity transform (rotation, uniform scale, translation)
/// mapping `source` onto `target`. This is what skimage's SimilarityTransform
/// computes, which is what insightface uses to build ArcFace crops.
///
/// Solved in closed form. In two dimensions the Procrustes problem reduces to a
/// pair of sums, so the SVD that the general Umeyama derivation calls for is
/// unnecessary, and avoiding it removes the reflection ambiguity that makes the
/// SVD route easy to get subtly wrong.
public func similarityTransform(from source: [SIMD2<Float>], to target: [SIMD2<Float>]) -> Affine {
    precondition(source.count == target.count && source.count >= 2)
    let count = Float(source.count)

    var sourceMean = SIMD2<Float>(0, 0)
    var targetMean = SIMD2<Float>(0, 0)
    for index in 0..<source.count {
        sourceMean += source[index]
        targetMean += target[index]
    }
    sourceMean /= count
    targetMean /= count

    // dot accumulates the aligned component, cross the perpendicular one; their
    // ratio is the rotation and their magnitude over the source spread is the scale.
    var dot: Float = 0
    var cross: Float = 0
    var sourceNormSquared: Float = 0
    for index in 0..<source.count {
        let p = source[index] - sourceMean
        let q = target[index] - targetMean
        dot += p.x * q.x + p.y * q.y
        cross += p.x * q.y - p.y * q.x
        sourceNormSquared += p.x * p.x + p.y * p.y
    }

    guard sourceNormSquared > 1e-12 else { return Affine(1, 0, 0, 0, 1, 0) }
    let a = dot / sourceNormSquared      // scale * cos(theta)
    let b = cross / sourceNormSquared    // scale * sin(theta)

    let translationX = targetMean.x - (a * sourceMean.x - b * sourceMean.y)
    let translationY = targetMean.y - (b * sourceMean.x + a * sourceMean.y)

    return Affine(a, -b, translationX,
                  b, a, translationY)
}
