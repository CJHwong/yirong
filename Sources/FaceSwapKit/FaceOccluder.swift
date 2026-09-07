import Foundation

/// Segments what is in front of the face.
///
/// A hand raised across the face still detects cleanly: it is frontal, the
/// landmarks fit, the detector is confident. Pose and confidence signals all
/// read fine, and the swapped face then paints straight over the hand. The only
/// way to know is to segment which pixels in the crop are actually face.
///
/// Uses DeepFaceLab's XSeg. Runs on the CPU by default, beside the swap
/// rather than after it: 55ms there hidden under the swap costs a frame
/// nothing, where 12ms on the GPU queued behind the swap costs it 14ms. The
/// price is CPU load: at 14 frames a second the process goes from under half
/// a core to about one and a half. The two paths agree to 1e-5. The Neural
/// Engine is not an option: XSeg is fp32, and an fp16 conversion bounces 183
/// of its ops back to the CPU.
public final class FaceOccluder {
    private let model: OnnxModel
    private let inputName: String
    public static let size = 256

    public init(modelPath: String, computeUnits: ComputeUnits = .coreMLCPU) throws {
        self.model = try OnnxModel(path: modelPath, computeUnits: computeUnits)
        guard let name = model.inputNames.first else {
            throw OnnxError.runtime("occluder has no inputs")
        }
        self.inputName = name
    }

    /// Returns a 256x256 mask over the aligned crop: 1 where the face is
    /// visible, 0 where something covers it.
    ///
    /// `transform` is the swapper's, which maps onto a crop of `cropSize`. This
    /// model always works at 256, so the transform is rescaled to match;
    /// applying it unscaled leaves the face in one corner of an empty frame.
    public func mask(for image: ImageBuffer, transform: Affine, cropSize: Int) throws -> [Float] {
        let scale = Float(Self.size) / Float(cropSize)
        var scaled = transform
        scaled.m.a *= scale; scaled.m.b *= scale; scaled.m.tx *= scale
        scaled.m.c *= scale; scaled.m.d *= scale; scaled.m.ty *= scale
        let crop = image.warped(by: scaled, width: Self.size, height: Self.size)
        let outputs = try model.run([inputName: crop.blobNHWC()])
        guard let result = outputs[model.outputNames[0]] else {
            throw OnnxError.runtime("occluder produced no output")
        }

        var values = result.data
        for index in values.indices { values[index] = min(max(values[index], 0), 1) }

        // Blur, then stretch the upper half of the range back over 0...1. This
        // is facefusion's treatment: it softens the edge while keeping the
        // mask decisive rather than leaving a wide grey band.
        var mask = Mask(width: Self.size, height: Self.size)
        for index in 0..<min(values.count, mask.values.count) {
            mask.values[index] = values[index] * 255
        }
        mask.gaussianBlur(kernelSize: 21)
        for index in mask.values.indices {
            let normalised = mask.values[index] / 255
            mask.values[index] = min(max((min(max(normalised, 0.5), 1) - 0.5) * 2, 0), 1)
        }
        return mask.values
    }
}
