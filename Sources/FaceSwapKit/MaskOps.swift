import Foundation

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
                       majorCount: height, minorCount: width, majorStride: width, minorStride: 1,
                       half: half)
        runningMinimum(source: scratch, destination: &values,
                       majorCount: width, minorCount: height, majorStride: 1, minorStride: width,
                       half: half)
    }

    /// Sliding-window minimum along one axis. Out-of-range taps count as zero,
    /// which matches cv2.erode's default border handling for this mask.
    private func runningMinimum(source: [Float], destination: inout [Float],
                                majorCount: Int, minorCount: Int,
                                majorStride: Int, minorStride: Int, half: Int) {
        var deque = [Int](repeating: 0, count: minorCount)
        for major in 0..<majorCount {
            let base = major * majorStride
            var head = 0, tail = 0

            for index in 0..<minorCount {
                let windowEnd = index + half
                if windowEnd < minorCount {
                    let value = source[base + windowEnd * minorStride]
                    while tail > head, source[base + deque[tail - 1] * minorStride] >= value { tail -= 1 }
                    deque[tail] = windowEnd; tail += 1
                }
                let windowStart = index - half
                while head < tail, deque[head] < windowStart { head += 1 }

                // A window overhanging either edge includes the zero border.
                let touchesBorder = (index - half) < 0 || (index + half) >= minorCount
                let minimum = head < tail ? source[base + deque[head] * minorStride] : 0
                destination[base + index * minorStride] = touchesBorder ? 0 : minimum
            }
        }
    }

    /// Separable Gaussian blur. Sigma follows OpenCV's rule for a zero sigma
    /// argument, so the feather width matches insightface's output.
    mutating func gaussianBlur(kernelSize: Int) {
        let size = kernelSize % 2 == 1 ? kernelSize : kernelSize + 1
        guard size > 1 else { return }
        let sigma = 0.3 * (Float(size - 1) * 0.5 - 1) + 0.8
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
