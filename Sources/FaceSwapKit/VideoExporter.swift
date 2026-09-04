import Foundation
import AVFoundation
import CoreVideo

/// Swaps every frame of a video file and writes a new one.
///
/// Streams through AVAssetReader and AVAssetWriter in a single pass. The original extracts every frame to PNG on disk, re-encodes with ffmpeg, then
/// restores the audio in a further pass; here the audio track is copied through
/// as compressed samples and never re-encoded.
public final class VideoExporter {
    public struct Progress {
        public let framesWritten: Int
        public let totalFrames: Int
        public let fractionComplete: Double
        public let millisecondsPerFrame: Double
    }

    public enum ExportError: Error, CustomStringConvertible {
        case noVideoTrack
        case cannotWrite(String)

        public var description: String {
            switch self {
            case .noVideoTrack: return "the file has no video track"
            case .cannotWrite(let reason): return "cannot write output: \(reason)"
            }
        }
    }

    private let pipeline: FaceSwapPipeline
    public init(pipeline: FaceSwapPipeline) { self.pipeline = pipeline }

    /// Set to stop an export early; the partial file is finalised.
    public var isCancelled = false

    public func export(source: URL,
                       to destination: URL,
                       allFaces: Bool = false,
                       onProgress: ((Progress) -> Void)? = nil) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noVideoTrack
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        let estimatedFrames = max(Int(duration.seconds * Double(nominalFrameRate)), 1)

        // Video and audio get their own readers. A single reader stalls its
        // outputs to keep them roughly in step, so draining all the video before
        // touching the audio would deadlock once the audio queue filled.
        let videoReader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOutput.alwaysCopiesSampleData = false
        videoReader.add(videoOutput)

        // Audio is read as-is and written back untouched, so it stays bit exact.
        var audioReader: AVAssetReader?
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioReader = reader
                audioOutput = output
            }
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(abs(naturalSize.width)),
            AVVideoHeightKey: Int(abs(naturalSize.height)),
        ])
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = transform
        guard writer.canAdd(videoInput) else { throw ExportError.cannotWrite("video input rejected") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioTrack != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(abs(naturalSize.width)),
                kCVPixelBufferHeightKey as String: Int(abs(naturalSize.height)),
            ])

        guard writer.startWriting() else {
            throw ExportError.cannotWrite(writer.error?.localizedDescription ?? "unknown")
        }
        writer.startSession(atSourceTime: .zero)
        videoReader.startReading()
        audioReader?.startReading()

        var framesWritten = 0
        let started = Date()

        while let sample = videoOutput.copyNextSampleBuffer() {
            if isCancelled { break }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sample)

            let frame = Self.imageBuffer(from: pixelBuffer)
            let processed = try pipeline.process(frame, allFaces: allFaces)

            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let output = Self.pixelBuffer(from: processed, pool: adaptor.pixelBufferPool) else {
                throw ExportError.cannotWrite("no pixel buffer available from the writer pool")
            }
            adaptor.append(output, withPresentationTime: presentationTime)

            framesWritten += 1
            let elapsed = Date().timeIntervalSince(started) * 1000
            onProgress?(Progress(
                framesWritten: framesWritten,
                totalFrames: estimatedFrames,
                fractionComplete: min(Double(framesWritten) / Double(estimatedFrames), 1),
                millisecondsPerFrame: elapsed / Double(framesWritten)))
        }
        videoInput.markAsFinished()

        if let audioInput, let audioOutput {
            while let sample = audioOutput.copyNextSampleBuffer() {
                while !audioInput.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                audioInput.append(sample)
            }
            audioInput.markAsFinished()
        }

        await writer.finishWriting()
        if writer.status == .failed {
            throw ExportError.cannotWrite(writer.error?.localizedDescription ?? "unknown")
        }
    }

    static func imageBuffer(from pixelBuffer: CVPixelBuffer) -> ImageBuffer {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            pixels.withUnsafeMutableBytes { destination in
                for row in 0..<height {
                    destination.baseAddress!.advanced(by: row * width * 4)
                        .copyMemory(from: base.advanced(by: row * stride), byteCount: width * 4)
                }
            }
        }
        return ImageBuffer(width: width, height: height, pixels: pixels)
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
