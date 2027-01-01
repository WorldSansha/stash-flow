import SwiftUI

enum AccentPreset: String, CaseIterable, Identifiable {
    case cyan = "cyan"
    case indigo = "indigo"
    case purple = "purple"
    case pink = "pink"
    case orange = "orange"
    case mint = "mint"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cyan: return "冰川青"
        case .indigo: return "极光蓝"
        case .purple: return "霓虹紫"
        case .pink: return "樱花粉"
        case .orange: return "琥珀橙"
        case .mint: return "薄荷绿"
        }
    }

    var color: Color {
        switch self {
        case .cyan: return .cyan
        case .indigo: return Color(red: 0.36, green: 0.54, blue: 1.0)
        case .purple: return Color(red: 0.72, green: 0.44, blue: 1.0)
        case .pink: return Color(red: 1.0, green: 0.36, blue: 0.62)
        case .orange: return .orange
        case .mint: return .mint
        }
    }
}

enum CardDensity: String, CaseIterable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case large = "large"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return "紧凑 (多列)"
        case .standard: return "标准"
        case .large: return "大图"
        }
    }

    var sceneMinWidth: CGFloat {
        switch self {
        case .compact: return 200
        case .standard: return 255
        case .large: return 330
        }
    }

    var sceneMaxWidth: CGFloat {
        switch self {
        case .compact: return 270
        case .standard: return 350
        case .large: return 460
        }
    }
}

enum SFTheme {
    static let canvas = Color(red: 0.045, green: 0.052, blue: 0.072)
    static let surface = Color(red: 0.088, green: 0.098, blue: 0.130)
    static let surfaceElevated = Color(red: 0.125, green: 0.138, blue: 0.180)
    static let border = Color.white.opacity(0.08)
    static let accent = Color.cyan
}
