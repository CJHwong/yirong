import AppKit
import AVFoundation
import FaceSwapKit

final class LookCamera {
    private let camera = CameraController()
    private let lock = NSLock()
    private var frame: ImageBuffer?
    private var nextFrameAt = Date.distantPast
    private var active = false

    init() {
        camera.shouldProcess = { [weak self] in self?.claimFrame() ?? false }
        camera.onFrame = { [weak self] frame in self?.store(frame) }
    }

    private func claimFrame() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard active, now >= nextFrameAt else { return false }
        nextFrameAt = now.addingTimeInterval(1.0 / 30.0)
        return true
    }

    private func store(_ image: ImageBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        frame = image
    }

    func start(device: AVCaptureDevice) {
        lock.lock()
        active = true
        nextFrameAt = .distantPast
        lock.unlock()
        camera.start(device: device)
    }

    func stop() {
        camera.stop()
        lock.lock(); defer { lock.unlock() }
        active = false
        frame = nil
    }

    func image(mirrored: Bool) -> NSImage? {
        lock.lock()
        let latest = frame
        lock.unlock()
        guard let latest,
              let portrait = (mirrored ? latest.mirroredHorizontally() : latest).makeCGImage()
        else { return nil }
        return NSImage(cgImage: portrait, size: .zero)
    }
}
