import CoreMedia
import CoreVideo
import FaceSwapKit
import Foundation
import ScreenCaptureKit

/// A window that can be captured, as YR_WINDOW matches it.
struct CapturableWindow: Identifiable, Hashable {
    /// The CGWindowID. Stable while the window lives, reused after it closes.
    let id: CGWindowID
    let application: String
    let title: String

    var label: String { title.isEmpty ? application : "\(application) — \(title)" }
}

/// Captures another application's window.
///
/// The window is chosen with macOS's own picker, which shows a live thumbnail
/// of every window and asks for the screen recording permission itself. The app
/// therefore keeps no list of its own: there is nothing to go stale, and
/// nothing to refresh.
///
/// The frames arrive the same way a camera's do, so everything downstream is
/// unaware of where they came from.
final class WindowSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate,
                          SCContentSharingPickerObserver {
    /// The capture is scaled so its long side is at most this many pixels.
    /// A window can be far larger than a camera frame, and face detection costs
    /// grow with the frame for no gain: the camera path runs at 1280 x 720.
    private static let longestSide = 1280

    /// Serialises capture handover. Two choices in quick succession would
    /// otherwise leave the older stream running forever: the newer capture's
    /// `stop()` can find no stream to stop while the older one is still
    /// starting, so neither stream is ever stopped. The generation counters
    /// that.
    private struct CaptureState {
        var generation = 0
        var stream: SCStream?
    }
    private let captureLock = NSLock()
    private var captureState = CaptureState()
    private let queue = DispatchQueue(label: "window.capture")
    private var observing = false
    /// A window has been chosen and its stream is still being started. The
    /// cancel that follows a choice can arrive before the stream exists, so
    /// `stream` alone does not tell a real cancel from that one.
    private var starting = false

    var shouldProcess: (() -> Bool)?
    var onFrame: ((ImageBuffer) -> Void)?
    /// Called when the capture ends on its own: the window closed, or the
    /// stream failed. The stream cannot be restarted, so the app picks again.
    var onStop: ((String) -> Void)?
    /// Called when the picker closes with nothing chosen, so the source
    /// selection can go back to what it was.
    var onCancel: (() -> Void)?
    /// Called once a capture is running.
    var onStart: (() -> Void)?

    // MARK: Choosing

    /// Opens macOS's window picker.
    func presentPicker() {
        let picker = SCContentSharingPicker.shared
        if !observing {
            picker.add(self)
            observing = true
        }
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow]
        picker.defaultConfiguration = configuration
        picker.isActive = true
        picker.present()
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        starting = true
        Task { await capture(filter) }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        // The picker reports a cancel after a successful choice too. Acting on
        // that would tear down the capture that just started and send the app
        // back to the camera, which is a restart on the main thread.
        let streamIdle: Bool = captureLock.withLock { captureState.stream == nil }
        guard streamIdle, !starting else { return }
        onCancel?()
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        onStop?(describe(error))
    }

    // MARK: Capturing

    func capture(_ filter: SCContentFilter) async {
        stop()
        defer { starting = false }
        let generation: Int = captureLock.withLock {
            captureState.generation += 1
            return captureState.generation
        }
        let configuration = SCStreamConfiguration()
        // contentRect is in points; the stream wants pixels.
        let pixels = CGSize(width: filter.contentRect.width * CGFloat(filter.pointPixelScale),
                            height: filter.contentRect.height * CGFloat(filter.pointPixelScale))
        let scale = min(1.0, CGFloat(Self.longestSide) / max(pixels.width, pixels.height))
        configuration.width = max(2, Int(pixels.width * scale))
        configuration.height = max(2, Int(pixels.height * scale))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        // The swap costs about ten frame intervals. A deep queue would only
        // hold frames that are stale by the time they are read.
        configuration.queueDepth = 3
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            // Adopted before the start, so a newer capture's stop can reach
            // this stream while the start is still pending. A capture that has
            // been superseded is never adopted at all: its stream stays
            // unstarted and is simply released.
            let adopted: Bool = captureLock.withLock {
                guard captureState.generation == generation else { return false }
                captureState.stream = stream
                return true
            }
            guard adopted else { return }
            try await stream.startCapture()
            let stillCurrent: Bool = captureLock.withLock {
                captureState.generation == generation
            }
            guard stillCurrent else { return }
            onStart?()
        } catch {
            let abandoned = clearAdopted(stream)
            let current: Bool = captureLock.withLock {
                captureState.generation == generation
            }
            guard abandoned, current else { return }
            onStop?(describe(error))
        }
    }

    /// Starts on a window matched by a piece of its title, for YR_WINDOW.
    ///
    /// The picker needs a click, so this is the only way a capture can be
    /// driven from a script. It is not reachable from the interface.
    func start(matching wanted: String) async throws {
        let windows: [CapturableWindow]
        do {
            windows = try await Self.available()
        } catch {
            throw NSError(domain: "WindowSource", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: describe(error)])
        }
        guard let match = windows.first(where: {
            $0.label.localizedCaseInsensitiveContains(wanted)
        }) else {
            throw NSError(domain: "WindowSource", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "no window matching \(wanted)"
            ])
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == match.id }) else {
            throw NSError(domain: "WindowSource", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "status.windowGone")
            ])
        }
        await capture(SCContentFilter(desktopIndependentWindow: window))
    }

    /// Lists the windows worth matching against.
    ///
    /// Throws when screen recording permission is missing, which is how
    /// ScreenCaptureKit reports it: there is no separate authorisation call.
    static func available() async throws -> [CapturableWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        return content.windows
            .filter { window in
                // Capturing Yirong's own window would feed the preview back
                // into itself. Untitled and tiny windows are the toolbars and
                // panels nobody means to pick.
                window.owningApplication?.bundleIdentifier != ownBundle
                    && !(window.title ?? "").isEmpty
                    && window.frame.width >= 120 && window.frame.height >= 120
            }
            .map {
                CapturableWindow(id: $0.windowID,
                                 application: $0.owningApplication?.applicationName ?? "",
                                 title: $0.title ?? "")
            }
            .sorted { ($0.application, $0.title) < ($1.application, $1.title) }
    }

    /// Turns ScreenCaptureKit's own wording into something a user can act on.
    ///
    /// Its refusal message names TCC and lists three capture kinds, which says
    /// nothing about what to do next.
    private func describe(_ error: Error) -> String {
        let failure = error as NSError
        guard failure.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain",
              failure.code == -3801
        else { return error.localizedDescription }
        return String(localized: "status.screenDenied")
    }

    func stop() {
        let stream: SCStream? = captureLock.withLock {
            let stream = captureState.stream
            captureState.stream = nil
            return stream
        }
        guard let stream else { return }
        Task { try? await stream.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        // Everything that can reject the frame comes before the claim. An idle
        // frame that claimed the pipeline and then returned would never give
        // the claim back, and the preview would stop for good.
        guard type == .screen, CMSampleBufferDataIsReady(sampleBuffer), isDirty(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard shouldProcess?() ?? true else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let buffer = ImageBuffer(pixelBuffer: pixelBuffer) else {
            return
        }
        onFrame?(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // A stream that has already been replaced must not clear its successor:
        // stop() would then find nothing to stop and the new capture would run
        // on with no way to reach it.
        guard clearAdopted(stream) else { return }
        onStop?(describe(error))
    }

    /// Clears the adopted stream when it is still this one. Returns true when
    /// it was, so the caller only reports a failure it actually caused.
    private func clearAdopted(_ stream: SCStream) -> Bool {
        captureLock.lock()
        defer { captureLock.unlock() }
        guard captureState.stream === stream else { return false }
        captureState.stream = nil
        return true
    }

    /// Reads the frame's status out of its attachments.
    ///
    /// ScreenCaptureKit sends idle and blank frames too, and swapping those
    /// would burn the whole budget re-running detection on a frame identical to
    /// the last one.
    private func isDirty(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return false }
        return status == .complete
    }
}
