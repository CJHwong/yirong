import AVFoundation
import CoreVideo
import FaceSwapKit

/// Captures frames from a camera as BGRA buffers.
///
/// Frames are delivered on a dedicated queue and late ones are discarded. The
/// swap costs far longer than a frame interval, so without dropping, latency
/// would grow without bound.
final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "camera.capture")

    /// Asked before any pixel copying. Returning false discards the frame at
    /// its cheapest point.
    var shouldProcess: (() -> Bool)?
    var onFrame: ((ImageBuffer) -> Void)?
    /// Milliseconds spent turning the last CVPixelBuffer into an ImageBuffer.
    private(set) var lastConversionMilliseconds: Double = 0

    static func availableCameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    func start(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for existing in session.outputs { session.removeOutput(existing) }

        session.sessionPreset = .hd1280x720
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "CameraController", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "cannot add \(device.localizedName)"])
        }
        session.addInput(input)

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            throw NSError(domain: "CameraController", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "cannot add video output"])
        }
        session.addOutput(output)
        session.commitConfiguration()

        Task.detached(priority: .userInitiated) { [session] in
            session.startRunning()
        }
    }

    func stop() {
        session.stopRunning()
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard shouldProcess?() ?? true else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        let conversionStart = Date()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { destination in
            for row in 0..<height {
                let source = base.advanced(by: row * stride)
                destination.baseAddress!
                    .advanced(by: row * width * 4)
                    .copyMemory(from: source, byteCount: width * 4)
            }
        }
        let buffer = ImageBuffer(width: width, height: height, pixels: pixels)
        lastConversionMilliseconds = Date().timeIntervalSince(conversionStart) * 1000
        onFrame?(buffer)
    }
}
