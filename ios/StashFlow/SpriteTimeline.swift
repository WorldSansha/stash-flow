import Foundation
import CoreGraphics

struct SpriteTimeline {
    struct Cue {
        let start: Double
        let end: Double
        let rect: CGRect
    }

    let cues: [Cue]

    init(vtt: String) {
        // Swift treats CRLF as a single newline character. The image reference
        // immediately follows the timestamp even on Windows-style WebVTT files.
        let lines = vtt.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var parsed: [Cue] = []
        var inNote = false
        for (i, line) in lines.dropLast().enumerated() {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.isEmpty { inNote = false; continue }
            if fields.first == "NOTE" { inNote = true }
            guard !inNote, fields.count >= 3, fields[1] == "-->",
                  let start = Self.timestamp(fields[0]),
                  let end = Self.timestamp(fields[2]), end > start,
                  let rect = Self.frame(lines[i + 1]) else { continue }
            parsed.append(Cue(start: start, end: end, rect: rect))
        }
        cues = parsed.sorted { $0.start < $1.start }
    }

    // The next cue owns its exact start. In gaps and beyond the final cue,
    // keep displaying the preceding frame instead of jumping to the first.
    func index(at seconds: Double) -> Int? {
        guard !cues.isEmpty, seconds.isFinite else { return nil }
        var low = 0
        var high = cues.count
        while low < high {
            let mid = low + (high - low) / 2
            if cues[mid].start <= seconds {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, low - 1)
    }

    func sampleTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0,
              let last = index(at: max(0, duration - 0.5)) else { return [] }
        // Match PlayerViewModel.seek's end clamp. Sample distinct VTT frames
        // even on short clips and when the sprite ends before the video does.
        let count = min(last + 1, Int(min(60, max(8, ceil(duration / 10)))))
        guard count > 1 else { return [0] }
        var times = [0.0]
        for i in 1..<count {
            let time = cues[i * last / (count - 1)].start
            if times.last != time { times.append(time) }
        }
        return times
    }

    private static func timestamp(_ text: Substring) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let hours = Int(parts.count == 3 ? parts[0] : "0"), hours >= 0,
              let minutes = Int(parts[parts.count - 2]), (0..<60).contains(minutes),
              let seconds = Double(parts[parts.count - 1]), (0..<60).contains(seconds) else { return nil }
        return Double(hours) * 3600 + Double(minutes) * 60 + seconds
    }

    private static func frame(_ payload: Substring) -> CGRect? {
        guard let anchor = payload.firstIndex(of: "#") else { return nil }
        let fragment = payload[anchor...]
        guard fragment.hasPrefix("#xywh=") else { return nil }
        var value = fragment.dropFirst("#xywh=".count)
        if value.hasPrefix("pixel:") { value = value.dropFirst("pixel:".count) }
        let coords = value.prefix { !$0.isWhitespace && $0 != "&" }
            .split(separator: ",", omittingEmptySubsequences: false)
        guard coords.count == 4,
              let x = Int(coords[0]), x >= 0, let y = Int(coords[1]), y >= 0,
              let width = Int(coords[2]), width > 0, let height = Int(coords[3]), height > 0 else { return nil }
        return CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }
}
