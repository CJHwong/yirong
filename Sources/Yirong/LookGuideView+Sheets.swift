import SwiftUI

/// The sheets of the Create a Look window.
extension LookGuideView {

// MARK: Sheets

var guideHelp: some View {
    VStack(alignment: .leading, spacing: 16) {
        Text("About Create a Look").font(.headline)
        Text("Your photo stays in Yirong until you paste it into another app.")
        Text("Makeup looks preserve your facial structure. Fun looks redraw you as a stylized original character.")
        Text("Live face swaps may not preserve every detail.")
        Text("The main camera pauses while this window is open. Start the camera only when you need a photo.")
        Text("You can close this window and resume your draft while Yirong is open.")
        HStack {
            Spacer()
            Button("Done") { draft.showingHelp = false }.keyboardShortcut(.defaultAction)
        }
    }
    .padding(20).frame(width: 380)
}
}
