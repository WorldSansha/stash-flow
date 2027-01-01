import Foundation

struct SubtitleCue: Identifiable {
    let id = UUID()
    let start: Double
    let end: Double
    let text: String
}

enum SubtitleFontSize: String, CaseIterable, Identifiable {
    case small = "小"
    case medium = "中"
    case large = "大"
    case extraLarge = "特大"

    var id: String { rawValue }

    var pointSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 19
        case .large: return 24
        case .extraLarge: return 30
        }
    }
}

@MainActor
final class SubtitleManager: ObservableObject {
    @Published var availableTracks: [StashCaption] = []
    @Published var selectedTrackId: String? = nil
    @Published var isLoading: Bool = false
    @Published var fontSize: SubtitleFontSize = .medium
    @Published var timeOffset: Double = 0.0

    private var cues: [SubtitleCue] = []
    private var loadTask: Task<Void, Never>?

    func configure(for scene: StashScene, settings: AppSettings) {
        cancel()
        let tracks = scene.captions ?? []
        availableTracks = tracks
        selectedTrackId = nil
        cues = []

        if let first = tracks.first {
            selectTrack(first, scene: scene, settings: settings)
        }
    }

    func selectTrack(_ track: StashCaption?, scene: StashScene, settings: AppSettings) {
        loadTask?.cancel()
        guard let track else {
            selectedTrackId = nil
            cues = []
            isLoading = false
            return
        }
        selectedTrackId = track.id
        cues = []

        guard let baseCaptionURL = settings.resolveStashMediaURL(scene.paths.caption)
                ?? URL(string: "\(settings.normalizedStashURL)/scene/\(scene.id)/caption") else {
            return
        }

        var comp = URLComponents(url: baseCaptionURL, resolvingAgainstBaseURL: false)
        var items = comp?.queryItems ?? []
        items.append(URLQueryItem(name: "lang", value: track.languageCode))
        items.append(URLQueryItem(name: "type", value: track.captionType))
        comp?.queryItems = items
        guard let finalURL = comp?.url else { return }

        isLoading = true
        let apiKey = settings.stashAPIKey
        loadTask = Task {
            var req = URLRequest(url: finalURL)
            req.timeoutInterval = 12
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                req.setValue(trimmed, forHTTPHeaderField: "ApiKey")
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard !Task.isCancelled else { return }
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    isLoading = false
                    return
                }
                if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                    let parsed = Self.parseSubtitles(text)
                    if !Task.isCancelled {
                        self.cues = parsed
                    }
                }
            } catch {
                // Ignore subtitle fetch errors gracefully
            }
            if !Task.isCancelled {
                isLoading = false
            }
        }
    }

    func activeText(at currentTime: Double) -> String? {
        guard selectedTrackId != nil, !cues.isEmpty else { return nil }
        let t = currentTime + timeOffset
        // Binary search / linear fallback for overlapping cues
        var low = 0
        var high = cues.count - 1
        var candidate = 0
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= t {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        // Check a small window around candidate for overlapping lines
        let startIdx = max(0, candidate - 3)
        let endIdx = min(cues.count - 1, candidate + 2)
        var lines: [String] = []
        for idx in startIdx...endIdx {
            let cue = cues[idx]
            if t >= cue.start && t <= cue.end {
                lines.append(cue.text)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        cues = []
        isLoading = false
    }

    // MARK: - VTT & SRT Parser

    private static func parseSubtitles(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [SubtitleCue] = []

        for block in blocks {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            guard let timeLineIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeLine = lines[timeLineIdx]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]),
                  let end = parseTime(parts[1]) else { continue }

            let textLines = lines[(timeLineIdx + 1)...]
            let joined = textLines.joined(separator: "\n")
            let clean = stripHTML(joined).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                result.append(SubtitleCue(start: start, end: end, text: clean))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func parseTime(_ raw: String) -> Double? {
        // Handle optional VTT cue settings after timestamp (e.g. "00:01:02.500 align:start")
        let firstToken = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let dotNormalized = firstToken.replacingOccurrences(of: ",", with: ".")
        let parts = dotNormalized.split(separator: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        }
        return nil
    }

    private static func stripHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
