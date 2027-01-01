import Foundation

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

    deinit {
        loadTask?.cancel()
    }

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
                ?? StashAPI.endpointURL(baseURL: settings.normalizedStashURL, path: "/scene/\(scene.id)/caption") else {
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
        loadTask = Task { [weak self] in
            var req = URLRequest(url: finalURL)
            req.timeoutInterval = 12
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                req.setValue(trimmed, forHTTPHeaderField: "ApiKey")
            }
            var parsedCues: [SubtitleCue]?
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard !Task.isCancelled else { return }
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    self?.isLoading = false
                    return
                }
                parsedCues = await Task.detached(priority: .userInitiated) {
                    guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
                        return nil
                    }
                    return SubtitleParser.parse(text)
                }.value
            } catch {
                // Ignore subtitle fetch errors gracefully
            }
            guard let self, !Task.isCancelled else { return }
            if let parsedCues {
                self.cues = parsedCues
            }
            self.isLoading = false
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

    static func parseSubtitles(_ raw: String) -> [SubtitleCue] {
        SubtitleParser.parse(raw)
    }
}
