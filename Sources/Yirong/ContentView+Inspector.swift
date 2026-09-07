import FaceSwapKit
import SwiftUI

/// The settings inspector on the right of the main window.
extension ContentView {

// MARK: Inspector

/// The inspector.
///
/// Ordered the way the work goes: where the video comes from, whose face
/// goes on, which swapper does it, then how it should look, then what to do
/// when it goes wrong, then what it costs. Every row carries a tooltip,
/// because none of these names explains itself on sight.
var settings: some View {
    Form {
        Section("Video") {
            Picker("Source", selection: $selectedSource) {
                ForEach(devices, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(FrameSourceID.camera(device.uniqueID))
                }
                Divider()
                Text(capturingWindow ? "Window" : "Choose Window\u{2026}")
                    .tag(FrameSourceID.window)
            }
            .onChange(of: selectedSource) { previous, source in
                sourceBeforePicker = previous
                capture(source)
            }
                                        // swiftlint:disable:next line_length
                                        .help("Where the frames come from: a camera, or another app's window. Choosing a window opens the macOS picker.")

            // A mirrored window is a window with backwards text in it.
            if selectedSource.isCamera {
                            Toggle("Mirror preview", isOn: $engine.mirrorPreview)
                                        // swiftlint:disable:next line_length
                                        .help("Shows the preview the way a mirror would. Recordings and exports keep the camera's own orientation.")
            }
        }

        Section("Source Face") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                // Ahead of the faces, because an empty-looking gallery is
                // exactly when someone needs them and the toolbar is the
                // last place they look.
                actionTile("photo.badge.plus",
                           "Add a face from a photo on disk (\u{2318}O)",
                           action: chooseSource)
                actionTile("camera",
                           "Take a face with the camera, after counting down from three (\u{2318}\u{21E7}P)",
                           action: takePhoto)
                    .disabled(engine.previewImage == nil || countdown != nil)
                actionTile("sparkles", "Create a facial look with Gemini or ChatGPT",
                           action: showLookGuide)
                ForEach(gallery.faces) { face in
                    faceTile(face)
                }
            }
            .padding(.vertical, 2)
            .help("Choose a face, add a photo, take a photo, or create a facial look.")
            if let problem = gallery.lastError {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Color.red)
                    .lineLimit(3)
            }
        }

        Section("Swap") {
            Picker("Swapper", selection: $engine.modelID) {
                ForEach(SwapModelSpec.all) { spec in
                    Text(spec.isInstalled(in: ModelLocator.directory)
                         ? spec.displayName
                         : "\(spec.displayName) (not installed)")
                        .tag(spec.id)
                            }
            }
                        // swiftlint:disable:next line_length
                        .help("The model that does the swap. They differ in likeness, in how they handle a turned head, and in speed.")
            if let note = SwapModelSpec.all.first(where: { $0.id == engine.modelID })?.licenceNote {
                Text(note)
                    .font(.caption)
                                    .foregroundStyle(.secondary)
            }
            Toggle("Swap every face in view", isOn: $engine.allFaces)
                                // swiftlint:disable:next line_length
                                .help("Swaps everyone in the frame instead of the largest face alone. Each extra face costs another full swap.")
            LabeledContent("Strength") {
                Slider(value: $engine.opacity, in: 0...1)
            }
            .help("How far to go towards the new face. Below full strength the real face shows through.")
        }

        Section("Realism") {
            Toggle("Keep the real mouth", isOn: $engine.mouthMask)
                .help("Leaves your own mouth in place so speech matches the sound. Costs about 7 ms a frame.")
            if engine.mouthMask {
                LabeledContent("Mouth area") {
                    Slider(value: $engine.mouthMaskSize, in: 0.2...2)
                            }
                .help("How much around the mouth to keep. Raise it if the chin or the teeth look wrong.")
            }
            Toggle("Keep hands and objects in front", isOn: $engine.occlusionMask)
                                // swiftlint:disable:next line_length
                                .help("Detects what is in front of the face, such as a hand, and leaves it on top instead of swapping over it. Costs about 28 ms a frame.")
            if engine.occlusionMask && !engine.occluderReady {
                Text("Loading occluder\u{2026}")
                    .font(.caption)
                                    .foregroundStyle(.secondary)
            }
            LabeledContent("Match lighting") {
                Slider(value: $engine.colourMatch, in: 0...1)
            }
                        // swiftlint:disable:next line_length
                        .help("Shifts the new face towards the lighting of the one it replaces. Usually subtle: the swapper already sees the target.")
            LabeledContent("Sharpen") {
                Slider(value: $engine.sharpness, in: 0...1.5)
                    }
                                        // swiftlint:disable:next line_length
                                        .help("The swap comes out of a small square and is enlarged, which softens it. This puts the detail back.")
        }

        Section("Stability") {
            Toggle("Pause when the swap slips", isOn: $engine.skipPoorFaces)
                                // swiftlint:disable:next line_length
                                .help("Holds the picture when the face turns too far, or changes shape abruptly enough that the swap would slide off and show the real face.")
            Toggle("Hold the last frame when the face is lost", isOn: $engine.holdOnLostFace)
                                // swiftlint:disable:next line_length
                                .help("Keeps showing the last good swap for as long as no face is found, rather than revealing the real one. Turn it off to see the video as it is.")
        }

        Section("Performance") {
            LabeledContent("Frame rate") {
                Text("\(engine.framesPerSecond, format: .number.precision(.fractionLength(1))) fps")
                    .font(.system(.body, design: .monospaced))
            }
            .help("Finished frames a second, measured over the last few seconds.")
            Toggle("Fast face tracking", isOn: $engine.fastDetect)
                                // swiftlint:disable:next line_length
                                .help("Finds the face every third frame and reuses its position in between. Saves about 15 ms a frame, and the swap trails quick movement a little.")
            LabeledContent("Find the face", value: milliseconds(engine.lastTimings.detectMilliseconds))
                .help("Time spent locating the face and its landmarks.")
            LabeledContent("Swap", value: milliseconds(engine.lastTimings.swapMilliseconds))
                .help("Time spent in the swapper itself. The largest cost, and the one the model choice changes.")
                    LabeledContent("Blend", value: milliseconds(engine.lastTimings.compositeMilliseconds))
                .help("Time spent putting the new face back into the frame and softening its edge.")
            LabeledContent("Occlusion", value: milliseconds(engine.lastTimings.occlusionMilliseconds))
                .help("Time spent working out what is in front of the face. Zero when that is off.")
            LabeledContent("Face quality") {
                Text("\(engine.lastTimings.faceQuality, format: .number.precision(.fractionLength(2)))")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(engine.lastTimings.faceQuality < 0.3 ? Color.orange : Color.secondary)
            }
                        // swiftlint:disable:next line_length
                        .help("How square-on the face is, from 0 to 1. Under 0.30 turns orange, and is where a swap starts to slip.")
        }

        Section("Language") {
            Picker("Language", selection: $language) {
                ForEach(AppLanguage.allCases) { choice in
                    Text(verbatim: choice.pickerTitle).tag(choice)
                }
            }
            .help("Switches the interface and the generated prompts. Takes effect after a restart.")
            .onChange(of: language) { _, choice in
                guard choice != AppLanguage.current else { return }
                asksLanguageRestart = true
            }
            .confirmationDialog("Restart to apply the language",
                                isPresented: $asksLanguageRestart, titleVisibility: .visible) {
                Button("Restart Now") {
                    AppLanguage.current = language
                    AppLanguage.relaunch()
                }
                Button("Later", role: .cancel) { language = AppLanguage.current }
            } message: {
                Text("The language switches when Yirong starts again.")
            }
        }
    }
    .formStyle(.grouped)
}

/// A tile that adds a face rather than choosing one. Dashed and untinted,
/// so it reads as a slot to fill and never as a face that is selected.
private func actionTile(_ symbol: String, _ title: LocalizedStringKey,
                        action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(width: 62, height: 62)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
    }
    .buttonStyle(.plain)
    .help(title)
}

/// One thumbnail. The selected face carries an accent border, and the
/// bundled one cannot be deleted, since the gallery seeds it again anyway.
private func faceTile(_ face: FaceGallery.Face) -> some View {
    Button {
        gallery.select(face.id)
        engine.setSource(url: face.url)
    } label: {
        Group {
            if let thumbnail = face.thumbnail {
                Image(nsImage: thumbnail).resizable()
            } else {
                Image(systemName: "person.crop.square").resizable().scaledToFit().padding(12)
            }
        }
        .frame(width: 62, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(gallery.selectedID == face.id ? Color.accentColor : Color.secondary.opacity(0.25),
                              lineWidth: gallery.selectedID == face.id ? 2.5 : 1)
        }
    }
    .buttonStyle(.plain)
    .help(face.name)
    .contextMenu {
        Button("Remove", role: .destructive) { gallery.remove(face) }
    }
}

private func milliseconds(_ value: Double) -> String {
    value > 0 ? String(format: "%.0f ms", value) : "–"
}

var recordingTime: String {
    let seconds = Int(recorder.duration)
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

func toggleRecording() {
    guard let image = engine.previewImage else { return }
    recorder.toggle(width: image.width, height: image.height)
}
}
