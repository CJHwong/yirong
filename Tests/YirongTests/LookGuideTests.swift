import AppKit
import XCTest
import SwiftUI
@testable import Yirong

@MainActor
final class LookGuideTests: XCTestCase {
    func testEveryPresetRestrictsChangesToTheFace() {
        for style in LookStyle.allCases where !style.isTransformation {
            let prompt = style.prompt(intensity: .balanced)
            XCTAssertTrue(prompt.contains("Apply makeup only"))
            XCTAssertTrue(prompt.contains("Do not reshape"))
            XCTAssertTrue(prompt.contains("Keep my hair, clothing, accessories, and background unchanged"))
            XCTAssertTrue(prompt.contains("same person"))
        }
    }

    func testFunPresetsTransformWithoutNamingProtectedCharacters() {
        for style in LookStyle.allCases where style.isTransformation {
            let prompt = style.prompt(intensity: .bold)
            XCTAssertTrue(prompt.contains("original character"))
            XCTAssertTrue(prompt.contains("Do not copy or imitate any existing copyrighted character"))
            XCTAssertTrue(prompt.contains("Keep the pose, framing"))
            for name in ["Shrek", "Disney", "Pixar", "DreamWorks", "Ghibli", "Shrek the Third"] {
                XCTAssertNil(prompt.range(of: name), "\(style) must not name a protected character or studio")
            }
            XCTAssertNil(prompt.range(of: "swamp"))
            XCTAssertNil(prompt.range(of: "ogre"))
            XCTAssertNil(prompt.range(of: "chibi"))
            XCTAssertNil(prompt.range(of: "Apply makeup only"))
        }
        XCTAssertEqual(LookStyle.allCases.filter { $0.isTransformation }.count, 4)
    }

    func testPromptRequiresThePhotoCopiedAndTheChatOpened() throws {
        let draft = LookDraft()
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        draft.setSource(try sampleImage())
        XCTAssertFalse(draft.copyPrompt(to: clipboard))
        XCTAssertTrue(draft.copyPhoto(to: clipboard))
        XCTAssertNotNil(LookImages.read(from: clipboard))
        XCTAssertFalse(draft.copyPrompt(to: clipboard))
        draft.chatOpened = true
        XCTAssertTrue(draft.copyPrompt(to: clipboard))
        XCTAssertEqual(clipboard.string(forType: .string), draft.prompt)
    }

    func testTraditionalChinesePromptsCoverEveryStyleAndIntensity() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundle = try XCTUnwrap(Bundle(url: root.appendingPathComponent("Localization/zh-Hant.lproj")))
        for style in LookStyle.allCases {
            for intensity in LookIntensity.allCases {
                let prompt = style.prompt(intensity: intensity, bundle: bundle)
                if style.isTransformation {
                    XCTAssertTrue(prompt.contains("原創角色"))
                    XCTAssertTrue(prompt.contains("不得複製或模仿任何受版權保護的既有角色"))
                } else {
                    XCTAssertTrue(prompt.contains("只能在原有臉孔上加上彩妝"))
                    XCTAssertTrue(prompt.contains("不得改變五官結構"))
                    XCTAssertTrue(prompt.contains("保持頭髮、服裝、配件與背景不變"))
                }
                XCTAssertNil(prompt.range(of: "[A-Za-z]", options: .regularExpression))
            }
        }
        XCTAssertEqual(Bundle.preferredLocalizations(from: ["en", "zh-Hant"], forPreferences: ["zh-TW"]), ["zh-Hant"])
    }

    func testStyleGroupsEachContainFourChoices() {
        for category in LookCategory.allCases {
            XCTAssertEqual(LookStyle.allCases.filter { $0.category == category }.count, 4)
        }
    }

    func testReplacingSourceResetsTransferAndResult() throws {
        let draft = LookDraft()
        draft.promptCopied = true
        draft.result = try sampleImage()
        draft.setSource(try sampleImage())
        XCTAssertFalse(draft.photoCopied)
        XCTAssertFalse(draft.promptCopied)
        XCTAssertNil(draft.result)
    }

    func testClipboardRejectsTextAndRemoteLinks() {
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        clipboard.setString("https://example.com/portrait.png", forType: .string)
        XCTAssertNil(LookImages.read(from: clipboard))
    }

    func testPausedEngineRejectsFramesUntilResumed() {
        let engine = SwapEngine()
        XCTAssertTrue(engine.canAcceptFrame())
        engine.setCapturePaused(true)
        XCTAssertFalse(engine.canAcceptFrame())
        engine.setCapturePaused(false)
        XCTAssertTrue(engine.canAcceptFrame())
    }

    func testClosingGuideResumesEngineAndReopensAtThePhotoStage() throws {
        let engine = SwapEngine()
        let controller = LookWindowController()
        controller.draft.setSource(try sampleImage())
        controller.draft.style = .cyberpunk
        controller.draft.stage = .send
        controller.draft.photoCopied = true
        controller.draft.chatOpened = true
        controller.onClose = { engine.setCapturePaused(false) }
        engine.setCapturePaused(true)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))

        XCTAssertTrue(engine.canAcceptFrame())
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.draft.cameraActive)
        XCTAssertEqual(controller.draft.stage, .photo)
        XCTAssertNotNil(controller.draft.source)
        XCTAssertEqual(controller.draft.style, .cyberpunk)
        XCTAssertFalse(controller.draft.photoCopied)
        XCTAssertFalse(controller.draft.chatOpened)
    }

    func testWindowHoldsNoToolbarAndDraftAdvancesAndSavesOnlyOnce() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = LookWindowController()
        controller.draft.setSource(try sampleImage())
        var saves = 0
        let save: (NSImage, String) -> String? = { _, name in
            XCTAssertEqual(name, "Rose Glow")
            saves += 1
            return nil
        }
        controller.show(save: save)
        let window = try XCTUnwrap(NSApplication.shared.windows.first { $0.title == "Create a Look" })
        defer { window.close() }
        window.orderOut(nil)
        XCTAssertNil(window.toolbar)
        XCTAssertEqual(window.subtitle, String(localized: "Photo"))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertGreaterThanOrEqual(window.contentMinSize.width, 960)

        let draft = controller.draft
        XCTAssertEqual(draft.stage, .photo)
        XCTAssertTrue(draft.canAdvance)
        draft.advance(using: save)
        XCTAssertEqual(draft.stage, .style)
        draft.goBack()
        XCTAssertEqual(draft.stage, .photo)
        draft.advance(using: save)
        XCTAssertEqual(draft.stage, .style)
        draft.advance(using: save)
        XCTAssertEqual(draft.stage, .send)
        draft.advance(using: save)
        XCTAssertEqual(draft.stage, .importImage)

        draft.result = try sampleImage()
        XCTAssertFalse(draft.canAdvance)
        draft.resultName = "Rose Glow"
        XCTAssertTrue(draft.canAdvance)
        draft.advance(using: save)
        XCTAssertTrue(draft.resultSaved)
        XCTAssertFalse(draft.canAdvance)
        XCTAssertEqual(saves, 1)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(saves, 1)
    }

    func testDraftGatesEachStageOfTheFlow() throws {
        let draft = LookDraft()
        XCTAssertFalse(draft.canAdvance)
        XCTAssertFalse(draft.canGoBack)
        draft.advance(using: { _, _ in nil })
        XCTAssertEqual(draft.stage, .photo)

        draft.setSource(try sampleImage())
        XCTAssertTrue(draft.canAdvance)
        draft.advance(using: { _, _ in nil })
        XCTAssertEqual(draft.stage, .style)
        draft.advance(using: { _, _ in nil })
        XCTAssertEqual(draft.stage, .send)

        draft.busy = true
        XCTAssertFalse(draft.canAdvance)
        XCTAssertFalse(draft.canGoBack)
        draft.busy = false
        draft.advance(using: { _, _ in nil })
        XCTAssertEqual(draft.stage, .importImage)

        draft.result = try sampleImage()
        XCTAssertFalse(draft.canAdvance)
        draft.resultName = "   "
        XCTAssertFalse(draft.canAdvance)
        draft.resultName = "Rose Glow"
        XCTAssertTrue(draft.canAdvance)
        draft.goBack()
        XCTAssertEqual(draft.stage, .send)
        draft.goBack()
        XCTAssertEqual(draft.stage, .style)
        draft.goBack()
        XCTAssertEqual(draft.stage, .photo)
    }

    func testForwardSaveReturnsSuccessAsNilAndFailureAsMessage() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = LookWindowController()
        let image = try sampleImage()
        controller.show { input, _ in
            input == image ? nil : "gallery failed"
        }
        let window = try XCTUnwrap(NSApplication.shared.windows.first { $0.title == "Create a Look" })
        defer { window.close() }
        window.orderOut(nil)
        let forward = try XCTUnwrap(controller.forwardSave)
        XCTAssertNil(forward(image, "Rose Glow"))
        XCTAssertEqual(forward(try sampleImage(), "Rose Glow"), "gallery failed")
    }

    func testImportAutoPasteSkipsTheClipboardThatStillHoldsTheCopiedPhoto() throws {
        let draft = LookDraft()
        draft.setSource(try sampleImage())
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        XCTAssertFalse(draft.clipboardStillHoldsTheCopiedPhoto)

        draft.copyPhoto(to: clipboard)
        XCTAssertTrue(draft.clipboardStillHoldsTheCopiedPhoto)

        // The browser puts a new image on the same clipboard.
        clipboard.clearContents()
        clipboard.writeObjects([try sampleImage()])
        XCTAssertFalse(draft.clipboardStillHoldsTheCopiedPhoto)

        draft.setSource(try sampleImage())
        XCTAssertFalse(draft.clipboardStillHoldsTheCopiedPhoto)
    }

    func testNativeSelectorWritesTheChosenIntensity() {
        var intensity = LookIntensity.balanced
        let picker = LookSegmentedPicker(choices: LookIntensity.allCases, title: { $0.title }, label: "Intensity",
                                        selection: Binding(get: { intensity }, set: { intensity = $0 }))
        let coordinator = picker.makeCoordinator()
        let control = NSSegmentedControl(labels: ["Subtle", "Balanced", "Bold"], trackingMode: .selectOne,
                                         target: coordinator, action: nil)
        control.selectedSegment = 2
        coordinator.select(control)
        XCTAssertEqual(intensity, .bold)
        control.selectedSegment = 0
        coordinator.select(control)
        XCTAssertEqual(intensity, .subtle)
    }

    func testChangingStyleReplacesPromptAndRequiresAnotherCopy() {
        let draft = LookDraft()
        draft.prompt = "Custom text"
        draft.promptCopied = true
        draft.style = .classic
        draft.intensity = .bold
        draft.updatePrompt()
        XCTAssertTrue(draft.prompt.contains("red lipstick"))
        XCTAssertTrue(draft.prompt.contains("stronger makeup colors"))
        XCTAssertFalse(draft.promptCopied)
    }

    func testFaceValidationRejectsMultipleFaces() async throws {
        let sample = try sampleImage()
        let pair = NSImage(size: NSSize(width: 1024, height: 512))
        pair.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1024, height: 512).fill()
        sample.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512))
        sample.draw(in: NSRect(x: 512, y: 0, width: 512, height: 512))
        pair.unlockFocus()
        do {
            try await LookImages.validate(pair)
            XCTFail("A photo with multiple faces must not enter the gallery.")
        } catch {
            XCTAssertEqual(error as? LookImageError, .faceCount)
        }
    }

    func testFaceValidationAcceptsPortraitAndRejectsBlankImage() async throws {
        try await LookImages.validate(try sampleImage())
        let blank = NSImage(size: NSSize(width: 256, height: 256))
        blank.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 256, height: 256).fill()
        blank.unlockFocus()
        do {
            try await LookImages.validate(blank)
            XCTFail("A blank image must not enter the gallery.")
        } catch {
            XCTAssertEqual(error as? LookImageError, .faceCount)
        }
    }

    private func sampleImage() throws -> NSImage {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try XCTUnwrap(NSImage(contentsOf: root.appendingPathComponent("Resources/Samples/Sample 0.jpg")))
    }
}
