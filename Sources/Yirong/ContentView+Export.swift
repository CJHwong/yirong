import FaceSwapKit
import SwiftUI

/// The export sheet and its controls.
extension ContentView {

// MARK: Export

var exportSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
        Text("Export Video").font(.headline)

        switch export.state {
        case .running(let frames, let total, let perFrame):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(frames), total: Double(max(total, 1)))
                Text(verbatim: "\(frames)/\(total) · \(Int(perFrame)) ms per frame")
                    .font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
                if perFrame > 0, total > frames {
                    Text(remaining(frames: total - frames, perFrame: perFrame))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .preparing:
            ProgressView().frame(maxWidth: .infinity)
        case .finished(let url):
            Label(url.lastPathComponent, systemImage: "checkmark.circle")
                .foregroundStyle(.green)
        case .failed(let reason):
            Text(reason).font(.caption).foregroundStyle(Color.red).lineLimit(4)
        case .idle:
            Form {
                Picker("Model", selection: $export.settings.modelID) {
                    ForEach(SwapModelSpec.all) { Text($0.displayName).tag($0.id) }
                }
                Toggle("Restore detail (slow)", isOn: $export.settings.enhance)
                    .help("Runs GFPGAN over every frame. Far too slow for the live preview, but worth it for a file.")
                Toggle("Respect occlusion", isOn: $export.settings.occlusion)
                Toggle("Keep original mouth", isOn: $export.settings.mouthMask)
                Toggle("Swap every face", isOn: $export.settings.allFaces)
            }
            .formStyle(.grouped)
            Text("export.note").font(.caption).foregroundStyle(.secondary)
        }

        HStack {
            Spacer()
            if export.isRunning {
                Button("Cancel") { export.cancel() }
            } else {
                Button("Close") { export.isPresented = false; export.state = .idle }
                Button("Choose Video…") { chooseVideo() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!engine.sourceLoaded)
            }
        }
    }
    .padding(20)
    .frame(width: 420)
}

private func remaining(frames: Int, perFrame: Double) -> String {
    let seconds = Int(Double(frames) * perFrame / 1000)
    let minutes = seconds / 60
    return minutes > 0
        ? String(format: String(localized: "export.remainingMinutes"), minutes, seconds % 60)
        : String(format: String(localized: "export.remainingSeconds"), seconds)
}

private func chooseVideo() {
    let open = NSOpenPanel()
    open.allowedContentTypes = [.movie]
    open.message = String(localized: "export.chooseInput")
    guard open.runModal() == .OK, let input = open.url else { return }

    let save = NSSavePanel()
    save.allowedContentTypes = [.quickTimeMovie]
    save.nameFieldStringValue = input.deletingPathExtension().lastPathComponent + " swapped.mov"
    save.message = String(localized: "export.chooseOutput")
    guard save.runModal() == .OK, let output = save.url else { return }

    export.run(source: input, destination: output,
               modelsDirectory: ModelLocator.directory,
               sourceFace: gallery.selected?.url)
}
}
