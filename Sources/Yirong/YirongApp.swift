import SwiftUI

@main
struct YirongApp: App {
    var body: some Scene {
        WindowGroup("Deep Live Cam") {
            ContentView()
        }
        .commands {
            // Replaces the default New Item entry, which this app has no use for.
            CommandGroup(replacing: .newItem) {
                Button("Choose Source Face…") {
                    NotificationCenter.default.post(name: .chooseSourceFace, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}
