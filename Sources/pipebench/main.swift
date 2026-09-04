import Foundation
import FaceSwapKit

// Times each pipeline stage at the app's real capture resolution, so the cost
// of the Swift-side image handling is visible separately from model inference.
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let sourcePath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/yirong-test/source_face.jpg"
let framePath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "/tmp/yirong-test/webcam1.jpg"
let iterations = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 15

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}
func time(_ count: Int, _ body: () throws -> Void) rethrows -> Double {
    for _ in 0..<3 { try body() }
    var samples: [Double] = []
    for _ in 0..<count {
        let tick = Date()
        try body()
        samples.append(Date().timeIntervalSince(tick) * 1000)
    }
    return median(samples)
}

do {
    guard let sourceImage = ImageIOHelper.load(URL(fileURLWithPath: sourcePath)),
          let frame = ImageIOHelper.load(URL(fileURLWithPath: framePath)) else {
        throw OnnxError.runtime("cannot load inputs")
    }
    print("frame \(frame.width)x\(frame.height)")

    let pipeline = try FaceSwapPipeline(modelsDirectory: root.appendingPathComponent("Models"))
    guard try pipeline.setSource(sourceImage) else { throw OnnxError.runtime("no source face") }

    let faces = try pipeline.detector.detect(in: frame)
    guard let target = faces.max(by: { $0.box.area < $1.box.area }) else {
        throw OnnxError.runtime("no face in frame")
    }

    // Individual image operations, to separate my Swift code from the models.
    let resizeMs = time(iterations) { _ = frame.resized(width: 640, height: 360) }
    let canvas = frame.resized(width: 640, height: 360)
    let blobMs = time(iterations) { _ = canvas.blob(mean: 127.5, inverseScale: 1.0 / 128.0) }
    let cgMs = time(iterations) { _ = frame.makeCGImage() }

    let detectMs = try time(iterations) { _ = try pipeline.detector.detect(in: frame) }
    let embedding = try pipeline.recognizer.embed(face: target, in: frame)
    let swapMs = try time(iterations) {
        _ = try pipeline.swapper.swap(target: target, in: frame, sourceEmbedding: embedding)
    }
    let (patch, transform) = try pipeline.swapper.swap(target: target, in: frame, sourceEmbedding: embedding)
    let compositor = Compositor(patchSize: pipeline.swapper.cropSize)
    let compositeMs = time(iterations) {
        var scratch = frame
        compositor.paste(patch: patch, transform: transform, into: &scratch)
    }
    let fullMs = try time(iterations) { _ = try pipeline.process(frame) }
    pipeline.detectionInterval = 3
    let fastMs = try time(iterations) { _ = try pipeline.process(frame) }
    pipeline.detectionInterval = 1
    pipeline.mouthMaskEnabled = true
    let mouthMs = try time(iterations) { _ = try pipeline.process(frame) }
    pipeline.mouthMaskEnabled = false

    print(String(format: "  resize   1280x720 -> 640x360   %7.2f ms", resizeMs))
    print(String(format: "  blob     640x360 -> CHW float  %7.2f ms", blobMs))
    print(String(format: "  makeCGImage full frame         %7.2f ms", cgMs))
    print("  ---")
    print(String(format: "  detect  (resize+blob+model)    %7.2f ms", detectMs))
    print(String(format: "  swap    (warp+blob+model)      %7.2f ms", swapMs))
    print(String(format: "  composite                      %7.2f ms", compositeMs))
    print(String(format: "  pipeline total                 %7.2f ms  -> %.1f fps", fullMs, 1000 / fullMs))
    print(String(format: "  + makeCGImage (app does this)  %7.2f ms  -> %.1f fps", fullMs + cgMs, 1000 / (fullMs + cgMs)))
    print(String(format: "  fast detect (1 in 3)           %7.2f ms  -> %.1f fps  (saves %.1f ms)",
                 fastMs, 1000 / fastMs, fullMs - fastMs))
    print(String(format: "  with mouth mask                %7.2f ms  -> %.1f fps  (costs %.1f ms)",
                 mouthMs, 1000 / mouthMs, mouthMs - fullMs))
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
