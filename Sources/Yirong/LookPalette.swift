import SwiftUI

struct LookPalette: View {
    let style: LookStyle

    private var colors: [Color] {
        switch style {
        case .fresh: return [Color(red: 0.81, green: 0.56, blue: 0.40), .pink.opacity(0.6), .orange.opacity(0.5)]
        case .polished: return [.brown, Color(red: 0.68, green: 0.46, blue: 0.41), .pink.opacity(0.5)]
        case .evening: return [.purple.opacity(0.7), .brown, Color(red: 0.62, green: 0.22, blue: 0.38)]
        case .classic: return [.black, .brown, .red]
        case .wuxia: return [.black, .gray, .red.opacity(0.7)]
        case .cyberpunk: return [.purple, .cyan, .indigo]
        case .peach: return [.orange.opacity(0.6), .pink.opacity(0.5), Color(red: 0.93, green: 0.46, blue: 0.33)]
        case .rose: return [.pink.opacity(0.6), Color(red: 0.75, green: 0.37, blue: 0.46), .pink]
        case .latte: return [.brown, Color(red: 0.66, green: 0.49, blue: 0.33),
                             Color(red: 0.77, green: 0.60, blue: 0.47)]
        case .softGlam: return [Color(red: 0.85, green: 0.74, blue: 0.54), .brown.opacity(0.7), .pink.opacity(0.5)]
        case .sparkling: return [.pink.opacity(0.4), .purple.opacity(0.4), Color(red: 0.9, green: 0.84, blue: 0.73)]
        case .festival: return [.purple.opacity(0.5), .cyan.opacity(0.6), .pink.opacity(0.7)]
        case .villageElder: return [Color(red: 0.80, green: 0.58, blue: 0.44),
                                    .brown.opacity(0.7), .orange.opacity(0.5)]
        case .animated: return [.cyan.opacity(0.7), .orange.opacity(0.6), .indigo.opacity(0.6)]
        case .dwarf: return [.brown.opacity(0.8), .orange.opacity(0.6), .gray]
        case .caricature: return [.black, .purple.opacity(0.5), .yellow.opacity(0.6)]
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(colors.indices, id: \.self) { index in
                Capsule().fill(colors[index]).frame(width: 9, height: 28)
            }
        }
        .accessibilityHidden(true)
    }
}
