import SwiftUI
import UniformTypeIdentifiers

struct LookGuideView: View {
    @ObservedObject var draft: LookDraft
    let capture: () -> NSImage?
    let startCamera: () -> Void
    let stopCamera: () -> Void
    let save: (NSImage, String) -> String?
    let close: () -> Void
    @State private var preview: NSImage?
    @State private var livePreview = false
    @State private var editingPrompt = false
    @State private var dropTargeted = false
    private let previewClock = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            if draft.stage == .photo || draft.stage == .importImage {
                Color.black.ignoresSafeArea()
            } else {
                Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            }
            switch draft.stage {
            case .photo, .importImage: workspace
            case .style: styleBoard
            case .send: sendBoard
            }
            VStack(spacing: 0) {
                header
                Spacer()
                controlBars
            }
            helpButton
            lastPhotoThumbnail
        }
        .frame(minWidth: 960, minHeight: 620)
        .onAppear {
            livePreview = draft.cameraActive
        }
        .onReceive(previewClock) { _ in
            guard draft.stage == .photo, draft.cameraActive else { return }
            preview = capture()
        }
        .onChange(of: draft.style) { _, _ in draft.updatePrompt() }
        .onChange(of: draft.intensity) { _, _ in draft.updatePrompt() }
        .onChange(of: draft.prompt) { _, _ in draft.promptCopied = false }
        .onChange(of: draft.source) { _, _ in livePreview = false }
        .onChange(of: draft.cameraActive) { _, active in livePreview = active }
        .onChange(of: draft.stage) { _, stage in
            draft.cancelCapture()
            livePreview = false
            stopCamera()
            draft.error = nil
            draft.notice = nil
            if stage == .importImage { pasteClipboardQuietly() }
        }
        .sheet(isPresented: $editingPrompt) { promptEditor }
        .sheet(isPresented: $draft.showingHelp) { guideHelp }
    }

    // MARK: Workspace

    private var shownImage: NSImage? {
        if draft.stage == .importImage { return draft.result }
        if !livePreview { return draft.source }
        return preview ?? draft.source
    }

    private var workspace: some View {
        ZStack {
            if let image = shownImage {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(draft.stage == .importImage ? "Generated image preview" : "Original photo preview")
            } else {
                emptyState
            }
            if let countdown = draft.countdown {
                Text(countdown.formatted()).font(.system(size: 64, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).shadow(radius: 8)
                    .accessibilityLabel(String(format: String(localized: "Photo in %d"), countdown))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
        }
        .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $dropTargeted) { providers in
            guard draft.stage == .importImage else { return false }
            return importDrop(providers)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: draft.stage == .importImage ? "photo.badge.arrow.down" : "person.crop.rectangle")
                .font(.system(size: 40, weight: .light))
            Text(draft.stage == .importImage ? "Drop your generated image here" : "Choose a photo or start the camera")
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.7))
    }

    // MARK: Style board

    private var styleBoard: some View {
        VStack(spacing: 24) {
            LookSegmentedPicker(choices: LookCategory.allCases, title: { $0.title },
                                label: String(localized: "Style group"), selection: Binding(
                                    get: { draft.style.category },
                                    set: { selection in
                                        guard draft.style.category != selection,
                                              let first = LookStyle.allCases.first(where: { $0.category == selection }) else { return }
                                        draft.style = first
                                    }))
                .frame(width: 360, height: 32)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(190), spacing: 14), count: 4)) {
                ForEach(visibleStyles) { style in
                    styleCard(style)
                }
            }
            LookSegmentedPicker(choices: LookIntensity.allCases, title: { $0.title },
                                label: String(localized: "Intensity"), selection: $draft.intensity)
                .frame(width: 360, height: 32)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func styleCard(_ style: LookStyle) -> some View {
        let selected = draft.style == style
        return Button {
            draft.style = style
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                LookPalette(style: style)
                Text(style.title).fontWeight(.medium)
                Text(style.detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 190, height: 110, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor),
                              lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var visibleStyles: [LookStyle] {
        LookStyle.allCases.filter { $0.category == draft.style.category }
    }

    // MARK: Send board

    private var sendBoard: some View {
        VStack(spacing: 20) {
            sendStep(number: 1, done: draft.photoCopied, active: true) {
                Button(draft.photoCopied ? "Copy Photo Again" : "Copy Photo") { draft.copyPhoto() }
                    .modifier(LookButtonStyle(prominent: !draft.photoCopied))
                    .disabled(draft.source == nil)
            }
            Divider()
            sendStep(number: 2, done: draft.chatOpened, active: draft.photoCopied) {
                HStack(spacing: 16) {
                    Text("Paste your photo into a new chat.")
                    Menu("Open Chat") {
                        Button("Open ChatGPT") { openService("https://chatgpt.com/") }
                        Button("Open Gemini") { openService("https://gemini.google.com/") }
                    }
                    .fixedSize()
                }
            }
            Divider()
            sendStep(number: 3, done: draft.promptCopied, active: draft.chatOpened) {
                HStack(spacing: 16) {
                    Button(draft.promptCopied ? "Copy Prompt Again" : "Copy Prompt") { draft.copyPrompt() }
                        .modifier(LookButtonStyle(prominent: true))
                        .disabled(!draft.photoCopied || !draft.chatOpened
                                  || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("Paste the prompt into the same chat, then send.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 16)
            .fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .strokeBorder(Color(nsColor: .separatorColor)))
        .frame(maxWidth: 620)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sendStep<Content: View>(number: Int, done: Bool, active: Bool,
                                         @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.green : Color.primary.opacity(0.12))
                    .frame(width: 26, height: 26)
                if done {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .opacity(active ? 1 : 0.35)
            Spacer(minLength: 0)
        }
        .animation(.easeInOut(duration: 0.2), value: done)
        .animation(.easeInOut(duration: 0.2), value: active)
    }

    // MARK: Instructions and status

    private var instruction: String {
        switch draft.stage {
        case .photo:
            return draft.cameraActive
                ? String(localized: "Face the camera. Use even light and keep both eyes visible.")
                : String(localized: "Choose a photo or start the camera")
        case .style:
            return draft.style.category == .fun
                ? String(localized: "Choose a fun style.")
                : String(localized: "Choose a makeup style.")
        case .send:
            return String(localized: "Copy the photo, paste it into your chat, then copy the prompt.")
        case .importImage:
            return String(localized: "Wait for the generated image. Copy the image itself, then paste it here.")
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Text(instruction)
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
            if draft.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking the face…")
                }
                .font(.caption).padding(.horizontal, 14).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
            } else if let error = draft.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.caption).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
            } else if let notice = draft.notice, draft.stage != .send {
                Text(notice)
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .padding(.top, 12)
    }

    private var lastPhotoThumbnail: some View {
        VStack {
            Spacer()
            HStack {
                if draft.stage == .photo, livePreview, let source = draft.source {
                    Button {
                        livePreview = false
                    } label: {
                        Image(nsImage: source)
                            .resizable().scaledToFill()
                            .frame(width: 96, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.white.opacity(0.6), lineWidth: 1))
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Original photo preview"))
                    .help(String(localized: "Original photo preview"))
                }
                Spacer()
            }
        }
        .padding(.leading, 16).padding(.bottom, 68)
    }

    private var helpButton: some View {
        VStack {
            HStack {
                Button { draft.showingHelp = true } label: {
                    Image(systemName: "questionmark.circle")
                }
                .modifier(LookButtonStyle())
                .accessibilityLabel(String(localized: "About Create a Look"))
                Spacer()
            }
            Spacer()
        }
        .padding(12)
    }

    // MARK: Control bars

    @ViewBuilder private var bar: some View {
        switch draft.stage {
        case .photo: photoBar
        case .style: styleBar
        case .send: sendBar
        case .importImage: importBar
        }
    }

    private var controlBars: some View {
        bar
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    private func barLayout<Leading: View, Center: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder center: () -> Center,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            leading()
            Spacer()
            center()
            Spacer()
            trailing()
        }
    }

    private var photoBar: some View {
        barLayout {
            HStack(spacing: 12) {
                iconButton("photo", label: "Choose Photo…") { chooseImage(asSource: true) }
                    .disabled(draft.countdown != nil || draft.busy)
                iconButton("square.and.arrow.down", label: "Import an Existing Result…") {
                    draft.stage = .importImage
                }
            }
        } center: {
            Color.clear.frame(width: 56, height: 28).overlay(shutter, alignment: .bottom)
        } trailing: {
            Button("Use Photo") { draft.advance(using: save) }
                .modifier(LookButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canAdvance)
        }
    }

    private var styleBar: some View {
        barLayout {
            backButton
        } center: {
            EmptyView()
        } trailing: {
            Button("Next") { draft.advance(using: save) }
                .modifier(LookButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canAdvance)
        }
    }

    private var sendBar: some View {
        barLayout {
            backButton
        } center: {
            EmptyView()
        } trailing: {
            Button("Import Result") { draft.advance(using: save) }
                .modifier(LookButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canAdvance)
        }
    }

    private var importBar: some View {
        barLayout {
            backButton
        } center: {
            if draft.result != nil {
                TextField("Name", text: $draft.resultName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                    .disabled(draft.resultSaved)
            }
        } trailing: {
            HStack(spacing: 12) {
                Button("Paste Image") { pasteImage() }
                    .modifier(LookButtonStyle())
                    .keyboardShortcut("v", modifiers: .command)
                    .disabled(draft.busy)
                iconButton("folder", label: "Choose File…") { chooseImage(asSource: false) }
                    .disabled(draft.busy)
                Button("Add to Gallery") {
                    draft.advance(using: save)
                    if draft.resultSaved { close() }
                }
                    .modifier(LookButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canAdvance)
            }
        }
    }

    private var backButton: some View {
        Button { draft.goBack() } label: {
            Image(systemName: "chevron.backward")
        }
        .modifier(LookButtonStyle())
        .disabled(!draft.canGoBack)
        .accessibilityLabel(String(localized: "Back"))
    }

    private func iconButton(_ systemImage: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 22, height: 16)
        }
        .modifier(LookButtonStyle())
        .accessibilityLabel(String(localized: String.LocalizationValue(label)))
        .help(String(localized: String.LocalizationValue(label)))
    }

    private var shutter: some View {
        Button {
            if livePreview {
                draft.takePhoto(using: capture)
            } else {
                livePreview = true
                startCamera()
            }
        } label: {
            ZStack {
                Circle().fill(Color.red)
                    .frame(width: 56, height: 56)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                Image(systemName: livePreview ? "camera.fill" : "arrow.counterclockwise")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .disabled(draft.busy || draft.countdown != nil)
        .accessibilityLabel(String(localized: livePreview ? "Take Photo" : "Retake Photo"))
        .animation(.easeInOut(duration: 0.15), value: livePreview)
    }

    // MARK: Sheets

    private var promptEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit Prompt").font(.headline)
            TextEditor(text: $draft.prompt)
                .font(.body).padding(8).border(Color(nsColor: .separatorColor))
                .accessibilityLabel("Prompt")
            Text("Changing the style or intensity replaces your edits. Prompts follow the app language.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { editingPrompt = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 400)
    }

    private var guideHelp: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("About Create a Look").font(.headline)
            Text("Your photo stays in Yirong until you paste it into another app.")
            Text("Makeup looks preserve your facial structure. Fun looks transform you into an original stylized character. Live face swaps may not preserve every detail.")
            Text("The main camera pauses while this window is open. Start the camera only when you need a photo.")
            Text("You can close this window and resume your draft while Yirong is open.")
            HStack {
                Spacer()
                Button("Done") { draft.showingHelp = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380)
    }

    // MARK: Import helpers

    private func chooseImage(asSource: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            loadImage(url, asSource: asSource)
        }
    }

    private func loadImage(_ url: URL, asSource: Bool) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let image = NSImage(contentsOf: url),
              let portrait = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            draft.error = LookImageError.unreadable.localizedDescription
            return
        }
        let loaded = NSImage(cgImage: portrait, size: .zero)
        Task { await draft.accept(loaded, asSource: asSource) }
    }

    private func pasteImage() {
        guard let image = LookImages.read(from: .general) else {
            draft.error = String(localized: "No image found. Copy the image itself, or choose the downloaded file.")
            return
        }
        Task { await draft.accept(image, asSource: false) }
    }

    /// Takes the clipboard image without complaint when the user arrives with
    /// one already copied. Stays silent when there is nothing to take, so the
    /// manual Paste Image button and its error remain the explicit path.
    private func pasteClipboardQuietly() {
        guard !draft.clipboardStillHoldsTheCopiedPhoto,
              let image = LookImages.read(from: .general) else { return }
        Task { await draft.accept(image, asSource: false) }
    }

    private func importDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !draft.busy, let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { image, error in
                Task { @MainActor in await acceptDrop(image as? NSImage, error: error) }
            }
            return true
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            Task { @MainActor in
                guard let url, url.isFileURL else {
                    draft.error = error?.localizedDescription ?? LookImageError.unreadable.localizedDescription
                    return
                }
                loadImage(url, asSource: false)
            }
        }
        return true
    }

    private func acceptDrop(_ image: NSImage?, error: Error?) async {
        guard let image else {
            draft.error = error?.localizedDescription ?? LookImageError.unreadable.localizedDescription
            return
        }
        await draft.accept(image, asSource: false)
    }

    private func openService(_ address: String) {
        guard let url = URL(string: address), NSWorkspace.shared.open(url) else {
            draft.error = String(localized: "Could not open the browser. Open Gemini or ChatGPT in your browser.")
            return
        }
        draft.chatOpened = true
        draft.error = nil
    }
}