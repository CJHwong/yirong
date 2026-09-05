import XCTest
@testable import FaceSwapKit

/// Stage two is the paste, fed by what stage one snapshotted. The split adds
/// no arithmetic of its own, so what these check is that every argument the
/// paste takes arrives through the hand-off unchanged.
final class SwappedFrameTests: XCTestCase {
    private let patchSize = 16
    /// Puts the patch at (20, 20) in the frame at scale one.
    private let placement = Affine(1, 0, -20, 0, 1, -20)

    private func plainFrame() -> ImageBuffer { ImageBuffer(width: 64, height: 64, fill: 128) }
    private func whitePatch() -> ImageBuffer { ImageBuffer(width: patchSize, height: patchSize, fill: 255) }

    private func handoff(occlusion: [Float]?, opacity: Float) -> SwappedFrame {
        let face = Face(box: Rect(x0: 20, y0: 20, x1: 36, y1: 36), score: 1, landmarks: [])
        return SwappedFrame(
            faces: [SwappedFrame.SwappedFace(patch: whitePatch(), transform: placement,
                                             occlusion: occlusion, target: face)],
            timings: FaceSwapPipeline.Timings(),
            compositor: Compositor(patchSize: patchSize), opacity: opacity,
            mouth: nil, restoration: nil)
    }

    func testCompositeIsThePlainPaste() throws {
        var expected = plainFrame()
        Compositor(patchSize: patchSize).paste(patch: whitePatch(), transform: placement, into: &expected)

        let actual = try handoff(occlusion: nil, opacity: 1).composite(into: plainFrame()).image
        XCTAssertEqual(actual.pixels, expected.pixels)
        XCTAssertNotEqual(actual.pixels, plainFrame().pixels, "the paste painted nothing")
    }

    func testCompositeCarriesOpacityAndOcclusionThrough() throws {
        // The left half of the mask hides the patch. A mask is always the
        // occluder's own size, whatever the patch size; the paste rescales.
        let maskSize = FaceOccluder.size
        var mask = [Float](repeating: 1, count: maskSize * maskSize)
        for row in 0..<maskSize {
            for column in 0..<maskSize / 2 { mask[row * maskSize + column] = 0 }
        }
        var expected = plainFrame()
        Compositor(patchSize: patchSize).paste(
            patch: whitePatch(), transform: placement, into: &expected,
            blend: 0.5, occlusion: mask, occlusionSize: maskSize)

        let actual = try handoff(occlusion: mask, opacity: 0.5).composite(into: plainFrame()).image
        XCTAssertEqual(actual.pixels, expected.pixels)

        var plain = plainFrame()
        Compositor(patchSize: patchSize).paste(patch: whitePatch(), transform: placement, into: &plain)
        XCTAssertNotEqual(actual.pixels, plain.pixels, "opacity and the mask changed nothing")
    }
}
