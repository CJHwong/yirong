import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// pinmodel <in.onnx> <out.onnx> [name=1,3,640,640 | --batch1]
let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("usage: pinmodel <in.onnx> <out.onnx> [<input>=1,3,640,640] [--batch1] [--crop-pads]")
    exit(2)
}
var shapes: [String: [Int64]] = [:]
for argument in arguments.dropFirst(3) where argument.contains("=") {
    let parts = argument.split(separator: "=", maxSplits: 1)
    shapes[String(parts[0])] = parts[1].split(separator: ",").compactMap { Int64($0) }
}
if arguments.contains("--emap") {
    do {
        let count = try EmbeddingMapExtractor.extract(
            from: URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2]))
        print("extracted \(count) floats")
        exit(0)
    } catch {
        FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
if arguments.contains("--crop-pads") {
    do {
        let count = try ConvTransposeCropRewriter.rewrite(
            modelAt: URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2]))
        print("rewrote \(count) ConvTranspose nodes")
        exit(0)
    } catch {
        FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
do {
    let changed = try ModelShapePinner.pin(
        modelAt: URL(fileURLWithPath: arguments[1]),
        to: URL(fileURLWithPath: arguments[2]),
        inputShapes: shapes,
        pinBatchToOne: arguments.contains("--batch1"))
    print(changed ? "pinned" : "already concrete")
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
