import Foundation
import AVFoundation
import CoreVideo

/// The per-export session and how one is opened. Kept out of the exporter
/// class so its body stays small.
extension VideoExporter {
/// The pieces one export run carries between its stages.
struct Session {
    let asset: AVURLAsset
    let videoReader: AVAssetReader
    let videoOutput: AVAssetReaderTrackOutput
    let audioReader: AVAssetReader?
    let audioOutput: AVAssetReaderTrackOutput?
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput?
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let codedWidth: Int
    let codedHeight: Int
    let estimatedFrames: Int
}

// MARK: Setup

/// Opens the readers and the writer, and returns them together so the
/// write and cleanup stages share one handle to the session.
static func open(source: URL, to destination: URL) async throws -> Session {
    let asset = AVURLAsset(url: source)
    guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
        throw ExportError.noVideoTrack
    }
    let audioTrack = try await asset.loadTracks(withMediaType: .audio).first

    // Buffer sizes come from the coded dimensions, not from naturalSize:
    // the reader hands back pixels in coded orientation, and coded
    // dimensions are integers, while naturalSize can be fractional
    // (an 853.3-wide track coded at 854). Sizing the pool from the
    // fractional value overruns its buffers row by row.
    let formatDescriptions = try await videoTrack.load(.formatDescriptions)
    guard let format = formatDescriptions.first else {
        throw ExportError.noVideoTrack
    }
    let dimensions = CMVideoFormatDescriptionGetDimensions(format)
    let codedWidth = Int(dimensions.width)
    let codedHeight = Int(dimensions.height)
    let transform = try await videoTrack.load(.preferredTransform)
    let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
    let duration = try await asset.load(.duration)
    let estimatedFrames = max(Int(duration.seconds * Double(nominalFrameRate)), 1)

    let readers = try Self.openReaders(asset: asset, videoTrack: videoTrack,
                                       audioTrack: audioTrack)

    let inputs = try Self.openWriter(
        destination: destination, transform: transform,
        codedWidth: codedWidth, codedHeight: codedHeight, hasAudio: audioTrack != nil)

    guard inputs.writer.startWriting() else {
        throw ExportError.cannotWrite(inputs.writer.error?.localizedDescription ?? "unknown")
    }
    inputs.writer.startSession(atSourceTime: .zero)
    guard readers.videoReader.startReading() else {
        inputs.writer.cancelWriting()
        throw ExportError.readFailed(readers.videoReader.error?.localizedDescription ?? "unknown")
    }
    if let audio = readers.audioReader, !audio.startReading() {
        readers.videoReader.cancelReading()
        inputs.writer.cancelWriting()
        throw ExportError.readFailed(audio.error?.localizedDescription ?? "cannot start audio reader")
    }

    return Session(
        asset: asset, videoReader: readers.videoReader, videoOutput: readers.videoOutput,
        audioReader: readers.audioReader, audioOutput: readers.audioOutput,
        writer: inputs.writer, videoInput: inputs.videoInput, audioInput: inputs.audioInput,
        adaptor: inputs.adaptor, codedWidth: codedWidth, codedHeight: codedHeight,
        estimatedFrames: estimatedFrames)
}

/// The writer and its inputs.
struct WriterInputs {
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput?
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
}

/// The two sample readers.
struct ReaderInputs {
    let videoReader: AVAssetReader
    let videoOutput: AVAssetReaderTrackOutput
    let audioReader: AVAssetReader?
    let audioOutput: AVAssetReaderTrackOutput?
}

/// Video and audio get their own readers. A single reader stalls its
/// outputs to keep them roughly in step, so draining all the video before
/// touching the audio would deadlock once the audio queue filled. Audio is
/// read as-is and written back untouched, so it stays bit exact.
static func openReaders(asset: AVURLAsset, videoTrack: AVAssetTrack,
                        audioTrack: AVAssetTrack?) throws -> ReaderInputs {
    let videoReader = try AVAssetReader(asset: asset)
    let videoOutput = AVAssetReaderTrackOutput(
        track: videoTrack,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    videoOutput.alwaysCopiesSampleData = false
    videoReader.add(videoOutput)

    var audioReader: AVAssetReader?
    var audioOutput: AVAssetReaderTrackOutput?
    if let audioTrack {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError.readFailed("audio track rejected") }
        reader.add(output)
        audioReader = reader
        audioOutput = output
    }
    return ReaderInputs(
        videoReader: videoReader, videoOutput: videoOutput,
        audioReader: audioReader, audioOutput: audioOutput)
}

/// Creates the writer and its inputs. The video buffer sizes come from the
/// coded dimensions, so the pool's buffers match the frames the reader
/// actually hands back.
static func openWriter(destination: URL, transform: CGAffineTransform,
                       codedWidth: Int, codedHeight: Int,
                       hasAudio: Bool) throws -> WriterInputs {
    let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)

    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: codedWidth,
        AVVideoHeightKey: codedHeight
    ])
    videoInput.expectsMediaDataInRealTime = false
    videoInput.transform = transform
    guard writer.canAdd(videoInput) else { throw ExportError.cannotWrite("video input rejected") }
    writer.add(videoInput)

    var audioInput: AVAssetWriterInput?
    if hasAudio {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw ExportError.cannotWrite("audio input rejected") }
        writer.add(input)
        audioInput = input
    }

    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: videoInput,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: codedWidth,
            kCVPixelBufferHeightKey as String: codedHeight
        ])
    return WriterInputs(
        writer: writer, videoInput: videoInput, audioInput: audioInput, adaptor: adaptor)
}

}
