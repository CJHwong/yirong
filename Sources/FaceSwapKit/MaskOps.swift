import Foundation
import Accelerate

/// Single-channel float mask operations, matching the OpenCV calls insightface
/// uses when it blends a swapped face back into the frame.
struct Mask {
    var width: Int
    var height: Int
    var values: [Float]

    init(width: Int, height: Int, fill: Float = 0) {
        self.width = width
        self.height = height
        self.values = [Float](repeating: fill, count: width * height)
    }

    /// Erosion by a square structuring element, which for a grayscale image is
    /// a minimum filter.
    ///
    /// Uses a monotonic deque so each pass is O(1) per pixel rather than O(k).
    /// The kernel here scales with face size and reaches ~35 taps, where the
    /// naive form cost 23ms a frame.
    mutating func erode(radius: Int) {
        guard radius > 1 else { return }
        let half = radius / 2
        var scratch = [Float](repeating: 0, count: width * height)

        runningMinimum(source: values, destination: &scratch,
                       axis: Axis(majorCount: height, minorCount: width,
                                  majorStride: width, minorStride: 1, half: half))
        runningMinimum(source: scratch, destination: &values,
                       axis: Axis(majorCount: width, minorCount: height,
                                  majorStride: 1, minorStride: width, half: half))
    }

    /// The geometry of one axis of the sliding window.
    private struct Axis {
        let majorCount: Int
        let minorCount: Int
        let majorStride: Int
        let minorStride: Int
        let half: Int
    }

    /// Sliding-window minimum along one axis. Out-of-range taps count as zero,
    /// which matches cv2.erode's default border handling for this mask.
    private func runningMinimum(source: [Float], destination: inout [Float], axis: Axis) {
        var deque = [Int](repeating: 0, count: axis.minorCount)
        for major in 0..<axis.majorCount {
            let base = major * axis.majorStride
            var head = 0, tail = 0

            for index in 0..<axis.minorCount {
                let windowEnd = index + axis.half
                if windowEnd < axis.minorCount {
                    let value = source[base + windowEnd * axis.minorStride]
                    while tail > head, source[base + deque[tail - 1] * axis.minorStride] >= value { tail -= 1 }
                    deque[tail] = windowEnd; tail += 1
                }
                let windowStart = index - axis.half
                while head < tail, deque[head] < windowStart { head += 1 }

                // A window overhanging either edge includes the zero border.
                let touchesBorder = (index - axis.half) < 0 || (index + axis.half) >= axis.minorCount
                let minimum = head < tail ? source[base + deque[head] * axis.minorStride] : 0
                destination[base + index * axis.minorStride] = touchesBorder ? 0 : minimum
            }
        }
    }

    /// Separable Gaussian blur. Sigma follows OpenCV's rule for a zero sigma
    /// argument, so the feather width matches insightface's output.
    ///
    /// vImage does the convolution. The occluder's 21-tap pass over 256x256 was
    /// 3.6ms of a 17ms mask written out by hand, and this is the same
    /// arithmetic on the same kernel: separable, edge-extended, one pass each
    /// way. `blurredByHand` keeps the original as the reference a test compares
    /// against.
    mutating func gaussianBlur(kernelSize: Int) {
        let size = kernelSize % 2 == 1 ? kernelSize : kernelSize + 1
        guard size > 1 else { return }
        var kernel = Self.gaussianKernel(size: size)

        var source = values
        let rowBytes = width * MemoryLayout<Float>.size
        source.withUnsafeMutableBufferPointer { input in
            values.withUnsafeMutableBufferPointer { output in
                var sourceImage = vImage_Buffer(
                    data: input.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: rowBytes)
                var destinationImage = vImage_Buffer(
                    data: output.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: rowBytes)
                // Edge extension replicates the border pixel, which is what
                // clamping the sample index did.
                vImageSepConvolve_PlanarF(
                    &sourceImage, &destinationImage, nil, 0, 0,
                    &kernel, UInt32(size), &kernel, UInt32(size),
                    0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
    }

    /// Normalised Gaussian kernel. `sigma` defaults to OpenCV's rule, which is
    /// what the mask feather was tuned with; the sharpen blur uses its own.
    static func gaussianKernel(size: Int, sigma sigmaOverride: Float? = nil) -> [Float] {
        let sigma = sigmaOverride ?? 0.3 * (Float(size - 1) * 0.5 - 1) + 0.8
        let half = size / 2
        var kernel = [Float](repeating: 0, count: size)
        var total: Float = 0
        for index in 0..<size {
            let distance = Float(index - half)
            let weight = exp(-(distance * distance) / (2 * sigma * sigma))
            kernel[index] = weight
            total += weight
        }
        for index in 0..<size { kernel[index] /= total }
        return kernel
    }

    /// The scalar form this replaced, kept as the reference a test measures the
    /// vImage version against.
    mutating func blurredByHand(kernelSize: Int) {
        let size = kernelSize % 2 == 1 ? kernelSize : kernelSize + 1
        guard size > 1 else { return }
        let kernel = Self.gaussianKernel(size: size)
        let half = size / 2

        var horizontal = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for k in 0..<size {
                    let sample = min(max(x + k - half, 0), width - 1)
                    sum += kernel[k] * values[y * width + sample]
                }
                horizontal[y * width + x] = sum
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for k in 0..<size {
                    let sample = min(max(y + k - half, 0), height - 1)
                    sum += kernel[k] * horizontal[sample * width + x]
                }
                values[y * width + x] = sum
            }
        }
    }
}
