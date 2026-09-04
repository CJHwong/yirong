import CoreVideo
import XCTest
@testable import FaceSwapKit

/// The conversion every frame goes through, from a camera, a window or a file.
final class PixelBufferTests: XCTestCase {
    func testDropsTheRowPaddingOfAStridedBuffer() {
        // Two rows of two BGRA pixels, with eight bytes of padding per row.
        let rowBytes = 2 * 4
        let stride = rowBytes + 8
        var source = [UInt8](repeating: 0xEE, count: stride * 2)
        for row in 0..<2 {
            for byte in 0..<rowBytes { source[row * stride + byte] = UInt8(row * 10 + byte) }
        }

        let pixels = source.withUnsafeBytes {
            ImageBuffer.packedRows(from: $0.baseAddress!, width: 2, height: 2, stride: stride)
        }

        XCTAssertEqual(pixels, [0, 1, 2, 3, 4, 5, 6, 7,
                                10, 11, 12, 13, 14, 15, 16, 17])
    }

    func testCopiesAnUnpaddedBufferUnchanged() {
        let source: [UInt8] = (0..<16).map { UInt8($0) }
        let pixels = source.withUnsafeBytes {
            ImageBuffer.packedRows(from: $0.baseAddress!, width: 2, height: 2, stride: 8)
        }
        XCTAssertEqual(pixels, source)
    }

    func testReadsAPixelBufferItsFullSize() throws {
        let buffer = try makePixelBuffer(width: 64, height: 48)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let image = try XCTUnwrap(ImageBuffer(pixelBuffer: buffer))

        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 48)
        XCTAssertEqual(image.pixels.count, 64 * 48 * 4)
    }

    func testFailsRatherThanReturningABlackFrameWhenUnlocked() throws {
        // Left unlocked on purpose: an IOSurface-backed buffer has no base
        // address until it is locked, and a black frame would swap a face onto
        // nothing instead of being skipped.
        let buffer = try makePixelBuffer(width: 64, height: 48)
        XCTAssertNil(ImageBuffer(pixelBuffer: buffer))
    }

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }
}
