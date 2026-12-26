import Darwin
import Foundation

/// Keep the last good movie until the writer has successfully finished.
/// The staging directory belongs to this operation on the destination volume.
struct MovieOutput {
    private let directory: URL
    private let destination: URL
    let staged: URL

    init(source: URL, destination: URL) throws {
        guard source.isFileURL, destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let files = FileManager.default
        let input = source.resolvingSymlinksInPath()
        let output = destination.resolvingSymlinksInPath()
        let sourceID = try input.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if files.fileExists(atPath: output.path) {
            let outputID = try output.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            guard input != output, let sourceID, let outputID, !sourceID.isEqual(outputID) else {
                throw VideoExporter.ExportError.cannotWrite("choose a destination different from the input movie")
            }
        }
        self.destination = destination
        directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: destination, create: true)
        staged = directory.appendingPathComponent("movie.mov")
    }

    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }

    func publish() throws {
        // A single rename either installs the complete movie or leaves the
        // original directory entry intact. Never fall back to delete + move.
        try staged.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw CocoaError(.fileWriteInvalidFileName) }
                guard rename(from, to) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}

extension VideoExporter {
    /// A take may live on another volume. Keep it recoverable until the
    /// destination copy has been published.
    public static func saveRecording(_ take: URL, to destination: URL) throws {
        let output = try MovieOutput(source: take, destination: destination)
        defer { output.discard() }
        try FileManager.default.copyItem(at: take, to: output.staged)
        try output.publish()
        try? FileManager.default.removeItem(at: take)
    }
}
