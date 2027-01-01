import SwiftUI
import AVFoundation

struct SpotlightProbe: View {
    private let scenes: [StashScene] = (1...8).map { index in
        let title = index == 2 ? String(repeating: "Long title ", count: 9) : "Clip \(index)"
        let details = index == 2 ? String(repeating: "Long description. ", count: 20) : ""
        let data = try! JSONSerialization.data(withJSONObject: [
            "id": String(index), "title": title, "details": details,
            "files": [["path": "clip.mp4", "duration": 60]],
            "paths": ["preview": "/preview.mp4", "screenshot": "/portrait/spotlight"],
            "tags": [["id": "1", "name": "Sample"]]
        ] as [String: Any])
        return try! JSONDecoder().decode(StashScene.self, from: data)
    }
    @State private var ready = false
    @State private var previews = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 26) {
                    if ready {
                        SpotlightHeroView(scenes: scenes, onPlay: { _, _ in }, onShuffle: {})
                        Text("Below Spotlight \(previews)").accessibilityIdentifier("below-spotlight")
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

            // Sample the live player independently of the carousel's SwiftUI state.
            var previous: AVPlayerItem?
            var start = 0.0
            var counted = false
            while !Task.isCancelled && previews < 2 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
                      let player = visiblePlayer(in: window.layer), player.isMuted,
                      player.timeControlStatus == .playing, let item = player.currentItem else { continue }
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

    private func visiblePlayer(in layer: CALayer) -> AVPlayer? {
        guard !layer.isHidden, (layer.presentation() ?? layer).opacity > 0.9 else { return nil }
        if let video = layer as? AVPlayerLayer, video.isReadyForDisplay,
           video.bounds.width > 300, video.bounds.height > 250 { return video.player }
        for child in layer.sublayers ?? [] {
            if let player = visiblePlayer(in: child) { return player }
        }
        return nil
    }
}
