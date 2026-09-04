import Foundation
import AppKit
import Combine

/// The faces a user has collected, kept as image files on disk.
///
/// Choosing a face adds it here rather than pointing at wherever it happened to
/// live, so a face stays available after the original is moved or deleted.
@MainActor
final class FaceGallery: ObservableObject {
    struct Face: Identifiable, Hashable {
        let id: String          // file name, unique within the directory
        let url: URL
        var name: String        // shown under the thumbnail
        var thumbnail: NSImage?
    }

    @Published private(set) var faces: [Face] = []
    /// Set when adding fails, so a silent no-op is never the outcome.
    @Published var lastError: String?
    @Published var selectedID: String?

    private let directory: URL
    private static let selectionKey = "SelectedFaceID"

    init() {
        directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yirong/Faces")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        seedDefaultFace()
        reload()
        // A remembered face may since have been removed, in which case fall
        // back rather than starting with nothing selected.
        let remembered = UserDefaults.standard.string(forKey: Self.selectionKey)
        selectedID = faces.contains { $0.id == remembered } ? remembered : faces.first?.id
    }

    /// The bundled face is copied in on first run, so the gallery is never empty
    /// and the default behaves like any other entry.
    private func seedDefaultFace() {
        guard let bundled = Bundle.main.url(forResource: "DefaultSource", withExtension: "jpg")
        else { return }
        let destination = directory.appendingPathComponent("Default.jpg")
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        try? FileManager.default.copyItem(at: bundled, to: destination)
    }

    func reload() {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []

        faces = contents
            .filter { NSImage(contentsOf: $0) != nil }
            .sorted { left, right in
                // Default first, then newest, so a face just added is easy to find.
                if left.lastPathComponent == "Default.jpg" { return true }
                if right.lastPathComponent == "Default.jpg" { return false }
                return modified(left) > modified(right)
            }
            .map { url in
                Face(id: url.lastPathComponent,
                     url: url,
                     name: url.deletingPathExtension().lastPathComponent,
                     thumbnail: Self.thumbnail(for: url))
            }
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    /// Copies an image in and selects it. A name already taken gets a suffix,
    /// so adding two files called the same thing keeps both.
    @discardableResult
    func add(from source: URL) -> Face? {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension
        var destination = directory.appendingPathComponent("\(base).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(base) \(suffix).\(ext)")
            suffix += 1
        }
        // A file dragged from Photos or another app may need explicit access.
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard NSImage(contentsOf: source) != nil else {
            lastError = String(format: String(localized: "gallery.notAnImage"),
                               source.lastPathComponent)
            return nil
        }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
        reload()
        let added = faces.first { $0.url == destination }
        if let added { select(added.id) }
        return added
    }

    func remove(_ face: Face) {
        try? FileManager.default.removeItem(at: face.url)
        reload()
        if selectedID == face.id { select(faces.first?.id) }
    }

    func select(_ id: String?) {
        selectedID = id
        UserDefaults.standard.set(id, forKey: Self.selectionKey)
    }

    var selected: Face? { faces.first { $0.id == selectedID } }

    private static func thumbnail(for url: URL) -> NSImage? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        let side: CGFloat = 128
        let target = NSImage(size: NSSize(width: side, height: side))
        target.lockFocus()
        defer { target.unlockFocus() }

        // Fill the square from the middle: portraits crop better than they letterbox.
        let size = image.size
        let scale = max(side / size.width, side / size.height)
        let scaled = NSSize(width: size.width * scale, height: size.height * scale)
        image.draw(in: NSRect(x: (side - scaled.width) / 2, y: (side - scaled.height) / 2,
                              width: scaled.width, height: scaled.height))
        return target
    }
}
