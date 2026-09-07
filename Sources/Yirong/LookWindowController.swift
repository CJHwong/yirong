import AppKit
import SwiftUI
import AVFoundation
import Combine

@MainActor
final class LookWindowController: NSObject, ObservableObject, NSWindowDelegate {
    let draft = LookDraft()
    private var window: NSWindow?
    private let camera = LookCamera()
    private var observation: AnyCancellable?
    private var saveImage: ((NSImage, String) -> String?)?
    private(set) var forwardSave: ((NSImage, String) -> String?)?
    var cameraDevice: AVCaptureDevice?
    var mirrorPhoto = true
    var onClose: (() -> Void)?
    @Published private(set) var isVisible = false

    func show(save: @escaping (NSImage, String) -> String?) {
        saveImage = save
        isVisible = true
        let forward: (NSImage, String) -> String? = { [weak self] image, name in
            guard let self, let saveImage = self.saveImage else {
                return String(localized: "Could not add the look. Try again.")
            }
            return saveImage(image, name)
        }
        forwardSave = forward
        if let window {
            window.makeKeyAndOrderFront(nil)
            startCamera()
            return
        }
        let guide = LookGuideView(draft: draft, capture: { [weak self] in
            guard let self, self.window?.isVisible == true else { return nil }
            return self.camera.image(mirrored: self.mirrorPhoto)
        }, startCamera: { [weak self] in self?.startCamera() },
           stopCamera: { [weak self] in self?.stopCamera() },
           save: forward,
           close: { [weak self] in self?.window?.close() })
        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0,
                                width: min(1360, available.width - 64),
                                height: min(740, available.height - 100)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = String(localized: "Create a Look")
        window.contentViewController = NSHostingController(rootView: guide)
        window.contentMinSize = NSSize(width: 960, height: 620)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CreateLookWideWindow")
        window.delegate = self
        window.center()
        self.window = window
        window.subtitle = draft.stage.title
        observation = draft.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateSubtitle() }
        }
        window.makeKeyAndOrderFront(nil)
        startCamera()
    }

    private func updateSubtitle() {
        window?.subtitle = draft.stage.title
    }

    func windowWillClose(_ notification: Notification) {
        isVisible = false
        stopCamera()
        draft.resetForReopen()
        onClose?()
    }

    private func startCamera() {
        guard let cameraDevice else {
            draft.error = String(localized: "Choose a camera in the main window, or choose a photo.")
            return
        }
        camera.start(device: cameraDevice)
        draft.cameraActive = true
    }

    private func stopCamera() {
        camera.stop()
        draft.cameraActive = false
    }
}
