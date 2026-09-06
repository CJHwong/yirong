import SwiftUI

@main
struct YirongApp: App {
    var body: some Scene {
        WindowGroup("易容 Yirong") {
            ContentView()
        }
        .commands {
            // Replaces the default New Item entry, which this app has no use for.
            CommandGroup(replacing: .newItem) {
                Button("Add Face…") {
                    NotificationCenter.default.post(name: .chooseSourceFace, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Take Photo") {
                    NotificationCenter.default.post(name: .takePhoto, object: nil)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("Create a Look…") {
                    NotificationCenter.default.post(name: .createLook, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button("Export Video…") {
                    NotificationCenter.default.post(name: .exportVideo, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("Record") {
                    NotificationCenter.default.post(name: .toggleRecording, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
