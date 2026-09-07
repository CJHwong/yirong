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

    /// Sums for one image's per-channel statistics. The mouth mask and the
    /// swap colour match both feed these from their own sampling, which
    /// differs: the mask samples only inside the mouth polygon, the swap
    /// samples every second pixel of the whole patch.
    struct Sample {
        var sum = SIMD3<Float>()
        var squares = SIMD3<Float>()
        var count: Float = 0

        mutating func add(_ value: SIMD3<Float>) {
            sum += value
            squares += value * value
            count += 1
        }
    }

    /// Mean-and-deviation transfer from sampled pairs, with the gain clamped.
    /// The clamp range stays with the caller: the mouth region is flatter than
    /// a full patch, so it tolerates a wider gain.
    static func correction(samples source: Sample, reference: Sample,
                           clamp: ClosedRange<Float>) -> Correction {
        guard source.count > 16 else { return .identity }

        var result = Correction.identity
        for channel in 0..<3 {
            let sourceMean = source.sum[channel] / source.count
            let referenceMean = reference.sum[channel] / reference.count
            let sourceDeviation = max(
                (source.squares[channel] / source.count - sourceMean * sourceMean).squareRoot(), 1)
            let referenceDeviation = max(
                (reference.squares[channel] / reference.count - referenceMean * referenceMean).squareRoot(), 1)
            // Clamped: a flat region would otherwise produce a wild gain.
            result.scale[channel] =
                min(max(referenceDeviation / sourceDeviation, clamp.lowerBound), clamp.upperBound)
            result.shift[channel] = referenceMean - result.scale[channel] * sourceMean
        }
        return result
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
        var sourceSample = Sample(), referenceSample = Sample()

        for y in stride(from: 0, to: source.height, by: 2) {
            for x in stride(from: 0, to: source.width, by: 2) {
                let base = (y * source.width + x) * ImageBuffer.channels
                sourceSample.add(SIMD3(Float(source.pixels[base]),
                                       Float(source.pixels[base + 1]),
                                       Float(source.pixels[base + 2])))
                referenceSample.add(SIMD3(Float(reference.pixels[base]),
                                          Float(reference.pixels[base + 1]),
                                          Float(reference.pixels[base + 2])))
            }
        }
        return correction(samples: sourceSample, reference: referenceSample, clamp: 0.6...1.7)
    }
}
