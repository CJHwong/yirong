import Foundation
import simd

/// Matches one image's colour statistics to another's.
///
/// The swapper returns a face lit as the source photo was, which rarely matches
/// the room the target is sitting in. Shifting each channel so its mean and
/// spread agree with the face being replaced removes most of that mismatch,
/// and costs a pass over a 128 or 256 pixel patch.
public enum ColourMatch {
    /// Per-channel gain and offset carrying `source` onto `reference`.
    struct Correction {
        var scale: SIMD3<Float>
        var shift: SIMD3<Float>
        static let identity = Correction(scale: SIMD3(repeating: 1), shift: SIMD3(repeating: 0))
    }

    /// `strength` blends between leaving the patch alone and matching fully.
    /// Full strength can overshoot when the two faces differ in more than
    /// lighting, so partial is usually better.
    public static func apply(to patch: inout ImageBuffer,
                             matching reference: ImageBuffer,
                             strength: Float) {
        guard strength > 0.001,
              patch.width == reference.width, patch.height == reference.height else { return }

        let correction = measure(source: patch, reference: reference)
        let amount = min(max(strength, 0), 1)

        patch.pixels.withUnsafeMutableBufferPointer { pixels in
            let count = patch.width * patch.height
            for index in 0..<count {
                let base = index * ImageBuffer.channels
                for channel in 0..<3 {
                    let original = Float(pixels[base + channel])
                    let matched = original * correction.scale[channel] + correction.shift[channel]
                    let blended = original + (matched - original) * amount
                    pixels[base + channel] = UInt8(clamping: Int(blended.rounded()))
                }
            }
        }
    }

    /// Samples every second pixel: the statistics are stable well before every
    /// pixel has been read.
    static func measure(source: ImageBuffer, reference: ImageBuffer) -> Correction {
        var sourceSum = SIMD3<Float>(), sourceSquares = SIMD3<Float>()
        var referenceSum = SIMD3<Float>(), referenceSquares = SIMD3<Float>()
        var count: Float = 0

        for y in stride(from: 0, to: source.height, by: 2) {
            for x in stride(from: 0, to: source.width, by: 2) {
                let base = (y * source.width + x) * ImageBuffer.channels
                let a = SIMD3(Float(source.pixels[base]),
                              Float(source.pixels[base + 1]),
                              Float(source.pixels[base + 2]))
                let b = SIMD3(Float(reference.pixels[base]),
                              Float(reference.pixels[base + 1]),
                              Float(reference.pixels[base + 2]))
                sourceSum += a; sourceSquares += a * a
                referenceSum += b; referenceSquares += b * b
                count += 1
            }
        }
        guard count > 16 else { return .identity }

        var correction = Correction.identity
        for channel in 0..<3 {
            let sourceMean = sourceSum[channel] / count
            let referenceMean = referenceSum[channel] / count
            let sourceDeviation = max((sourceSquares[channel] / count - sourceMean * sourceMean).squareRoot(), 1)
            let referenceDeviation = max((referenceSquares[channel] / count - referenceMean * referenceMean).squareRoot(), 1)
            // Clamped: a flat patch would otherwise produce a wild gain.
            correction.scale[channel] = min(max(referenceDeviation / sourceDeviation, 0.6), 1.7)
            correction.shift[channel] = referenceMean - correction.scale[channel] * sourceMean
        }
        return correction
    }
}
