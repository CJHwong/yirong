import Foundation
import FaceSwapKit

// Runs the full pipeline on still images so its output can be diffed against
// the reference implementation before the camera is involved.
let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    print("usage: swapimage <source.jpg> <target.jpg> <output.png> [--all-faces]")
    exit(2)
}
let allFaces = arguments.contains("--all-faces")
var spec = SwapModelSpec.inswapper128
if let index = arguments.firstIndex(of: "--model"), index + 1 < arguments.count {
    guard let match = SwapModelSpec.all.first(where: { $0.id == arguments[index + 1] }) else {
        print("unknown model. available: \(SwapModelSpec.all.map(\.id).joined(separator: ", "))")
        exit(2)
    }
    spec = match
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

do {
    guard let sourceImage = ImageIOHelper.load(URL(fileURLWithPath: arguments[1])) else {
        throw OnnxError.runtime("cannot read source image \(arguments[1])")
    }
    guard let targetImage = ImageIOHelper.load(URL(fileURLWithPath: arguments[2])) else {
        throw OnnxError.runtime("cannot read target image \(arguments[2])")
    }

    let pipeline = try FaceSwapPipeline(modelsDirectory: root.appendingPathComponent("Models"), spec: spec)
    if let index = arguments.firstIndex(of: "--sharpness"), index + 1 < arguments.count {
        pipeline.sharpness = Float(arguments[index + 1]) ?? 0.6
    }
    if let index = arguments.firstIndex(of: "--opacity"), index + 1 < arguments.count {
        pipeline.opacity = Float(arguments[index + 1]) ?? 1
    }
    if arguments.contains("--occlusion") {
        pipeline.occlusionMaskEnabled = true
        pipeline.attach(occluder: try FaceOccluder(
            modelPath: root.appendingPathComponent("Models").appendingPathComponent(ModelCatalog.occluderFile).path))
    }
    if let index = arguments.firstIndex(of: "--colour"), index + 1 < arguments.count {
        pipeline.colourMatch = Float(arguments[index + 1]) ?? 0.6
    }
    if arguments.contains("--mouth-mask") {
        pipeline.mouthMaskEnabled = true
        pipeline.attach(landmarkDetector: try LandmarkDetector(
            modelPath: root.appendingPathComponent("Models/2d106det_192.onnx").path))
        if let index = arguments.firstIndex(of: "--mouth-size"), index + 1 < arguments.count {
            pipeline.mouthMaskSize = Float(arguments[index + 1]) ?? 1
        }
    }
    print("sharpness \(pipeline.sharpness), opacity \(pipeline.opacity), mouth mask \(pipeline.mouthMaskEnabled)")
    if arguments.contains("--enhance") {
        try pipeline.enableEnhancer()
        if let index = arguments.firstIndex(of: "--enhance-blend"), index + 1 < arguments.count {
            pipeline.enhancerBlend = Float(arguments[index + 1]) ?? 0.8
        }
        print("enhancer: \(pipeline.enhancer!.spec.displayName) blend \(pipeline.enhancerBlend)")
    }
    print("model: \(spec.displayName) (\(spec.cropSize)px crop)")

    let sourceFaces = try pipeline.detector.detect(in: sourceImage)
    let targetFaces = try pipeline.detector.detect(in: targetImage)
    print("source: \(sourceFaces.count) face(s), target: \(targetFaces.count) face(s)")
    for face in targetFaces.sorted(by: { $0.box.x0 < $1.box.x0 }) {
        print(String(format: "  box [%6.1f %6.1f %6.1f %6.1f] score %.3f",
                     face.box.x0, face.box.y0, face.box.x1, face.box.y1, face.score))
    }

    guard try pipeline.setSource(sourceImage) else {
        throw OnnxError.runtime("no face found in source image")
    }

    // Repeating the frame lets the quality gate settle, as it would live.
    var repeats = 1
    if let index = arguments.firstIndex(of: "--repeat"), index + 1 < arguments.count {
        repeats = Int(arguments[index + 1]) ?? 1
    }
    var output = targetImage
    for _ in 0..<repeats { output = try pipeline.process(targetImage, allFaces: allFaces) }
    let timings = pipeline.lastTimings
    print(String(format: "faces swapped: %d   quality %.3f", timings.facesSwapped, timings.faceQuality))
    print(String(format: "detect %6.1f | swap %6.1f | composite %6.1f | enhance %6.1f | total %6.1f ms",
                 timings.detectMilliseconds, timings.swapMilliseconds,
                 timings.compositeMilliseconds, timings.enhanceMilliseconds,
                 timings.totalMilliseconds))

    guard ImageIOHelper.save(output, to: URL(fileURLWithPath: arguments[3])) else {
        throw OnnxError.runtime("cannot write \(arguments[3])")
    }
    print("wrote \(arguments[3])")
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
