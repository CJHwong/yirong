import FaceSwapKit
import Foundation
import AVFoundation
import CoreVideo
import CoreGraphics
import Combine
import AppKit
import UniformTypeIdentifiers

/// Records the swapped preview to a file.
///
/// The take is written to a temporary file and only becomes a real one once
/// you say where it goes. Recording therefore never interrupts you, and a take
/// you did not want leaves nothing behind.
///
/// Frames arrive at whatever rate the pipeline manages, which is neither
/// constant nor close to the camera's, so each is written at the time it was
/// actually produced. The result plays back at the speed it was captured at
/// rather than being silently sped up.
@MainActor
final class Recorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var frameCount = 0
    @Published private(set) var lastSaved: URL?
    @Published var lastError: String?

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var startedAt: Date?
    private var size: CGSize = .zero

    /// Where the save panel starts. Movies rather than Application Support:
    /// these are the user's own output, not the app's data.
    static var directory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = movies.appendingPathComponent("Yirong")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    var duration: TimeInterval {
        guard let startedAt else { return 0 }
        return Date().timeIntervalSince(startedAt)
    }

    func toggle(width: Int, height: Int) {
        if isRecording {
            stop()
        } else {
            start(width: width, height: height)
        }
    }

    private func start(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        let stamp = Self.nameFormatter.string(from: Date())
        // Written aside first. Creating the folder in Movies before anyone has
        // said they want the take would leave a directory behind for nothing.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Yirong \(stamp).mov")

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                lastError = String(localized: "record.cannotStart"); return
            }
            writer.add(input)

            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height
                ])

            guard writer.startWriting() else {
                lastError = writer.error?.localizedDescription ?? String(localized: "record.cannotStart")
                return
            }
            writer.startSession(atSourceTime: .zero)

            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.size = CGSize(width: width, height: height)
            self.startedAt = Date()
            self.frameCount = 0
            self.lastError = nil
            self.isRecording = true
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Appends a frame. Dropped silently when the writer is not ready, which is
    /// preferable to stalling the preview.
    func append(_ image: CGImage) {
        guard isRecording, let adaptor, let input, let startedAt,
              input.isReadyForMoreMediaData,
              Int(size.width) == image.width, Int(size.height) == image.height,
              let pool = adaptor.pixelBufferPool
        else { return }

        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(
                data: base, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        // Timed from the wall clock, since the pipeline's rate varies.
        let elapsed = Date().timeIntervalSince(startedAt)
        adaptor.append(buffer, withPresentationTime: CMTime(seconds: elapsed, preferredTimescale: 600))
        frameCount += 1
    }

    private func stop() {
        guard let writer, let input else { return }
        isRecording = false
        input.markAsFinished()
        let url = writer.outputURL
        Task { [weak self] in
            await writer.finishWriting()
            await MainActor.run {
                guard let self else { return }
                // Finishing takes long enough that a second take can already
                // have started. Tearing its writer down here would leave it
                // recording nothing with no way to stop it.
                if self.writer === writer {
                    self.writer = nil
                    self.input = nil
                    self.adaptor = nil
                    self.startedAt = nil
                }
                if writer.status != .completed {
                    self.lastError = writer.error?.localizedDescription
                    try? FileManager.default.removeItem(at: url)
                } else {
                    self.save(recording: url)
                }
            }
        }
    }

    /// Asks where the take goes, and puts it there.
    ///
    /// Cancelling deletes the temporary file: a take nobody wanted should not
    /// sit in the temporary directory until the system clears it.
    private func save(recording temporary: URL) {
        let panel = NSSavePanel()
        panel.title = String(localized: "record.savePanelTitle")
        panel.nameFieldStringValue = temporary.lastPathComponent
        panel.directoryURL = Self.directory
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.canCreateDirectories = true

        // begin, not runModal: the writer finishes inside a task on the main
        // actor, and running a nested modal loop from there wedges the app.
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else {
                try? FileManager.default.removeItem(at: temporary)
                return
            }
            // A take can be large, especially when copying to an external drive.
            Task { @MainActor [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try VideoExporter.saveRecording(temporary, to: destination)
                    }.value
                    self?.lastSaved = destination
                } catch {
                    self?.lastError = "\(error.localizedDescription)\n\(temporary.path)"
                }
            }
        }
    }

    private static let nameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()
}
