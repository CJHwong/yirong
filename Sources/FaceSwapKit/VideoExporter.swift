import Foundation
import AVFoundation
import CoreVideo
import os

/// Swaps every frame of a video file and writes a new one.
///
/// Streams through AVAssetReader and AVAssetWriter in a single pass. The audio
/// track is copied through as compressed samples and never re-encoded.
public final class VideoExporter {
    public struct Progress {
        public let framesWritten: Int
        public let totalFrames: Int
        public let fractionComplete: Double
        public let millisecondsPerFrame: Double
    }

    public enum ExportError: Error, CustomStringConvertible {
        case noVideoTrack
        case readFailed(String)
        case mismatch(String)
        case cancelled
        case cannotWrite(String)

        public var description: String {
            switch self {
            case .noVideoTrack: return "the file has no video track"
            case .readFailed(let reason): return "cannot read source: \(reason)"
            case .mismatch(let reason): return "frame mismatch: \(reason)"
            case .cancelled: return "the export was cancelled"
            case .cannotWrite(let reason): return "cannot write output: \(reason)"
            }
        }
    }

    private let pipeline: FaceSwapPipeline
    public init(pipeline: FaceSwapPipeline) { self.pipeline = pipeline }

    /// Set to stop an export and discard its unfinished output.
    ///
    /// The export task reads this inside its frame loop while the UI thread
    /// writes it, so the flag goes through a lock.
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    public var isCancelled: Bool {
        get { cancelled.withLock { $0 } }
        set { cancelled.withLock { $0 = newValue } }
    }

    public func export(source: URL,
                       to destination: URL,
                       allFaces: Bool = false,
                       onProgress: ((Progress) -> Void)? = nil) async throws {
        let output = try MovieOutput(source: source, destination: destination)
        defer { output.discard() }
        let session = try await Self.open(source: source, to: output.staged)
        let started = Date()

        do {
            _ = try await writeFrames(
                session: session, allFaces: allFaces, started: started, onProgress: onProgress)
        } catch {
            teardown(session: session)
            throw error
        }

        await session.writer.finishWriting()
        guard session.writer.status == .completed else {
            throw ExportError.cannotWrite(
                session.writer.error?.localizedDescription ?? "unknown")
        }
        guard !isCancelled && !Task.isCancelled else { throw ExportError.cancelled }
        try output.publish()
    }

    // MARK: Writing

    /// Runs the video pass and then the audio pass. Returns how many video
    /// frames were written.
    private func writeFrames(session: Session, allFaces: Bool, started: Date,
                             onProgress: ((Progress) -> Void)?) async throws -> Int {
        var framesWritten = 0
        let context = FrameContext(
            allFaces: allFaces, started: started,
            estimatedFrames: session.estimatedFrames, onProgress: onProgress)

        while let sample = session.videoOutput.copyNextSampleBuffer() {
            if isCancelled || Task.isCancelled { throw ExportError.cancelled }
            try await writeOneFrame(session: session, sample: sample,
                                    framesWritten: &framesWritten, context: context)
        }

        // A failed reader ends the sample stream silently, exactly like a
        // clean end, so the status is the only way to see it. An empty
        // result on a healthy reader is also an error: a video with no
        // frames is not an export.
        guard !isCancelled && !Task.isCancelled else { throw ExportError.cancelled }
        guard session.videoReader.status == .completed, framesWritten > 0 else {
            throw ExportError.readFailed(
                session.videoReader.error?.localizedDescription ?? "no frames were read")
        }
        session.videoInput.markAsFinished()

        try await copyAudio(session: session)
        return framesWritten
    }

    /// What one frame's progress report needs.
    private struct FrameContext {
        let allFaces: Bool
        let started: Date
        let estimatedFrames: Int
        let onProgress: ((Progress) -> Void)?
    }

    /// Swaps, waits for the writer, appends and reports one frame.
    private func writeOneFrame(session: Session, sample: CMSampleBuffer,
                               framesWritten: inout Int,
                               context: FrameContext) async throws {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            throw ExportError.readFailed("a video frame arrived without a pixel buffer")
        }
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sample)

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        let frame = ImageBuffer(pixelBuffer: pixelBuffer)
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        guard let frame else {
            throw ExportError.readFailed("could not read the pixels of a video frame")
        }
        let processed = try pipeline.process(frame, allFaces: context.allFaces)
        guard processed.width == session.codedWidth, processed.height == session.codedHeight else {
            throw ExportError.mismatch(
                "the pipeline returned \(processed.width)x\(processed.height) "
                    + "but the track is \(session.codedWidth)x\(session.codedHeight)")
        }

        try await waitFor(session.videoInput, writer: session.writer)
        guard let output = Self.pixelBuffer(from: processed, pool: session.adaptor.pixelBufferPool) else {
            throw ExportError.cannotWrite("no pixel buffer available from the writer pool")
        }
        guard session.adaptor.append(output, withPresentationTime: presentationTime) else {
            throw ExportError.cannotWrite(
                session.writer.error?.localizedDescription ?? "the writer rejected a video frame")
        }

        framesWritten += 1
        let elapsed = Date().timeIntervalSince(context.started) * 1000
        context.onProgress?(Progress(
            framesWritten: framesWritten,
            totalFrames: context.estimatedFrames,
            fractionComplete: min(Double(framesWritten) / Double(context.estimatedFrames), 1),
            millisecondsPerFrame: elapsed / Double(framesWritten)))
    }

    /// Copies the compressed audio samples through untouched.
    private func copyAudio(session: Session) async throws {
        guard let audioInput = session.audioInput, let audioOutput = session.audioOutput else {
            return
        }
        while let sample = audioOutput.copyNextSampleBuffer() {
            if isCancelled || Task.isCancelled { throw ExportError.cancelled }
            try await waitFor(audioInput, writer: session.writer)
            guard audioInput.append(sample) else {
                throw ExportError.cannotWrite(
                    session.writer.error?.localizedDescription ?? "the writer rejected an audio sample")
            }
        }
        guard session.audioReader?.status == .completed else {
            throw ExportError.readFailed(session.audioReader?.error?.localizedDescription ?? "audio read failed")
        }
        audioInput.markAsFinished()
    }

    /// Waits until the writer accepts media again, or throws when the writer
    /// has failed. A failed writer never becomes ready again, so waiting on it
    /// would spin forever.
    private func waitFor(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            if isCancelled || Task.isCancelled { throw ExportError.cancelled }
            if let error = writer.error {
                throw ExportError.cannotWrite(error.localizedDescription)
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// Leaves nothing half-written and nothing still holding its resources
    /// behind.
    private func teardown(session: Session) {
        session.videoReader.cancelReading()
        session.audioReader?.cancelReading()
        if session.writer.status == .writing { session.writer.cancelWriting() }
    }

    static func pixelBuffer(from image: ImageBuffer, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        }
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard CVPixelBufferGetWidth(buffer) == image.width, stride >= image.width * 4 else {
            return nil
        }
        image.pixels.withUnsafeBytes { source in
            for row in 0..<image.height {
                base.advanced(by: row * stride)
                    .copyMemory(from: source.baseAddress!.advanced(by: row * image.width * 4),
                                byteCount: image.width * 4)
            }
        }
        return buffer
    }
}
