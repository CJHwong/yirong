import Foundation
import AppKit
import Combine
import FaceSwapKit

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
    private static let seededKey = "SeededSampleNames"

    init() {
        directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yirong/Faces")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let added = seedSamples()
        reload()
        // A remembered face may since have been removed, in which case fall
        // back rather than starting with nothing selected. A sample that has
        // just arrived wins over both: it is the new default face.
        let remembered = UserDefaults.standard.string(forKey: Self.selectionKey)
        if let arrived = added.sorted().first {
            // Remembered as well, or the choice would last exactly one launch
            // and the next would fall back to the old face.
            select(arrived)
        } else {
            selectedID = faces.contains { $0.id == remembered } ? remembered : faces.first?.id
        }
    }

    /// Copies the bundled faces in, so the gallery is never empty and the app
    /// does something before anything has been chosen.
    ///
    /// Each sample is recorded by name once it has been copied, rather than the
    /// whole set being marked done at once. A sample the user deletes stays
    /// deleted, and a sample added in a later version still arrives.
    ///
    /// Returns the names copied this time.
    private func seedSamples() -> [String] {
        var seeded = Set(UserDefaults.standard.stringArray(forKey: Self.seededKey) ?? [])
        if seeded.isEmpty && UserDefaults.standard.bool(forKey: "SeededSamples") {
            // Upgrading from the single flag. Whatever is in the gallery now is
            // what that flag stood for.
            seeded = Set((try? FileManager.default.contentsOfDirectory(
                atPath: directory.path)) ?? [])
        }

        guard let samples = Bundle.main.resourceURL?.appendingPathComponent("Samples"),
              let contents = try? FileManager.default.contentsOfDirectory(
                at: samples, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }

        var added: [String] = []
        for sample in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = sample.lastPathComponent
            guard !seeded.contains(name) else { continue }
            let destination = directory.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                seeded.insert(name)
                continue
            }
            // Recorded only once the copy has worked. A copy that failed on a
            // full disk is tried again next launch rather than lost for good.
            guard (try? FileManager.default.copyItem(at: sample, to: destination)) != nil else {
                continue
            }
            seeded.insert(name)
            added.append(name)
        }
        UserDefaults.standard.set(Array(seeded), forKey: Self.seededKey)
        return added
    }

    func reload() {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []

        faces = contents
            .filter { NSImage(contentsOf: $0) != nil }
            .sorted { left, right in
                // Newest first, so a face just added is easy to find; the
                // bundled samples fall to the end in their own order.
                let leftSample = left.lastPathComponent.hasPrefix("Sample ")
                let rightSample = right.lastPathComponent.hasPrefix("Sample ")
                if leftSample != rightSample { return !leftSample }
                if leftSample { return left.lastPathComponent < right.lastPathComponent }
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

    /// Saves a frame straight into the gallery and selects it.
    ///
    /// Named by the moment it was taken, which sorts and reads sensibly when
    /// there are a dozen of them.
    @discardableResult
    func add(photo: ImageBuffer, name: String? = nil) -> Face? {
        let stamp = Self.photoNameFormatter.string(from: Date())
        let cleaned = name?.components(separatedBy: CharacterSet(charactersIn: "/:\n\r"))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) } ?? "Photo \(stamp)"
        var destination = directory.appendingPathComponent("\(base).jpg")
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(base) \(suffix).jpg")
            suffix += 1
        }
        // Capped to the same size as the bundled samples. The recogniser works
        // from a 112px crop, so a full frame buys nothing and the gallery fills
        // up quickly once photographs are easy to take.
        let longEdge = max(photo.width, photo.height)
        let scaled: ImageBuffer
        if longEdge > 1280 {
            let factor = 1280.0 / Double(longEdge)
            scaled = photo.resized(width: Int(Double(photo.width) * factor),
                                   height: Int(Double(photo.height) * factor))
        } else {
            scaled = photo
        }

        guard ImageIOHelper.saveJPEG(scaled, to: destination) else {
            lastError = String(localized: "gallery.cannotSavePhoto")
            return nil
        }
        reload()
        let added = faces.first { $0.url == destination }
        if let added { select(added.id) }
        return added
    }

    private static let photoNameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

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
