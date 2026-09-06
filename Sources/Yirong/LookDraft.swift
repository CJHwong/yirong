import AppKit
import Combine
import Vision

enum LookStyle: String, CaseIterable, Identifiable {
    case fresh, polished, evening, classic, wuxia, cyberpunk
    case peach, rose, latte, softGlam, sparkling, festival

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fresh: return String(localized: "Fresh Face")
        case .polished: return String(localized: "Polished")
        case .evening: return String(localized: "Evening")
        case .classic: return String(localized: "Classic")
        case .wuxia: return String(localized: "Wuxia Hero")
        case .cyberpunk: return String(localized: "Cyberpunk")
        case .peach: return String(localized: "Peach Bloom")
        case .rose: return String(localized: "Rose Glow")
        case .latte: return String(localized: "Latte")
        case .softGlam: return String(localized: "Soft Glam")
        case .sparkling: return String(localized: "Sparkling Eyes")
        case .festival: return String(localized: "Festival Shimmer")
        }
    }

    var detail: String {
        switch self {
        case .fresh: return String(localized: "Soft blush and natural lips")
        case .polished: return String(localized: "Tidy brows and neutral makeup")
        case .evening: return String(localized: "Smoky eyes and berry lips")
        case .classic: return String(localized: "Winged liner and red lips")
        case .wuxia: return String(localized: "Ink liner and muted red lips")
        case .cyberpunk: return String(localized: "Metallic eyes and graphic liner")
        case .peach: return String(localized: "Peach blush and coral lips")
        case .rose: return String(localized: "Rosy cheeks and glossy pink lips")
        case .latte: return String(localized: "Warm brown eyes and nude lips")
        case .softGlam: return String(localized: "Champagne eyes and satin lips")
        case .sparkling: return String(localized: "Pearl highlights and sparkling eyes")
        case .festival: return String(localized: "Pastel liner and fine shimmer")
        }
    }

    private var instruction: String {
        switch self {
        case .fresh: return "Apply soft peach blush, natural lip color, and gentle eye definition. Keep realistic skin texture."
        case .polished: return "Fill sparse areas within my existing brows. Apply neutral eye makeup and muted rose lips. Do not add contour."
        case .evening: return "Apply smoky plum eye shadow, soft mauve blush, and berry lip color within my natural lip outline."
        case .classic: return "Apply classic winged eyeliner and red lipstick within my natural lip outline. Preserve my existing brow shape."
        case .wuxia: return "Apply wuxia-inspired ink eyeliner and muted red lip tint. Lightly fill my existing brows without changing their shape."
        case .cyberpunk: return "Apply metallic eye shadow, precise geometric eyeliner, and cool violet accents on my face. Keep the result photorealistic."
        case .peach: return "Apply peach eye shadow, soft peach blush, and a sheer coral lip tint within my natural lip outline."
        case .rose: return "Apply dusty rose eye shadow, rosy blush, and glossy pink lips within my natural lip outline."
        case .latte: return "Apply warm brown eye shadow, fine brown eyeliner, and caramel nude lips. Do not add contour or darken my skin tone."
        case .softGlam: return "Apply champagne eye shadow, softly blended brown eyeliner, delicate blush, and satin rose lips. Keep visible skin texture."
        case .sparkling: return "Apply pearl eye shadow and tiny shimmer accents near the inner eye corners. Add pink blush and a sheer lip gloss."
        case .festival: return "Apply pastel lilac and aqua eyeliner, fine cosmetic shimmer on the eyelids, and a sheer berry lip gloss."
        }
    }

    var category: LookCategory {
        switch self {
        case .fresh, .polished, .peach, .latte: return .everyday
        case .evening, .classic, .rose, .softGlam: return .glamour
        case .wuxia, .cyberpunk, .sparkling, .festival: return .creative
        }
    }

    func prompt(intensity: LookIntensity, bundle: Bundle = .main) -> String {
        let identity = """
        Edit the attached photo of the same person. Apply makeup only, as cosmetics on the existing face.
        Preserving my identity takes priority over the makeup style.
        Do not reshape, slim, enlarge, or replace any facial feature.
        Keep my exact face shape, jawline, cheekbones, nose, eyes, eyelids, brows, lips, and facial proportions.
        Preserve my age, skin tone, pores, freckles, moles, and other identifying details. Do not smooth my skin or apply beauty filters.
        """
        let finish = """
        Keep my hair, clothing, accessories, and background unchanged. Do not add headwear or jewelry.
        Preserve the original lighting, framing, pose, gaze, and expression. Do not redraw the portrait or imitate another person's face.
        If a makeup effect would require changing my facial structure, omit that effect.
        Generate one edited image without text or a collage.
        """
        return [
            bundle.localizedString(forKey: "look.prompt.identity", value: identity, table: nil),
            bundle.localizedString(forKey: "look.prompt.style.\(rawValue)", value: instruction, table: nil),
            intensity.instruction(bundle: bundle),
            bundle.localizedString(forKey: "look.prompt.finish", value: finish, table: nil),
        ].joined(separator: "\n\n")
    }
}

enum LookCategory: String, CaseIterable, Identifiable {
    case everyday, glamour, creative
    var id: String { rawValue }
    var title: String {
        switch self {
        case .everyday: return String(localized: "Everyday")
        case .glamour: return String(localized: "Glamour")
        case .creative: return String(localized: "Creative")
        }
    }
}

enum LookIntensity: String, CaseIterable, Identifiable {
    case subtle, balanced, bold
    var id: String { rawValue }
    var title: String {
        switch self {
        case .subtle: return String(localized: "Subtle")
        case .balanced: return String(localized: "Balanced")
        case .bold: return String(localized: "Bold")
        }
    }
    func instruction(bundle: Bundle) -> String {
        let fallback: String
        switch self {
        case .subtle: fallback = "Use sheer makeup colors and light coverage. Intensity changes only the cosmetics, never my facial structure."
        case .balanced: fallback = "Use moderate makeup color and coverage. Intensity changes only the cosmetics, never my facial structure."
        case .bold: fallback = "Use stronger makeup colors and more visible liner. Intensity changes only the cosmetics, never my facial structure."
        }
        return bundle.localizedString(forKey: "look.prompt.intensity.\(rawValue)", value: fallback, table: nil)
    }
}

enum LookStage: Int, CaseIterable, Identifiable {
    case photo, style, send, importImage
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .photo: return String(localized: "Photo")
        case .style: return String(localized: "Style")
        case .send: return String(localized: "Send")
        case .importImage: return String(localized: "Import")
        }
    }
}

@MainActor
final class LookDraft: ObservableObject {
    @Published var stage = LookStage.photo
    @Published var style = LookStyle.fresh
    @Published var intensity = LookIntensity.balanced
    @Published var prompt = LookStyle.fresh.prompt(intensity: .balanced)
    @Published var source: NSImage?
    @Published var result: NSImage?
    @Published var photoCopied = false
    @Published var chatOpened = false
    @Published var promptCopied = false
    @Published var notice: String?
    @Published var error: String?
    @Published var busy = false
    @Published var resultName = ""
    @Published var resultSaved = false
    @Published var showingHelp = false
    @Published var countdown: Int?
    @Published var cameraActive = false
    private var captureTask: Task<Void, Never>?
    /// The clipboard and its change count at the moment the photo was copied,
    /// so the import stage can tell a new clipboard image from the copied photo.
    private var photoClipboard: (board: NSPasteboard, changeCount: Int)?

    func takePhoto(using capture: @escaping () -> NSImage?) {
        guard countdown == nil, !busy else { return }
        error = nil
        countdown = 3
        captureTask = Task {
            do {
                for remaining in stride(from: 3, through: 1, by: -1) {
                    countdown = remaining
                    try await Task.sleep(for: .seconds(1))
                }
                countdown = nil
                guard let image = capture() else {
                    error = String(localized: "Choose a camera in the main window, or choose a photo.")
                    return
                }
                await accept(image, asSource: true)
            } catch is CancellationError {
                countdown = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancelCapture() {
        captureTask?.cancel()
        captureTask = nil
        countdown = nil
    }

    func setSource(_ image: NSImage) {
        source = image
        result = nil
        resultSaved = false
        photoCopied = false
        chatOpened = false
        promptCopied = false
        photoClipboard = nil
        notice = nil
        error = nil
    }

    func updatePrompt() {
        prompt = style.prompt(intensity: intensity)
        promptCopied = false
        notice = nil
    }

    @discardableResult
    func copyPhoto(to clipboard: NSPasteboard = .general) -> Bool {
        guard let source else { return false }
        clipboard.clearContents()
        guard clipboard.writeObjects([source]) else {
            error = String(localized: "Could not copy the photo. Try again.")
            return false
        }
        photoCopied = true
        promptCopied = false
        photoClipboard = (clipboard, clipboard.changeCount)
        error = nil
        return true
    }

    /// True when the clipboard has not changed since the photo was copied, so
    /// it still holds exactly the photo this draft put there. Auto-pasting
    /// then would import the original photo as if it were the generated one.
    var clipboardStillHoldsTheCopiedPhoto: Bool {
        guard let copied = photoClipboard else { return false }
        return copied.board.changeCount == copied.changeCount
    }

    @discardableResult
    func copyPrompt(to clipboard: NSPasteboard = .general) -> Bool {
        guard photoCopied, chatOpened, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        clipboard.clearContents()
        guard clipboard.setString(prompt, forType: .string) else {
            error = String(localized: "Could not copy the prompt. Try again.")
            return false
        }
        promptCopied = true
        error = nil
        notice = String(localized: "Prompt copied. Paste it into the same chat, then send the message.")
        return true
    }

    func accept(_ image: NSImage, asSource: Bool) async {
        guard !busy else { return }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            try await LookImages.validate(image)
            if asSource {
                setSource(image)
            } else {
                result = image
                resultSaved = false
                resultName = style.title
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func saveResult(using save: (NSImage, String) -> String?) {
        guard let result, !busy, !resultSaved else { return }
        if let failure = save(result, resultName) {
            error = failure
            return
        }
        resultSaved = true
        error = nil
        notice = String(localized: "Added to your gallery and selected in the main window.")
    }

    /// Returns the draft to the photo stage for the next visit of the guide.
    /// Keeps the photo, the style, and the imported result; drops the transfer
    /// state, which died with the clipboard and the browser when the window closed.
    func resetForReopen() {
        cancelCapture()
        stage = .photo
        photoCopied = false
        chatOpened = false
        promptCopied = false
        photoClipboard = nil
        error = nil
        notice = nil
    }

    var canGoBack: Bool {
        stage != .photo && !busy && countdown == nil
    }

    func goBack() {
        guard canGoBack else { return }
        cancelCapture()
        switch stage {
        case .photo: break
        case .style: stage = .photo
        case .send: stage = .style
        case .importImage: stage = source != nil ? .send : .photo
        }
    }

    var canAdvance: Bool {
        switch stage {
        case .photo:
            return source != nil && !busy && countdown == nil
        case .style, .send:
            return !busy
        case .importImage:
            return result != nil && !busy && !resultSaved
                && !resultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func advance(using save: (NSImage, String) -> String?) {
        guard canAdvance else { return }
        cancelCapture()
        switch stage {
        case .photo: stage = .style
        case .style: stage = .send
        case .send: stage = .importImage
        case .importImage: saveResult(using: save)
        }
    }
}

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
