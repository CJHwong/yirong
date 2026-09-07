import XCTest
import FaceSwapKit

/// The gate bounds come from measured faces, so these tests pin the measured
/// poses: a frontal face and the strongly turned sample face must both swap,
/// and only a near-profile face may stop.
final class FaceQualityTests: XCTestCase {
    private func quality(yaw: Float, score: Float = 0.87, residual: Float = 0.015) -> FaceQuality {
        FaceQuality(residual: residual, detectionScore: score, roll: 0, yaw: yaw)
    }

    func testAFrontalFacePassesAtFullConfidence() {
        XCTAssertEqual(quality(yaw: 0.043).confidence, 1)
    }

    func testTheMeasuredTurnedSampleStillSwaps() {
        // Sample 0.jpg measures yaw 0.778, residual 0.040. Its sustained score
        // must stay above the stop threshold, or the guide holds the last
        // frame during ordinary head turns.
        let turned = quality(yaw: 0.778, residual: 0.040)
        var gate = QualityGate()
        for _ in 0..<30 {
            XCTAssertTrue(gate.accept(turned.confidence))
        }
        XCTAssertGreaterThan(gate.smoothedScore, QualityGate().stopBelow)
    }

    func testANearProfileFaceStopsAndOnlyResumesWhenItTurnsBack() {
        // A full profile measured yaw 0.94, where the swap twists. The gate
        // smooths from a passing state, so it stops only after the pose holds.
        let profile = quality(yaw: 0.94, residual: 0.071)
        var gate = QualityGate()
        for _ in 0..<30 { _ = gate.accept(profile.confidence) }
        XCTAssertFalse(gate.accept(profile.confidence))
        XCTAssertFalse(gate.accept(quality(yaw: 0.2).confidence))
        XCTAssertTrue(gate.accept(quality(yaw: 0.0).confidence))
    }

    func testAPartlyCoveredFaceDegradesButKeepsSwapping() {
        // Covering part of a face dropped the detector score to about 0.70.
        // That degrades the confidence without crossing the stop threshold,
        // which matches what a live face shows: a weaker swap, not a freeze.
        let covered = quality(yaw: 0.043, score: 0.70)
        XCTAssertLessThan(covered.confidence, 1)
        var gate = QualityGate()
        for _ in 0..<30 {
            XCTAssertTrue(gate.accept(covered.confidence))
        }
    }
}
