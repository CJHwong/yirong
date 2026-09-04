import XCTest
import simd
@testable import FaceSwapKit

final class FaceTrackerTests: XCTestCase {
    private func face(centre: SIMD2<Float>, jitter: Float = 0) -> Face {
        let box = Rect(x0: centre.x - 50, y0: centre.y - 50, x1: centre.x + 50, y1: centre.y + 50)
        let landmarks = arcFaceTemplate.map { $0 + centre + SIMD2(jitter, jitter) }
        return Face(box: box, score: 0.9, landmarks: landmarks)
    }

    func testFirstDetectionPassesThroughUnchanged() {
        let tracker = FaceTracker()
        let input = face(centre: SIMD2(300, 300))
        let output = tracker.update(with: [input])
        XCTAssertEqual(output.count, 1)
        XCTAssertEqual(output[0].landmarks[0].x, input.landmarks[0].x, accuracy: 1e-4)
    }

    func testSmallJitterIsDamped() {
        let tracker = FaceTracker()
        tracker.responsiveness = 0.5
        let settled = face(centre: SIMD2(300, 300))
        _ = tracker.update(with: [settled])

        // A two-pixel wobble should come through at half strength.
        let wobbled = face(centre: SIMD2(300, 300), jitter: 2)
        let output = tracker.update(with: [wobbled])
        let moved = output[0].landmarks[0].x - settled.landmarks[0].x
        XCTAssertEqual(moved, 1.0, accuracy: 1e-3)
    }

    func testLargeMovementBypassesSmoothing() {
        let tracker = FaceTracker()
        tracker.responsiveness = 0.5
        tracker.snapDistance = 45
        _ = tracker.update(with: [face(centre: SIMD2(300, 300))])

        // Beyond the snap distance the face is really moving; lag would show.
        let moved = face(centre: SIMD2(400, 300))
        let output = tracker.update(with: [moved])
        XCTAssertEqual(output[0].landmarks[0].x, moved.landmarks[0].x, accuracy: 1e-4)
    }

    func testFacesAreMatchedByProximityNotOrder() {
        let tracker = FaceTracker()
        tracker.responsiveness = 0.5
        let left = face(centre: SIMD2(200, 300))
        let right = face(centre: SIMD2(800, 300))
        _ = tracker.update(with: [left, right])

        // Same two faces, reported in the opposite order.
        let output = tracker.update(with: [face(centre: SIMD2(802, 300)), face(centre: SIMD2(202, 300))])
        XCTAssertEqual(output.count, 2)
        XCTAssertEqual((output[0].box.x0 + output[0].box.x1) / 2, 801, accuracy: 1)
        XCTAssertEqual((output[1].box.x0 + output[1].box.x1) / 2, 201, accuracy: 1)
    }

    func testEmptyDetectionClearsTrack() {
        let tracker = FaceTracker()
        _ = tracker.update(with: [face(centre: SIMD2(300, 300))])
        XCTAssertEqual(tracker.update(with: []).count, 0)
        XCTAssertTrue(tracker.faces.isEmpty)
    }
}
