import SwiftUI

/// The stage instructions, the status line and the floating buttons.
extension LookGuideView {

// MARK: Instructions and status

private var instruction: String {
    switch draft.stage {
    case .photo:
        return draft.cameraActive
            ? String(localized: "Face the camera. Use even light and keep both eyes visible.")
            : String(localized: "Choose a photo or start the camera")
    case .style:
        return draft.style.category == .fun
            ? String(localized: "Choose a fun style.")
            : String(localized: "Choose a makeup style.")
    case .send:
        return String(localized: "Copy the photo, paste it into your chat, then copy the prompt.")
    case .importImage:
        return String(localized: "Wait for the generated image. Copy the image itself, then paste it here.")
    }
}

var header: some View {
    VStack(spacing: 8) {
        Text(instruction)
            .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
        if draft.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking the face…")
            }
            .font(.caption).padding(.horizontal, 14).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
        } else if let error = draft.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .font(.caption).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
        } else if let notice = draft.notice, draft.stage != .send {
            Text(notice)
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
        }
    }
    .padding(.top, 12)
}

var lastPhotoThumbnail: some View {
    VStack {
        Spacer()
        HStack {
            if draft.stage == .photo, livePreview, let source = draft.source {
                Button {
                    livePreview = false
                } label: {
                    Image(nsImage: source)
                        .resizable().scaledToFill()
                        .frame(width: 96, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.white.opacity(0.6), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Original photo preview"))
                .help(String(localized: "Original photo preview"))
            }
            Spacer()
        }
    }
    .padding(.leading, 16).padding(.bottom, 68)
}

var helpButton: some View {
    VStack {
        HStack {
            Button { draft.showingHelp = true } label: {
                Image(systemName: "questionmark.circle")
            }
            .modifier(LookButtonStyle())
            .accessibilityLabel(String(localized: "About Create a Look"))
            Spacer()
        }
        Spacer()
    }
    .padding(12)
}
}
