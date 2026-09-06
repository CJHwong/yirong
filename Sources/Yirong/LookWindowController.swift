import AppKit
import SwiftUI
import AVFoundation
import Combine

@MainActor
final class LookWindowController: NSObject, ObservableObject, NSWindowDelegate, NSToolbarDelegate {
    let draft = LookDraft()
    private var window: NSWindow?
    private let camera = LookCamera()
    private var observation: AnyCancellable?
    private var saveImage: ((NSImage, String) -> String?)?
    private let backItem = NSToolbarItem(itemIdentifier: .lookBack)
    private let nextItem = NSToolbarItem(itemIdentifier: .lookNext)
    private let previewItem = NSToolbarItem(itemIdentifier: .lookPreview)
    var cameraDevice: AVCaptureDevice?
    var mirrorPhoto = true
    var onClose: (() -> Void)?
    @Published private(set) var isVisible = false

    func show(save: @escaping (NSImage, String) -> String?) {
        saveImage = save
        isVisible = true
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let guide = LookGuideView(draft: draft, capture: { [weak self] in
            guard let self, self.window?.isVisible == true else { return nil }
            return self.camera.image(mirrored: self.mirrorPhoto)
        }, startCamera: { [weak self] in self?.startCamera() },
           stopCamera: { [weak self] in self?.stopCamera() })
        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(1360, available.width - 64), height: min(740, available.height - 100)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = String(localized: "Create a Look")
        window.contentViewController = NSHostingController(rootView: guide)
        window.contentMinSize = NSSize(width: 960, height: 620)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let toolbar = NSToolbar(identifier: "LookWorkspaceToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CreateLookWideWindow")
        window.delegate = self
        window.center()
        self.window = window
        updateToolbar()
        observation = draft.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateToolbar() }
        }
        window.makeKeyAndOrderFront(nil)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.lookBack, .flexibleSpace, .lookPreview, .lookHelp, .lookNext]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == .lookBack {
            backItem.label = String(localized: "Back")
            backItem.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: backItem.label)
            backItem.target = self
            backItem.action = #selector(goBack)
            backItem.isNavigational = true
            backItem.autovalidates = false
            return backItem
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        if identifier == .lookPreview {
            previewItem.target = self
            previewItem.action = #selector(togglePreview)
            return previewItem
        }
        if identifier == .lookHelp {
            item.label = String(localized: "About Create a Look")
            item.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: item.label)
            item.target = self
            item.action = #selector(showHelp)
            return item
        }
        guard identifier == .lookNext else { return nil }
        nextItem.target = self
        nextItem.action = #selector(advance)
        nextItem.autovalidates = false
        nextItem.isBordered = true
        nextItem.visibilityPriority = .high
        if #available(macOS 26.0, *) { nextItem.style = .prominent }
        return nextItem
    }

    private func updateToolbar() {
        window?.subtitle = draft.stage.title
        previewItem.label = String(localized: draft.previewExpanded ? "Show Controls" : "Expand Preview")
        previewItem.image = NSImage(systemSymbolName: draft.previewExpanded ? "sidebar.right" : "arrow.up.left.and.arrow.down.right",
                                    accessibilityDescription: previewItem.label)
        previewItem.toolTip = previewItem.label
        backItem.isEnabled = draft.stage != .photo && !draft.busy
        switch draft.stage {
        case .photo:
            nextItem.title = String(localized: "Use Photo")
            nextItem.isEnabled = draft.source != nil && !draft.busy && draft.countdown == nil
        case .create:
            nextItem.title = String(localized: "Import Result")
            nextItem.isEnabled = !draft.busy
        case .importImage:
            nextItem.title = String(localized: "Add to Gallery")
            nextItem.isEnabled = draft.result != nil && !draft.busy && !draft.resultSaved
                && !draft.resultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        nextItem.label = nextItem.title
    }

    @objc private func goBack() {
        guard !draft.busy else { return }
        draft.stage = draft.stage == .importImage && draft.source != nil ? .create : .photo
    }

    @objc private func showHelp() { draft.showingHelp = true }

    @objc private func togglePreview() { draft.previewExpanded.toggle() }

    @objc private func advance() {
        guard nextItem.isEnabled else { return }
        draft.previewExpanded = false
        switch draft.stage {
        case .photo: draft.stage = .create
        case .create: draft.stage = .importImage
        case .importImage:
            guard let saveImage else { return }
            draft.saveResult(using: saveImage)
        }
    }

    func windowWillClose(_ notification: Notification) {
        isVisible = false
        draft.cancelCapture()
        stopCamera()
        onClose?()
    }

    private func startCamera() {
        guard let cameraDevice else {
            draft.error = String(localized: "Choose a camera in the main window, or choose a photo.")
            return
        }
        camera.start(device: cameraDevice)
        draft.cameraActive = true
    }

    private func stopCamera() {
        camera.stop()
        draft.cameraActive = false
    }
}

private extension NSToolbarItem.Identifier {
    static let lookBack = NSToolbarItem.Identifier("look.back")
    static let lookHelp = NSToolbarItem.Identifier("look.help")
    static let lookNext = NSToolbarItem.Identifier("look.next")
    static let lookPreview = NSToolbarItem.Identifier("look.preview")
}
