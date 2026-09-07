import Foundation
import simd

/// Restores the target's own mouth over a swapped face.
///
/// The swapper replaces the whole face including the mouth, so speech and
/// expression come from the source photo rather than from the person on camera.
/// Painting the original mouth back keeps the movement real.
public struct MouthMask {
    /// Landmark indices tracing the lower lip and chin, in drawing order. These
    /// are positions in the 106-point set, not arbitrary.
    static let lowerLipOrder = [65, 66, 62, 70, 69, 18, 19, 20, 21, 22, 23, 24,
                                0, 8, 7, 6, 5, 4, 3, 2, 65]
    /// Offsets within `lowerLipOrder` that get pushed outward, so the mask
    /// covers the upper lip too rather than stopping at the lip line.
    static let topLipOffsets = [20, 0, 1, 2, 3, 4, 5]
    /// Offsets pushed downward to take in the chin.
    static let chinOffsets = [11, 12, 13, 14, 15, 16]

    /// Scales the polygon outward from its centre.
    public var size: Float = 1.0
    /// Feather width in pixels.
    public var featherRadius: Int = 7

    public init() {}

    /// The lower-lip polygon, scaled outward by `size`, with the upper lip and
    /// the chin pushed out as well.
    private func expandedPolygon(from landmarks: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var polygon = Self.lowerLipOrder.map { landmarks[$0] }
        var centre = SIMD2<Float>(0, 0)
        for point in polygon { centre += point }
        centre /= Float(polygon.count)

        let expansion = 1 + 0.5 * size
        for index in polygon.indices {
            polygon[index] = (polygon[index] - centre) * expansion + centre
        }
        let topLipExtension = size * 0.5 * 8
        for offset in Self.topLipOffsets where offset < polygon.count {
            let direction = polygon[offset] - centre
            let length = simd_length(direction)
            if length > 0 { polygon[offset] += direction / length * topLipExtension }
        }
        for offset in Self.chinOffsets where offset < polygon.count {
            polygon[offset].y += (polygon[offset].y - centre.y) * 0.4
        }
        return polygon
    }

    /// Blends the mouth region of `original` back over `frame`.
    public func restore(from original: ImageBuffer,
                        into frame: inout ImageBuffer,
                        landmarks: [SIMD2<Float>]) {
        guard landmarks.count >= LandmarkDetector.pointCount else { return }

        let polygon = expandedPolygon(from: landmarks)

        var minX = Float.greatestFiniteMagnitude, minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude, maxY = -Float.greatestFiniteMagnitude
        for point in polygon {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let padding = (maxX - minX) * 0.1 + Float(featherRadius) * 2
        let left = max(Int(minX - padding), 0)
        let top = max(Int(minY - padding), 0)
        let right = min(Int(maxX + padding) + 1, frame.width)
        let bottom = min(Int(maxY + padding) + 1, frame.height)
        guard right > left + 1, bottom > top + 1 else { return }

        let width = right - left, height = bottom - top
        var mask = Mask(width: width, height: height)
        fill(polygon: polygon.map { $0 - SIMD2(Float(left), Float(top)) }, into: &mask)
        mask.gaussianBlur(kernelSize: featherRadius * 2 + 1)

        // The mouth comes from the unswapped frame, so its colour follows the
        // original lighting. Matching it to the swapped face keeps the seam
        // invisible; this is the mean and deviation transfer the original masking logic does.
        let region = Region(left: left, top: top, width: width, height: height)
        let correction = colourCorrection(original: original, frame: frame,
                                          region: region, mask: mask)

        let frameWidth = frame.width
        let maskValues = mask.values
        frame.pixels.withUnsafeMutableBufferPointer { destination in
            original.pixels.withUnsafeBufferPointer { source in
                maskValues.withUnsafeBufferPointer { weights in
                for y in 0..<height {
                    for x in 0..<width {
                        let alpha = weights[y * width + x] / 255
                        guard alpha > 0.004 else { continue }
                        let offset = ((top + y) * frameWidth + left + x) * ImageBuffer.channels
                        for channel in 0..<3 {
                            let incoming = Float(source[offset + channel]) * correction.scale[channel]
                                + correction.shift[channel]
                            let existing = Float(destination[offset + channel])
                            destination[offset + channel] =
                                UInt8(clamping: Int((alpha * incoming + (1 - alpha) * existing).rounded()))
                        }
                    }
                }
                }
            }
        }
    }

    /// The rectangle the mask covers, inside the frame.
    private struct Region {
        let left: Int
        let top: Int
        let width: Int
        let height: Int
    }

    private func colourCorrection(original: ImageBuffer, frame: ImageBuffer,
                                  region: Region, mask: Mask)
        -> (scale: [Float], shift: [Float]) {
        // Only pixels inside the mouth polygon are sampled.
        var sourceSample = ColourMatch.Sample(), referenceSample = ColourMatch.Sample()
        for y in stride(from: 0, to: region.height, by: 2) {
            for x in stride(from: 0, to: region.width, by: 2) {
                guard mask.values[y * region.width + x] > 128 else { continue }
                let offset = ((region.top + y) * frame.width + region.left + x) * ImageBuffer.channels
                sourceSample.add(SIMD3(Float(original.pixels[offset]),
                                       Float(original.pixels[offset + 1]),
                                       Float(original.pixels[offset + 2])))
                referenceSample.add(SIMD3(Float(frame.pixels[offset]),
                                          Float(frame.pixels[offset + 1]),
                                          Float(frame.pixels[offset + 2])))
            }
        }
        let correction = ColourMatch.correction(
            samples: sourceSample, reference: referenceSample, clamp: 0.5...2)
        return ([correction.scale.x, correction.scale.y, correction.scale.z],
                [correction.shift.x, correction.shift.y, correction.shift.z])
    }

    /// Even-odd scanline fill. The crossings buffer is reused across scanlines
    /// rather than reallocated per row.
    private func fill(polygon: [SIMD2<Float>], into mask: inout Mask) {
        guard polygon.count >= 3 else { return }
        var crossings = [Float](); crossings.reserveCapacity(polygon.count)
        let width = mask.width
        mask.values.withUnsafeMutableBufferPointer { values in
        for y in 0..<mask.height {
            let scanY = Float(y) + 0.5
            crossings.removeAll(keepingCapacity: true)
            for index in polygon.indices {
                let a = polygon[index]
                let b = polygon[(index + 1) % polygon.count]
                guard (a.y > scanY) != (b.y > scanY) else { continue }
                crossings.append(a.x + (scanY - a.y) / (b.y - a.y) * (b.x - a.x))
            }
            guard crossings.count >= 2 else { continue }
            crossings.sort()
            var pair = 0
            while pair + 1 < crossings.count {
                let runStart = max(Int(crossings[pair].rounded()), 0)
                let runEnd = min(Int(crossings[pair + 1].rounded()), width - 1)
                if runEnd >= runStart {
                    for x in runStart...runEnd { values[y * width + x] = 255 }
                }
                pair += 2
            }
        }
        }
    }
}
