import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// Prints the quality signals for every face in an image, so thresholds can be
// chosen from real numbers rather than guessed.
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let models = ProcessInfo.processInfo.environment["YR_MODELS"].map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("Models")

do {
    let detector = try FaceDetector(modelPath: models.appendingPathComponent("det_10g_640.onnx").path)
    let spec = SwapModelSpec.inswapper128
    print("file                        score  residual     roll      yaw")
    for path in CommandLine.arguments.dropFirst() {
        guard let image = ImageIOHelper.load(URL(fileURLWithPath: path)) else { continue }
        let faces = try detector.detect(in: image).sorted { $0.box.x0 < $1.box.x0 }
        let name = (path as NSString).lastPathComponent
        for face in faces {
            let q = FaceQuality.measure(face: face, template: spec.template, cropSize: spec.cropSize)
            print(String(format: "%-24s %7.3f %9.4f %8.1f %8.3f",
                         (name as NSString).utf8String!, q.detectionScore, q.residual, q.roll, q.yaw))
        }
    }
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
