import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Wires detection, recognition, swapping and compositing into one object.
/// The source identity is embedded once and reused for every frame.
public final class FaceSwapPipeline {
    public let detector: FaceDetector
    public let recognizer: FaceRecognizer
    public let swapper: FaceSwapper
    private let compositor = Compositor()

    private var sourceEmbedding: [Float]?

    public struct Timings {
        public init() {}
        public var detectMilliseconds: Double = 0
        public var swapMilliseconds: Double = 0
        public var compositeMilliseconds: Double = 0
        public var totalMilliseconds: Double { detectMilliseconds + swapMilliseconds + compositeMilliseconds }
    }

    public private(set) var lastTimings = Timings()

    public init(modelsDirectory: URL) throws {
        detector = try FaceDetector(
            modelPath: modelsDirectory.appendingPathComponent("det_10g_640.onnx").path)
        recognizer = try FaceRecognizer(
            modelPath: modelsDirectory.appendingPathComponent("w600k_r50_112.onnx").path)
        swapper = try FaceSwapper(
            modelPath: modelsDirectory.appendingPathComponent("inswapper_128_fp16.onnx").path,
            embeddingMapPath: modelsDirectory.appendingPathComponent("emap.bin").path)
    }

    public var hasSource: Bool { sourceEmbedding != nil }

    /// Picks the largest face in `image` as the identity to paint onto targets.
    @discardableResult
    public func setSource(_ image: ImageBuffer) throws -> Bool {
        let faces = try detector.detect(in: image)
        guard let face = faces.max(by: { $0.box.area < $1.box.area }) else { return false }
        sourceEmbedding = try recognizer.embed(face: face, in: image)
        return true
    }

    /// Swaps every detected face in `frame`. Returns the frame untouched when
    /// no source has been set or no face is found.
    public func process(_ frame: ImageBuffer, allFaces: Bool = false) throws -> ImageBuffer {
        guard let sourceEmbedding else { return frame }
        var timings = Timings()

        var clock = Date()
        let faces = try detector.detect(in: frame)
        timings.detectMilliseconds = Date().timeIntervalSince(clock) * 1000
        guard !faces.isEmpty else {
            lastTimings = timings
            return frame
        }

        let targets = allFaces ? faces : [faces.max(by: { $0.box.area < $1.box.area })!]
        var output = frame
        for target in targets {
            clock = Date()
            let (patch, transform) = try swapper.swap(
                target: target, in: frame, sourceEmbedding: sourceEmbedding)
            timings.swapMilliseconds += Date().timeIntervalSince(clock) * 1000

            clock = Date()
            compositor.paste(patch: patch, transform: transform, into: &output)
            timings.compositeMilliseconds += Date().timeIntervalSince(clock) * 1000
        }
        lastTimings = timings
        return output
    }
}

public enum ImageIOHelper {
    public static func load(_ url: URL) -> ImageBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return ImageBuffer(cgImage: cgImage)
    }

    @discardableResult
    public static func save(_ image: ImageBuffer, to url: URL) -> Bool {
        guard let cgImage = image.makeCGImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination)
    }
}
