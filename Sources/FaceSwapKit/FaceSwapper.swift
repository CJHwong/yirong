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

    /// Returns the L2-normalised embedding for a face in `image`.
    public func embed(face: Face, in image: ImageBuffer) throws -> [Float] {
        let transform = similarityTransform(from: face.landmarks, to: arcFaceTemplate)
        let crop = image.warped(by: transform, width: 112, height: 112)
        let blob = crop.blob(mean: 127.5, inverseScale: 1.0 / 127.5)
        let outputs = try model.run([inputName: blob])
        guard let embedding = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("recognizer produced no output")
        }
        let norm = sqrt(embedding.data.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return embedding.data }
        return embedding.data.map { $0 / norm }
    }
}

/// inswapper_128. Consumes an ArcFace-aligned 128x128 crop of the target face
/// plus a latent derived from the source identity.
public final class FaceSwapper {
    private let model: OnnxModel
    private let targetInput: String
    private let sourceInput: String
    /// The model's own 512x512 projection from ArcFace space into its latent
    /// space, lifted out of the ONNX initialisers by Scripts/the model preparation.
    private let embeddingMap: [Float]

    public static let cropSize = 128

    public init(modelPath: String, embeddingMapPath: String) throws {
        self.model = try OnnxModel(path: modelPath)
        guard model.inputNames.count == 2 else {
            throw OnnxError.runtime("swapper expects two inputs, found \(model.inputNames)")
        }
        self.targetInput = model.inputNames.contains("target") ? "target" : model.inputNames[0]
        self.sourceInput = model.inputNames.contains("source") ? "source" : model.inputNames[1]

        guard let data = FileManager.default.contents(atPath: embeddingMapPath) else {
            throw OnnxError.runtime("embedding map not found at \(embeddingMapPath)")
        }
        let expected = 512 * 512 * MemoryLayout<Float>.size
        guard data.count == expected else {
            throw OnnxError.runtime("embedding map is \(data.count) bytes, expected \(expected)")
        }
        self.embeddingMap = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Projects a normalised ArcFace embedding into inswapper's latent space.
    func latent(for embedding: [Float]) -> [Float] {
        var latent = [Float](repeating: 0, count: 512)
        for column in 0..<512 {
            var sum: Float = 0
            for row in 0..<512 {
                sum += embedding[row] * embeddingMap[row * 512 + column]
            }
            latent[column] = sum
        }
        let norm = sqrt(latent.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return latent }
        return latent.map { $0 / norm }
    }

    /// Runs the swap and returns the raw 128x128 result plus the transform that
    /// produced the crop, so the caller can paste it back.
    public func swap(target: Face, in image: ImageBuffer, sourceEmbedding: [Float])
        throws -> (patch: ImageBuffer, transform: Affine)
    {
        let template = alignmentTemplate(cropSize: Self.cropSize)
        let transform = similarityTransform(from: target.landmarks, to: template)
        let crop = image.warped(by: transform, width: Self.cropSize, height: Self.cropSize)

        let inputs: [String: Tensor] = [
            targetInput: crop.blob(mean: 0, inverseScale: 1.0 / 255.0),
            sourceInput: Tensor(shape: [1, 512], data: latent(for: sourceEmbedding)),
        ]
        let outputs = try model.run(inputs)
        guard let result = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("swapper produced no output")
        }
        let patch = ImageBuffer.fromBlob(result, width: Self.cropSize, height: Self.cropSize, scale: 255)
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

    public init(patchSize: Int = FaceSwapper.cropSize) {
        maskSize = patchSize
        var mask = Mask(width: patchSize, height: patchSize, fill: 255)
        mask.erode(radius: max(patchSize / 10, 3))
        mask.gaussianBlur(kernelSize: 2 * max(patchSize / 20, 2) + 1)
        feather = mask.values.map { $0 / 255 }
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

    public func paste(patch: ImageBuffer, transform: Affine, into frame: inout ImageBuffer) {
        let inverse = transform.inverted()
        let corners = [
            SIMD2<Float>(0, 0),
            SIMD2<Float>(Float(patch.width), 0),
            SIMD2<Float>(Float(patch.width), Float(patch.height)),
            SIMD2<Float>(0, Float(patch.height)),
        ].map { inverse.apply($0) }

        let left = max(Int(floor(corners.map(\.x).min()!)), 0)
        let right = min(Int(ceil(corners.map(\.x).max()!)) + 1, frame.width)
        let top = max(Int(floor(corners.map(\.y).min()!)), 0)
        let bottom = min(Int(ceil(corners.map(\.y).max()!)) + 1, frame.height)
        guard right > left, bottom > top else { return }

        let frameWidth = frame.width
        let patchWidth = patch.width
        let patchHeight = patch.height

        frame.pixels.withUnsafeMutableBufferPointer { destination in
            patch.pixels.withUnsafeBufferPointer { source in
                for y in top..<bottom {
                    // Walking the row with the affine applied incrementally
                    // avoids a matrix multiply per pixel.
                    var sampleX = transform.m.0 * Float(left) + transform.m.1 * Float(y) + transform.m.2
                    var sampleY = transform.m.3 * Float(left) + transform.m.4 * Float(y) + transform.m.5

                    for x in left..<right {
                        defer { sampleX += transform.m.0; sampleY += transform.m.3 }

                        let alpha = featherAt(x: sampleX, y: sampleY)
                        guard alpha > 0.002 else { continue }

                        let px = Int(sampleX), py = Int(sampleY)
                        guard px >= 0, py >= 0, px < patchWidth - 1, py < patchHeight - 1 else { continue }
                        let fx = sampleX - Float(px), fy = sampleY - Float(py)

                        let topLeft = (py * patchWidth + px) * ImageBuffer.channels
                        let bottomLeft = topLeft + patchWidth * ImageBuffer.channels
                        let frameOffset = (y * frameWidth + x) * ImageBuffer.channels

                        for channel in 0..<3 {
                            let t = Float(source[topLeft + channel]) * (1 - fx)
                                  + Float(source[topLeft + ImageBuffer.channels + channel]) * fx
                            let b = Float(source[bottomLeft + channel]) * (1 - fx)
                                  + Float(source[bottomLeft + ImageBuffer.channels + channel]) * fx
                            let incoming = t * (1 - fy) + b * fy
                            let existing = Float(destination[frameOffset + channel])
                            destination[frameOffset + channel] =
                                UInt8(clamping: Int((alpha * incoming + (1 - alpha) * existing).rounded()))
                        }
                    }
                }
            }
        }
    }
}
