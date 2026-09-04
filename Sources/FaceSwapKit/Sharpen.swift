import Foundation

public extension ImageBuffer {
    /// Unsharp mask: the image plus a scaled copy of what a blur removed.
    ///
    /// Applied to the swapper's own patch rather than the frame. The patch is
    /// 128 or 256 pixels square while a face at 720p is often 400, so it is
    /// magnified on paste and the interpolation softens it. Sharpening before
    /// that magnification is both cheaper and more effective than sharpening
    /// after, and it cannot touch anything outside the face.
    ///
    /// `amount` of 0 returns the image untouched.
    func sharpened(amount: Float, radius: Int = 2) -> ImageBuffer {
        guard amount > 0.001, radius > 0 else { return self }

        let kernel = gaussianKernel(radius: radius)
        let taps = kernel.count
        let half = taps / 2
        let pixelCount = width * height

        // Separable blur held in floats so the subtraction keeps its precision.
        var horizontal = [Float](repeating: 0, count: pixelCount * 3)
        var blurred = [Float](repeating: 0, count: pixelCount * 3)

        pixels.withUnsafeBufferPointer { source in
            horizontal.withUnsafeMutableBufferPointer { output in
                for y in 0..<height {
                    for x in 0..<width {
                        var sums = (Float(0), Float(0), Float(0))
                        for k in 0..<taps {
                            let sampleX = min(max(x + k - half, 0), width - 1)
                            let weight = kernel[k]
                            let base = (y * width + sampleX) * Self.channels
                            sums.0 += Float(source[base]) * weight
                            sums.1 += Float(source[base + 1]) * weight
                            sums.2 += Float(source[base + 2]) * weight
                        }
                        let target = (y * width + x) * 3
                        output[target] = sums.0
                        output[target + 1] = sums.1
                        output[target + 2] = sums.2
                    }
                }
            }
        }
        horizontal.withUnsafeBufferPointer { source in
            blurred.withUnsafeMutableBufferPointer { output in
                for y in 0..<height {
                    for x in 0..<width {
                        var sums = (Float(0), Float(0), Float(0))
                        for k in 0..<taps {
                            let sampleY = min(max(y + k - half, 0), height - 1)
                            let weight = kernel[k]
                            let base = (sampleY * width + x) * 3
                            sums.0 += source[base] * weight
                            sums.1 += source[base + 1] * weight
                            sums.2 += source[base + 2] * weight
                        }
                        let target = (y * width + x) * 3
                        output[target] = sums.0
                        output[target + 1] = sums.1
                        output[target + 2] = sums.2
                    }
                }
            }
        }

        var result = self
        result.pixels.withUnsafeMutableBufferPointer { destination in
            blurred.withUnsafeBufferPointer { blur in
                for index in 0..<pixelCount {
                    let pixelBase = index * Self.channels
                    let blurBase = index * 3
                    for channel in 0..<3 {
                        let original = Float(destination[pixelBase + channel])
                        let detail = original - blur[blurBase + channel]
                        destination[pixelBase + channel] =
                            UInt8(clamping: Int((original + amount * detail).rounded()))
                    }
                }
            }
        }
        return result
    }
}

func gaussianKernel(radius: Int) -> [Float] {
    let size = radius * 2 + 1
    let sigma = Float(radius) / 2
    var kernel = [Float](repeating: 0, count: size)
    var total: Float = 0
    for index in 0..<size {
        let distance = Float(index - radius)
        let weight = exp(-(distance * distance) / (2 * sigma * sigma))
        kernel[index] = weight
        total += weight
    }
    for index in 0..<size { kernel[index] /= total }
    return kernel
}
