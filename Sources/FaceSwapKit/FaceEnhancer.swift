import Foundation
import simd

/// GFPGAN face restoration, applied to the composited frame rather than to the
/// swapper's raw patch: it re-crops the face at 512 using its own template, so
/// it restores whatever is actually on screen.
///
/// This is far too slow for live preview. Measured on an M1 Pro, gfpgan_1.4
/// costs 623ms a frame against a whole live budget of about 55ms, so it is
/// meant for still images and file export.
public final class FaceEnhancer {
    public struct Spec {
        public let displayName: String
        public let fileName: String
        public let size: Int
        public let normalisedTemplate: [SIMD2<Float>]

        public var template: [SIMD2<Float>] { normalisedTemplate.map { $0 * Float(size) } }

        /// ffhq_512, the alignment GFPGAN and its relatives were trained on.
        static let ffhq512: [SIMD2<Float>] = [
            SIMD2(0.37691676, 0.46864664), SIMD2(0.62285697, 0.46912813),
            SIMD2(0.50123859, 0.61331904), SIMD2(0.39308822, 0.72541100),
            SIMD2(0.61150205, 0.72490465),
        ]

        public static let gfpgan14 = Spec(
            displayName: "GFPGAN 1.4",
            fileName: "gfpgan_1.4.onnx",
            size: 512,
            normalisedTemplate: ffhq512)
    }

    public let spec: Spec
    private let model: OnnxModel
    private let inputName: String

    public init(spec: Spec = .gfpgan14, modelsDirectory: URL) throws {
        self.spec = spec
        self.model = try OnnxModel(
            path: modelsDirectory.appendingPathComponent(spec.fileName).path)
        guard let name = model.inputNames.first else {
            throw OnnxError.runtime("enhancer has no inputs")
        }
        self.inputName = name
    }

    /// Restores one face and returns the patch plus the transform that cropped
    /// it, ready for the compositor.
    public func enhance(face: Face, in image: ImageBuffer) throws -> (patch: ImageBuffer, transform: Affine) {
        let transform = similarityTransform(from: face.landmarks, to: spec.template)
        let crop = image.warped(by: transform, width: spec.size, height: spec.size)

        // GFPGAN wants -1...1 rather than the swappers' 0...1.
        let blob = crop.blob(mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5))
        let outputs = try model.run([inputName: blob])
        guard let result = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("enhancer produced no output")
        }

        // Undo that range: clip to -1...1, shift to 0...1, then to bytes.
        var scaled = result
        for index in 0..<scaled.data.count {
            scaled.data[index] = (min(max(scaled.data[index], -1), 1) + 1) / 2
        }
        let patch = ImageBuffer.fromBlob(scaled, width: spec.size, height: spec.size, scale: 255)
        return (patch, transform)
    }
}
