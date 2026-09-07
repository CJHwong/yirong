import AppKit
import XCTest
@testable import Yirong

/// The photo validation and import rules of a Look draft.
@MainActor
final class LookDraftValidationTests: XCTestCase {
    func testFaceValidationRejectsMultipleFaces() async throws {
        let sample = try sampleImage()
        let pair = NSImage(size: NSSize(width: 1024, height: 512))
        pair.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1024, height: 512).fill()
        sample.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512))
        sample.draw(in: NSRect(x: 512, y: 0, width: 512, height: 512))
        pair.unlockFocus()
        do {
            try await LookImages.validate(pair)
            XCTFail("A photo with multiple faces must not enter the gallery.")
        } catch {
            XCTAssertEqual(error as? LookImageError, .faceCount)
        }
    }

    func testFaceValidationAcceptsPortraitAndRejectsBlankImage() async throws {
        try await LookImages.validate(try sampleImage())
        let blank = NSImage(size: NSSize(width: 256, height: 256))
        blank.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 256, height: 256).fill()
        blank.unlockFocus()
        do {
            try await LookImages.validate(blank)
            XCTFail("A blank image must not enter the gallery.")
        } catch {
            XCTAssertEqual(error as? LookImageError, .faceCount)
        }
    }

    private func sampleImage() throws -> NSImage {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try XCTUnwrap(NSImage(contentsOf: root.appendingPathComponent("Resources/Samples/Sample 0.jpg")))
    }
}
