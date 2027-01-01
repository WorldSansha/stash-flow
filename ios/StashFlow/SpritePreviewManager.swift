import CoreGraphics
import Foundation
import UIKit

struct VTTCue {
    let start: Double
    let end: Double
    let rect: CGRect
}

@MainActor
final class SpritePreviewManager: ObservableObject {
    @Published private(set) var isReady: Bool = false

    private var cues: [VTTCue] = []
    private var spriteCGImage: CGImage?
    private var loadTask: Task<Void, Never>?

    func load(vttURL: URL?, spriteURL: URL?, apiKey: String) {
        cancel()
        guard let vttURL, let spriteURL else { return }

        loadTask = Task {
            async let vttDataTask = fetchData(url: vttURL, apiKey: apiKey)
            async let spriteDataTask = fetchData(url: spriteURL, apiKey: apiKey)

            guard let vttData = await vttDataTask,
                  let spriteData = await spriteDataTask,
                  !Task.isCancelled,
                  let vttText = String(data: vttData, encoding: .utf8),
                  let uiImg = UIImage(data: spriteData),
                  let cgImg = uiImg.cgImage else {
                return
            }

            let parsed = Self.parseVTT(vttText)
            guard !parsed.isEmpty, !Task.isCancelled else { return }
            self.cues = parsed
            self.spriteCGImage = cgImg
            self.isReady = true
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        cues = []
        spriteCGImage = nil
        isReady = false
    }

    func thumbnail(at seconds: Double) -> UIImage? {
        guard let cg = spriteCGImage, !cues.isEmpty else { return nil }
        // Binary search for matching cue
        var low = 0
        var high = cues.count - 1
        var matched = cues[0]

        while low <= high {
            let mid = (low + high) / 2
            let cue = cues[mid]
            if seconds < cue.start {
                high = mid - 1
            } else if seconds > cue.end {
                low = mid + 1
            } else {
                matched = cue
                break
            }
        }
        if low < cues.count && seconds >= cues[low].start {
            matched = cues[low]
        } else if high >= 0 && seconds <= cues[high].end {
            matched = cues[high]
        } else if high >= 0 {
            matched = cues[high]
        }

        let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let cropRect = matched.rect.intersection(bounds)
        guard !cropRect.isEmpty, let cropped = cg.cropping(to: cropRect) else { return nil }
        return UIImage(cgImage: cropped)
    }

    private func fetchData(url: URL, apiKey: String) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            req.setValue(trimmed, forHTTPHeaderField: "ApiKey")
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func parseVTT(_ text: String) -> [VTTCue] {
        let lines = text.components(separatedBy: .newlines)
        var result: [VTTCue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains("-->") {
                let parts = line.components(separatedBy: "-->")
                if parts.count == 2,
                   let start = parseTimestamp(parts[0]),
                   let end = parseTimestamp(parts[1]),
                   i + 1 < lines.count {
                    let payload = lines[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if let rect = parseXYWH(payload) {
                        result.append(VTTCue(start: start, end: end, rect: rect))
                    }
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return result
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        }
        return nil
    }

    private static func parseXYWH(_ raw: String) -> CGRect? {
        guard let range = raw.range(of: "#xywh=") else { return nil }
        let coords = raw[range.upperBound...].split(separator: ",")
        guard coords.count == 4,
              let x = Double(coords[0]),
              let y = Double(coords[1]),
              let w = Double(coords[2]),
              let h = Double(coords[3]) else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
