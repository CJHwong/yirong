import Foundation
import Accelerate
import CoreGraphics
import simd

/// An 8-bit BGRA image. BGRA is what CoreVideo hands back from the camera and
/// what CoreGraphics draws into, so keeping it as the interchange format avoids
/// a conversion on every frame.
public struct ImageBuffer {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]

    public static let channels = 4

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: fill, count: width * height * Self.channels)
    }

    @inline(__always)
    public func pixel(x: Int, y: Int) -> SIMD4<Float> {
        let offset = (y * width + x) * Self.channels
        return SIMD4(Float(pixels[offset]), Float(pixels[offset + 1]),
                     Float(pixels[offset + 2]), Float(pixels[offset + 3]))
    }

    /// Bilinear sample in pixel coordinates. Out-of-bounds reads clamp to zero,
    /// matching cv2.warpAffine with a zero border.
    @inline(__always)
    func sampleBilinear(x: Float, y: Float) -> SIMD4<Float> {
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let x1 = x0 + 1, y1 = y0 + 1
        if x1 < 0 || y1 < 0 || x0 >= width || y0 >= height { return SIMD4(repeating: 0) }

        let fx = x - Float(x0), fy = y - Float(y0)
        func at(_ px: Int, _ py: Int) -> SIMD4<Float> {
            guard px >= 0, py >= 0, px < width, py < height else { return SIMD4(repeating: 0) }
            return pixel(x: px, y: py)
        }
        let top = at(x0, y0) * (1 - fx) + at(x1, y0) * fx
        let bottom = at(x0, y1) * (1 - fx) + at(x1, y1) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Resizes with vImage.
    ///
    /// The detector needs a 1280x720 frame scaled into its 640 letterbox on
    /// every frame. Doing that in a Swift loop cost about 4ms; Accelerate does
    /// the same work in well under one.
    public func resized(width newWidth: Int, height newHeight: Int) -> ImageBuffer {
        var output = ImageBuffer(width: newWidth, height: newHeight)
        var source = self

        source.pixels.withUnsafeMutableBufferPointer { sourceBuffer in
            output.pixels.withUnsafeMutableBufferPointer { destinationBuffer in
                var sourceImage = vImage_Buffer(
                    data: sourceBuffer.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width * Self.channels)
                var destinationImage = vImage_Buffer(
                    data: destinationBuffer.baseAddress,
                    height: vImagePixelCount(newHeight),
                    width: vImagePixelCount(newWidth),
                    rowBytes: newWidth * Self.channels)
                vImageScale_ARGB8888(&sourceImage, &destinationImage, nil,
                                     vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return output
    }

    /// Applies `transform` mapping this image's coordinates into an output of
    /// the given size, equivalent to cv2.warpAffine with a zero border.
    public func warped(by transform: Affine, width outWidth: Int, height outHeight: Int) -> ImageBuffer {
        var output = ImageBuffer(width: outWidth, height: outHeight)
        let inverse = transform.inverted()
        output.pixels.withUnsafeMutableBufferPointer { destination in
            for y in 0..<outHeight {
                for x in 0..<outWidth {
                    let source = inverse.apply(SIMD2(Float(x), Float(y)))
                    let sample = sampleBilinear(x: source.x, y: source.y)
                    let offset = (y * outWidth + x) * Self.channels
                    destination[offset] = UInt8(clamping: Int(sample.x.rounded()))
                    destination[offset + 1] = UInt8(clamping: Int(sample.y.rounded()))
                    destination[offset + 2] = UInt8(clamping: Int(sample.z.rounded()))
                    destination[offset + 3] = 255
                }
            }
        }
        return output
    }

    /// Planar CHW float tensor in RGB order, matching cv2.dnn.blobFromImage with
    /// swapRB. Pixels are (value / scale) - mean / scale, expressed here as
    /// (value - mean) * inverseScale to keep it in one multiply.
    public func blob(mean: Float, inverseScale: Float) -> Tensor {
        let pixelCount = width * height
        var data = [Float](repeating: 0, count: 3 * pixelCount)
        data.withUnsafeMutableBufferPointer { output in
            pixels.withUnsafeBufferPointer { input in
                for index in 0..<pixelCount {
                    let offset = index * Self.channels
                    // BGRA in memory, RGB planar out.
                    output[index] = (Float(input[offset + 2]) - mean) * inverseScale
                    output[pixelCount + index] = (Float(input[offset + 1]) - mean) * inverseScale
                    output[2 * pixelCount + index] = (Float(input[offset]) - mean) * inverseScale
                }
            }
        }
        return Tensor(shape: [1, 3, Int64(height), Int64(width)], data: data)
    }

    /// Planar CHW float tensor in RGB order with per-channel normalisation:
    /// value/255, then (value - mean) / standardDeviation. This is what the
    /// swapper models expect; inswapper uses mean 0 and deviation 1, so it
    /// reduces to a plain divide by 255.
    public func blob(mean: SIMD3<Float>, standardDeviation: SIMD3<Float>) -> Tensor {
        let pixelCount = width * height
        var data = [Float](repeating: 0, count: 3 * pixelCount)
        let scale = SIMD3<Float>(repeating: 1.0 / 255.0) / standardDeviation
        let offset = mean / standardDeviation
        data.withUnsafeMutableBufferPointer { output in
            pixels.withUnsafeBufferPointer { input in
                for index in 0..<pixelCount {
                    let base = index * Self.channels
                    // BGRA in memory, RGB planar out.
                    output[index] = Float(input[base + 2]) * scale.x - offset.x
                    output[pixelCount + index] = Float(input[base + 1]) * scale.y - offset.y
                    output[2 * pixelCount + index] = Float(input[base]) * scale.z - offset.z
                }
            }
        }
        return Tensor(shape: [1, 3, Int64(height), Int64(width)], data: data)
    }

    /// Interleaved NHWC float tensor in RGB order, scaled to 0...1.
    /// The occluder wants this layout rather than the planar one every other
    /// model here uses.
    public func blobNHWC() -> Tensor {
        let pixelCount = width * height
        var data = [Float](repeating: 0, count: pixelCount * 3)
        data.withUnsafeMutableBufferPointer { output in
            pixels.withUnsafeBufferPointer { input in
                for index in 0..<pixelCount {
                    let source = index * Self.channels
                    let target = index * 3
                    output[target] = Float(input[source + 2]) / 255      // R
                    output[target + 1] = Float(input[source + 1]) / 255  // G
                    output[target + 2] = Float(input[source]) / 255      // B
                }
            }
        }
        return Tensor(shape: [1, Int64(height), Int64(width), 3], data: data)
    }

    /// Builds an image from a planar CHW RGB tensor scaled to 0...255.
    public static func fromBlob(_ tensor: Tensor, width: Int, height: Int, scale: Float) -> ImageBuffer {
        var output = ImageBuffer(width: width, height: height)
        let pixelCount = width * height
        output.pixels.withUnsafeMutableBufferPointer { destination in
            tensor.data.withUnsafeBufferPointer { source in
                for index in 0..<pixelCount {
                    let offset = index * Self.channels
                    let r = source[index] * scale
                    let g = source[pixelCount + index] * scale
                    let b = source[2 * pixelCount + index] * scale
                    destination[offset] = UInt8(clamping: Int(b.rounded()))
                    destination[offset + 1] = UInt8(clamping: Int(g.rounded()))
                    destination[offset + 2] = UInt8(clamping: Int(r.rounded()))
                    destination[offset + 3] = 255
                }
            }
        }
        return output
    }
}

public extension ImageBuffer {
    init?(cgImage: CGImage) {
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * Self.channels)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = pixels.withUnsafeMutableBytes({ raw in
            CGContext(data: raw.baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width * Self.channels,
                      space: colorSpace, bitmapInfo: info)
        }) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.init(width: width, height: height, pixels: pixels)
    }

    func makeCGImage() -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        // makeImage() copies the data itself, so handing it the pixels
        // directly skips a full-frame copy per save.
        return pixels.withUnsafeBytes { raw -> CGImage? in
            guard let context = CGContext(
                data: UnsafeMutableRawPointer(mutating: raw.baseAddress), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * Self.channels,
                space: colorSpace, bitmapInfo: info) else { return nil }
            return context.makeImage()
        }
    }
}

public extension ImageBuffer {
    /// Flips left to right, for saving a photograph the way a mirrored preview
    /// showed it.
    func mirroredHorizontally() -> ImageBuffer {
        var output = ImageBuffer(width: width, height: height)
        let rowBytes = width * Self.channels
        pixels.withUnsafeBufferPointer { source in
            output.pixels.withUnsafeMutableBufferPointer { destination in
                for y in 0..<height {
                    let row = y * rowBytes
                    for x in 0..<width {
                        let sourceIndex = row + x * Self.channels
                        let targetIndex = row + (width - 1 - x) * Self.channels
                        for channel in 0..<Self.channels {
                            destination[targetIndex + channel] = source[sourceIndex + channel]
                        }
                    }
                }
            }
        }
        return output
    }
}
