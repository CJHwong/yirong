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
    /// Session control runs here, never on the main thread. Configuring a
    /// session asks TCC for the camera over IPC, and starting and stopping one
    /// both block until the hardware answers. On the main thread that is a
    /// frozen window.
    private let control = DispatchQueue(label: "camera.control")
    /// The device the session is running on, so picking the same one again
    /// costs nothing.
    private(set) var runningDeviceID: String?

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

    func start(device: AVCaptureDevice) {
        runningDeviceID = device.uniqueID
        control.async { [session, output] in
            Self.configure(session, output: output, device: device, delegate: self)
        }
    }

    private static func configure(_ session: AVCaptureSession,
                                  output: AVCaptureVideoDataOutput,
                                  device: AVCaptureDevice,
                                  delegate: CameraController) {
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for existing in session.outputs { session.removeOutput(existing) }

        session.sessionPreset = .hd1280x720
        guard let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(delegate, queue: delegate.queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    func stop() {
        guard runningDeviceID != nil else { return }
        runningDeviceID = nil
        control.async { [session] in session.stopRunning() }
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
