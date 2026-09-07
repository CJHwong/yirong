import Foundation
import simd

/// SCRFD detector (insightface's det_10g). Emits boxes plus the five landmarks
/// ArcFace alignment needs.
///
/// The model must have a pinned input shape. CoreML cannot compile unbounded
/// dimensions and silently falls back to the CPU; see `pinmodel --batch1`.
public final class FaceDetector {
    private let model: OnnxModel
    private let inputName: String
    private let inputSize: Int

    /// SCRFD's feature pyramid: three strides, two anchors per location, and
    /// outputs grouped as [scores x3, boxes x3, landmarks x3].
    private let strides = [8, 16, 32]
    private let anchorsPerLocation = 2

    public var scoreThreshold: Float = 0.5
    public var nmsThreshold: Float = 0.4

    public init(modelPath: String, inputSize: Int = 640) throws {
        self.model = try OnnxModel(path: modelPath)
        guard let name = model.inputNames.first else {
            throw OnnxError.runtime("detector has no inputs")
        }
        self.inputName = name
        self.inputSize = inputSize

        if let shape = model.inputShapes[name], shape.contains(where: { $0 <= 0 }) {
            throw OnnxError.runtime(
                "detector input \(shape) has a dynamic dimension; run pinmodel --batch1")
        }
    }

    /// Detects faces in `image`, returning coordinates in the image's own space.
    public func detect(in image: ImageBuffer) throws -> [Face] {
        let letterbox = Self.letterbox(image, inputSize: inputSize)
        let blob = letterbox.canvas.blob(mean: 127.5, inverseScale: 1.0 / 128.0)
        let outputs = try model.run([inputName: blob])
        let detectionScale = letterbox.scale

        // Outputs come back keyed by name; the graph declares them in the
        // order the pyramid expects.
        let names = model.outputNames
        guard names.count == strides.count * 3 else {
            throw OnnxError.runtime("expected \(strides.count * 3) detector outputs, got \(names.count)")
        }

        let candidates = decodeAnchors(outputs: outputs, names: names,
                                       detectionScale: detectionScale)

        return nonMaximumSuppression(candidates, threshold: nmsThreshold)
    }

    /// Decodes every anchor above the threshold into image-space candidates.
    private func decodeAnchors(outputs: [String: Tensor], names: [String],
                               detectionScale: Float) -> [Face] {
        var candidates: [Face] = []
        for (level, stride) in strides.enumerated() {
            guard let scores = outputs[names[level]],
                  let boxDeltas = outputs[names[level + strides.count]],
                  let landmarkDeltas = outputs[names[level + strides.count * 2]]
            else { continue }

            let gridSize = inputSize / stride
            let strideFloat = Float(stride)

            for y in 0..<gridSize {
                for x in 0..<gridSize {
                    for anchor in 0..<anchorsPerLocation {
                        let row = (y * gridSize + x) * anchorsPerLocation + anchor
                        guard row < scores.data.count else { continue }
                        let score = scores.data[row]
                        guard score >= scoreThreshold else { continue }

                        let centreX = Float(x) * strideFloat
                        let centreY = Float(y) * strideFloat

                        // Box deltas are distances from the anchor centre to
                        // each edge, expressed in stride units.
                        let base = row * 4
                        let box = Rect(
                            x0: (centreX - boxDeltas.data[base] * strideFloat) / detectionScale,
                            y0: (centreY - boxDeltas.data[base + 1] * strideFloat) / detectionScale,
                            x1: (centreX + boxDeltas.data[base + 2] * strideFloat) / detectionScale,
                            y1: (centreY + boxDeltas.data[base + 3] * strideFloat) / detectionScale)

                        var landmarks: [SIMD2<Float>] = []
                        landmarks.reserveCapacity(5)
                        let landmarkBase = row * 10
                        for point in 0..<5 {
                            let dx = landmarkDeltas.data[landmarkBase + point * 2] * strideFloat
                            let dy = landmarkDeltas.data[landmarkBase + point * 2 + 1] * strideFloat
                            landmarks.append(SIMD2((centreX + dx) / detectionScale,
                                                   (centreY + dy) / detectionScale))
                        }

                        candidates.append(Face(box: box, score: score, landmarks: landmarks))
                    }
                }
            }
        }
        return candidates
    }

    /// The letterboxed input: scale to fit, anchor at the top-left, zero-pad
    /// the rest. This is what insightface does, and the padding position
    /// matters because detections are rescaled by a single scalar afterwards.
    private static func letterbox(_ image: ImageBuffer,
                                  inputSize: Int) -> (canvas: ImageBuffer, scale: Float) {
        let imageRatio = Float(image.height) / Float(image.width)
        var newWidth = inputSize
        var newHeight = Int(Float(inputSize) * imageRatio)
        if imageRatio > 1 {
            newHeight = inputSize
            newWidth = Int(Float(inputSize) / imageRatio)
        }
        let scale = Float(newHeight) / Float(image.height)

        let resized = image.resized(width: newWidth, height: newHeight)
        var canvas = ImageBuffer(width: inputSize, height: inputSize)
        for y in 0..<newHeight {
            let sourceRow = y * newWidth * ImageBuffer.channels
            let destinationRow = y * inputSize * ImageBuffer.channels
            let rowBytes = newWidth * ImageBuffer.channels
            canvas.pixels.replaceSubrange(
                destinationRow..<(destinationRow + rowBytes),
                with: resized.pixels[sourceRow..<(sourceRow + rowBytes)])
        }
        return (canvas, scale)
    }
}
