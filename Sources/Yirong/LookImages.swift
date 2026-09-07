import AppKit
import Vision

enum LookImageError: LocalizedError, Equatable {
    case unreadable, faceCount, tooLarge
    var errorDescription: String? {
        switch self {
        case .unreadable: return String(localized: "Could not read this image. Choose another image.")
        case .faceCount: return String(localized: "Choose a photo with one clear face. Keep both eyes visible.")
        case .tooLarge: return String(localized: "This image is too large. Choose an image smaller than 40 megapixels.")
        }
    }
}

enum LookImages {
    @MainActor
    static func read(from clipboard: NSPasteboard) -> NSImage? {
        if let image = clipboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage {
            return image
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let url = clipboard.readObjects(forClasses: [NSURL.self], options: options)?.first as? URL,
              url.isFileURL else { return nil }
        return NSImage(contentsOf: url)
    }

    @MainActor
    static func validate(_ image: NSImage) async throws {
        guard let portrait = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw LookImageError.unreadable
        }
        guard portrait.width * portrait.height < 40_000_000 else { throw LookImageError.tooLarge }
        try await Task.detached(priority: .userInitiated) {
            let request = VNDetectFaceLandmarksRequest()
            try VNImageRequestHandler(cgImage: portrait).perform([request])
            guard let faces = request.results, faces.count == 1,
                  let landmarks = faces.first?.landmarks,
                  landmarks.leftEye != nil, landmarks.rightEye != nil else {
                throw LookImageError.faceCount
            }
        }.value
    }
}
