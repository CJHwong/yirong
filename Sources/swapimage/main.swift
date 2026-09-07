import Foundation
import FaceSwapKit

// Runs the full pipeline on still images, without the camera involved.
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

let models = CLITools.modelsDirectory()

do {
    guard let sourceImage = ImageIOHelper.load(URL(fileURLWithPath: arguments[1])) else {
        throw OnnxError.runtime("cannot read source image \(arguments[1])")
    }
    guard let targetImage = ImageIOHelper.load(URL(fileURLWithPath: arguments[2])) else {
        throw OnnxError.runtime("cannot read target image \(arguments[2])")
    }

    // A mistyped value used to be swapped for the default without a word, so
    // the tool ran with settings the user never asked for. Absent flags keep
    // the pipeline's own defaults.
    func floatOption(_ name: String) throws -> Float? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
            return nil
        }
        guard let value = Float(arguments[index + 1]) else {
            throw OnnxError.runtime("invalid value '\(arguments[index + 1])' for \(name)")
        }
        return value
    }

    let pipeline = try FaceSwapPipeline(modelsDirectory: models, spec: spec)
    pipeline.sharpness = try floatOption("--sharpness") ?? pipeline.sharpness
    pipeline.opacity = try floatOption("--opacity") ?? pipeline.opacity
    if arguments.contains("--occlusion") {
        pipeline.occlusionMaskEnabled = true
        pipeline.attach(occluder: try FaceOccluder(
            modelPath: models.appendingPathComponent(ModelCatalog.occluderFile).path))
    }
    pipeline.colourMatch = try floatOption("--colour") ?? pipeline.colourMatch
    if arguments.contains("--mouth-mask") {
        pipeline.mouthMaskEnabled = true
        pipeline.attach(landmarkDetector: try LandmarkDetector(
            modelPath: models.appendingPathComponent("2d106det_192.onnx").path))
        pipeline.mouthMaskSize = try floatOption("--mouth-size") ?? pipeline.mouthMaskSize
    }
    print("sharpness \(pipeline.sharpness), opacity \(pipeline.opacity), mouth mask \(pipeline.mouthMaskEnabled)")
    if arguments.contains("--enhance") {
        try pipeline.enableEnhancer()
        pipeline.enhancerBlend = try floatOption("--enhance-blend") ?? pipeline.enhancerBlend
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
        guard let count = Int(arguments[index + 1]), count > 0 else {
            throw OnnxError.runtime("--repeat must be a positive integer")
        }
        repeats = count
    }
    var output = targetImage
    for _ in 0..<repeats { output = try pipeline.process(targetImage, allFaces: allFaces) }
    let timings = pipeline.lastTimings
    print(String(format: "faces swapped: %d   quality %.3f", timings.facesSwapped, timings.faceQuality))
    print(String(format: "detect %6.1f | swap %6.1f | composite %6.1f | enhance %6.1f | total %6.1f ms",
                 timings.detectMilliseconds, timings.swapMilliseconds,
                 timings.compositeMilliseconds, timings.enhanceMilliseconds,
                 timings.totalMilliseconds))

    let outputURL = URL(fileURLWithPath: arguments[3])
    if FileManager.default.fileExists(atPath: outputURL.path), !arguments.contains("--force") {
        throw OnnxError.runtime("\(arguments[3]) exists; pass --force to overwrite it")
    }
    guard ImageIOHelper.save(output, to: outputURL) else {
        throw OnnxError.runtime("cannot write \(arguments[3])")
    }
    print("wrote \(arguments[3])")
} catch {
    CLITools.fail("\(error)")
}
