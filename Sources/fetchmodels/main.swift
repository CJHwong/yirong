import Foundation
import FaceSwapKit

setvbuf(stdout, nil, _IOLBF, 0)

// fetchmodels <directory> [--required]
let arguments = CommandLine.arguments.dropFirst()
let knownFlags: Set<String> = ["--required"]
if let unknown = arguments.first(where: { $0.hasPrefix("--") && !knownFlags.contains($0) }) {
    CLITools.fail("unknown flag \(unknown); usage: fetchmodels [directory] [--required]")
}
guard arguments.filter({ !$0.hasPrefix("--") }).count <= 1 else {
    CLITools.fail("usage: fetchmodels [directory] [--required]")
}
// A flag must never be mistaken for the directory it sits next to.
let directory = URL(fileURLWithPath: arguments.first { !$0.hasPrefix("--") } ?? "Models")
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
    CLITools.fail("\(error)")
}
