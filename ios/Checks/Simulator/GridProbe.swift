import SwiftUI
import UIKit

struct GridProbe: View {
    @State private var ready = false
    @State private var result = "Checking images"
    private let base = URL(string: "http://127.0.0.1:18951")!

    var body: some View {
        VStack {
            Text(result).accessibilityIdentifier("grid.result")
            if ready {
                CachedAsyncImage(url: base.appendingPathComponent("studio/1/image"), contentMode: .fit, animateGIF: true) {
                    Color.gray
                }
                .frame(width: 32, height: 32)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Studio logo")
                .accessibilityIdentifier("grid.logo")
                Button("Check requests") {
                    Task {
                        let requests = try? await counts()
                        result = requests?["page1"] == 1 && requests?["page2"] == 1 &&
                            requests?["/portrait/1"] == 1 && requests?["/portrait/52"] == 1 &&
                            requests?["/studio/1/image"] == 1
                            ? "Grid passed" : "Unexpected page, portrait or logo requests"
                    }
                }
                NavigationStack { PerformersView() }
            }
        }
        .task {
            do { try await checkImages() }
            catch { result = error.localizedDescription }
        }
    }

    private func counts(_ metrics: String = "") async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("counts" + metrics))
        return try JSONDecoder().decode([String: Int].self, from: data)
    }

    @MainActor
    private func checkImages() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 2400, height: 3600)
        let bytes = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.95) { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.yellow.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 900))
        }
        var request = URLRequest(url: base.appendingPathComponent("fixture"))
        request.httpMethod = "POST"
        _ = try await URLSession.shared.upload(for: request, from: bytes)
        let cache = ImageCacheManager.shared
        let url = base.appendingPathComponent("portrait/shared")
        let target = ImageTarget.card(CGSize(width: 155, height: 232.5), scale: 2, mode: .fill)
        let wide = ImageTarget.display(width: 576, height: 324, fill: true)
        async let first = cache.loadImage(from: url, apiKey: "", target: target)
        async let duplicate = cache.loadImage(from: url, apiKey: "", target: target)
        async let crop = cache.loadImage(from: url, apiKey: "", target: wide)
        async let original = cache.loadImage(from: url, apiKey: "")
        let (a, b, c, d) = await (first, duplicate, crop, original)
        // The fixture disables HTTP caching. A new layout still needs no second transfer.
        let rotated = await cache.loadImage(from: url, apiKey: "", target: .display(width: 720, height: 480, fill: false))
        let requests = try await counts()
        guard requests["/portrait/shared"] == 1, let a, a === b, let rotated, rotated !== a,
              cache.cachedImage(for: url, apiKey: "", target: target) === a,
              let thumb = a.cgImage, let cropped = c?.cgImage, let full = d?.cgImage,
              thumb.width >= 310, thumb.height >= 465, cropped.width >= 576,
              full.width == 2400, full.height == 3600,
              thumb.bytesPerRow * thumb.height < full.bytesPerRow * full.height / 10 else {
            result = "Unexpected decode size or duplicate request"
            return
        }
        cache.invalidate(url)
        guard cache.cachedImage(for: url, apiKey: "", target: target) == nil,
              cache.cachedImage(for: url, apiKey: "", target: .original) == nil else {
            result = "Stale image after invalidation"
            return
        }
        let reloaded = await cache.loadImage(from: url, apiKey: "", target: target)
        let metrics = "/card-\(thumb.width)x\(thumb.height)-\(thumb.bytesPerRow * thumb.height)B"
            + "-original-\(full.width)x\(full.height)-\(full.bytesPerRow * full.height)B"
        let afterPurge = try await counts(metrics)
        guard reloaded != nil, afterPurge["/portrait/shared"] == 2 else {
            result = "Invalidation did not refresh the source"
            return
        }
        result = "Card \(thumb.width)x\(thumb.height), original \(full.width)x\(full.height)"
        ready = true
    }
}
