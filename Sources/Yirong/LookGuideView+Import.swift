import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bringing images into a Look draft: the panel, the clipboard and drag and drop.
extension LookGuideView {

// MARK: Import helpers

func chooseImage(asSource: Bool) {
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

func loadImage(_ url: URL, asSource: Bool) {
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

func pasteImage() {
    guard let image = LookImages.read(from: .general) else {
        draft.error = String(localized: "No image found. Copy the image itself, or choose the downloaded file.")
        return
    }
    Task { await draft.accept(image, asSource: false) }
}

/// Takes the clipboard image without complaint when the user arrives with
/// one already copied. Stays silent when there is nothing to take, so the
/// manual Paste Image button and its error remain the explicit path.
func pasteClipboardQuietly() {
    guard !draft.clipboardStillHoldsTheCopiedPhoto,
          let image = LookImages.read(from: .general) else { return }
    Task { await draft.accept(image, asSource: false) }
}

func importDrop(_ providers: [NSItemProvider]) -> Bool {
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

func acceptDrop(_ image: NSImage?, error: Error?) async {
    guard let image else {
        draft.error = error?.localizedDescription ?? LookImageError.unreadable.localizedDescription
        return
    }
    await draft.accept(image, asSource: false)
}

func openService(_ address: String) {
    guard let url = URL(string: address), NSWorkspace.shared.open(url) else {
        draft.error = String(localized: "Could not open the browser. Open Gemini or ChatGPT in your browser.")
        return
    }
    draft.chatOpened = true
    draft.error = nil
}
}
