import AVFoundation
import Combine
import Foundation
import SwiftUI
import UIKit

struct ServerProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var stashURL = ""
    var apiKey = ""
    var gatewayURL = ""

    var normalized: Self {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.stashURL = AppSettings.normalizeBaseURL(stashURL)
        result.gatewayURL = AppSettings.normalizeBaseURL(gatewayURL)
        result.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    var validAddresses: Bool {
        func valid(_ value: String) -> Bool {
            guard !value.contains(where: \.isWhitespace),
                  let url = URLComponents(string: value),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty, url.url != nil else { return false }
            if let port = url.port, !(1...65535).contains(port) { return false }
            return url.query == nil && url.fragment == nil && url.user == nil && url.password == nil
        }
        return valid(stashURL) && (gatewayURL.isEmpty || valid(gatewayURL))
    }
}

@MainActor
final class AppSettings: ObservableObject {
    // The first profile is active. Store the complete selection in one atomic write.
    @Published private(set) var profiles: [ServerProfile]
    @Published private(set) var profilesUnavailable = false
    @Published private(set) var libraryID = UUID()
    @Published var mediaRevision = 0
    private let profilesFile = URL.applicationSupportDirectory.appendingPathComponent("Servers.json")
    private var unlockObserver: AnyCancellable?
    var activeServer: ServerProfile { profiles[0] }
    var stashAPIKey: String { activeServer.apiKey }
    @AppStorage("spotlightPreviewEnabled") var spotlightPreviewEnabled = true
    @AppStorage("rifeMaxHeight") var rifeMaxHeight: Int = 1080
    @AppStorage("rifeBitrateMbps") var rifeBitrateMbps: Int = 16
    @AppStorage("rifeEnhanceMode") var rifeEnhanceModeRaw: String = EnhanceMode.off.rawValue
    @AppStorage("rtxVsrQuality") var rtxVsrQuality: Int = 0
    @AppStorage("rtxTrueHDR") var rtxTrueHDR: Bool = false
    @AppStorage("rtxTrueHDRLuminance") var rtxTrueHDRLuminance: Int = 1000
    @AppStorage("rtxTrueHDRContrast") var rtxTrueHDRContrast: Int = 100
    @AppStorage("rtxTrueHDRSaturation") var rtxTrueHDRSaturation: Int = 100
    @AppStorage("rtxTrueHDRDebanding") var rtxTrueHDRDebanding: Bool = true
    @AppStorage("rtxDeinterlaceMode") var rtxDeinterlaceModeRaw: String = DeinterlaceMode.off.rawValue
    @AppStorage("rtxTemporalDenoiseMode") var rtxTemporalDenoiseModeRaw: String = TemporalDenoiseMode.off.rawValue
    @AppStorage("defaultPlaybackMode") var defaultPlaybackModeRaw: String = PlaybackMode.original.rawValue
    @AppStorage("interpEngine") var frameGenQualityRaw: String = FrameGenQuality.medium.rawValue
    @AppStorage("tapCardOpensDetail") var tapCardOpensDetail: Bool = true
    @AppStorage("accentPreset") var accentPresetRaw: String = AccentPreset.abyssWhite.rawValue
    @AppStorage("cardDensity") var cardDensityRaw: String = CardDensity.standard.rawValue

    init() {
        profiles = [ServerProfile(name: "服务器配置不可用")]
        loadServers()
        unlockObserver = NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.profilesUnavailable == true { self?.loadServers() }
            }
    }

    func loadServers() {
        WirelessDebug.shared.disable()
        guard UIApplication.shared.isProtectedDataAvailable else {
            profilesUnavailable = true
            return
        }
        let defaults = UserDefaults.standard
        do {
            let saved: [ServerProfile]
            if FileManager.default.fileExists(atPath: profilesFile.path) {
                let data = try Data(contentsOf: profilesFile)
                saved = try JSONDecoder().decode([ServerProfile].self, from: data)
                guard !saved.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                // Persist the original profile UUID before creating any downloads.
                saved = [ServerProfile(
                    name: "默认服务器",
                    stashURL: defaults.string(forKey: "stashURL") ?? "",
                    apiKey: defaults.string(forKey: "stashAPIKey") ?? "",
                    gatewayURL: defaults.string(forKey: "gatewayURL") ?? ""
                ).normalized]
                try writeServers(saved)
            }
            profiles = saved
            profilesUnavailable = false
            libraryID = UUID()
            defaults.removeObject(forKey: "stashAPIKey")
        } catch {
            // Never replace a protected or unreadable configuration with a new default.
            profilesUnavailable = true
        }
    }

    private func writeServers(_ updated: [ServerProfile]) throws {
        try FileManager.default.createDirectory(at: profilesFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: profilesFile, options: [.atomic, .completeFileProtection])
        var file = profilesFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    func setServers(_ updated: [ServerProfile]) throws {
        guard let active = updated.first, !profilesUnavailable else { throw CocoaError(.fileReadNoPermission) }
        try writeServers(updated)
        let changed = active.id != activeServer.id || active.stashURL != activeServer.stashURL
            || active.apiKey != activeServer.apiKey || active.gatewayURL != activeServer.gatewayURL
        profiles = updated
        if changed {
            WirelessDebug.shared.disable()
            ImageCacheManager.shared.clearAll()
            libraryID = UUID()
        }
    }

    func mediaItem(for url: URL) -> AVPlayerItem {
        let key = stashAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let base = URL(string: normalizedStashURL),
              url.host == base.host, url.port == base.port, url.scheme == base.scheme else {
            return AVPlayerItem(url: url)
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["ApiKey": key]])
        return AVPlayerItem(asset: asset)
    }

    var accentPreset: AccentPreset {
        get { AccentPreset(rawValue: accentPresetRaw) ?? .abyssWhite }
        set { accentPresetRaw = newValue.rawValue }
    }

    var accentColor: Color { accentPreset.color }
    var accentInkColor: Color { accentPreset.inkColor }

    var cardDensity: CardDensity {
        get { CardDensity(rawValue: cardDensityRaw) ?? .standard }
        set { cardDensityRaw = newValue.rawValue }
    }

    var normalizedStashURL: String {
        Self.normalizeBaseURL(activeServer.stashURL)
    }

    var normalizedGatewayURL: String {
        Self.normalizeBaseURL(activeServer.gatewayURL)
    }

    var defaultPlaybackMode: PlaybackMode {
        get { PlaybackMode(rawValue: defaultPlaybackModeRaw) ?? .original }
        set { defaultPlaybackModeRaw = newValue.rawValue }
    }

    var frameGenQuality: FrameGenQuality {
        get { FrameGenQuality(rawValue: frameGenQualityRaw) ?? .medium }
        set { frameGenQualityRaw = newValue.rawValue }
    }

    var rifeEnhanceMode: EnhanceMode {
        get { EnhanceMode(rawValue: rifeEnhanceModeRaw) ?? .off }
        set { rifeEnhanceModeRaw = newValue.rawValue }
    }

    var rtxDeinterlaceMode: DeinterlaceMode {
        get { DeinterlaceMode(rawValue: rtxDeinterlaceModeRaw) ?? .off }
        set { rtxDeinterlaceModeRaw = newValue.rawValue }
    }

    var rtxTemporalDenoiseMode: TemporalDenoiseMode {
        get { TemporalDenoiseMode(rawValue: rtxTemporalDenoiseModeRaw) ?? .off }
        set { rtxTemporalDenoiseModeRaw = newValue.rawValue }
    }

    nonisolated static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") && !trimmed.hasSuffix("://") {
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
