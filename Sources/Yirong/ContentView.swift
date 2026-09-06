import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import FaceSwapKit

struct ContentView: View {
    @StateObject private var engine = SwapEngine()
    @StateObject private var gallery = FaceGallery()
    @StateObject private var setup = ModelSetup(directory: ModelLocator.directory)
    @StateObject private var export = ExportController()
    @StateObject private var recorder = Recorder()
    @StateObject private var lookWindow = LookWindowController()
    @State private var camera = CameraController()
    @State private var window = WindowSource()
    /// Set by YR_FRAMES. Held so the timer keeps running.
    @State private var replay: ReplaySource?
    @State private var devices: [AVCaptureDevice] = []
    @State private var selectedSource: FrameSourceID = .none
    /// What to go back to when the window picker is dismissed with nothing
    /// chosen. Without it, cancelling would leave the picker showing a window
    /// that is not running.
    @State private var sourceBeforePicker: FrameSourceID = .none
    /// Whether a window capture is running, which is all the app knows about
    /// the choice: macOS's picker keeps the window to itself.
    @State private var capturingWindow = false
    @State private var sourceError: String?
    @State private var showInspector = true
    @State private var language = AppLanguage.current
    @State private var asksLanguageRestart = false
    /// Seconds left before the shutter, or nil when not counting down.
    @State private var countdown: Int?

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
    private var mirroring: Bool { engine.mirrorPreview && selectedSource.isCamera }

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
                    .resizable()
                    .aspectRatio(contentMode: .fit)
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

    // MARK: Inspector

    /// The inspector.
    ///
    /// Ordered the way the work goes: where the video comes from, whose face
    /// goes on, which swapper does it, then how it should look, then what to do
    /// when it goes wrong, then what it costs. Every row carries a tooltip,
    /// because none of these names explains itself on sight.
    private var settings: some View {
        Form {
            Section("Video") {
                Picker("Source", selection: $selectedSource) {
                    ForEach(devices, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(FrameSourceID.camera(device.uniqueID))
                    }
                    Divider()
                    Text(capturingWindow ? "Window" : "Choose Window\u{2026}")
                        .tag(FrameSourceID.window)
                }
                .onChange(of: selectedSource) { previous, source in
                    sourceBeforePicker = previous
                    capture(source)
                }
                .help("Where the frames come from: a camera, or another app's window. Choosing a window opens the macOS picker.")

                // A mirrored window is a window with backwards text in it.
                if selectedSource.isCamera {
                    Toggle("Mirror preview", isOn: $engine.mirrorPreview)
                        .help("Shows the preview the way a mirror would. Recordings and exports keep the camera's own orientation.")
                }
            }

            Section("Source Face") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                    // Ahead of the faces, because an empty-looking gallery is
                    // exactly when someone needs them and the toolbar is the
                    // last place they look.
                    actionTile("photo.badge.plus",
                               "Add a face from a photo on disk (\u{2318}O)",
                               action: chooseSource)
                    actionTile("camera",
                               "Take a face with the camera, after counting down from three (\u{2318}\u{21E7}P)",
                               action: takePhoto)
                        .disabled(engine.previewImage == nil || countdown != nil)
                    actionTile("sparkles", "Create a facial look with Gemini or ChatGPT",
                               action: showLookGuide)
                    ForEach(gallery.faces) { face in
                        faceTile(face)
                    }
                }
                .padding(.vertical, 2)
                .help("Choose a face, add a photo, take a photo, or create a facial look.")
                if let problem = gallery.lastError {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                        .lineLimit(3)
                }
            }

            Section("Swap") {
                Picker("Swapper", selection: $engine.modelID) {
                    ForEach(SwapModelSpec.all) { spec in
                        Text(spec.isInstalled(in: ModelLocator.directory)
                             ? spec.displayName
                             : "\(spec.displayName) (not installed)")
                            .tag(spec.id)
                    }
                }
                .help("The model that does the swap. They differ in likeness, in how they handle a turned head, and in speed.")
                if let note = SwapModelSpec.all.first(where: { $0.id == engine.modelID })?.licenceNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Swap every face in view", isOn: $engine.allFaces)
                    .help("Swaps everyone in the frame instead of the largest face alone. Each extra face costs another full swap.")
                LabeledContent("Strength") {
                    Slider(value: $engine.opacity, in: 0...1)
                }
                .help("How far to go towards the new face. Below full strength the real face shows through.")
            }

            Section("Realism") {
                Toggle("Keep the real mouth", isOn: $engine.mouthMask)
                    .help("Leaves your own mouth in place so speech matches the sound. Costs about 7 ms a frame.")
                if engine.mouthMask {
                    LabeledContent("Mouth area") {
                        Slider(value: $engine.mouthMaskSize, in: 0.2...2)
                    }
                    .help("How much around the mouth to keep. Raise it if the chin or the teeth look wrong.")
                }
                Toggle("Keep hands and objects in front", isOn: $engine.occlusionMask)
                    .help("Detects what is in front of the face, such as a hand, and leaves it on top instead of swapping over it. Costs about 28 ms a frame.")
                if engine.occlusionMask && !engine.occluderReady {
                    Text("Loading occluder\u{2026}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Match lighting") {
                    Slider(value: $engine.colourMatch, in: 0...1)
                }
                .help("Shifts the new face towards the lighting of the one it replaces. Usually subtle: the swapper already sees the target.")
                LabeledContent("Sharpen") {
                    Slider(value: $engine.sharpness, in: 0...1.5)
                }
                .help("The swap comes out of a small square and is enlarged, which softens it. This puts the detail back.")
            }

            Section("Stability") {
                Toggle("Pause when the swap slips", isOn: $engine.skipPoorFaces)
                    .help("Holds the picture when the face turns too far, or changes shape abruptly enough that the swap would slide off and show the real face.")
                Toggle("Hold the last frame when the face is lost", isOn: $engine.holdOnLostFace)
                    .help("Keeps showing the last good swap for as long as no face is found, rather than revealing the real one. Turn it off to see the video as it is.")
            }

            Section("Performance") {
                LabeledContent("Frame rate") {
                    Text("\(engine.framesPerSecond, format: .number.precision(.fractionLength(1))) fps")
                        .font(.system(.body, design: .monospaced))
                }
                .help("Finished frames a second, measured over the last few seconds.")
                Toggle("Fast face tracking", isOn: $engine.fastDetect)
                    .help("Finds the face every third frame and reuses its position in between. Saves about 15 ms a frame, and the swap trails quick movement a little.")
                LabeledContent("Find the face", value: milliseconds(engine.lastTimings.detectMilliseconds))
                    .help("Time spent locating the face and its landmarks.")
                LabeledContent("Swap", value: milliseconds(engine.lastTimings.swapMilliseconds))
                    .help("Time spent in the swapper itself. The largest cost, and the one the model choice changes.")
                LabeledContent("Blend", value: milliseconds(engine.lastTimings.compositeMilliseconds))
                    .help("Time spent putting the new face back into the frame and softening its edge.")
                LabeledContent("Occlusion", value: milliseconds(engine.lastTimings.occlusionMilliseconds))
                    .help("Time spent working out what is in front of the face. Zero when that is off.")
                LabeledContent("Face quality") {
                    Text("\(engine.lastTimings.faceQuality, format: .number.precision(.fractionLength(2)))")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(engine.lastTimings.faceQuality < 0.3 ? Color.orange : Color.secondary)
                }
                .help("How square-on the face is, from 0 to 1. Under 0.30 turns orange, and is where a swap starts to slip.")
            }

            Section("Language") {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { choice in
                        Text(verbatim: choice.pickerTitle).tag(choice)
                    }
                }
                .help("Switches the interface and the generated prompts. Takes effect after a restart.")
                .onChange(of: language) { _, choice in
                    guard choice != AppLanguage.current else { return }
                    asksLanguageRestart = true
                }
                .confirmationDialog("Restart to apply the language",
                                    isPresented: $asksLanguageRestart, titleVisibility: .visible) {
                    Button("Restart Now") {
                        AppLanguage.current = language
                        AppLanguage.relaunch()
                    }
                    Button("Later", role: .cancel) { language = AppLanguage.current }
                } message: {
                    Text("The language switches when Yirong starts again.")
                }
            }
        }
        .formStyle(.grouped)
    }

    /// A tile that adds a face rather than choosing one. Dashed and untinted,
    /// so it reads as a slot to fill and never as a face that is selected.
    private func actionTile(_ symbol: String, _ title: LocalizedStringKey,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 62, height: 62)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.secondary.opacity(0.35),
                                      style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
        }
        .buttonStyle(.plain)
        .help(title)
    }

    /// One thumbnail. The selected face carries an accent border, and the
    /// bundled one cannot be deleted, since the gallery seeds it again anyway.
    private func faceTile(_ face: FaceGallery.Face) -> some View {
        Button {
            gallery.select(face.id)
            engine.setSource(url: face.url)
        } label: {
            Group {
                if let thumbnail = face.thumbnail {
                    Image(nsImage: thumbnail).resizable()
                } else {
                    Image(systemName: "person.crop.square").resizable().scaledToFit().padding(12)
                }
            }
            .frame(width: 62, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(gallery.selectedID == face.id ? Color.accentColor : Color.secondary.opacity(0.25),
                                  lineWidth: gallery.selectedID == face.id ? 2.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .help(face.name)
        .contextMenu {
            Button("Remove", role: .destructive) { gallery.remove(face) }
        }
    }

    private func milliseconds(_ value: Double) -> String {
        value > 0 ? String(format: "%.0f ms", value) : "–"
    }

    private var recordingTime: String {
        let seconds = Int(recorder.duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func toggleRecording() {
        guard let image = engine.previewImage else { return }
        recorder.toggle(width: image.width, height: image.height)
    }

    // MARK: Export

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Video").font(.headline)

            switch export.state {
            case .running(let frames, let total, let perFrame):
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: Double(frames), total: Double(max(total, 1)))
                    Text(verbatim: "\(frames)/\(total) · \(Int(perFrame)) ms per frame")
                        .font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                    if perFrame > 0, total > frames {
                        Text(remaining(frames: total - frames, perFrame: perFrame))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .preparing:
                ProgressView().frame(maxWidth: .infinity)
            case .finished(let url):
                Label(url.lastPathComponent, systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            case .failed(let reason):
                Text(reason).font(.caption).foregroundStyle(Color.red).lineLimit(4)
            case .idle:
                Form {
                    Picker("Model", selection: $export.settings.modelID) {
                        ForEach(SwapModelSpec.all) { Text($0.displayName).tag($0.id) }
                    }
                    Toggle("Restore detail (slow)", isOn: $export.settings.enhance)
                        .help("Runs GFPGAN over every frame. Far too slow for the live preview, but worth it for a file.")
                    Toggle("Respect occlusion", isOn: $export.settings.occlusion)
                    Toggle("Keep original mouth", isOn: $export.settings.mouthMask)
                    Toggle("Swap every face", isOn: $export.settings.allFaces)
                }
                .formStyle(.grouped)
                Text("export.note").font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                if export.isRunning {
                    Button("Cancel") { export.cancel() }
                } else {
                    Button("Close") { export.isPresented = false; export.state = .idle }
                    Button("Choose Video…") { chooseVideo() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!engine.sourceLoaded)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func remaining(frames: Int, perFrame: Double) -> String {
        let seconds = Int(Double(frames) * perFrame / 1000)
        let minutes = seconds / 60
        return minutes > 0
            ? String(format: String(localized: "export.remainingMinutes"), minutes, seconds % 60)
            : String(format: String(localized: "export.remainingSeconds"), seconds)
    }

    private func chooseVideo() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.movie]
        open.message = String(localized: "export.chooseInput")
        guard open.runModal() == .OK, let input = open.url else { return }

        let save = NSSavePanel()
        save.allowedContentTypes = [.quickTimeMovie]
        save.nameFieldStringValue = input.deletingPathExtension().lastPathComponent + " swapped.mov"
        save.message = String(localized: "export.chooseOutput")
        guard save.runModal() == .OK, let output = save.url else { return }

        export.run(source: input, destination: output,
                   modelsDirectory: ModelLocator.directory,
                   sourceFace: gallery.selected?.url)
    }

    // MARK: Wiring

    private func start() {
        engine.loadModels(from: ModelLocator.directory)
        if let model = ProcessInfo.processInfo.environment["YR_MODEL"],
           SwapModelSpec.all.contains(where: { $0.id == model }) {
            engine.modelID = model
        }
        // The gallery always holds at least the bundled face, so the preview
        // does something the moment it starts.
        if let preset = ProcessInfo.processInfo.environment["YR_SOURCE"] {
            engine.setSource(url: URL(fileURLWithPath: preset))
        } else if let face = gallery.selected {
            engine.setSource(url: face.url)
        }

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
    private func startTestWindow(matching wanted: String) async {
        do {
            try await window.start(matching: wanted)
        } catch {
            sourceError = error.localizedDescription
        }
    }

    /// Starts the chosen source, and stops whichever one was running.
    private func capture(_ source: FrameSourceID) {
        guard !lookWindow.isVisible else {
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
    private func takePhoto() {
        guard countdown == nil, !lookWindow.isVisible else { return }
        gallery.lastError = nil
        let wasSwapping = engine.swapEnabled
        engine.swapEnabled = false

        Task {
            for remaining in stride(from: 3, through: 1, by: -1) {
                countdown = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            countdown = nil
            capture(restoringSwapTo: wasSwapping)
        }
    }

    private func capture(restoringSwapTo wasSwapping: Bool) {
        let tracing = ProcessInfo.processInfo.environment["YR_TRACE"] == "1"
        guard let photo = engine.capturePhoto(mirrored: mirroring) else {
            engine.swapEnabled = wasSwapping
            if tracing { FileHandle.standardError.write("trace-photo no frame available\n".data(using: .utf8)!) }
            return
        }
        if tracing {
            FileHandle.standardError.write("trace-photo captured \(photo.width)x\(photo.height)\n".data(using: .utf8)!)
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
                if tracing { FileHandle.standardError.write("trace-photo discarded, no face in it\n".data(using: .utf8)!) }
                gallery.lastError = String(localized: "gallery.photoNoFace")
                gallery.remove(added)
                gallery.select(previous)
                if let restored = gallery.selected { engine.setSource(url: restored.url) }
            }
            engine.swapEnabled = wasSwapping
        }
    }

    private func updateLookCamera() {
        if case .camera(let deviceID) = selectedSource {
            lookWindow.cameraDevice = devices.first { $0.uniqueID == deviceID }
        } else {
            lookWindow.cameraDevice = devices.first
        }
        lookWindow.mirrorPhoto = engine.mirrorPreview
    }

    private func showLookGuide() {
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

    private func chooseSource() {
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
