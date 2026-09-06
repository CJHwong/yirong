import XCTest
import simd
@testable import FaceSwapKit

/// Reference matrices produced by scikit-image's SimilarityTransform, the
/// same routine insightface uses to build ArcFace crops.
final class GeometryTests: XCTestCase {
    private let cases: [([SIMD2<Float>], [Float])] = [
        ([SIMD2(536.3202514648438, 185.66983032226562), SIMD2(666.2488403320312, 204.68414306640625),
          SIMD2(591.9768676757812, 267.796875), SIMD2(530.9259033203125, 338.1546630859375),
          SIMD2(637.30615234375, 349.0731506347656)],
         [0.2692708078988006, 0.03402113194472947, -112.68600973444669,
          -0.03402113194472947, 0.2692708078988006, 19.605946860621053]),
        ([SIMD2(694.8042602539062, 570.1947631835938), SIMD2(788.6431884765625, 571.684326171875),
          SIMD2(742.68408203125, 626.0670776367188), SIMD2(706.05810546875, 680.0870361328125),
          SIMD2(779.6837768554688, 679.4830932617188)],
         [0.37735546036700945, 0.0005562311866337255, -224.46090797688447,
          -0.0005562311866337255, 0.37735546036700945, -163.72337250328658]),
        ([SIMD2(277.3285217285156, 139.42478942871094), SIMD2(364.79736328125, 153.53713989257812),
          SIMD2(314.0329284667969, 197.17747497558594), SIMD2(273.3162841796875, 243.61683654785156),
          SIMD2(345.4438171386719, 253.81130981445312)],
         [0.3930751889029836, 0.05300742084978823, -78.25583502395813,
          -0.05300742084978823, 0.3930751889029836, 10.959600408527372]),
        ([SIMD2(443.2724914550781, 579.104736328125), SIMD2(570.5638427734375, 577.3850708007812),
          SIMD2(510.68798828125, 650.5421752929688), SIMD2(453.9099426269531, 722.0614013671875),
          SIMD2(559.9161987304688, 722.1066284179688)],
         [0.28009532135760423, 0.0007179040210118334, -86.63666136008649,
          -0.0007179040210118334, 0.28009532135760423, -109.86394091233731]),
        ([SIMD2(625.4194946289062, 402.8312072753906), SIMD2(697.4779663085938, 425.76153564453125),
          SIMD2(647.3538818359375, 454.17877197265625), SIMD2(605.6993408203125, 488.6891174316406),
          SIMD2(667.1206665039062, 504.4389953613281)],
         [0.4486538021442351, 0.1371800077826287, -297.4186782636489,
          -0.1371800077826287, 0.4486538021442351, -43.34051833155564]),
    ]

    func testSimilarityTransformMatchesSkimage() {
        for (index, testCase) in cases.enumerated() {
            let (landmarks, expected) = testCase
            let affine = similarityTransform(from: landmarks, to: arcFaceTemplate)
            let actual = [affine.m.0, affine.m.1, affine.m.2, affine.m.3, affine.m.4, affine.m.5]
            for component in 0..<6 {
                XCTAssertEqual(actual[component], expected[component], accuracy: 1e-3,
                               "case \(index) component \(component)")
            }
        }
    }

    func testInverseRoundTrips() {
        let affine = similarityTransform(from: cases[0].0, to: arcFaceTemplate)
        let inverse = affine.inverted()
        for point in [SIMD2<Float>(0, 0), SIMD2(128, 0), SIMD2(64, 64), SIMD2(127, 127)] {
            let round = inverse.apply(affine.apply(point))
            XCTAssertEqual(round.x, point.x, accuracy: 1e-2)
            XCTAssertEqual(round.y, point.y, accuracy: 1e-2)
        }
    }

    /// insightface branches on which of 112/128 divides the crop size. The 128
    /// case is ratio 1.0 plus an 8px x shift, not a 128/112 rescale.
    func testAlignmentTemplateMatchesInsightface() {
        let expected112: [SIMD2<Float>] = [
            SIMD2(38.2946, 51.6963), SIMD2(73.5318, 51.5014), SIMD2(56.0252, 71.7366),
            SIMD2(41.5493, 92.3655), SIMD2(70.7299, 92.2041)]
        let expected128: [SIMD2<Float>] = [
            SIMD2(46.2946, 51.6963), SIMD2(81.5318, 51.5014), SIMD2(64.0252, 71.7366),
            SIMD2(49.5493, 92.3655), SIMD2(78.7299, 92.2041)]

        for (actual, expected) in [(alignmentTemplate(cropSize: 112), expected112),
                                   (alignmentTemplate(cropSize: 128), expected128)] {
            XCTAssertEqual(actual.count, expected.count)
            for index in 0..<expected.count {
                XCTAssertEqual(actual[index].x, expected[index].x, accuracy: 1e-3)
                XCTAssertEqual(actual[index].y, expected[index].y, accuracy: 1e-3)
            }
        }
    }

    func testNonMaximumSuppressionKeepsBestAndDropsOverlap() {
        let strong = Face(box: Rect(x0: 0, y0: 0, x1: 100, y1: 100), score: 0.9, landmarks: [])
        let overlapping = Face(box: Rect(x0: 5, y0: 5, x1: 100, y1: 100), score: 0.5, landmarks: [])
        let distinct = Face(box: Rect(x0: 500, y0: 500, x1: 600, y1: 600), score: 0.7, landmarks: [])
        let kept = nonMaximumSuppression([strong, overlapping, distinct], threshold: 0.4)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept[0].score, 0.9)
        XCTAssertEqual(kept[1].score, 0.7)
    }
}

/// The mask feather decides how a swapped face meets the frame, so replacing
/// the blur with a vImage call has to produce the same numbers, not merely a
/// similar-looking edge.
final class MaskBlurTests: XCTestCase {
    private func noise(width: Int, height: Int, seed: UInt64) -> Mask {
        var generator = SystemRandomNumberGenerator()
        _ = generator
        var state = seed
        var mask = Mask(width: width, height: height)
        for index in mask.values.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            mask.values[index] = Float(state >> 40) / Float(1 << 24)
        }
        return mask
    }

    func testMatchesTheScalarBlurItReplaced() {
        for kernelSize in [3, 7, 13, 21] {
            let source = noise(width: 64, height: 48, seed: UInt64(kernelSize))
            var accelerated = source
            var byHand = source
            accelerated.gaussianBlur(kernelSize: kernelSize)
            byHand.blurredByHand(kernelSize: kernelSize)

            var worst: Float = 0
            for index in byHand.values.indices {
                worst = max(worst, abs(accelerated.values[index] - byHand.values[index]))
            }
            XCTAssertLessThan(worst, 1e-5, "kernel \(kernelSize) drifted by \(worst)")
        }
    }

    func testLeavesAFlatMaskFlatAtTheEdges() {
        // Edge extension, not zero padding: a mask that is 1 everywhere has to
        // stay 1 in the corners, or every feather would darken at its border.
        var mask = Mask(width: 32, height: 32, fill: 1)
        mask.gaussianBlur(kernelSize: 21)
        XCTAssertEqual(mask.values.min() ?? 0, 1, accuracy: 1e-5)
        XCTAssertEqual(mask.values.max() ?? 0, 1, accuracy: 1e-5)
    }
}
