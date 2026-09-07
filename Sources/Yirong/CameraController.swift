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
    /// costs nothing. Set only after the session actually came up, so a failed
    /// start leaves the picker free to try the same camera again.
    private(set) var runningDeviceID: String?

    /// Called when the camera cannot be started: the device is gone, held by
    /// another app, or permission was revoked. Without this the preview sits
    /// on "Waiting for Video" with no explanation.
    var onFailure: ((String) -> Void)?

    var shouldProcess: (() -> Bool)?
    var onFrame: ((ImageBuffer) -> Void)?

    static func availableCameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    func start(device: AVCaptureDevice) {
        control.async { [weak self, session, output] in
            guard let self else { return }
            if let failure = Self.configure(session, output: output, device: device, delegate: self) {
                runningDeviceID = nil
                onFailure?(failure)
            } else {
                runningDeviceID = device.uniqueID
            }
        }
    }

    /// Returns nil on success, or the message the interface should show.
    private static func configure(_ session: AVCaptureSession,
                                  output: AVCaptureVideoDataOutput,
                                  device: AVCaptureDevice,
                                  delegate: CameraController) -> String? {
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for existing in session.outputs { session.removeOutput(existing) }

        session.sessionPreset = .hd1280x720
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                return String(localized: "status.cameraFailed \(String(localized: "status.cameraRejected"))")
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            return String(localized: "status.cameraFailed \(error.localizedDescription)")
        }

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(delegate, queue: delegate.queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return String(localized: "status.cameraFailed \(String(localized: "status.cameraRejected"))")
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        return nil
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

        guard let buffer = ImageBuffer(pixelBuffer: pixelBuffer) else {
            return
        }
        onFrame?(buffer)
    }
}
