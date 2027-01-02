import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum DisplayNativeMetrics {
    static var longEdge: Int {
        #if canImport(UIKit)
        let bounds = UIScreen.main.nativeBounds
        return max(Int(bounds.width.rounded()), Int(bounds.height.rounded()))
        #else
        return 2560
        #endif
    }

    static var shortEdge: Int {
        #if canImport(UIKit)
        let bounds = UIScreen.main.nativeBounds
        return min(Int(bounds.width.rounded()), Int(bounds.height.rounded()))
        #else
        return 1440
        #endif
    }

    static var maxRefreshHz: Int {
        #if canImport(UIKit)
        return max(30, UIScreen.main.maximumFramesPerSecond)
        #else
        return 120
        #endif
    }

    static var resolutionLabel: String {
        "\(longEdge)×\(shortEdge)"
    }
}

enum PlaybackMode: String, CaseIterable, Identifiable {
    case original = "original"
    case matchScreen = "screen"
    // Keep the stored multiplier when upgrading from the RIFE selector.
    case x2 = "rife2x"
    case x4 = "rife4x"

    var id: String { rawValue }
    var interpEngine: String? { self == .original ? nil : "nvfg_med" }

    var title: String {
        switch self {
        case .original: return "关闭"
        case .matchScreen: return "\(DisplayNativeMetrics.maxRefreshHz)Hz"
        case .x2: return "2×"
        case .x4: return "4×"
        }
    }

    var multiplier: Int {
        switch self {
        case .original: return 1
        case .matchScreen: return 1
        case .x2: return 2
        case .x4: return 4
        }
    }

    var targetFps: Double? {
        self == .matchScreen ? Double(DisplayNativeMetrics.maxRefreshHz) : nil
    }
}

enum EnhanceMode: String, CaseIterable, Identifiable {
    case off = "off"
    case denoise = "denoise"
    case denoiseStrong = "denoise_strong"
    case superres = "superres"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .denoise: return "去噪"
        case .denoiseStrong: return "强力去噪"
        case .superres: return "超分＋去噪"
        }
    }
}

enum DeinterlaceMode: String, CaseIterable, Identifiable {
    case off = "off"
    case auto = "auto"
    case on = "on"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .auto: return "自动"
        case .on: return "强制"
        }
    }
}

enum TemporalDenoiseMode: String, CaseIterable, Identifiable {
    case off = "off"
    case light = "light"
    case strong = "strong"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .light: return "柔和"
        case .strong: return "强力"
        }
    }
}

enum FrameGenQuality: String, CaseIterable, Identifiable {
    case low = "nvfg_low"
    case medium = "nvfg_med"
    case high = "nvfg_high"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "流畅"
        case .medium: return "均衡"
        case .high: return "极致"
        }
    }

    var label: String {
        "NV \(title)"
    }
}

struct PlaybackEffects: Equatable {
    var interpolation: PlaybackMode
    var enhancement: EnhanceMode
    var frameGenQuality: FrameGenQuality = .medium
    var hdr: Bool = false
    var deinterlace: DeinterlaceMode = .off
    var temporalDenoise: TemporalDenoiseMode = .off

    static let direct = PlaybackEffects(interpolation: .original, enhancement: .off)
    var usesGateway: Bool {
        interpolation != .original || enhancement != .off || hdr || deinterlace != .off || temporalDenoise != .off
    }

    var requestedInterpEngine: String? {
        interpolation == .original ? nil : frameGenQuality.rawValue
    }

    var title: String {
        var parts: [String] = []
        if interpolation != .original {
            parts.append("\(frameGenQuality.label) \(interpolation.title)")
        }
        if enhancement != .off {
            parts.append(interpolation == .original ? "RTX \(enhancement.title)" : "RTX")
        }
        if temporalDenoise != .off {
            parts.append("时序去噪")
        }
        if hdr {
            parts.append("TrueHDR")
        }
        if deinterlace != .off {
            parts.append("反交错")
        }
        return parts.isEmpty ? "原画直连" : parts.joined(separator: " · ")
    }
}

enum SceneSortField: String, CaseIterable, Identifiable {
    case createdAt = "created_at"
    case date = "date"
    case updatedAt = "updated_at"
    case lastPlayedAt = "last_played_at"
    case playCount = "play_count"
    case rating = "rating"
    case oCounter = "o_counter"
    case duration = "duration"
    case filesize = "filesize"
    case random = "random"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .createdAt: return "最新入库"
        case .date: return "发布日期"
        case .updatedAt: return "最近更新"
        case .lastPlayedAt: return "最近播放"
        case .playCount: return "播放次数"
        case .rating: return "评分"
        case .oCounter: return "O-Counter"
        case .duration: return "时长"
        case .filesize: return "文件大小"
        case .random: return "随机"
        }
    }
}

enum PerformerSortField: String, CaseIterable, Identifiable {
    case scenesCount = "scenes_count"
    case name = "name"
    case rating = "rating"
    case oCounter = "o_counter"
    case createdAt = "created_at"
    case random = "random"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .scenesCount: return "作品数"
        case .name: return "名称"
        case .rating: return "评分"
        case .oCounter: return "O-Counter"
        case .createdAt: return "最新添加"
        case .random: return "随机"
        }
    }
}

enum StudioSortField: String, CaseIterable, Identifiable {
    case scenesCount = "scenes_count"
    case name = "name"
    case rating = "rating"
    case createdAt = "created_at"
    case random = "random"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .scenesCount: return "作品数"
        case .name: return "名称"
        case .rating: return "评分"
        case .createdAt: return "最新添加"
        case .random: return "随机"
        }
    }
}

enum TagSortField: String, CaseIterable, Identifiable {
    case scenesCount = "scenes_count"
    case name = "name"
    case createdAt = "created_at"
    case random = "random"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .scenesCount: return "视频数"
        case .name: return "名称"
        case .createdAt: return "最新添加"
        case .random: return "随机"
        }
    }
}

enum ResolutionFilter: String, CaseIterable, Identifiable, Hashable {
    case any = ""
    case hd720 = "STANDARD_HD"
    case hd1080 = "FULL_HD"
    case qhd1440 = "QUAD_HD"
    case uhd4k = "FOUR_K"

    // Stash's GREATER_THAN excludes the selected tier itself.
    var precedingTier: String {
        switch self {
        case .any: return ""
        case .hd720: return "WEB_HD"
        case .hd1080: return "STANDARD_HD"
        case .qhd1440: return "FULL_HD"
        case .uhd4k: return "QUAD_HD"
        }
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .any: return "不限"
        case .hd720: return "720p+"
        case .hd1080: return "1080p+"
        case .qhd1440: return "2K+"
        case .uhd4k: return "4K+"
        }
    }
}

struct SceneQueryFilter: Hashable {
    var performerId: String?
    var performerName: String?
    var studioId: String?
    var studioName: String?
    var tagId: String?
    var tagName: String?
    var organizedOnly: Bool = false
    var favoritePerformersOnly: Bool = false
    var unwatchedOnly: Bool = false
    var hasResumeOnly: Bool = false
    var verticalOnly = false
    var unratedOnly = false
    var minRating100: Int? = nil
    var resolution: ResolutionFilter = .any
    var minDurationMinutes: Int? = nil
    var saved: StashSavedFilter?

    var isEmpty: Bool {
        performerId == nil &&
        studioId == nil &&
        tagId == nil &&
        !organizedOnly &&
        !favoritePerformersOnly &&
        !unwatchedOnly &&
        !hasResumeOnly &&
        !verticalOnly && !unratedOnly &&
        minRating100 == nil &&
        resolution == .any &&
        minDurationMinutes == nil && saved == nil
    }

    var activeAdvancedCount: Int {
        var c = 0
        if organizedOnly { c += 1 }
        if favoritePerformersOnly { c += 1 }
        if unwatchedOnly { c += 1 }
        if verticalOnly { c += 1 }
        if unratedOnly { c += 1 }
        if minRating100 != nil { c += 1 }
        if resolution != .any { c += 1 }
        if minDurationMinutes != nil { c += 1 }
        if saved != nil { c += 1 }
        return c
    }
}

struct StashSavedFilter: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let findFilter: SavedFindFilter?
    let objectFilter: [String: SavedValue]?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case findFilter = "find_filter"
        case objectFilter = "object_filter"
    }

    struct SavedFindFilter: Codable, Hashable {
        let q: String?
        let sort: String?
        let direction: String?
    }
}

struct StashStats: Codable {
    let sceneCount: Int
    let scenesSize: Double
    let scenesDuration: Double
    let performerCount: Int
    let studioCount: Int
    let tagCount: Int
    let totalOCount: Int
    let totalPlayCount: Int

    enum CodingKeys: String, CodingKey {
        case sceneCount = "scene_count"
        case scenesSize = "scenes_size"
        case scenesDuration = "scenes_duration"
        case performerCount = "performer_count"
        case studioCount = "studio_count"
        case tagCount = "tag_count"
        case totalOCount = "total_o_count"
        case totalPlayCount = "total_play_count"
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(scenesSize), countStyle: .file)
    }

    var formattedDurationHours: String {
        let hours = Int(scenesDuration / 3600.0)
        return "\(hours) 小时"
    }
}

struct StashFile: Codable, Hashable {
    let path: String?
    let size: Int64?
    let duration: Double?
    let width: Int?
    let height: Int?
    let frameRate: Double?
    let videoCodec: String?
    let bitRate: Int?

    enum CodingKeys: String, CodingKey {
        case path
        case size
        case duration
        case width
        case height
        case frameRate = "frame_rate"
        case videoCodec = "video_codec"
        case bitRate = "bit_rate"
    }

    var formattedSize: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var formattedBitrate: String? {
        guard let bitRate, bitRate > 0 else { return nil }
        let mbps = Double(bitRate) / 1_000_000.0
        return String(format: "%.1f Mbps", mbps)
    }
}

struct StashCaption: Codable, Hashable, Identifiable {
    let languageCode: String
    let captionType: String

    var id: String { "\(languageCode)_\(captionType)" }

    enum CodingKeys: String, CodingKey {
        case languageCode = "language_code"
        case captionType = "caption_type"
    }

    var displayLabel: String {
        let lang = Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode.uppercased()
        return "\(lang) (\(captionType.uppercased()))"
    }
}

struct StashPaths: Codable, Hashable {
    let screenshot: String?
    let stream: String?
    let preview: String?
    let vtt: String?
    let sprite: String?
    let caption: String?
}

struct StashNamedEntity: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

struct StashStudioSummary: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let imagePath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case imagePath = "image_path"
    }
}

struct StashPerformerSummary: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let imagePath: String?
    let favorite: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case imagePath = "image_path"
        case favorite
    }
}

struct StashSceneMarker: Codable, Hashable, Identifiable {
    let id: String
    let title: String?
    let seconds: Double
    let primaryTag: StashNamedEntity?
    let screenshot: String?
    let stream: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case seconds
        case primaryTag = "primary_tag"
        case screenshot
        case stream
    }

    var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        return primaryTag?.name ?? "标记"
    }
}

struct SceneMetadata: Equatable {
    var title: String
    var details: String
    var date: String
    var performerIDs: [String]
    var studioID: String?

    init(_ scene: StashScene) {
        title = scene.title ?? ""
        details = scene.details ?? ""
        date = scene.date ?? ""
        performerIDs = scene.performers?.map(\.id) ?? []
        studioID = scene.studio?.id
    }
}

struct StashScene: Codable, Identifiable, Hashable {
    let id: String
    let title: String?
    let date: String?
    let details: String?
    var rating100: Int?
    var oCounter: Int?
    var organized: Bool?
    var playCount: Int?
    var resumeTime: Double?
    let createdAt: String?
    let files: [StashFile]
    let paths: StashPaths
    let studio: StashStudioSummary?
    let performers: [StashPerformerSummary]?
    var tags: [StashNamedEntity]?
    let sceneMarkers: [StashSceneMarker]?
    let captions: [StashCaption]?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case date
        case details
        case rating100
        case oCounter = "o_counter"
        case organized
        case playCount = "play_count"
        case resumeTime = "resume_time"
        case createdAt = "created_at"
        case files
        case paths
        case studio
        case performers
        case tags
        case sceneMarkers = "scene_markers"
        case captions
    }

    var primaryFile: StashFile? { files.first }

    var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        if let path = primaryFile?.path, !path.isEmpty {
            let normalized = path.replacingOccurrences(of: "\\", with: "/")
            return (normalized as NSString).lastPathComponent
        }
        return "Scene #\(id)"
    }

    var durationSeconds: Double {
        primaryFile?.duration ?? 0
    }

    var formattedDuration: String {
        formatTime(durationSeconds)
    }

    var resumeProgress: Double? {
        guard let r = resumeTime, r > 5, durationSeconds > 10 else { return nil }
        let ratio = r / durationSeconds
        if ratio > 0.96 { return nil }
        return min(max(ratio, 0), 1)
    }

    var starRating: Double? {
        guard let rating100, rating100 > 0 else { return nil }
        return Double(rating100) / 20.0
    }

    var resolutionLabel: String? {
        guard let h = primaryFile?.height, h > 0 else { return nil }
        if h >= 2100 { return "4K" }
        if h >= 1400 { return "2K" }
        if h >= 1000 { return "1080p" }
        if h >= 700 { return "720p" }
        return "\(h)p"
    }

    var fpsLabel: String? {
        guard let fps = primaryFile?.frameRate, fps > 0 else { return nil }
        return "\(Int(fps.rounded()))fps"
    }

    var specBadge: String? {
        switch (resolutionLabel, fpsLabel) {
        case let (r?, f?): return "\(r) · \(f)"
        case let (r?, nil): return r
        case let (nil, f?): return f
        default: return nil
        }
    }
}

struct StashPerformer: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let imagePath: String?
    var favorite: Bool
    let rating100: Int?
    let sceneCount: Int
    let country: String?
    let birthdate: String?
    let details: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case imagePath = "image_path"
        case favorite
        case rating100
        case sceneCount = "scene_count"
        case country
        case birthdate
        case details
    }
}

struct StashStudio: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let imagePath: String?
    var favorite: Bool
    let rating100: Int?
    let sceneCount: Int

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case imagePath = "image_path"
        case favorite
        case rating100
        case sceneCount = "scene_count"
    }
}

struct StashTag: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
    let aliases: [String]?
    let imagePath: String?
    let favorite: Bool
    let sceneCount: Int

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description, aliases
        case imagePath = "image_path"
        case favorite
        case sceneCount = "scene_count"
    }
}

struct PlaybackLaunchRequest: Identifiable {
    let id = UUID()
    let scene: StashScene
    let startAt: Double
    let preferredMode: PlaybackMode?
    var playlist: [StashScene] = []
}

struct GatewaySessionResponse: Codable {
    let sessionId: String
    let hlsUrl: String
    let duration: Double
    let srcWidth: Int
    let srcHeight: Int
    let outWidth: Int
    let outHeight: Int
    let srcFps: Double
    let outFps: Double
    let startSec: Double
    let multiplier: Int
    let interpEngine: String?
    let enhance: String?
    let enhanceLabel: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case hlsUrl = "hls_url"
        case duration
        case srcWidth = "src_width"
        case srcHeight = "src_height"
        case outWidth = "out_width"
        case outHeight = "out_height"
        case srcFps = "src_fps"
        case outFps = "out_fps"
        case startSec = "start_sec"
        case multiplier
        case interpEngine = "interp_engine"
        case enhance
        case enhanceLabel = "enhance_label"
    }
}

struct GatewaySessionTelemetry: Codable {
    let sessionId: String
    let status: String
    let error: String?
    let framesIn: Int
    let framesOut: Int
    let avgOutFps: Double
    let outWidth: Int
    let outHeight: Int
    let outFps: Double
    let interpEngine: String?
    let enhance: String?
    let enhanceLabel: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
        case error
        case framesIn = "frames_in"
        case framesOut = "frames_out"
        case avgOutFps = "avg_out_fps"
        case outWidth = "out_width"
        case outHeight = "out_height"
        case outFps = "out_fps"
        case interpEngine = "interp_engine"
        case enhance
        case enhanceLabel = "enhance_label"
    }
}

struct GatewayHealthResponse: Codable {
    let ok: Bool
    let cudaAvailable: Bool
    let nvfgAvailable: Bool?
    let nvvfxAvailable: Bool?

    enum CodingKeys: String, CodingKey {
        case ok
        case cudaAvailable = "cuda_available"
        case nvfgAvailable = "nvfg_available"
        case nvvfxAvailable = "nvvfx_available"
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%d:%02d", m, s)
}
