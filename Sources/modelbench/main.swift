import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// Compares swapper models on speed and on how well the result actually carries
// the source identity. Latency alone cannot answer "which is best": a fast model
// that barely changes the face is useless.
//
// Identity is scored with ArcFace, the same recogniser the pipeline already
// uses: cosine similarity between the swapped face and the source face. The
// same score against the original target face shows how much was left behind.

let models = CLITools.modelsDirectory()

struct Pair { let source: String; let target: String; let name: String }
let pairs = [
    Pair(source: "/tmp/yirong-test/other_face.jpg", target: "/tmp/yirong-test/closeup.jpg", name: "male->female"),
    Pair(source: "/tmp/yirong-test/source_face.jpg", target: "/tmp/yirong-test/webcam1.jpg", name: "female->female")
]

/// Swift's String(format:) reads %s as a C string, so passing a Swift String
/// there dereferences a garbage pointer. Padding by hand avoids the whole trap.
func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}
func padLeft(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}

func cosine(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count else { return 0 }
    var dot: Float = 0, na: Float = 0, nb: Float = 0
    for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
    return (na > 0 && nb > 0) ? dot / (na.squareRoot() * nb.squareRoot()) : 0
}

do {
    let detector = try FaceDetector(modelPath: models.appendingPathComponent("det_10g_640.onnx").path)
    let recognizer = try FaceRecognizer(modelPath: models.appendingPathComponent("w600k_r50_112.onnx").path)

    struct Prepared {
        let name: String
        let frame: ImageBuffer
        let targetFace: Face
        let sourceEmbedding: [Float]
        let sourceIdentity: [Float]
        let targetIdentity: [Float]
    }
    var prepared: [Prepared] = []
    for pair in pairs {
        guard let sourceImage = ImageIOHelper.load(URL(fileURLWithPath: pair.source)),
              let frame = ImageIOHelper.load(URL(fileURLWithPath: pair.target)) else {
            print("skip \(pair.name): cannot load images"); continue
        }
        guard let sourceFace = CLITools.largestFace(of: try detector.detect(in: sourceImage)),
              let targetFace = CLITools.largestFace(of: try detector.detect(in: frame)) else {
            print("skip \(pair.name): no face"); continue
        }
        let sourceRaw = try recognizer.embed(face: sourceFace, in: sourceImage)
        prepared.append(Prepared(
            name: pair.name, frame: frame, targetFace: targetFace,
            sourceEmbedding: sourceRaw,
            sourceIdentity: l2Normalised(sourceRaw),
            targetIdentity: l2Normalised(try recognizer.embed(face: targetFace, in: frame))))
    }

    // Every pair skipped: with nothing to time, the loop below would crash on
    // an empty median instead of saying why.
    guard !prepared.isEmpty else {
        CLITools.fail("no pair could be prepared; check \(pairs.map(\.source).joined(separator: ", "))")
    }

    print(pad("model", 24) + padLeft("ms", 8) + padLeft("id(src)", 10)
          + padLeft("id(tgt)", 10) + "  note")
    print(String(repeating: "-", count: 74))

    for spec in SwapModelSpec.candidates {
        let path = models.appendingPathComponent(spec.fileName).path
        guard FileManager.default.fileExists(atPath: path) else {
            print(pad(spec.id, 24) + padLeft("-", 8) + padLeft("-", 10) + padLeft("-", 10)
                  + "  not installed")
            continue
        }
        do {
            let swapper = try FaceSwapper(spec: spec, modelsDirectory: models)
            let compositor = Compositor(patchSize: spec.cropSize)

            var latencies: [Double] = []
            var sourceScores: [Float] = []
            var targetScores: [Float] = []

            for item in prepared {
                // Warm CoreML before timing; the first call carries compilation.
                _ = try swapper.swap(target: item.targetFace, in: item.frame,
                                     sourceEmbedding: item.sourceEmbedding)
                for _ in 0..<7 {
                    let tick = Date()
                    _ = try swapper.swap(target: item.targetFace, in: item.frame,
                                         sourceEmbedding: item.sourceEmbedding)
                    latencies.append(Date().timeIntervalSince(tick) * 1000)
                }

                let (patch, transform) = try swapper.swap(
                    target: item.targetFace, in: item.frame, sourceEmbedding: item.sourceEmbedding)
                var output = item.frame
                compositor.paste(patch: patch, transform: transform, into: &output)

                // Re-detect in the result: a model that wrecks the face fails here.
                guard let swappedFace = CLITools.largestFace(of: try detector.detect(in: output)) else {
                    sourceScores.append(-1); targetScores.append(-1); continue
                }
                let identity = l2Normalised(try recognizer.embed(face: swappedFace, in: output))
                sourceScores.append(cosine(identity, item.sourceIdentity))
                targetScores.append(cosine(identity, item.targetIdentity))
            }

            latencies.sort()
            let median = latencies[latencies.count / 2]
            let toSource = sourceScores.reduce(0, +) / Float(max(sourceScores.count, 1))
            let toTarget = targetScores.reduce(0, +) / Float(max(targetScores.count, 1))
            let note = sourceScores.contains(-1) ? "face lost in output" : (spec.licenceNote ?? "")
            print(pad(spec.id, 24)
                  + padLeft(String(format: "%.1f", median), 8)
                  + padLeft(String(format: "%.3f", toSource), 10)
                  + padLeft(String(format: "%.3f", toTarget), 10)
                  + "  " + note)
        } catch {
            print(pad(spec.id, 24) + padLeft("-", 8) + padLeft("-", 10) + padLeft("-", 10)
                  + "  " + String("\(error)".prefix(46)))
        }
    }
} catch {
    CLITools.fail("\(error)")
}
