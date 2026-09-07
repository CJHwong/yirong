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
    @State var livePreview = false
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
                    .accessibilityLabel(draft.stage == .importImage
                        ? "Generated image preview" : "Original photo preview")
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

}
