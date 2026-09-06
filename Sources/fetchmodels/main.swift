import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// fetchmodels <directory> [--required]
let arguments = CommandLine.arguments
let directory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "Models")
let requiredOnly = arguments.contains("--required")

let missing = ModelCatalog.missing(in: directory, requiredOnly: requiredOnly)
guard !missing.isEmpty else { print("nothing missing"); exit(0) }
print("missing \(missing.count):")
for entry in missing { print("  \(entry.fileName)  \(entry.purpose)  [\(entry.licence)]") }

let installer = ModelInstaller(directory: directory)
var lastLine = ""
do {
    try await installer.install(requiredOnly: requiredOnly) { progress in
        let line: String
        if let fraction = progress.fraction {
            let filled = Int(fraction * 24)
            let bar = "[" + String(repeating: "#", count: filled)
                + String(repeating: ".", count: 24 - filled) + "]"
            line = "  \(progress.completed + 1)/\(progress.total) \(bar) \(progress.megabytes)MB  \(progress.entry)"
        } else {
            // Preparing has no count of its own: a spinner, not a number.
            line = "  \(progress.entry)…"
        }
        if line != lastLine { lastLine = line; print(line) }
    }
    print("done")
} catch {
    FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
    exit(1)
}
