import SwiftUI

/// The control bars of the Create a Look window.
extension LookGuideView {

// MARK: Control bars

@ViewBuilder private var bar: some View {
    switch draft.stage {
    case .photo: photoBar
    case .style: styleBar
    case .send: sendBar
    case .importImage: importBar
    }
}

var controlBars: some View {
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
}
