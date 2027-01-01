import SwiftUI

enum AccentPreset: String, CaseIterable, Identifiable {
    case abyssWhite = "abyssWhite"
    case cyan = "cyan"
    case indigo = "indigo"
    case purple = "purple"
    case pink = "pink"
    case orange = "orange"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .abyssWhite: return "Abyss 极简白 (默认)"
        case .cyan: return "冰川青"
        case .indigo: return "极光蓝"
        case .purple: return "霓虹紫"
        case .pink: return "樱花粉"
        case .orange: return "琥珀橙"
        }
    }

    var color: Color {
        switch self {
        case .abyssWhite: return Color(red: 0.96, green: 0.96, blue: 0.97) // #F5F5F7
        case .cyan: return .cyan
        case .indigo: return Color(red: 0.36, green: 0.54, blue: 1.0)
        case .purple: return Color(red: 0.72, green: 0.44, blue: 1.0)
        case .pink: return Color(red: 1.0, green: 0.36, blue: 0.62)
        case .orange: return .orange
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
        case .compact: return 210
        case .standard: return 265
        case .large: return 340
        }
    }

    var sceneMaxWidth: CGFloat {
        switch self {
        case .compact: return 280
        case .standard: return 360
        case .large: return 460
        }
    }
}

/// Exact AbyssStash design tokens (tokens.css)
enum SFTheme {
    // Surfaces & Canvas
    static let canvas = Color(red: 38/255, green: 38/255, blue: 38/255)                 // #262626
    static let canvasDeep = Color.black                                                // #000000
    static let surface = Color(red: 46/255, green: 46/255, blue: 46/255)               // #2E2E2E
    static let surfaceElevated = Color(red: 58/255, green: 58/255, blue: 58/255)       // #3A3A3A
    static let cardFill = Color(red: 68/255, green: 68/255, blue: 68/255).opacity(0.72) // rgba(68,68,68,0.72)

    // Ink / Typography
    static let ink = Color(red: 245/255, green: 245/255, blue: 245/255)                // #F5F5F5
    static let inkSoft = Color(red: 200/255, green: 200/255, blue: 200/255)            // #C8C8C8
    static let muted = Color(red: 178/255, green: 178/255, blue: 178/255)              // #B2B2B2

    // Borders
    static let border = Color.white.opacity(0.10)                                      // --as-line
    static let borderStrong = Color.white.opacity(0.20)                                // --as-line-strong

    // Semantic Pill Colors
    static let accent = Color(red: 245/255, green: 245/255, blue: 247/255)             // #F5F5F7
    static let accentInk = Color(red: 13/255, green: 13/255, blue: 14/255)             // #0D0D0E
    static let gold = Color(red: 255/255, green: 203/255, blue: 107/255)               // #FFCB6B
    static let lavender = Color(red: 207/255, green: 178/255, blue: 255/255)           // #CFB2FF
    static let skyBlue = Color(red: 96/255, green: 165/255, blue: 250/255)             // #60A5FA
    static let success = Color(red: 115/255, green: 214/255, blue: 149/255)            // #73D695

    /// AbyssStash 5-tier rating banner colors (.rating-banner[data-as-rating-tier])
    static func ratingTierColors(for starRating: Double) -> (bg: Color, fg: Color) {
        let tier = Int(starRating.rounded())
        switch tier {
        case 5...:
            return (Color(red: 70/255, green: 46/255, blue: 8/255).opacity(0.92),
                    Color(red: 255/255, green: 223/255, blue: 153/255))
        case 4:
            return (Color(red: 26/255, green: 66/255, blue: 48/255).opacity(0.92),
                    Color(red: 190/255, green: 249/255, blue: 210/255))
        case 3:
            return (Color(red: 25/255, green: 53/255, blue: 85/255).opacity(0.92),
                    Color(red: 198/255, green: 230/255, blue: 255/255))
        case 2:
            return (Color(red: 84/255, green: 39/255, blue: 14/255).opacity(0.92),
                    Color(red: 255/255, green: 219/255, blue: 190/255))
        default:
            return (Color(red: 83/255, green: 28/255, blue: 38/255).opacity(0.92),
                    Color(red: 255/255, green: 205/255, blue: 213/255))
        }
    }
}
