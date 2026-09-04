import Foundation
import FaceSwapKit

// Benchmarks any model through FaceSwapKit, synthesising inputs from the
// graph's declared shapes. Used to confirm the Swift host costs nothing over
// the reference, and to spot models CoreML refuses to compile.
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let modelPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : root.appendingPathComponent("Models/inswapper_128_fp16.onnx").path

do {
    let start = Date()
    let units: ComputeUnits = CommandLine.arguments.count > 2
        ? (ComputeUnits(rawValue: CommandLine.arguments[2]) ?? .cpuAndGPU) : .cpuAndGPU
    // ortprobe <model> [units] [dimName=value ...]
    var freeDimensions: [String: Int64] = [:]
    for argument in CommandLine.arguments.dropFirst(3) {
        let parts = argument.split(separator: "=")
        if parts.count == 2, let value = Int64(parts[1]) {
            freeDimensions[String(parts[0])] = value
        }
    }
    let model = try OnnxModel(path: modelPath, computeUnits: units, freeDimensions: freeDimensions)
    let loadSeconds = Date().timeIntervalSince(start)

    var inputs: [String: Tensor] = [:]
    for name in model.inputNames {
        let declared = model.inputShapes[name] ?? []
        let shape = declared.map { $0 > 0 ? $0 : 1 }
        if declared.contains(where: { $0 <= 0 }) {
            print("  warning: '\(name)' has a dynamic dimension \(declared); CoreML will fall back to CPU")
        }
        inputs[name] = Tensor(
            shape: shape,
            data: (0..<Int(shape.reduce(1, *))).map { _ in Float.random(in: 0...1) })
    }

    for _ in 0..<5 { _ = try model.run(inputs) }
    var timings: [Double] = []
    for _ in 0..<25 {
        let tick = Date()
        _ = try model.run(inputs)
        timings.append(Date().timeIntervalSince(tick) * 1000)
    }
    timings.sort()
    let median = timings[timings.count / 2]
    print(String(format: "%@  [%@]  load %.2fs  median %7.2f ms  -> %5.1f fps",
                 (modelPath as NSString).lastPathComponent, units.rawValue,
                 loadSeconds, median, 1000.0 / median))
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
