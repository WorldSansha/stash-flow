import Foundation

enum PlaybackMode: String, CaseIterable, Identifiable {
    case original = "original"
    case rife2x = "rife2x"
    case rife4x = "rife4x"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "原画直连"
        case .rife2x: return "RIFE 2x"
        case .rife4x: return "RIFE 4x"
        }
    }

    var multiplier: Int {
        switch self {
        case .original: return 1
        case .rife2x: return 2
        case .rife4x: return 4
        }
    }
}

enum SceneSortField: String, CaseIterable, Identifiable {
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case duration = "duration"
    case rating = "rating"
    case random = "random"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .createdAt: return "最新入库"
        case .updatedAt: return "最近更新"
        case .duration: return "时长"
        case .rating: return "评分"
        case .random: return "随机"
        }
    }
}

struct StashFile: Codable, Hashable {
    let path: String?
    let duration: Double?
    let width: Int?
    let height: Int?
    let frameRate: Double?
    let videoCodec: String?

    enum CodingKeys: String, CodingKey {
        case path
        case duration
        case width
        case height
        case frameRate = "frame_rate"
        case videoCodec = "video_codec"
    }
}

struct StashPaths: Codable, Hashable {
    let screenshot: String?
    let stream: String?
}

struct StashNamedEntity: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

struct StashScene: Codable, Identifiable, Hashable {
    let id: String
    let title: String?
    let rating100: Int?
    let createdAt: String?
    let files: [StashFile]
    let paths: StashPaths
    let studio: StashNamedEntity?
    let tags: [StashNamedEntity]?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case rating100
        case createdAt = "created_at"
        case files
        case paths
        case studio
        case tags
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
    }
}

struct GatewayHealthResponse: Codable {
    let ok: Bool
    let cudaAvailable: Bool
    let gpu: String
    let vramMb: Int
    let rifeLoaded: Bool
    let rifeVersion: Double?

    enum CodingKeys: String, CodingKey {
        case ok
        case cudaAvailable = "cuda_available"
        case gpu
        case vramMb = "vram_mb"
        case rifeLoaded = "rife_loaded"
        case rifeVersion = "rife_version"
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
