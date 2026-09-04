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
                Button("Choose Source Face…") {
                    NotificationCenter.default.post(name: .chooseSourceFace, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Take Photo") {
                    NotificationCenter.default.post(name: .takePhoto, object: nil)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }
}
