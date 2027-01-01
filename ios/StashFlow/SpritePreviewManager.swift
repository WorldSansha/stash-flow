import CoreGraphics
import Foundation
import UIKit

@MainActor
final class SpritePreviewManager: ObservableObject {
    @Published private(set) var isReady: Bool = false

    private var timeline: SpriteTimeline?
    private var samples: (duration: Double, times: [Double])?
    private var spriteCGImage: CGImage?
    private let frames = NSCache<NSNumber, UIImage>()
    private var loadTask: Task<Void, Never>?

    init() {
        frames.countLimit = 60
    }

    deinit {
        loadTask?.cancel()
    }

    func load(vttURL: URL?, spriteURL: URL?, apiKey: String) {
        cancel()
        guard let vttURL, let spriteURL else { return }

        loadTask = Task { [weak self] in
            async let vttDataTask = Self.fetchData(url: vttURL, apiKey: apiKey)
            async let spriteDataTask = Self.fetchData(url: spriteURL, apiKey: apiKey)

            guard let vttData = await vttDataTask,
                  let spriteData = await spriteDataTask,
                  !Task.isCancelled else {
                return
            }

            let decoded: (SpriteTimeline, CGImage)? = await Task.detached(priority: .userInitiated) {
                guard let vttText = String(data: vttData, encoding: .utf8),
                      let uiImg = UIImage(data: spriteData),
                      let cgImg = uiImg.cgImage else {
                    return nil
                }
                let parsed = SpriteTimeline(vtt: vttText)
                guard !parsed.cues.isEmpty else { return nil }
                return (parsed, cgImg)
            }.value

            guard let self, !Task.isCancelled, let (parsed, cgImg) = decoded else { return }
            self.timeline = parsed
            self.spriteCGImage = cgImg
            self.isReady = true
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        timeline = nil
        samples = nil
        frames.removeAllObjects()
        spriteCGImage = nil
        isReady = false
    }

    func sampleTimes(duration: Double) -> [Double] {
        guard let timeline else { return [] }
        if let samples, samples.duration == duration { return samples.times }
        let times = timeline.sampleTimes(duration: duration)
        samples = (duration, times)
        return times
    }

    func thumbnail(at seconds: Double) -> UIImage? {
        guard let cg = spriteCGImage, let timeline, let index = timeline.index(at: seconds) else { return nil }
        let key = NSNumber(value: index)
        if let cached = frames.object(forKey: key) { return cached }
        let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let cropRect = timeline.cues[index].rect
        guard bounds.contains(cropRect), let cropped = cg.cropping(to: cropRect) else { return nil }
        let image = UIImage(cgImage: cropped)
        frames.setObject(image, forKey: key)
        return image
    }

    private nonisolated static func fetchData(url: URL, apiKey: String) async -> Data? {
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
}
