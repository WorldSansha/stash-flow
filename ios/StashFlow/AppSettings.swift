import Foundation
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    @AppStorage("stashURL") var stashURL: String = ""
    @AppStorage("stashAPIKey") var stashAPIKey: String = ""
    @AppStorage("gatewayURL") var gatewayURL: String = ""
    @AppStorage("rifeMaxHeight") var rifeMaxHeight: Int = 1080
    @AppStorage("rifeBitrateMbps") var rifeBitrateMbps: Int = 16
    @AppStorage("rifeEnhanceMode") var rifeEnhanceModeRaw: String = EnhanceMode.off.rawValue
    @AppStorage("defaultPlaybackMode") var defaultPlaybackModeRaw: String = PlaybackMode.original.rawValue
    @AppStorage("tapCardOpensDetail") var tapCardOpensDetail: Bool = true
    @AppStorage("accentPreset") var accentPresetRaw: String = AccentPreset.abyssWhite.rawValue
    @AppStorage("cardDensity") var cardDensityRaw: String = CardDensity.standard.rawValue

    var accentPreset: AccentPreset {
        get { AccentPreset(rawValue: accentPresetRaw) ?? .abyssWhite }
        set { accentPresetRaw = newValue.rawValue }
    }

    var accentColor: Color { accentPreset.color }

    var cardDensity: CardDensity {
        get { CardDensity(rawValue: cardDensityRaw) ?? .standard }
        set { cardDensityRaw = newValue.rawValue }
    }

    var normalizedStashURL: String {
        Self.normalizeBaseURL(stashURL)
    }

    var normalizedGatewayURL: String {
        Self.normalizeBaseURL(gatewayURL)
    }

    var defaultPlaybackMode: PlaybackMode {
        get { PlaybackMode(rawValue: defaultPlaybackModeRaw) ?? .rife2x }
        set { defaultPlaybackModeRaw = newValue.rawValue }
    }

    var rifeEnhanceMode: EnhanceMode {
        get { EnhanceMode(rawValue: rifeEnhanceModeRaw) ?? .off }
        set { rifeEnhanceModeRaw = newValue.rawValue }
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.isEmpty && !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    func resolveStashMediaURL(_ rawPathOrURL: String?) -> URL? {
        guard let raw = rawPathOrURL, !raw.isEmpty else { return nil }
        guard let base = URL(string: normalizedStashURL) else { return URL(string: raw) }

        if raw.hasPrefix("/") {
            return URL(string: normalizedStashURL + raw)
        }
        guard var comp = URLComponents(string: raw) else { return URL(string: raw) }
        if comp.host == "127.0.0.1" || comp.host == "localhost" {
            comp.scheme = base.scheme
            comp.host = base.host
            comp.port = base.port
        }
        return comp.url
    }

    func resolveGatewayURL(_ rawURL: String) -> URL? {
        guard let base = URL(string: normalizedGatewayURL) else { return URL(string: rawURL) }
        if rawURL.hasPrefix("/") {
            return URL(string: normalizedGatewayURL + rawURL)
        }
        guard var comp = URLComponents(string: rawURL) else { return URL(string: rawURL) }
        if comp.host == "127.0.0.1" || comp.host == "localhost" {
            comp.scheme = base.scheme
            comp.host = base.host
            comp.port = base.port
        }
        return comp.url
    }
}
