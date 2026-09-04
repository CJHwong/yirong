import CoreVideo

public extension ImageBuffer {
    /// Copies a BGRA pixel buffer into the pipeline's own packed storage.
    ///
    /// The caller locks the buffer. Fails when the buffer has no base address,
    /// which is what an IOSurface-backed buffer reports until it is locked.
    init?(pixelBuffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        self.init(width: width, height: height,
                  pixels: ImageBuffer.packedRows(from: base, width: width, height: height,
                                                 stride: CVPixelBufferGetBytesPerRow(pixelBuffer)))
    }

    /// Reads `height` rows of `width` BGRA pixels out of a padded buffer.
    ///
    /// A capture buffer's rows carry whatever padding the producer found
    /// convenient, so its stride is not `width * 4` and the copy goes row by
    /// row. Exposed on its own because a test can hand it a stride, where
    /// building a padded CVPixelBuffer proves the same arithmetic less clearly.
    static func packedRows(from base: UnsafeRawPointer,
                           width: Int, height: Int, stride: Int) -> [UInt8] {
        let rowBytes = width * channels
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        pixels.withUnsafeMutableBytes { destination in
            for row in 0..<height {
                destination.baseAddress!
                    .advanced(by: row * rowBytes)
                    .copyMemory(from: base.advanced(by: row * stride), byteCount: rowBytes)
            }
        }
        return pixels
    }
}
