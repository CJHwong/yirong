import Foundation
import Combine
import FaceSwapKit

/// Fetches the models the first time the app runs.
///
/// They are not shipped inside the app: most are non-commercial or
/// research-only, and one was withdrawn from public release by its authors.
/// Downloading them here means each is obtained from whoever published it,
/// under that publisher's terms.
@MainActor
final class ModelSetup: ObservableObject {
    enum Phase: Equatable {
        case checking
        case ready
        case downloading(what: String, licence: String, step: Int, of: Int, fraction: Double?, megabytes: Int)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .checking
    /// True once the required models are present, whatever the optional ones
    /// are doing, so the preview can start.
    @Published private(set) var canStart = false
    /// True once the occluder, landmarks, second swapper and enhancer are in.
    @Published private(set) var optionalsReady = false
    /// Set when one of those could not be fetched.
    @Published private(set) var optionalProblem: String?

    private let directory: URL
    private var started = false

    init(directory: URL) {
        self.directory = directory
    }

    func begin() {
        guard !started else { return }
        started = true

        // A model prepared a different way gets a different name, so the old
        // file is 67MB nothing reads. Removing it here rather than after the
        // replacement arrives costs nothing: the feature is already waiting on
        // the new name either way.
        ModelCatalog.removeSuperseded(in: directory)

        if ModelCatalog.missing(in: directory, requiredOnly: true).isEmpty {
            canStart = true
            phase = .ready
            fetchOptionalInBackground()
            return
        }

        Task { await fetchRequired() }
    }

    private func fetchRequired() async {
        let installer = ModelInstaller(directory: directory)
        do {
            try await installer.install(requiredOnly: true) { [weak self] progress in
                Task { @MainActor in
                    self?.phase = .downloading(
                        what: progress.entry, licence: progress.licence,
                        step: progress.completed + 1, of: progress.total,
                        fraction: progress.fraction, megabytes: progress.megabytes)
                }
            }
            canStart = true
            phase = .ready
            fetchOptionalInBackground()
        } catch {
            phase = .failed("\(error)")
        }
    }

    /// The occluder, the landmark model, the second swapper and the enhancer all
    /// arrive after the preview is already running.
    ///
    /// A failure here is not fatal, since the features they serve simply stay
    /// unavailable, but it is still reported: swallowing it would leave a
    /// permanently missing feature with nothing to explain it.
    private func fetchOptionalInBackground() {
        let directory = self.directory
        Task.detached(priority: .utility) {
            let installer = ModelInstaller(directory: directory)
            var problem: String?
            do {
                try await installer.install(requiredOnly: false) { _ in }
            } catch {
                problem = "\(error)"
            }
            let outcome = problem
            await MainActor.run { [weak self] in
                if let outcome { self?.optionalProblem = outcome }
                else { self?.optionalsReady = true }
            }
        }
    }

    var totalRequiredMegabytes: Int {
        ModelCatalog.downloads(for: ModelCatalog.missing(in: directory, requiredOnly: true))
            .reduce(0) { $0 + (ModelCatalog.megabytes[$1.absoluteString] ?? 0) }
    }
}
