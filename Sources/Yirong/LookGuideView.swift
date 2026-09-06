import SwiftUI
import UniformTypeIdentifiers

struct LookGuideView: View {
    @ObservedObject var draft: LookDraft
    let capture: () -> NSImage?
    let startCamera: () -> Void
    let stopCamera: () -> Void
    @State private var preview: NSImage?
    @State private var editingPrompt = false
    @State private var dropTargeted = false
    @State private var category = LookCategory.everyday
    private let previewClock = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            photoWorkspace
            if !draft.previewExpanded {
                Divider()
                inspector.frame(width: 340)
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .modifier(LookButtonStyle())
        .onAppear { category = draft.style.category }
        .onReceive(previewClock) { _ in
            guard draft.stage == .photo, draft.cameraActive else { return }
            preview = capture()
        }
        .onChange(of: draft.style) { _, style in
            category = style.category
            draft.updatePrompt()
        }
        .onChange(of: category) { _, selection in
            guard draft.style.category != selection, let first = visibleStyles.first else { return }
            draft.style = first
        }
        .onChange(of: draft.intensity) { _, _ in draft.updatePrompt() }
        .onChange(of: draft.prompt) { _, _ in draft.promptCopied = false }
        .onChange(of: draft.stage) { _, _ in
            draft.cancelCapture()
            draft.previewExpanded = false
            stopCamera()
            draft.error = nil
            draft.notice = nil
        }
        .onChange(of: draft.source) { _, _ in stopCamera() }
        .sheet(isPresented: $editingPrompt) { promptEditor }
        .sheet(isPresented: $draft.showingHelp) { guideHelp }
    }

    private var photoWorkspace: some View {
        VStack(spacing: 0) {
            HStack {
                Text(draft.stage == .importImage ? "Generated image" : "Original")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if draft.stage == .create {
                    Button("Change Photo") { draft.stage = .photo }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            GeometryReader { geometry in
                portrait.frame(width: geometry.size.width, height: geometry.size.height)
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .overlay(alignment: .bottom) {
            if draft.previewExpanded && draft.stage == .photo {
                cameraButton.padding(20)
            }
        }
        .overlay {
            if dropTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
        }
        .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $dropTargeted) { providers in
            guard draft.stage == .importImage else { return false }
            return importDrop(providers)
        }
    }

    private var shownImage: NSImage? {
        if draft.stage == .importImage { return draft.result }
        if draft.cameraActive { return preview }
        return draft.source
    }

    private var portrait: some View {
        ZStack {
            if let image = shownImage {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(draft.stage == .importImage ? "Generated image preview" : "Original photo preview")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: draft.stage == .importImage ? "photo.badge.arrow.down" : "person.crop.rectangle")
                        .font(.system(size: 40, weight: .light))
                    Text(draft.stage == .importImage ? "Drop your generated image here" : "Choose a photo or start the camera")
                        .font(.callout).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
            }
            if let countdown = draft.countdown {
                Text(countdown.formatted()).font(.system(size: 64, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).shadow(radius: 8)
                    .accessibilityLabel(String(format: String(localized: "Photo in %d"), countdown))
            }
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            switch draft.stage {
            case .photo: photoControls
            case .create: makeupControls
            case .importImage: importControls
            }
            status
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var photoControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your photo").font(.headline)
            Text("Face the camera. Use even light and keep both eyes visible.")
                .foregroundStyle(.secondary)
            cameraButton
            Button("Choose Photo…", systemImage: "photo") { chooseImage(asSource: true) }
                .disabled(draft.countdown != nil || draft.busy)
            if draft.source != nil {
                Label("Photo ready", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Import an Existing Result…") { draft.stage = .importImage }
                .buttonStyle(.link)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var cameraButton: some View {
        if draft.cameraActive {
            Button("Take Photo", systemImage: "camera") { draft.takePhoto(using: capture) }
                .modifier(LookButtonStyle(prominent: true))
                .disabled(preview == nil || draft.countdown != nil || draft.busy)
        } else {
            Button(draft.source == nil ? "Start Camera" : "Retake Photo", systemImage: "camera") {
                preview = nil
                startCamera()
            }
            .disabled(draft.busy)
        }
    }

    private var makeupControls: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Makeup").font(.headline)
                LookSegmentedPicker(choices: LookCategory.allCases, title: { $0.title },
                                    label: String(localized: "Style group"), selection: $category)
                    .frame(height: 32)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20).padding(.bottom, -8)
            styleList
            VStack(alignment: .leading, spacing: 12) {
                Text("Intensity").font(.callout).foregroundStyle(.secondary)
                LookSegmentedPicker(choices: LookIntensity.allCases, title: { $0.title },
                                    label: String(localized: "Intensity"), selection: $draft.intensity)
                    .frame(height: 32)
                Button("Edit Prompt…") { editingPrompt = true }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20).padding(.top, 8)
            Divider()
            transferControls.padding(20)
        }
        .frame(maxHeight: .infinity)
    }

    private var styleList: some View {
        List(selection: Binding<LookStyle?>(
            get: { draft.style },
            set: { if let selection = $0 { draft.style = selection } }
        )) {
            ForEach(visibleStyles) { style in
                HStack(spacing: 12) {
                    LookPalette(style: style)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(style.title).fontWeight(.medium)
                        Text(style.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .tag(style)
                .accessibilityElement(children: .combine)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("Makeup styles")
        .frame(minHeight: 160)
    }

    private var visibleStyles: [LookStyle] {
        LookStyle.allCases.filter { $0.category == category }
    }

    private var transferControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.photoPasted ? "Paste the prompt into the same chat, then send." : "Paste your photo into a new chat.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(draft.photoCopied ? "Copy Photo Again" : "Copy Photo") { draft.copyPhoto() }
                Menu("Open Chat") {
                    Button("Open Gemini") { openService("https://gemini.google.com/") }
                    Button("Open ChatGPT") { openService("https://chatgpt.com/") }
                }
                .fixedSize()
            }
            Toggle("I pasted my photo into the chat", isOn: $draft.photoPasted)
                .toggleStyle(.checkbox).disabled(!draft.photoCopied)
            Button(draft.promptCopied ? "Copy Prompt Again" : "Copy Prompt") { draft.copyPrompt() }
                .modifier(LookButtonStyle(prominent: true))
                .disabled(!draft.photoPasted || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var importControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your new look").font(.headline)
            Text("Wait for the generated image. Copy the image itself, then paste it here.")
                .foregroundStyle(.secondary)
            Button("Paste Image") { pasteImage() }
                .modifier(LookButtonStyle(prominent: true))
                .keyboardShortcut("v", modifiers: .command).disabled(draft.busy)
            Button("Choose File…") { chooseImage(asSource: false) }.disabled(draft.busy)
            if draft.result != nil {
                TextField("Name", text: $draft.resultName).textFieldStyle(.roundedBorder)
                Label(draft.resultSaved ? "Added to your gallery" : "One face found. Ready to add.",
                      systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            Spacer()
            Text("If copying does not work, download the image and choose the file.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var status: some View {
        if draft.busy {
            HStack {
                ProgressView().controlSize(.small)
                Text("Checking the face…")
                Spacer()
            }
            .font(.caption).padding(16)
        } else if let error = draft.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red).font(.caption).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        } else if let notice = draft.notice {
            Text(notice).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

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
            Text("These looks apply makeup while preserving your facial structure. Live face swaps may not preserve every detail.")
            Text("The main camera pauses while this window is open. Start the camera only when you need a photo.")
            Text("You can close this window and resume your draft while Yirong is open.")
            HStack {
                Spacer()
                Button("Done") { draft.showingHelp = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380)
    }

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
    }
}
