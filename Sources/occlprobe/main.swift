import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// Saves the occlusion mask so it can be looked at, rather than trusted.
let models = CLITools.modelsDirectory()
let maskDirectory = "/tmp/yirong-test"

do {
    let detector = try FaceDetector(modelPath: models.appendingPathComponent("det_10g_640.onnx").path)
    let occluder = try FaceOccluder(modelPath: models.appendingPathComponent(ModelCatalog.occluderFile).path)
    let spec = SwapModelSpec.inswapper128

    for path in CommandLine.arguments.dropFirst() {
        guard let image = ImageIOHelper.load(URL(fileURLWithPath: path)),
              let face = CLITools.largestFace(of: try detector.detect(in: image))
        else { print("\((path as NSString).lastPathComponent): no face"); continue }

        let transform = similarityTransform(from: face.landmarks, to: spec.template)
        let mask = try occluder.mask(for: image, transform: transform, cropSize: spec.cropSize)
        let covered = mask.filter { $0 < 0.5 }.count
        let mean = mask.reduce(0, +) / Float(mask.count)
        print(String(format: "%-18s mean %.3f   covered %5.1f%%",
                     ((path as NSString).lastPathComponent as NSString).utf8String!,
                     mean, 100 * Float(covered) / Float(mask.count)))

        var visual = ImageBuffer(width: FaceOccluder.size, height: FaceOccluder.size)
        for index in 0..<mask.count {
            let value = UInt8(clamping: Int(mask[index] * 255))
            let base = index * ImageBuffer.channels
            visual.pixels[base] = value; visual.pixels[base+1] = value
            visual.pixels[base+2] = value; visual.pixels[base+3] = 255
        }
        let out = maskDirectory + "/mask_" + (path as NSString).lastPathComponent
            .replacingOccurrences(of: ".jpg", with: ".png")
        // The mask is the whole point of the probe: a silent save failure
        // would leave nothing to look at.
        try FileManager.default.createDirectory(atPath: maskDirectory, withIntermediateDirectories: true)
        guard ImageIOHelper.save(visual, to: URL(fileURLWithPath: out)) else {
            CLITools.fail("cannot save mask to \(out)")
        }
    }
} catch {
    CLITools.fail("\(error)")
}
