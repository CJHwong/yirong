import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import FaceSwapKit

struct ContentView: View {
    @StateObject var engine = SwapEngine()
    @StateObject var gallery = FaceGallery()
    @StateObject var setup = ModelSetup(directory: ModelLocator.directory)
    @StateObject var export = ExportController()
    @StateObject var recorder = Recorder()
    @StateObject var lookWindow = LookWindowController()
    @State var camera = CameraController()
    @State var window = WindowSource()
    /// Set by YR_FRAMES. Held so the timer keeps running.
    @State var replay: ReplaySource?
    @State var devices: [AVCaptureDevice] = []
    @State var selectedSource: FrameSourceID = .none
    /// What to go back to when the window picker is dismissed with nothing
    /// chosen. Without it, cancelling would leave the picker showing a window
    /// that is not running.
    @State var sourceBeforePicker: FrameSourceID = .none
    /// Whether a window capture is running, which is all the app knows about
    /// the choice: macOS's picker keeps the window to itself.
    @State var capturingWindow = false
    @State var sourceError: String?
    @State var showInspector = true
    @State var language = AppLanguage.current
    @State var asksLanguageRestart = false
    /// Seconds left before the shutter, or nil when not counting down.
    @State var countdown: Int?
    @State var countdownTask: Task<Void, Never>?

    var body: some View {
        Group {
            if setup.canStart { preview } else { setupView }
        }
            .toolbar { toolbarContent }
            .inspector(isPresented: $showInspector) {
                settings
                    .inspectorColumnWidth(min: 240, ideal: 280, max: 340)
            }
            .navigationTitle("易容 Yirong")
            .navigationSubtitle(subtitle)
            .frame(minWidth: 760, minHeight: 520)
            .frame(idealWidth: 1180, idealHeight: 760)
            .onAppear {
                setup.begin()
                if setup.canStart { start() }
            }
            .onChange(of: setup.canStart) { _, ready in
                if ready { start() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .chooseSourceFace)) { _ in
                chooseSource()
            }
            .onReceive(NotificationCenter.default.publisher(for: .takePhoto)) { _ in
                takePhoto()
            }
            .onReceive(NotificationCenter.default.publisher(for: .createLook)) { _ in
                showLookGuide()
            }
            .onChange(of: selectedSource) { _, _ in updateLookCamera() }
            .onChange(of: engine.mirrorPreview) { _, _ in updateLookCamera() }
            .onReceive(NotificationCenter.default.publisher(for: .exportVideo)) { _ in
                export.isPresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleRecording)) { _ in
                toggleRecording()
            }
            .onChange(of: engine.previewImage) { _, image in
                if let image, recorder.isRecording { recorder.append(image) }
            }
            .sheet(isPresented: $export.isPresented) { exportSheet }
    }

    /// Whether the preview is flipped. A mirrored window is a window with
    /// backwards text in it, and its toggle is hidden, so the camera's own
    /// setting must not carry over to a window capture.
    var mirroring: Bool { engine.mirrorPreview && selectedSource.isCamera }

    /// Kept short. The window subtitle truncates, and per-stage timings already
    /// live in the inspector, so this carries only what stays useful at a glance.
    private var subtitle: String {
        if lookWindow.isVisible { return String(localized: "Preview paused while Create a Look is open") }
        if let sourceError { return sourceError }
        if let problem = recorder.lastError { return problem }
        guard engine.sourceLoaded else { return String(localized: "status.noSourceFace") }
        let model = SwapModelSpec.all.first { $0.id == engine.modelID }?.displayName ?? engine.modelID
        return String(format: "%@ · %.1f fps", model, engine.framesPerSecond)
    }

    /// Shown until the models needed for a first swap are in place.
    private var setupView: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("Getting the models")
                .font(.title3)

            switch setup.phase {
            case .downloading(let what, let licence, let step, let total, let fraction, let megabytes):
                VStack(spacing: 6) {
                    Text(what).font(.callout)
                    if let fraction {
                        ProgressView(value: fraction).frame(width: 320)
                    } else {
                        ProgressView().frame(width: 320)
                    }
                    Text(verbatim: "\(step)/\(total) · \(megabytes) MB")
                        .font(.caption).foregroundStyle(.secondary)
                    if !licence.isEmpty {
                        Text(licence).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            case .failed(let reason):
                Text(reason)
                    .font(.caption).foregroundStyle(Color.red)
                    .multilineTextAlignment(.center).frame(maxWidth: 360)
            default:
                ProgressView().frame(width: 320)
            }

            Text("models.note")
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: Preview

    private var preview: some View {
        ZStack {
            // Matching the window's background rather than pure black keeps the
            // letterbox from reading as a fault when the aspects differ.
            Rectangle().fill(Color(nsColor: .windowBackgroundColor))
            if let image = engine.previewImage {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable().scaledToFit()
                    .scaleEffect(x: mirroring ? -1 : 1, y: 1)
                    .overlay {
                        if let countdown {
                            ZStack {
                                Circle()
                                    .fill(.black.opacity(0.45))
                                    .frame(width: 132, height: 132)
                                Text("\(countdown)")
                                    .font(.system(size: 78, weight: .light, design: .rounded))
                                    .foregroundStyle(.white)
                                    .contentTransition(.numericText(countsDown: true))
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: countdown)
                    .overlay(alignment: .topTrailing) {
                        if recorder.isRecording {
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 9, height: 9)
                                Text(recordingTime).monospacedDigit()
                            }
                            .font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .padding(10)
                        }
                    }
                    .overlay(alignment: .top) {
                        if engine.holdingFrame {
                            Label(engine.holdReason, systemImage: "pause.circle")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.top, 10)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.15), value: engine.holdingFrame)
            } else {
                ContentUnavailableView {
                    Label(sourceError == nil ? "Waiting for Video" : "No Video",
                          systemImage: sourceError == nil ? "video" : "video.slash")
                } description: {
                    Text(sourceError ?? "The preview will appear once the video starts.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Nothing takes the navigation placement: a wide control there crowds
        // the window buttons. The camera belongs in the inspector anyway, since
        // it is picked once rather than adjusted.
        ToolbarItemGroup {
            // Adding a face lives in the gallery, next to the faces it joins.
            // The menu keeps the shortcuts.
            Toggle(isOn: $engine.swapEnabled) {
                Label(engine.swapEnabled ? "Swapping" : "Swap Off",
                      systemImage: engine.swapEnabled ? "person.fill.checkmark" : "person.slash")
            }
            .disabled(!engine.sourceLoaded)
            .help(engine.sourceLoaded ? "Turn face swapping on or off" : "Choose a source face first")
        }

        ToolbarItem {
            Button(action: toggleRecording) {
                Label(recorder.isRecording ? "Stop Recording" : "Record",
                      systemImage: recorder.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .disabled(engine.previewImage == nil)
            .help(recorder.isRecording
                  ? "Stop recording and choose where to save it (\u{2318}R)"
                  : "Record the preview to a file (\u{2318}R)")
        }

        ToolbarItem {
            Button {
                showInspector.toggle()
            } label: {
                Label("Options", systemImage: "sidebar.trailing")
            }
            .help("Show or hide options")
        }
    }

}

extension Notification.Name {
    static let chooseSourceFace = Notification.Name("chooseSourceFace")
    static let takePhoto = Notification.Name("takePhoto")
    static let createLook = Notification.Name("createLook")
    static let exportVideo = Notification.Name("exportVideo")
    static let toggleRecording = Notification.Name("toggleRecording")
}

/// Finds the models.
///
/// The full set runs to several gigabytes, so they are not copied into the app.
/// Application Support is checked first: Scripts/make-app.sh points it at the
/// working tree, and a distributed build can hold real files there instead.
enum ModelLocator {
    static let applicationSupport = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Yirong/Models")

    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["YR_MODELS"] {
            return URL(fileURLWithPath: override)
        }
        for candidate in [applicationSupport, Bundle.main.resourceURL?.appendingPathComponent("Models")] {
            guard let candidate else { continue }
            if FileManager.default.fileExists(
                atPath: candidate.appendingPathComponent("emap.bin").path) {
                return candidate
            }
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Models")
    }
}
