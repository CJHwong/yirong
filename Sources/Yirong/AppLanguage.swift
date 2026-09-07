import AppKit

/// The in-app language choice.
///
/// macOS resolves localized strings once at launch, so a switch takes effect
/// on relaunch. The choice persists into the AppleLanguages preference, the
/// same place the system-wide override writes, and the app relaunches itself.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, english, traditionalChinese

    var id: String { rawValue }

    /// Language names stay in their own language so speakers of either
    /// language can find theirs in any UI language.
    var pickerTitle: String {
        switch self {
        case .system: return String(localized: "System")
        case .english: return "English"
        case .traditionalChinese: return "繁體中文"
        }
    }

    /// The AppleLanguages value; nil restores the system default.
    var languages: [String]? {
        switch self {
        case .system: return nil
        case .english: return ["en"]
        case .traditionalChinese: return ["zh-Hant"]
        }
    }

    static var current: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "appLanguage")
            if let languages = newValue.languages {
                UserDefaults.standard.set(languages, forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
        }
    }

    /// Starts the app again and ends this process. The replacement process
    /// reads the persisted choice, so the new language is live immediately.
    @MainActor
    static func relaunch() {
        if Bundle.main.bundlePath.hasSuffix(".app") {
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                               configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if error != nil { NSApp.presentError(error!) }
                exit(0)
            }
            return
        }
        // A bare SwiftPM binary has no bundle to hand to Launch Services.
        guard let executable = Bundle.main.executableURL else { return }
        do {
            try Process.run(executable, arguments: [])
            exit(0)
        } catch {
            NSApp.presentError(error)
        }
    }
}
