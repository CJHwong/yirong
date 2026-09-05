import Foundation
import FaceSwapKit

/// Replays a directory of images as if it were a camera.
///
/// Profiling the real app needs a face in front of the lens, a granted camera
/// permission and someone to sit still. This needs a folder. It drives the same
/// claim protocol, the same work queue and the same preview path as a camera,
/// so what it measures is the app rather than the pipeline in isolation.
///
/// Set `YR_FRAMES` to a directory of images. Frames repeat in name order.
final class ReplaySource: FrameSource {
    var shouldProcess: (() -> Bool)?
    var onFrame: ((ImageBuffer) -> Void)?
    var didDiscard: (() -> Void)?
    private(set) var lastConversionMilliseconds: Double = 0

    private let frames: [ImageBuffer]
    private let queue = DispatchQueue(label: "replay.source", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var next = 0

    /// Nil when the directory holds nothing readable, so a caller can report
    /// that rather than run a source that never delivers.
    init?(directory: String, framesPerSecond: Int = 30) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { ["png", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
        frames = names.compactMap {
            ImageIOHelper.load(URL(fileURLWithPath: directory).appendingPathComponent($0))
        }
        guard !frames.isEmpty else { return nil }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(1000 / max(framesPerSecond, 1)))
        timer.setEventHandler { [weak self] in self?.deliver() }
        self.timer = timer
        timer.resume()
    }

    private func deliver() {
        // The claim comes after nothing can reject the frame, matching what a
        // real source has to do: a claim taken and not released stops the
        // pipeline for good.
        guard shouldProcess?() ?? true else { return }
        let frame = frames[next % frames.count]
        next += 1
        lastConversionMilliseconds = 0
        onFrame?(frame)
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}
