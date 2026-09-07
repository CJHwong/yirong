import Foundation

/// Shared plumbing for the probe and tool executables.
///
/// Each tool used to carry its own copy of this plumbing, and the copies had
/// drifted: four tools resolved `YR_MODELS` one way, four ignored it entirely,
/// and the largest-face selection was spelled out eight times.
public enum CLITools {
    /// The repo root, worked out from this file's path, so the tools work from
    /// any working directory.
    public static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // FaceSwapKit
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // repo root
    }

    /// The models directory: `YR_MODELS` when set, otherwise `Models/` below
    /// the repo root.
    public static func modelsDirectory() -> URL {
        if let value = ProcessInfo.processInfo.environment["YR_MODELS"], !value.isEmpty {
            return URL(fileURLWithPath: value)
        }
        return repoRoot.appendingPathComponent("Models")
    }

    /// The face a single-target swap should follow: the largest one.
    public static func largestFace(of faces: [Face]) -> Face? {
        faces.max { $0.box.area < $1.box.area }
    }

    /// Prints the error to stderr and exits 1. Replaces the byte-identical
    /// catch block every tool carried.
    public static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }
}
