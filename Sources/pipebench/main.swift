import Foundation
import FaceSwapKit
import simd

// Times each pipeline stage at the app's real capture resolution, so the cost
// of the Swift-side image handling is visible separately from model inference.
let models = CLITools.modelsDirectory()
let sourcePath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/yirong-test/source_face.jpg"
let framePath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "/tmp/yirong-test/webcam1.jpg"
let iterations: Int
if CommandLine.arguments.count > 3 {
    // Zero or less would run no samples and crash the median instead of
    // saying why, and a non-number used to crash outright.
    guard let value = Int(CommandLine.arguments[3]), value > 0 else {
        CLITools.fail("iterations must be a positive integer, got '\(CommandLine.arguments[3])'")
    }
    iterations = value
} else {
    iterations = 15
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}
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

    let pipeline = try FaceSwapPipeline(modelsDirectory: models)
    guard try pipeline.setSource(sourceImage) else { throw OnnxError.runtime("no source face") }

    let faces = try pipeline.detector.detect(in: frame)
    guard let target = CLITools.largestFace(of: faces) else {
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
    print(String(format: "  + makeCGImage (app does this)  %7.2f ms  -> %.1f fps",
                 fullMs + cgMs, 1000 / (fullMs + cgMs)))
    print(String(format: "  fast detect (1 in 3)           %7.2f ms  -> %.1f fps  (saves %.1f ms)",
                 fastMs, 1000 / fastMs, fullMs - fastMs))
    print(String(format: "  with mouth mask                %7.2f ms  -> %.1f fps  (costs %.1f ms)",
                 mouthMs, 1000 / mouthMs, mouthMs - fullMs))

    // Regions of process() that Timings never reports. A stage nobody measures
    // is where unexplained milliseconds hide.
    let qualityMs = time(iterations) {
        _ = FaceQuality.measure(face: target, template: pipeline.swapper.spec.template,
                                cropSize: pipeline.swapper.cropSize)
    }
    let copyMs = time(iterations) {
        var copy = frame
        copy.pixels[0] = copy.pixels[0] &+ 1
        _ = copy
    }
    print("  ---")
    print(String(format: "  quality gate (untimed)         %7.2f ms", qualityMs))
    print(String(format: "  frame copy-on-write (untimed)  %7.2f ms", copyMs))

    // The swap is most of a frame, so its stages are rebuilt here one by one.
    let swapSpec = pipeline.swapper.spec
    let swapWarpMs = time(iterations) {
        _ = frame.warped(by: transform, width: swapSpec.cropSize, height: swapSpec.cropSize)
    }
    let swapCrop = frame.warped(by: transform, width: swapSpec.cropSize, height: swapSpec.cropSize)
    let swapBlobMs = time(iterations) {
        _ = swapCrop.blob(mean: swapSpec.mean, standardDeviation: swapSpec.standardDeviation)
    }
    let latentMs = try time(iterations) { _ = try pipeline.swapper.latent(forRawEmbedding: embedding) }
    let swapModel = try OnnxModel(
        path: models.appendingPathComponent(swapSpec.fileName).path)
    let swapInputs: [String: Tensor] = [
        swapModel.inputNames.contains("target") ? "target" : swapModel.inputNames[0]:
            swapCrop.blob(mean: swapSpec.mean, standardDeviation: swapSpec.standardDeviation),
        swapModel.inputNames.contains("source") ? "source" : swapModel.inputNames[1]:
            Tensor(shape: [1, 512], data: try pipeline.swapper.latent(forRawEmbedding: embedding))
    ]
    let swapModelMs = try time(iterations) { _ = try swapModel.run(swapInputs) }
    let swapName = swapModel.outputNames[0]
    guard let swapRaw = try swapModel.run(swapInputs)[swapName] else {
        throw OnnxError.runtime("swap model produced no output named \(swapName)")
    }
    let fromBlobMs = time(iterations) {
        _ = ImageBuffer.fromBlob(swapRaw, width: swapSpec.cropSize, height: swapSpec.cropSize, scale: 255)
    }
    let sharpenMs = time(iterations) { _ = patch.sharpened(amount: 0.6) }

    print("  ---")
    print(String(format: "  swap warp   -> %dx%d          %7.2f ms", swapSpec.cropSize, swapSpec.cropSize, swapWarpMs))
    print(String(format: "  swap blob                      %7.2f ms", swapBlobMs))
    print(String(format: "  swap latent (emap 512x512)     %7.2f ms", latentMs))
    print(String(format: "  swap model run                 %7.2f ms", swapModelMs))
    print(String(format: "  swap fromBlob + denormalise    %7.2f ms", fromBlobMs))
    print(String(format: "  sharpen patch                  %7.2f ms", sharpenMs))
    print(String(format: "  swap() measured total          %7.2f ms   (swap stage reports %.2f)",
                 swapWarpMs + swapBlobMs + latentMs + swapModelMs + fromBlobMs, swapMs))

    // Occlusion. The stages are rebuilt here from the public pieces so the
    // model's own time is visible apart from the warp, the tensor build and the
    // mask post-processing.
    let occluderPath = models.appendingPathComponent(ModelCatalog.occluderFile).path
    let occluder = try FaceOccluder(modelPath: occluderPath)
    let occluderModel = try OnnxModel(path: occluderPath)
    let scale = Float(FaceOccluder.size) / Float(pipeline.swapper.cropSize)
    var scaled = transform
    scaled.m.a *= scale; scaled.m.b *= scale; scaled.m.tx *= scale
    scaled.m.c *= scale; scaled.m.d *= scale; scaled.m.ty *= scale

    let occlWarpMs = time(iterations) {
        _ = frame.warped(by: scaled, width: FaceOccluder.size, height: FaceOccluder.size)
    }
    let crop = frame.warped(by: scaled, width: FaceOccluder.size, height: FaceOccluder.size)
    let occlBlobMs = time(iterations) { _ = crop.blobNHWC() }
    let occlTensor = crop.blobNHWC()
    let occlInput = occluderModel.inputNames[0]
    let occlModelMs = try time(iterations) { _ = try occluderModel.run([occlInput: occlTensor]) }
    let occlMaskMs = try time(iterations) {
        _ = try occluder.mask(for: frame, transform: transform, cropSize: pipeline.swapper.cropSize)
    }

    pipeline.attach(occluder: occluder)
    pipeline.occlusionMaskEnabled = true
    let occludedMs = try time(iterations) { _ = try pipeline.process(frame) }
    pipeline.occlusionMaskEnabled = false

    print("  ---")
    print(String(format: "  occl warp   -> 256x256         %7.2f ms", occlWarpMs))
    print(String(format: "  occl blobNHWC                  %7.2f ms", occlBlobMs))
    print(String(format: "  occl model run                 %7.2f ms", occlModelMs))
    print(String(format: "  occl post (clamp+blur+stretch) %7.2f ms",
                 occlMaskMs - occlWarpMs - occlBlobMs - occlModelMs))
    print(String(format: "  occl mask() total              %7.2f ms", occlMaskMs))
    print(String(format: "  with occlusion mask            %7.2f ms  -> %.1f fps  (costs %.1f ms)",
                 occludedMs, 1000 / occludedMs, occludedMs - fullMs))

    // Where the GPU is the constraint, moving work onto it buys nothing. Two
    // swaps at once say whether one already fills it.
    let secondSwapper = try FaceSwapper(spec: pipeline.swapper.spec, modelsDirectory: models)
    _ = try secondSwapper.swap(target: target, in: frame, sourceEmbedding: embedding)
    func alongsideSwap(_ other: @escaping () -> Void) -> Double {
        time(iterations) {
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { other(); group.leave() }
            _ = try? pipeline.swapper.swap(target: target, in: frame, sourceEmbedding: embedding)
            group.wait()
        }
    }
    let swapAloneMs = try time(iterations) {
        _ = try pipeline.swapper.swap(target: target, in: frame, sourceEmbedding: embedding)
    }
    let twoSwapsMs = alongsideSwap {
        _ = try? secondSwapper.swap(target: target, in: frame, sourceEmbedding: embedding)
    }
    let swapPlusOcclMs = alongsideSwap {
        _ = try? occluder.mask(for: frame, transform: transform, cropSize: pipeline.swapper.cropSize)
    }
    print("  ---")
    print(String(format: "  swap alone                     %7.2f ms", swapAloneMs))
    print(String(format: "  two swaps at once              %7.2f ms  (%.2fx: 1.0 overlaps, 2.0 queues)",
                 twoSwapsMs, twoSwapsMs / swapAloneMs))
    print(String(format: "  swap + occluder at once        %7.2f ms  (occluder adds %.1f of its %.1f ms)",
                 swapPlusOcclMs, swapPlusOcclMs - swapAloneMs, occlMaskMs))

    // An alternate occluder to compare against, such as the form before its
    // ConvTranspose padding was rewritten.
    if let alternate = ProcessInfo.processInfo.environment["YR_OCCLUDER"] {
        let other = try OnnxModel(path: alternate)
        let key = other.inputNames[0]
        let ms = try time(iterations) { _ = try other.run([key: occlTensor]) }
        let mineName = occluderModel.outputNames[0]
        let theirsName = other.outputNames[0]
        guard let mine = try occluderModel.run([occlInput: occlTensor])[mineName],
              let theirs = try other.run([key: occlTensor])[theirsName] else {
            throw OnnxError.runtime("an occluder produced no output named \(mineName) / \(theirsName)")
        }
        var worst: Float = 0
        for index in mine.data.indices {
            worst = max(worst, abs(mine.data[index] - theirs.data[index]))
        }
        print("  ---")
        print(String(format: "  %@", (alternate as NSString).lastPathComponent))
        print(String(format: "  model run                      %7.2f ms  (installed %.2f ms)   max diff %.3e",
                     ms, occlModelMs, worst))
    }
    // What a reused swap patch actually costs.
    //
    // The patch lives in the aligned space the template defines, so pasting an
    // older one through the current frame's transform still follows the head.
    // What it cannot follow is a change of expression or lighting. This walks a
    // real clip and measures that error directly, before anything is built on
    // the idea.
    if let framesPath = ProcessInfo.processInfo.environment["YR_REUSE"] {
        let files = try FileManager.default.contentsOfDirectory(atPath: framesPath)
            .filter { $0.hasSuffix(".png") }.sorted()
        var patches: [ImageBuffer] = []
        var transforms: [Affine] = []
        var frames: [ImageBuffer] = []
        for file in files {
            guard let image = ImageIOHelper.load(URL(fileURLWithPath: framesPath + "/" + file)),
                  let face = CLITools.largestFace(of: try pipeline.detector.detect(in: image))
            else { continue }
            let (patch, patchTransform) = try pipeline.swapper.swap(
                target: face, in: image, sourceEmbedding: embedding)
            patches.append(patch)
            transforms.append(patchTransform)
            frames.append(image)
        }

        /// Mean absolute channel difference between two patches, 0...255.
        func difference(_ a: ImageBuffer, _ b: ImageBuffer) -> Double {
            var total = 0.0
            var counted = 0
            for index in stride(from: 0, to: min(a.pixels.count, b.pixels.count), by: 4) {
                for channel in 0..<3 {
                    total += abs(Double(a.pixels[index + channel]) - Double(b.pixels[index + channel]))
                    counted += 1
                }
            }
            return counted > 0 ? total / Double(counted) : 0
        }

        print("  ---")
        print("  swap patch reuse over \(patches.count) frames of a real clip")
        print("  gap   mean diff   p90 diff   worst    (0-255 per channel, aligned patch)")
        for gap in [1, 2, 3, 4, 6] {
            var samples: [Double] = []
            for index in gap..<patches.count {
                samples.append(difference(patches[index], patches[index - gap]))
            }
            guard !samples.isEmpty else { continue }
            let sorted = samples.sorted()
            let mean = samples.reduce(0, +) / Double(samples.count)
            print(String(format: "  %3d   %8.2f   %8.2f   %6.2f",
                         gap, mean, sorted[Int(Double(sorted.count) * 0.9)], sorted.last!))
        }

        // For scale: how different are two neighbouring frames of the clip
        // before any swap? A reuse error well under this is invisible.
        var frameSamples: [Double] = []
        for index in 1..<frames.count {
            frameSamples.append(difference(frames[index], frames[index - 1]))
        }
        if !frameSamples.isEmpty {
            print(String(format: "  for scale: neighbouring source frames differ by %.2f on average",
                         frameSamples.reduce(0, +) / Double(frameSamples.count)))
        }
    }

    // Detection at a smaller input. The model is fully convolutional, so the
    // only questions are what it costs and whether the landmarks still land in
    // the same place: the swap is aligned from them.
    if ProcessInfo.processInfo.environment["YR_DETSIZE"] != nil {
        let baseline = CLITools.largestFace(of: try pipeline.detector.detect(in: frame))!
        print("  ---")
        print("  detector    ms    faces   landmark drift (px, 1280x720 space)")
        for size in [320, 384, 448, 512, 640] {
            let path = size == 640
                ? models.appendingPathComponent("det_10g_640.onnx").path
                : "/tmp/xseg_exp/det_\(size).onnx"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let small = try FaceDetector(modelPath: path, inputSize: size)
            let ms = try time(iterations) { _ = try small.detect(in: frame) }
            let found = try small.detect(in: frame)
            guard let face = CLITools.largestFace(of: found) else {
                print(String(format: "  %4d      %6.2f    none", size, ms))
                continue
            }
            var worst: Float = 0, mean: Float = 0
            for index in 0..<min(face.landmarks.count, baseline.landmarks.count) {
                let drift = simd_length(face.landmarks[index] - baseline.landmarks[index])
                worst = max(worst, drift); mean += drift
            }
            mean /= Float(baseline.landmarks.count)
            print(String(format: "  %4d      %6.2f   %4d      mean %.2f  worst %.2f",
                         size, ms, found.count, mean, worst))
        }
    }

    if ProcessInfo.processInfo.environment["YR_PLAN"] != nil {
        // CoreML's own compute plan: the device each operator landed on and
        // what share of the total it is estimated to cost.
        let path = models.appendingPathComponent(
            ProcessInfo.processInfo.environment["YR_PLAN"]!).path
        _ = try OnnxModel(path: path, tuning: CoreMLTuning(profileComputePlan: true))
    }

    // A sweep of the CoreML settings that change how a graph runs rather than
    // what it computes. Off by default: each variant compiles its own cache
    // entry, so a full pass costs minutes.
    if ProcessInfo.processInfo.environment["YR_SWEEP"] != nil {
        let inswapperKey = swapModel.inputNames.contains("target") ? "target" : swapModel.inputNames[0]
        guard let inswapperTensor = swapInputs[inswapperKey] else {
            throw OnnxError.runtime("no input named \(inswapperKey) prepared for the sweep")
        }
        struct Subject {
            let label: String
            let fileName: String
            let tensor: Tensor
        }
        let subjects = [
            Subject(label: "inswapper", fileName: swapSpec.fileName, tensor: inswapperTensor),
            Subject(label: "xseg", fileName: ModelCatalog.occluderFile, tensor: occlTensor)
        ]
        print("  ---")
        for subject in subjects {
            let label = subject.label
            let fileName = subject.fileName
            let tensor = subject.tensor
            let path = models.appendingPathComponent(fileName).path
            for units in [ComputeUnits.cpuAndGPU, .all] {
                for tuning in [CoreMLTuning(),
                               CoreMLTuning(lowPrecisionAccumulation: true),
                               CoreMLTuning(fastPrediction: true),
                               CoreMLTuning(lowPrecisionAccumulation: true, fastPrediction: true)] {
                    let probe = try OnnxModel(path: path, computeUnits: units, tuning: tuning)
                    var inputs: [String: Tensor] = [probe.inputNames[0]: tensor]
                    if probe.inputNames.count > 1 {
                        let latent = try pipeline.swapper.latent(forRawEmbedding: embedding)
                        inputs[probe.inputNames[1]] = swapInputs["source"]
                            ?? Tensor(shape: [1, 512], data: latent)
                    }
                    let ms = try time(iterations) { _ = try probe.run(inputs) }
                    let names = tuning.providerOptions.map(\.0).joined(separator: "+")
                    print(String(format: "  %@  %@  %@  %7.2f ms",
                                 pad(label, 10), pad(units.rawValue, 10),
                                 pad(names.isEmpty ? "plain" : names, 52), ms))
                }
            }
        }
    }

} catch {
    CLITools.fail("\(error)")
}
