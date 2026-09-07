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
    var parsed: [Int64] = []
    for dim in parts[1].split(separator: ",") {
        // A dropped token would pin half a shape and still report success, so
        // anything unparsable is refused here.
        guard let value = Int64(dim) else {
            CLITools.fail("cannot parse dimension '\(dim)' in \(argument)")
        }
        parsed.append(value)
    }
    shapes[String(parts[0])] = parsed
}
if arguments.contains("--emap") {
    do {
        let count = try EmbeddingMapExtractor.extract(
            from: URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2]))
        print("extracted \(count) floats")
        exit(0)
    } catch {
        CLITools.fail("\(error)")
    }
}
if arguments.contains("--crop-pads") {
    do {
        let count = try ConvTransposeCropRewriter.rewrite(
            modelAt: URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2]))
        print("rewrote \(count) ConvTranspose nodes")
        exit(0)
    } catch {
        CLITools.fail("\(error)")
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
    CLITools.fail("\(error)")
}
