import Foundation
import simd

/// insightface's 2d106det: 106 dense facial landmarks, used here to find the
/// mouth. Cheap next to the swapper, about 1.3ms.
public final class LandmarkDetector {
    private let model: OnnxModel
    private let inputName: String
    private let inputSize = 192
    public static let pointCount = 106

    public init(modelPath: String) throws {
        self.model = try OnnxModel(path: modelPath)
        guard let name = model.inputNames.first else {
            throw OnnxError.runtime("landmark model has no inputs")
        }
        self.inputName = name
    }

    /// Returns 106 points in the image's coordinate space.
    public func landmarks(for face: Face, in image: ImageBuffer) throws -> [SIMD2<Float>] {
        // insightface crops a square around the box, scaled so the larger side
        // fills two thirds of the input. No rotation, so the transform is a
        // scale plus a translation.
        let width = face.box.width, height = face.box.height
        let centreX = (face.box.x0 + face.box.x1) / 2
        let centreY = (face.box.y0 + face.box.y1) / 2
        let scale = Float(inputSize) / (max(width, height) * 1.5)
        let half = Float(inputSize) / 2
        let transform = Affine(scale, 0, -scale * centreX + half,
                               0, scale, -scale * centreY + half)

        let crop = image.warped(by: transform, width: inputSize, height: inputSize)
        // This model takes raw 0...255 values: mean 0, scale 1.
        let blob = crop.blob(mean: 0, inverseScale: 1)
        let outputs = try model.run([inputName: blob])
        guard let prediction = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("landmark model produced no output")
        }

        // Some variants emit 3 components per point; keep the last 106 points.
        // The 2-component form is 106 x 2 = 212 elements, so the split sits
        // between 212 and 318, where the 3-component variant starts.
        let componentsPerPoint = prediction.data.count > 2 * Self.pointCount ? 3 : 2
        let total = prediction.data.count / componentsPerPoint
        let firstPoint = max(total - Self.pointCount, 0)

        let inverse = transform.inverted()
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(Self.pointCount)
        for index in firstPoint..<total {
            let base = index * componentsPerPoint
            // Predictions are in -1...1 relative to the crop centre.
            let x = (prediction.data[base] + 1) * half
            let y = (prediction.data[base + 1] + 1) * half
            points.append(inverse.apply(SIMD2(x, y)))
        }
        return points
    }
}
