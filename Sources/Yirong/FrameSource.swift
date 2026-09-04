import CoreGraphics
import FaceSwapKit

/// Somewhere frames come from: a camera, or another application's window.
///
/// Both kinds deliver BGRA frames on their own queue and drop what they cannot
/// keep up with. A swap costs about ten frame intervals, so a source that
/// queued instead of dropping would grow its latency without bound.
protocol FrameSource: AnyObject {
    /// Asked before any pixel copying. Returning false discards the frame at
    /// its cheapest point.
    var shouldProcess: (() -> Bool)? { get set }
    var onFrame: ((ImageBuffer) -> Void)? { get set }
    /// Called when a frame claimed through `shouldProcess` is dropped before it
    /// reaches `onFrame`. The claim has to be given back, or the pipeline stays
    /// marked busy and never processes another frame.
    var didDiscard: (() -> Void)? { get set }
    /// Milliseconds spent turning the last frame into an ImageBuffer.
    var lastConversionMilliseconds: Double { get }
    func stop()
}

/// Which source the app is showing.
///
/// A camera is identified by its unique ID, which survives a relaunch. A
/// window carries no identifier: macOS's picker holds the choice, and the app
/// only knows a capture is running.
enum FrameSourceID: Hashable {
    case none
    case camera(String)
    case window

    var isCamera: Bool {
        if case .camera = self { return true }
        return false
    }
}
