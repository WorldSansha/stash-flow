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
    var inkColor: Color {
        switch self {
        case .abyssWhite, .cyan, .orange:
            return Color(red: 13/255, green: 13/255, blue: 14/255)
        case .indigo, .purple, .pink:
            return Color(red: 245/255, green: 245/255, blue: 247/255)
        }
    }
}

enum SFMetrics {
    static let cardRadius: CGFloat = 14
    static let thumbRadius: CGFloat = 10
    static let panelRadius: CGFloat = 14
    static let pagePaddingWide: CGFloat = 24
    static let pagePaddingCompact: CGFloat = 16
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

/// Exact AbyssStash design tokens (refined 4-tier charcoal elevation)
enum SFTheme {
    // Surfaces & Canvas
    static let canvas = Color(red: 30/255, green: 30/255, blue: 30/255)                 // #1E1E1E
    static let canvasDeep = Color.black                                                // #000000
    static let surface = Color(red: 42/255, green: 42/255, blue: 42/255)               // #2A2A2A
    static let surfaceElevated = Color(red: 54/255, green: 54/255, blue: 54/255)       // #363636
    static let cardFill = Color(red: 44/255, green: 44/255, blue: 44/255)              // #2C2C2C

    // Ink / Typography
    static let ink = Color(red: 245/255, green: 245/255, blue: 245/255)                // #F5F5F5
    static let inkSoft = Color(red: 200/255, green: 200/255, blue: 200/255)            // #C8C8C8
    static let muted = Color(red: 158/255, green: 158/255, blue: 158/255)              // #9E9E9E

    // Borders & Top-Lit Rim
    static let border = Color.white.opacity(0.09)                                      // --as-line
    static let borderStrong = Color.white.opacity(0.18)                                // --as-line-strong
    static var topLitBorder: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.15), Color.white.opacity(0.04)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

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

// MARK: - Shared Interaction & Surface Helpers

struct SFPressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

extension View {
    func sfCardChrome(radius: CGFloat = SFMetrics.cardRadius, fill: Color = SFTheme.cardFill) -> some View {
        self
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(SFTheme.topLitBorder, lineWidth: 1)
            )
    }

    func sfGlassCircle(size: CGFloat = 40) -> some View {
        self
            .frame(width: size, height: size)
            .background(Color(white: 0.14).opacity(0.56))
            .background(.ultraThinMaterial)
            .clipShape(Circle())
            .overlay(Circle().stroke(SFTheme.topLitBorder, lineWidth: 1))
    }

    func sfGlassCapsule() -> some View {
        self
            .background(Color(white: 0.14).opacity(0.56))
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(SFTheme.topLitBorder, lineWidth: 1))
    }
}

// MARK: - iOS 16 Compatible FlowLayout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { acc, row in
            acc + row.height
        } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let measuredWidth = rows.map(\.width).max() ?? 0
        return CGSize(width: min(maxWidth, measuredWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x: CGFloat
            switch alignment {
            case .center:
                x = bounds.minX + (bounds.width - row.width) / 2
            case .trailing:
                x = bounds.maxX - row.width
            default:
                x = bounds.minX
            }
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let addedWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && addedWidth > maxWidth {
                rows.append(current)
                current = Row(items: [(subview, size)], width: size.width, height: size.height)
            } else {
                current.items.append((subview, size))
                current.width = addedWidth
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

// MARK: - Unified Empty, Error & Skeleton Views

struct SFEmptyStateView: View {
    let icon: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .light))
                .foregroundColor(SFTheme.muted)
                .padding(16)
                .background(SFTheme.surface, in: Circle())
                .overlay(Circle().stroke(SFTheme.border, lineWidth: 1))

            Text(title)
                .font(.headline)
                .foregroundColor(SFTheme.ink)

            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(SFTheme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(SFTheme.accentInk)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(SFTheme.accent, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SFErrorStateView: View {
    let title: String
    let message: String
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36, weight: .medium))
                .foregroundColor(SFTheme.gold)
                .padding(16)
                .background(SFTheme.gold.opacity(0.12), in: Circle())

            Text(title)
                .font(.headline)
                .foregroundColor(SFTheme.ink)

            Text(message)
                .font(.subheadline)
                .foregroundColor(SFTheme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            HStack(spacing: 12) {
                Button("重试", action: retry)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(SFTheme.accentInk)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(SFTheme.accent, in: Capsule())

                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(SFTheme.ink)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(SFTheme.surfaceElevated, in: Capsule())
                        .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))
                }
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SFSceneSkeletonGrid: View {
    let columns: [GridItem]
    var count: Int = 8
    @State private var pulse = false

    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Color.clear
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .background(SFTheme.surfaceElevated)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(SFTheme.surfaceElevated)
                            .frame(height: 14)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(SFTheme.surfaceElevated.opacity(0.7))
                            .frame(width: 120, height: 11)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .sfCardChrome()
                .opacity(pulse ? 0.55 : 0.92)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
