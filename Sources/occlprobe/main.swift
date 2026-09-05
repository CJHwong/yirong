import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// Saves the occlusion mask so it can be looked at, rather than trusted.
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let models = ProcessInfo.processInfo.environment["YR_MODELS"].map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("Models")

do {
    let detector = try FaceDetector(modelPath: models.appendingPathComponent("det_10g_640.onnx").path)
    let occluder = try FaceOccluder(modelPath: models.appendingPathComponent(ModelCatalog.occluderFile).path)
    let spec = SwapModelSpec.inswapper128

    for path in CommandLine.arguments.dropFirst() {
        guard let image = ImageIOHelper.load(URL(fileURLWithPath: path)),
              let face = try detector.detect(in: image).max(by: { $0.box.area < $1.box.area })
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
        let out = "/tmp/yirong-test/mask_" + (path as NSString).lastPathComponent
            .replacingOccurrences(of: ".jpg", with: ".png")
        ImageIOHelper.save(visual, to: URL(fileURLWithPath: out))
    }
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
