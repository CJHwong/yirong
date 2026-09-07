import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// Swaps every frame of a video file. Restoration is worth enabling here even
// though it is far too slow live.
let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    print("""
    usage: swapvideo <source-face.jpg> <input.mp4> <output.mov> [options]
      --model <id>        \(SwapModelSpec.all.map(\.id).joined(separator: " | "))
      --enhance           run GFPGAN restoration on every frame
      --enhance-blend <f> restoration strength, default 0.8
      --sharpness <f>     unsharp on the swapped patch, default 0.6
      --occlusion         keep whatever is in front of the face
      --mouth-mask        keep the target's own mouth
      --all-faces         swap every face, not just the largest
      --force             overwrite an existing output
    """)
    exit(2)
}

let models = CLITools.modelsDirectory()

func flag(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

// A typo'd model id used to fall back silently and run a full video export
// with the wrong model.
let spec: SwapModelSpec
if let modelID = flag("--model") {
    guard let match = SwapModelSpec.all.first(where: { $0.id == modelID }) else {
        print("unknown model '\(modelID)'. available: \(SwapModelSpec.all.map(\.id).joined(separator: ", "))")
        exit(2)
    }
    spec = match
} else {
    spec = .inswapper128
}

let destination = arguments[3]
if FileManager.default.fileExists(atPath: destination), !arguments.contains("--force") {
    // An export that dies mid-way would leave the previous output gone.
    print("\(destination) exists; pass --force to overwrite it")
    exit(2)
}

do {
    guard let sourceImage = ImageIOHelper.load(URL(fileURLWithPath: arguments[1])) else {
        throw OnnxError.runtime("cannot read source face \(arguments[1])")
    }
    let pipeline = try FaceSwapPipeline(modelsDirectory: models, spec: spec)
    // Mistyped values are refused, not ignored: the export is far too
    // expensive to discover the settings only in the result.
    if let value = flag("--sharpness") {
        guard let amount = Float(value) else {
            throw OnnxError.runtime("invalid value '\(value)' for --sharpness")
        }
        pipeline.sharpness = amount
    }
    guard try pipeline.setSource(sourceImage) else {
        throw OnnxError.runtime("no face found in the source image")
    }
    // The optional models are attached explicitly: the pipeline no longer loads
    // them up front, so that the app can start before they arrive.
    if arguments.contains("--occlusion") {
        pipeline.occlusionMaskEnabled = true
        pipeline.attach(occluder: try FaceOccluder(
            modelPath: models.appendingPathComponent(ModelCatalog.occluderFile).path))
    }
    if arguments.contains("--mouth-mask") {
        pipeline.mouthMaskEnabled = true
        pipeline.attach(landmarkDetector: try LandmarkDetector(
            modelPath: models.appendingPathComponent("2d106det_192.onnx").path))
    }
    if arguments.contains("--enhance") {
        try pipeline.enableEnhancer()
        if let value = flag("--enhance-blend") {
            guard let blend = Float(value) else {
                throw OnnxError.runtime("invalid value '\(value)' for --enhance-blend")
            }
            pipeline.enhancerBlend = blend
        }
    }

    print("model \(spec.displayName)"
          + (pipeline.enhancer != nil ? " + \(pipeline.enhancer!.spec.displayName)" : "")
          + ", occlusion \(pipeline.occlusionMaskEnabled)"
          + ", mouth mask \(pipeline.mouthMaskEnabled)")

    let exporter = VideoExporter(pipeline: pipeline)
    let started = Date()
    var lastReport = 0

    try await exporter.export(
        source: URL(fileURLWithPath: arguments[2]),
        to: URL(fileURLWithPath: destination),
        allFaces: arguments.contains("--all-faces")
    ) { progress in
        if progress.framesWritten - lastReport >= 15 || progress.fractionComplete >= 1 {
            lastReport = progress.framesWritten
            print(String(format: "  %4d/%4d frames (%.0f%%)  %.0f ms/frame",
                         progress.framesWritten, progress.totalFrames,
                         progress.fractionComplete * 100, progress.millisecondsPerFrame))
        }
    }
    print(String(format: "done in %.1fs -> %@", Date().timeIntervalSince(started), destination))
} catch {
    CLITools.fail("\(error)")
}
