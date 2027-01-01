import Foundation

struct SubtitleCue: Identifiable, Equatable {
    let id = UUID()
    let start: Double
    let end: Double
    let text: String
}

enum SubtitleParser {
    private static let htmlTagRegex = try? NSRegularExpression(pattern: "<[^>]+>")

    static func parse(_ raw: String) -> [SubtitleCue] {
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
        guard let regex = htmlTagRegex else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }
}
