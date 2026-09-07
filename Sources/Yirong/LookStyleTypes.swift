import Foundation

enum LookCategory: String, CaseIterable, Identifiable {
    case everyday, glamour, creative, fun
    var id: String { rawValue }
    var title: String {
        switch self {
        case .everyday: return String(localized: "Everyday")
        case .glamour: return String(localized: "Glamour")
        case .creative: return String(localized: "Creative")
        case .fun: return String(localized: "Fun")
        }
    }
}

enum LookStage: Int, CaseIterable, Identifiable {
    case photo, style, send, importImage
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .photo: return String(localized: "Photo")
        case .style: return String(localized: "Style")
        case .send: return String(localized: "Send")
        case .importImage: return String(localized: "Import")
        }
    }
}
