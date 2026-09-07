import Foundation
import simd

/// ArcFace recognition. Produces the 512-d identity embedding inswapper needs
/// for the source face. Vision has no equivalent, so this model is required
/// whichever detector is used.
public final class FaceRecognizer {
    private let model: OnnxModel
    private let inputName: String

    public init(modelPath: String) throws {
        self.model = try OnnxModel(path: modelPath)
        guard let name = model.inputNames.first else {
            throw OnnxError.runtime("recognizer has no inputs")
        }
        self.inputName = name
    }

    /// Returns the raw 512-d embedding for a face in `image`.
    ///
    /// Raw rather than normalised because the two swappers need different
    /// forms: inswapper multiplies the normalised vector by its embedding map,
    /// while simswap feeds the raw vector to a converter model.
    public func embed(face: Face, in image: ImageBuffer) throws -> [Float] {
        let transform = similarityTransform(from: face.landmarks, to: arcFaceTemplate)
        let crop = image.warped(by: transform, width: 112, height: 112)
        let blob = crop.blob(mean: 127.5, inverseScale: 1.0 / 127.5)
        let outputs = try model.run([inputName: blob])
        guard let embedding = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("recognizer produced no output")
        }
        return embedding.data
    }
}

public func l2Normalised(_ vector: [Float]) -> [Float] {
    let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
    guard norm > 0 else { return vector }
    return vector.map { $0 / norm }
}

/// Runs a face swapper model described by a `SwapModelSpec`.
public final class FaceSwapper {
    public let spec: SwapModelSpec

    private let model: OnnxModel
    private let targetInput: String
    private let sourceInput: String

    /// inswapper's 512x512 projection, when the spec calls for it.
    private let embeddingMap: [Float]?
    /// simswap's converter model, when the spec calls for that instead.
    private let converter: OnnxModel?

    public var cropSize: Int { spec.cropSize }

    public init(spec: SwapModelSpec, modelsDirectory: URL) throws {
        self.spec = spec
        self.model = try OnnxModel(
            path: modelsDirectory.appendingPathComponent(spec.fileName).path)
        guard model.inputNames.count == 2 else {
            throw OnnxError.runtime("swapper expects two inputs, found \(model.inputNames)")
        }
        self.targetInput = model.inputNames.contains("target") ? "target" : model.inputNames[0]
        self.sourceInput = model.inputNames.contains("source") ? "source" : model.inputNames[1]

        switch spec.conversion {
        case .embeddingMap(let fileName):
            let path = modelsDirectory.appendingPathComponent(fileName).path
            guard let data = FileManager.default.contents(atPath: path) else {
                throw OnnxError.runtime("embedding map not found at \(path)")
            }
            let expected = 512 * 512 * MemoryLayout<Float>.size
            guard data.count == expected else {
                throw OnnxError.runtime("embedding map is \(data.count) bytes, expected \(expected)")
            }
            self.embeddingMap = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            self.converter = nil

        default:
            self.embeddingMap = nil
            if let fileName = spec.conversion.converterFileName {
                self.converter = try OnnxModel(
                    path: modelsDirectory.appendingPathComponent(fileName).path)
            } else {
                self.converter = nil
            }
        }
    }

    /// Turns a raw ArcFace embedding into the latent this model expects.
    ///
    /// Public so pipebench can time it apart from the model. It is 0.23ms of a
    /// 65ms swap, which is the answer to whether caching it would be worth it.
    public func latent(forRawEmbedding raw: [Float]) throws -> [Float] {
        switch spec.conversion {
        case .embeddingMap:
            guard let embeddingMap else { return raw }
            // insightface normalises before the projection and again after.
            let normalised = l2Normalised(raw)
            var projected = [Float](repeating: 0, count: 512)
            for column in 0..<512 {
                var sum: Float = 0
                for row in 0..<512 {
                    sum += normalised[row] * embeddingMap[row * 512 + column]
                }
                projected[column] = sum
            }
            return l2Normalised(projected)

        case .rawEmbedding:
            return raw

        case .normalisedEmbedding:
            return l2Normalised(raw)

        case .converterNormalised, .converterRaw:
            guard let converter, let inputName = converter.inputNames.first else { return raw }
            let outputs = try converter.run([inputName: Tensor(shape: [1, 512], data: raw)])
            guard let converted = outputs[converter.outputNames[0]] else {
                throw OnnxError.runtime("embedding converter produced no output")
            }
            // ghost consumes the converter output as-is; simswap and hififace
            // normalise it first.
            if case .converterRaw = spec.conversion { return converted.data }
            return l2Normalised(converted.data)
        }
    }

    /// Runs the swap and returns the raw patch plus the transform that produced
    /// the crop, so the caller can paste it back.
    public func swap(target: Face, in image: ImageBuffer, sourceEmbedding: [Float])
        throws -> (patch: ImageBuffer, transform: Affine) {
        let transform = similarityTransform(from: target.landmarks, to: spec.template)
        let crop = image.warped(by: transform, width: spec.cropSize, height: spec.cropSize)

        let inputs: [String: Tensor] = [
            targetInput: crop.blob(mean: spec.mean, standardDeviation: spec.standardDeviation),
            sourceInput: Tensor(shape: [1, 512], data: try latent(forRawEmbedding: sourceEmbedding))
        ]
        let outputs = try model.run(inputs)
        guard let result = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("swapper produced no output")
        }
        var pixels = result
        if spec.denormalisesOutput {
            // Undo the model's own normalisation before the values mean anything
            // as colour. Without this every negative output clamps to black.
            let plane = spec.cropSize * spec.cropSize
            for channel in 0..<3 {
                let deviation = spec.standardDeviation[channel]
                let centre = spec.mean[channel]
                let base = channel * plane
                for index in 0..<plane {
                    pixels.data[base + index] = pixels.data[base + index] * deviation + centre
                }
            }
        }
        let patch = ImageBuffer.fromBlob(pixels, width: spec.cropSize, height: spec.cropSize, scale: 255)
        return (patch, transform)
    }
}

/// Blends a swapped patch back into the frame.
///
/// insightface builds the feather in frame space: it warps a white square out
/// to the full frame, erodes it by faceSize/10 and blurs it by faceSize/20.
/// Both radii are proportional to face size, so the same feather can be built
/// once in the patch's own 128px space, where those radii are the constants
/// 12.8 and 6.4. Warping that prebuilt mask alongside the patch gives the same
/// result while removing a per-frame erode and blur whose cost grew with the
/// square of the face size: 325ms for a close-up face, against ~3ms now.
public struct Compositor {
    private let maskSize: Int
    private let feather: [Float]

    public init(patchSize: Int) {
        maskSize = patchSize
        var mask = Mask(width: patchSize, height: patchSize, fill: 255)
        mask.erode(radius: max(patchSize / 10, 3))
        mask.gaussianBlur(kernelSize: 2 * max(patchSize / 20, 2) + 1)
        feather = mask.values.map { $0 / 255 }
    }

    // Vectorising the paste with SIMD3 was tried and reverted. It produced
    // pixel-identical output and measured 4.00ms against 4.14ms on a close-up
    // face, which is noise: the compiler already vectorises this loop.
    //
    /// Catmull-Rom weights for one axis.
    @inline(__always)
    private func cubicWeights(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(
            0.5 * (-t3 + 2 * t2 - t),
            0.5 * (3 * t3 - 5 * t2 + 2),
            0.5 * (-3 * t3 + 4 * t2 + t),
            0.5 * (t3 - t2))
    }

    @inline(__always)
    private func featherAt(x: Float, y: Float) -> Float {
        let x0 = Int(x), y0 = Int(y)
        guard x0 >= 0, y0 >= 0, x0 < maskSize - 1, y0 < maskSize - 1 else { return 0 }
        let fx = x - Float(x0), fy = y - Float(y0)
        let top = feather[y0 * maskSize + x0] * (1 - fx) + feather[y0 * maskSize + x0 + 1] * fx
        let bottom = feather[(y0 + 1) * maskSize + x0] * (1 - fx) + feather[(y0 + 1) * maskSize + x0 + 1] * fx
        return top * (1 - fy) + bottom * fy
    }

    /// `blend` scales the whole effect: 1 pastes the patch fully, lower values
    /// mix it with what was already there. GFPGAN is usually blended rather than
    /// applied outright, since full strength can look plastic.
    /// `occlusion` is an optional square mask over the same crop, 1 where the
    /// face is visible and 0 where something covers it. Multiplying it into the
    /// alpha leaves the covering object untouched instead of painting over it.
    public func paste(patch: ImageBuffer, transform: Affine, into frame: inout ImageBuffer,
                      blend: Float = 1, occlusion: [Float]? = nil, occlusionSize: Int = 0) {
        let inverse = transform.inverted()
        let corners = [
            SIMD2<Float>(0, 0),
            SIMD2<Float>(Float(patch.width), 0),
            SIMD2<Float>(Float(patch.width), Float(patch.height)),
            SIMD2<Float>(0, Float(patch.height))
        ].map { inverse.apply($0) }

        let left = max(Int(floor(corners.map(\.x).min()!)), 0)
        let right = min(Int(ceil(corners.map(\.x).max()!)) + 1, frame.width)
        let top = max(Int(floor(corners.map(\.y).min()!)), 0)
        let bottom = min(Int(ceil(corners.map(\.y).max()!)) + 1, frame.height)
        guard right > left, bottom > top else { return }

        let frameWidth = frame.width
        let patchWidth = patch.width
        let patchHeight = patch.height

        // The transform maps frame pixels into patch pixels, so a scale below 1
        // means the patch is being magnified. Cubic resampling is worth its
        // extra taps only in that direction; shrinking looks the same either way.
        let patchScale = (transform.m.a * transform.m.a + transform.m.c * transform.m.c).squareRoot()
        let useCubic = patchScale < 0.95

        frame.pixels.withUnsafeMutableBufferPointer { destination in
            patch.pixels.withUnsafeBufferPointer { source in
                for y in top..<bottom {
                    // Walking the row with the affine applied incrementally
                    // avoids a matrix multiply per pixel.
                    var sampleX = transform.m.a * Float(left) + transform.m.b * Float(y) + transform.m.tx
                    var sampleY = transform.m.c * Float(left) + transform.m.d * Float(y) + transform.m.ty

                    for x in left..<right {
                        defer { sampleX += transform.m.a; sampleY += transform.m.c }

                        var alpha = featherAt(x: sampleX, y: sampleY) * blend
                        alpha *= occlusionAlpha(
                            occlusion, size: occlusionSize, sampleX: sampleX,
                            sampleY: sampleY, patchWidth: patchWidth)
                        guard alpha > 0.002 else { continue }

                        let px = Int(sampleX), py = Int(sampleY)
                        guard px >= 0, py >= 0, px < patchWidth - 1, py < patchHeight - 1 else { continue }
                        let fx = sampleX - Float(px), fy = sampleY - Float(py)
                        let frameOffset = (y * frameWidth + x) * ImageBuffer.channels

                        if useCubic, px >= 1, py >= 1, px < patchWidth - 2, py < patchHeight - 2 {
                            pasteCubic(source: source,
                                       target: Target(buffer: destination, patchWidth: patchWidth,
                                                      frameOffset: frameOffset),
                                       corner: Corner(px: px, py: py, fx: fx, fy: fy), alpha: alpha)
                            continue
                        }

                        pasteLinear(source: source,
                                    target: Target(buffer: destination, patchWidth: patchWidth,
                                                   frameOffset: frameOffset),
                                    corner: Corner(px: px, py: py, fx: fx, fy: fy), alpha: alpha)
                    }
                }
            }
        }
    }

    /// Where the cubic pass lands inside the patch.
    private struct Corner {
        let px: Int
        let py: Int
        let fx: Float
        let fy: Float
    }

    /// The frame side of one paste: the destination and where this pixel goes.
    private struct Target {
        let buffer: UnsafeMutableBufferPointer<UInt8>
        let patchWidth: Int
        let frameOffset: Int
    }

    /// The magnified-patch path: cubic resampling keeps the interpolated face
    /// from going soft where the patch is stretched onto a larger crop.
    private func pasteCubic(source: UnsafeBufferPointer<UInt8>,
                            target: Target, corner: Corner, alpha: Float) {
        let wx = cubicWeights(corner.fx), wy = cubicWeights(corner.fy)
        for channel in 0..<3 {
            var accumulated: Float = 0
            for row in 0..<4 {
                let rowBase = ((corner.py - 1 + row) * target.patchWidth + corner.px - 1)
                    * ImageBuffer.channels + channel
                let a = Float(source[rowBase])
                let b = Float(source[rowBase + ImageBuffer.channels])
                let c = Float(source[rowBase + 2 * ImageBuffer.channels])
                let d = Float(source[rowBase + 3 * ImageBuffer.channels])
                accumulated += wy[row] * (wx[0] * a + wx[1] * b + wx[2] * c + wx[3] * d)
            }
            let existing = Float(target.buffer[target.frameOffset + channel])
            target.buffer[target.frameOffset + channel] =
                UInt8(clamping: Int((alpha * accumulated + (1 - alpha) * existing).rounded()))
        }
    }

    /// The plain bilinear paste.
    private func pasteLinear(source: UnsafeBufferPointer<UInt8>,
                             target: Target, corner: Corner, alpha: Float) {
        let topLeft = (corner.py * target.patchWidth + corner.px) * ImageBuffer.channels
        let bottomLeft = topLeft + target.patchWidth * ImageBuffer.channels
        for channel in 0..<3 {
            let t = Float(source[topLeft + channel]) * (1 - corner.fx)
                + Float(source[topLeft + ImageBuffer.channels + channel]) * corner.fx
            let b = Float(source[bottomLeft + channel]) * (1 - corner.fx)
                + Float(source[bottomLeft + ImageBuffer.channels + channel]) * corner.fx
            let incoming = t * (1 - corner.fy) + b * corner.fy
            let existing = Float(target.buffer[target.frameOffset + channel])
            target.buffer[target.frameOffset + channel] =
                UInt8(clamping: Int((alpha * incoming + (1 - alpha) * existing).rounded()))
        }
    }

    /// Scales the patch coordinates onto the occlusion mask and returns the
    /// mask's weight there. The mask spans the same crop, so patch coordinates
    /// rescale straight onto it.
    private func occlusionAlpha(_ occlusion: [Float]?, size: Int,
                                sampleX: Float, sampleY: Float, patchWidth: Int) -> Float {
        guard let occlusion, size > 1 else { return 1 }
        let scale = Float(size) / Float(patchWidth)
        let ox = Int(sampleX * scale), oy = Int(sampleY * scale)
        guard ox >= 0, oy >= 0, ox < size, oy < size else { return 1 }
        return occlusion[oy * size + ox]
    }
}
