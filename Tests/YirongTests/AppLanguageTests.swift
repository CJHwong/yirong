import XCTest
@testable import Yirong

final class AppLanguageTests: XCTestCase {
    func testEachChoiceMapsToTheAppleLanguagesValue() {
        XCTAssertNil(AppLanguage.system.languages)
        XCTAssertEqual(AppLanguage.english.languages, ["en"])
        XCTAssertEqual(AppLanguage.traditionalChinese.languages, ["zh-Hant"])
    }

    func testSystemChoiceResolvesToChineseWhenTheSystemPrefersIt() {
        XCTAssertEqual(Bundle.preferredLocalizations(from: ["en", "zh-Hant"], forPreferences: ["zh-Hant"]),
                       ["zh-Hant"])
        XCTAssertEqual(Bundle.preferredLocalizations(from: ["en", "zh-Hant"], forPreferences: ["en"]),
                       ["en"])
    }

    func testSavingTheChoiceWritesAndRestoresAppleLanguages() {
        let defaults = UserDefaults.standard
        let original = defaults.stringArray(forKey: "AppleLanguages")
        let originalChoice = defaults.string(forKey: "appLanguage")
        defer {
            if let original {
                defaults.set(original, forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
            if let originalChoice {
                defaults.set(originalChoice, forKey: "appLanguage")
            } else {
                defaults.removeObject(forKey: "appLanguage")
            }
        }

        AppLanguage.current = .traditionalChinese
        XCTAssertEqual(AppLanguage.current, .traditionalChinese)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["zh-Hant"])

        AppLanguage.current = .english
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["en"])

        AppLanguage.current = .system
        // The merged lookup still sees the machine's global preference; what
        // the app controls is its own persistent domain, and that must be
        // clear of the override.
        let domain = Bundle.main.bundleIdentifier ?? ""
        let persistent = defaults.persistentDomain(forName: domain) as? [String: Any]
        XCTAssertNil(persistent?["AppleLanguages"] as? [String])
        XCTAssertEqual(AppLanguage.current, .system)
    }

    func testAnUnsetChoiceReadsAsSystem() {
        let defaults = UserDefaults.standard
        let original = defaults.string(forKey: "appLanguage")
        defer {
            if let original {
                defaults.set(original, forKey: "appLanguage")
            } else {
                defaults.removeObject(forKey: "appLanguage")
            }
        }
        defaults.removeObject(forKey: "appLanguage")
        XCTAssertEqual(AppLanguage.current, .system)
    }
}
