import SwiftUI
import AVFoundation

struct SpotlightProbe: View {
    @State private var scenes: [StashScene] = (1...8).map { index in
        let title = index == 2 ? String(repeating: "Long title ", count: 9) : "Clip \(index)"
        let details = index == 2 ? String(repeating: "Long description. ", count: 20) : ""
        let data = try! JSONSerialization.data(withJSONObject: [
            "id": String(index), "title": title, "details": details,
            "files": [["path": "clip.mp4", "duration": 60]],
            "paths": ["preview": "/preview.mp4?clip=\(index)", "screenshot": "/portrait/spotlight"],
            "tags": [["id": "1", "name": "Sample"]]
        ] as [String: Any])
        return try! JSONDecoder().decode(StashScene.self, from: data)
    }
    @State private var ready = false
    @State private var previews = 0
    @State private var dissolves = 0
    @State private var gap = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 26) {
                    if ready {
                        SpotlightHeroView(scenes: scenes, onPlay: { _, _ in }, onShuffle: {
                            scenes.reverse()
                        })
                        Text("Below Spotlight \(previews)").accessibilityIdentifier("below-spotlight")
                            .accessibilityValue("Dissolves \(dissolves), gap \(gap ? 1 : 0)")
                        Color.clear.frame(height: 900)
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("首页")
        }
        .task {
            let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180))
                .jpegData(withCompressionQuality: 0.9) { context in
                    UIColor.blue.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
                }
            var request = URLRequest(url: URL(string: "http://127.0.0.1:18951/fixture")!)
            request.httpMethod = "POST"
            guard (try? await URLSession.shared.upload(for: request, from: jpeg)) != nil else { return }
            ready = true

            // Sample actual AVPlayerLayer presentation opacity, without relying on carousel state.
            var previous: AVPlayerItem?
            var start = 0.0
            var counted = false
            var rising: (item: AVPlayerItem, opacity: Float)?
            while !Task.isCancelled && previews < 5 {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { continue }
                var videos: [(AVPlayerItem, Float)] = []
                collect(in: window.layer, opacity: 1, videos: &videos)
                if counted, let previous, videos.count == 2, videos[0].0 === previous,
                   videos[0].1 >= 0.98, (0.05...0.95).contains(videos[1].1) {
                    let incoming = videos[1]
                    if rising?.item !== incoming.0 {
                        rising = incoming
                    } else if let observed = rising, incoming.1 > observed.opacity + 0.15, dissolves < previews {
                        dissolves += 1
                    }
                }
                guard let (item, _) = videos.last(where: { $0.1 >= 0.98 }) else {
                    if previews > 0 && !gap { gap = true }
                    continue
                }
                if item !== previous {
                    previous = item
                    start = item.currentTime().seconds
                    counted = false
                } else if !counted && item.currentTime().seconds - start >= 0.5 {
                    counted = true
                    previews += 1
                }
            }
        }
    }

    private func collect(in layer: CALayer, opacity: Float, videos: inout [(AVPlayerItem, Float)]) {
        guard !layer.isHidden else { return }
        let alpha = opacity * (layer.presentation() ?? layer).opacity
        if let video = layer as? AVPlayerLayer, video.isReadyForDisplay,
           video.bounds.width > 300, video.bounds.height > 250, let player = video.player,
           player.isMuted, player.timeControlStatus == .playing, let item = player.currentItem {
            videos.append((item, alpha))
            return
        }
        for child in layer.sublayers ?? [] {
            collect(in: child, opacity: alpha, videos: &videos)
        }
    }
}
