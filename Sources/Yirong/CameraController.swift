import AVFoundation
import CoreVideo
import FaceSwapKit

/// Captures frames from a camera.
///
/// Late frames are discarded by the capture output itself, which is the
/// cheapest place to drop them.
final class CameraController: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "camera.capture")

    var shouldProcess: (() -> Bool)?
    var onFrame: ((ImageBuffer) -> Void)?
    var didDiscard: (() -> Void)?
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
        // Claimed only once the frame is known to be usable: a claim that is
        // taken and then dropped is never given back, and the pipeline stays
        // busy for good.
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard shouldProcess?() ?? true else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let conversionStart = Date()
        guard let buffer = ImageBuffer(pixelBuffer: pixelBuffer) else {
            didDiscard?()
            return
        }
        lastConversionMilliseconds = Date().timeIntervalSince(conversionStart) * 1000
        onFrame?(buffer)
    }
}
