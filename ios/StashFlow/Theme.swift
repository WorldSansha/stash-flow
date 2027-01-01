import SwiftUI

enum SFTheme {
    static let canvas = Color(red: 0.045, green: 0.052, blue: 0.072)
    static let surface = Color(red: 0.088, green: 0.098, blue: 0.130)
    static let surfaceElevated = Color(red: 0.125, green: 0.138, blue: 0.180)
    static let border = Color.white.opacity(0.08)
    static let accent = Color.cyan
    static let accentGradient = LinearGradient(
        colors: [Color.cyan, Color(red: 0.28, green: 0.56, blue: 1.0)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
