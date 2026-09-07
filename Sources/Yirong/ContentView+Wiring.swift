import AVFoundation
import FaceSwapKit
import SwiftUI

/// How the pieces of the main window talk to each other: the source
/// picker, the camera lifecycle, the gallery and the engine.
extension ContentView {

// MARK: Wiring

func start() {
    loadModelAndSource()

    // Both run on the source's own queue: the guard keeps discarded frames
    // from costing a copy, and processing hands straight to the pipeline
    // queue without a main-actor round trip.
    var sources: [FrameSource] = [camera, window]
    // Replaying a folder needs no camera permission and no one in front of
    // the lens, which is the only way to profile the app itself on a
    // machine where neither is available.
    if let folder = ProcessInfo.processInfo.environment["YR_FRAMES"] {
        guard let source = ReplaySource(directory: folder) else {
            sourceError = "YR_FRAMES: no images in \(folder)"
            return
        }
        replay = source
        sources.append(source)
    }
    for source in sources {
        source.shouldProcess = { engine.canAcceptFrame() }
        source.onFrame = { frame in engine.process(frame: frame) }
    }
    if replay != nil { return }
    wireWindowSource()

    AVCaptureDevice.requestAccess(for: .video) { granted in
        Task { @MainActor in
            devices = granted ? CameraController.availableCameras() : []
            if let wanted = ProcessInfo.processInfo.environment["YR_WINDOW"] {
                await startTestWindow(matching: wanted)
                return
            }
            guard granted else {
                sourceError = String(localized: "status.cameraDenied")
                return
            }
            guard let first = devices.first else {
                sourceError = String(localized: "status.noCamera")
                return
            }
            // Reuse last time's camera when it is still attached. A window
            // is not remembered: window IDs are handed out afresh, so the
            // one from last launch is now some other window.
            let remembered = UserDefaults.standard.string(forKey: "SelectedCameraID")
            selectedSource = .camera((devices.first { $0.uniqueID == remembered } ?? first).uniqueID)
            capture(selectedSource)
        }
    }
}

/// Starts on a window chosen by a piece of its title, for YR_WINDOW.
///
/// Alongside YR_MODEL and YR_SOURCE: it drives a capture without anyone
/// clicking macOS's picker, which a script cannot do. The camera list is
/// built either way, so switching back to a camera works exactly as it
/// does on an ordinary launch.
func startTestWindow(matching wanted: String) async {
    do {
        try await window.start(matching: wanted)
    } catch {
        sourceError = error.localizedDescription
    }
}

/// Starts the chosen source, and stops whichever one was running.
func capture(_ source: FrameSourceID) {
    guard !lookWindow.isVisible else {
        if source == .window {
            // The guide holds the camera, and its own window capture is
            // already running, so a second one here would only fight it.
            sourceError = String(localized: "status.lookGuideBusy")
        }
        updateLookCamera()
        return
    }
    switch source {
    case .none:
        // The error is left alone. Nothing selects `.none` but a capture
        // that ended on its own, which sets the reason in the same breath,
        // and clearing it here would wipe it before it is ever read.
        camera.stop()
        window.stop()
    case .camera(let deviceID):
        sourceError = nil
        capturingWindow = false
        guard camera.runningDeviceID != deviceID else { return }
        window.stop()
        camera.stop()
        guard let device = devices.first(where: { $0.uniqueID == deviceID }) else { return }
        UserDefaults.standard.set(deviceID, forKey: "SelectedCameraID")
        camera.start(device: device)
    case .window:
        sourceError = nil
        // The running capture is left alone until a window is chosen, so
        // dismissing the picker costs nothing. macOS's own menu bar item
        // changes or stops the capture once one is running.
        guard !capturingWindow else { return }
        window.presentPicker()
    }
}

/// Counts down, then captures the current camera frame as a source face.
///
/// Swapping is turned off for the duration so you can see your own face
/// while framing the shot, and put back afterwards. The capture itself
/// always uses the unswapped frame, so this is purely so the preview shows
/// what is about to be photographed.
///
/// The countdown is cancellable: opening the Look guide stops it, since
/// the guide takes the camera and a stale frame must not land in the
/// gallery three seconds after the photo was requested.
func takePhoto() {
    guard countdown == nil, !lookWindow.isVisible else { return }
    gallery.lastError = nil
    let wasSwapping = engine.swapEnabled
    engine.swapEnabled = false

    countdownTask?.cancel()
    countdownTask = Task {
        for remaining in stride(from: 3, through: 1, by: -1) {
            countdown = remaining
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                countdown = nil
                engine.swapEnabled = wasSwapping
                return
            }
        }
        countdown = nil
        guard !lookWindow.isVisible else {
            engine.swapEnabled = wasSwapping
            return
        }
        capture(restoringSwapTo: wasSwapping)
    }
}

func capture(restoringSwapTo wasSwapping: Bool) {
    let tracing = ProcessInfo.processInfo.environment["YR_TRACE"] == "1"
    guard let photo = engine.capturePhoto(mirrored: mirroring) else {
        engine.swapEnabled = wasSwapping
        if tracing { FileHandle.standardError.write(Data("trace-photo no frame available\n".utf8)) }
        return
    }
    if tracing {
        FileHandle.standardError.write(Data("trace-photo captured \(photo.width)x\(photo.height)\n".utf8))
    }

    let previous = gallery.selectedID
    guard let added = gallery.add(photo: photo) else {
        engine.swapEnabled = wasSwapping
        return
    }
    engine.setSource(url: added.url)

    // A photograph with no usable face is discarded rather than left
    // selected with the swap silently off.
    Task {
        try? await Task.sleep(nanoseconds: 900_000_000)
        if !engine.lastSourceHadFace {
            if tracing { FileHandle.standardError.write(Data("trace-photo discarded, no face in it\n".utf8)) }
            gallery.lastError = String(localized: "gallery.photoNoFace")
            gallery.remove(added)
            gallery.select(previous)
            if let restored = gallery.selected { engine.setSource(url: restored.url) }
        }
        engine.swapEnabled = wasSwapping
    }
}

func updateLookCamera() {
    if case .camera(let deviceID) = selectedSource {
        lookWindow.cameraDevice = devices.first { $0.uniqueID == deviceID }
    } else {
        lookWindow.cameraDevice = devices.first
    }
    lookWindow.mirrorPhoto = engine.mirrorPreview
}

func showLookGuide() {
    countdownTask?.cancel()
    countdownTask = nil
    updateLookCamera()
    engine.setCapturePaused(true)
    camera.stop()
    lookWindow.onClose = {
        engine.setCapturePaused(false)
        capture(selectedSource)
    }
    lookWindow.show { image, name in
        guard let portrait = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let buffer = ImageBuffer(cgImage: portrait) else {
            return String(localized: "Could not read this image. Choose another image.")
        }
        guard let face = gallery.add(photo: buffer, name: name) else {
            return gallery.lastError ?? String(localized: "gallery.cannotSavePhoto")
        }
        engine.setSource(url: face.url)
        return nil
    }
}

func chooseSource() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.message = String(localized: "panel.addFace")
    panel.prompt = String(localized: "panel.add")
    panel.allowsMultipleSelection = true
    gallery.lastError = nil
    guard panel.runModal() == .OK else { return }
    // Copied into the gallery, so a face survives its original being moved.
    let previous = gallery.selectedID
    var lastAdded: FaceGallery.Face?
    for url in panel.urls {
        if let added = gallery.add(from: url) { lastAdded = added }
    }
    guard let lastAdded else { return }
    engine.setSource(url: lastAdded.url)

    // An image with no face in it must not take over the selection, or the
    // swap simply stops with nothing on screen to say why.
    Task {
        try? await Task.sleep(nanoseconds: 900_000_000)
        if !engine.lastSourceHadFace {
            gallery.lastError = String(
                format: String(localized: "gallery.noFace"), lastAdded.name)
            gallery.remove(lastAdded)
            gallery.select(previous)
            if let restored = gallery.selected { engine.setSource(url: restored.url) }
        }
    }
}
    /// The model choice and the source face the preview starts with. The
    /// gallery always holds at least the bundled face, so the preview does
    /// something the moment it starts.
    private func loadModelAndSource() {
        engine.loadModels(from: ModelLocator.directory)
        if let model = ProcessInfo.processInfo.environment["YR_MODEL"],
           SwapModelSpec.all.contains(where: { $0.id == model }) {
            engine.modelID = model
        }
        if let preset = ProcessInfo.processInfo.environment["YR_SOURCE"] {
            engine.setSource(url: URL(fileURLWithPath: preset))
        } else if let face = gallery.selected {
            engine.setSource(url: face.url)
        }
    }

    /// The callbacks the window source fires as macOS's picker opens, closes
    /// or stops.
    private func wireWindowSource() {
        window.onStart = {
            Task { @MainActor in
                camera.stop()
                capturingWindow = true
                selectedSource = .window
            }
        }
        window.onCancel = {
            Task { @MainActor in
                // Nothing was chosen, so put the picker back where it was.
                selectedSource = capturingWindow ? .window : sourceBeforePicker
            }
        }
        window.onStop = { reason in
            Task { @MainActor in
                capturingWindow = false
                selectedSource = .none
                sourceError = reason
            }
        }
    }

}
