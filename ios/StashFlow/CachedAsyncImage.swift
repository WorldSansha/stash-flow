import SwiftUI
import UIKit
import ImageIO

enum ImageTarget: Hashable {
    case original
    case display(width: Int, height: Int, fill: Bool)

    // Round up in device pixels. Small layout fluctuations reuse the same render.
    static func card(_ size: CGSize, scale: CGFloat, mode: ContentMode) -> ImageTarget {
        func pixels(_ points: CGFloat) -> Int { Int(ceil(points * scale / 32)) * 32 }
        return .display(width: pixels(size.width), height: pixels(size.height), fill: mode == .fill)
    }
}

private actor ImageDecoder {
    func decode(_ data: Data, for target: ImageTarget) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        guard case let .display(width, height, fill) = target,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = info[kCGImagePropertyPixelHeight] as? Int, h > 0 else {
            return UIImage(data: data)
        }
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        let x = Double(width) / Double(rotated ? h : w)
        let y = Double(height) / Double(rotated ? w : h)
        // Fill must cover BOTH axes after cropping. Allow for the hero's 1.08x zoom.
        let ratio = min(1, (fill ? max(x, y) : min(x, y)) * 1.10)
        let longest = Int(ceil(Double(max(w, h)) * ratio))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: image)
    }
}

@MainActor
final class ImageCacheManager {
    static let shared = ImageCacheManager()

    private struct Source: Hashable {
        let url: URL
        let key: String
    }

    private final class Variants {
        let key: String
        var images: [ImageTarget: UIImage] = [:]
        init(key: String) { self.key = key }
    }

    // A visible cell can join a prefetch or share its download with a larger view.
    private final class Batch {
        let download: Task<Data?, Never>
        var renders: [ImageTarget: Task<UIImage?, Never>] = [:]
        var consumers: Set<UUID> = []

        init(download: Task<Data?, Never>) { self.download = download }

        func cancel() {
            download.cancel()
            for render in renders.values { render.cancel() }
        }
    }

    private let memory = NSCache<NSURL, Variants>()
    private let session: URLSession
    private var pending: [Source: Batch] = [:]
    // Keep a short, bounded window of compressed bytes across layout/foreground changes.
    // Split the previous 24 MiB response budget with URLCache. Nothing extra goes to disk.
    private let recentLimit = 12 * 1024 * 1024
    private var recent: [Source: (data: Data, time: TimeInterval)] = [:]
    private let decoders = [ImageDecoder(), ImageDecoder()]
    private var nextDecoder = 0

    private init() {
        let configuration = URLSessionConfiguration.default
        memory.countLimit = 180
        memory.totalCostLimit = 96 * 1024 * 1024
        configuration.urlCache = URLCache(
            memoryCapacity: 12 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024,
            diskPath: "StashFlowImageCache"
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: configuration)
    }

    func cachedImage(for url: URL, apiKey: String, target: ImageTarget) -> UIImage? {
        guard let bucket = memory.object(forKey: url as NSURL), bucket.key == apiKey else { return nil }
        if let exact = bucket.images[target] { return exact }
        guard case let .display(width, height, fill) = target else { return nil }
        for (size, image) in bucket.images {
            if case let .display(w, h, mode) = size, fill == mode, w >= width, h >= height {
                return image
            }
        }
        return nil
    }

    private func imageData(for source: Source) async -> Data? {
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = recent[source], now - hit.time < 60 {
            recent[source]?.time = now
            return hit.data
        }
        var request = URLRequest(url: source.url)
        let key = source.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "ApiKey") }
        guard !Task.isCancelled, let (data, response) = try? await session.data(for: request),
              !Task.isCancelled else { return nil }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
        if data.count <= 2 * 1024 * 1024 {
            recent[source] = (data, ProcessInfo.processInfo.systemUptime)
            var cost = recent.values.reduce(0) { $0 + $1.data.count }
            while recent.count > 64 || cost > recentLimit {
                guard let oldest = recent.min(by: { $0.value.time < $1.value.time }) else { break }
                cost -= oldest.value.data.count
                recent.removeValue(forKey: oldest.key)
            }
        }
        return data
    }

    func loadImage(from url: URL, apiKey: String, target: ImageTarget = .original) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = cachedImage(for: url, apiKey: apiKey, target: target) { return hit }
        let source = Source(url: url, key: apiKey)
        let batch: Batch
        if let running = pending[source] {
            batch = running
        } else {
            batch = Batch(download: Task { await imageData(for: source) })
            pending[source] = batch
        }
        let ticket = UUID()
        batch.consumers.insert(ticket)
        let render: Task<UIImage?, Never>
        if let running = batch.renders[target] {
            render = running
        } else {
            let worker = decoders[nextDecoder]
            nextDecoder = (nextDecoder + 1) % decoders.count
            let download = batch.download
            render = Task {
                guard let data = await download.value, !Task.isCancelled else { return nil }
                return await worker.decode(data, for: target)
            }
            batch.renders[target] = render
        }

        defer { release(ticket, source: source) }
        let result = await withTaskCancellationHandler {
            await render.value
        } onCancel: {
            Task { @MainActor in
                // A prefetch disappearing and its visible card appearing can straddle a frame.
                try? await Task.sleep(nanoseconds: 250_000_000)
                self.release(ticket, source: source)
            }
        }
        guard !Task.isCancelled, pending[source] === batch else { return nil }
        guard let result else {
            recent.removeValue(forKey: source)
            return nil
        }
        let existing = memory.object(forKey: url as NSURL)
        let bucket = existing.flatMap { $0.key == apiKey ? $0 : nil } ?? Variants(key: apiKey)
        if bucket.images[target] == nil {
            bucket.images[target] = result
            let cost = bucket.images.values.reduce(0) { cost, image in
                guard let cg = image.cgImage else { return cost }
                return cost + cg.bytesPerRow * cg.height
            }
            memory.setObject(bucket, forKey: url as NSURL, cost: cost)
        }
        return result
    }

    private func release(_ ticket: UUID, source: Source) {
        guard let batch = pending[source], batch.consumers.remove(ticket) != nil,
              batch.consumers.isEmpty else { return }
        pending.removeValue(forKey: source)
        batch.cancel()
    }

    func invalidate(_ url: URL) {
        for source in pending.keys.filter({ $0.url == url }) {
            pending.removeValue(forKey: source)?.cancel()
        }
        for source in recent.keys.filter({ $0.url == url }) {
            recent.removeValue(forKey: source)
        }
        memory.removeObject(forKey: url as NSURL)
        session.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: url))
    }

    func clearAll() {
        for batch in pending.values { batch.cancel() }
        pending.removeAll()
        recent.removeAll()
        memory.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

private struct ImageRequest: Equatable {
    let url: URL
    let apiKey: String
    let target: ImageTarget
}

struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL?
    var apiKey: String = ""
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var original = false
    var prefetchURL: URL?
    @ViewBuilder let placeholder: () -> Placeholder

    @Environment(\.displayScale) private var scale
    @Environment(\.stashDestinationActive) private var active
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @State private var loaded: (request: ImageRequest, image: UIImage)?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let target: ImageTarget = original ? .original : .card(size, scale: scale, mode: contentMode)
            let request = url.map { ImageRequest(url: $0, apiKey: apiKey, target: target) }
            let visible = active && mediaAllowed && phase == .active && size.width > 0 && size.height > 0
            Group {
                if let request, let image = image(for: request) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                } else {
                    placeholder()
                }
            }
            .frame(width: size.width, height: size.height, alignment: alignment)
            .task(id: visible ? request : nil) {
                guard visible, let request, loaded?.request != request else { return }
                let image = await ImageCacheManager.shared.loadImage(from: request.url, apiKey: apiKey, target: target)
                if !Task.isCancelled { loaded = image.map { (request, $0) } }
            }
            .background {
                if visible, let next = prefetchURL, next != url {
                    Color.clear.task(id: ImageRequest(url: next, apiKey: apiKey, target: target), priority: .utility) {
                        // During fast flings, skip speculative work for short-lived cells.
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        guard !Task.isCancelled else { return }
                        _ = await ImageCacheManager.shared.loadImage(from: next, apiKey: apiKey, target: target)
                    }
                }
            }
            .onDisappear { loaded = nil }
        }
    }

    private func image(for request: ImageRequest) -> UIImage? {
        if let loaded, loaded.request == request { return loaded.image }
        if let cached = ImageCacheManager.shared.cachedImage(for: request.url, apiKey: apiKey, target: request.target) {
            return cached
        }
        // Keep the old size of this exact image on screen during rotation.
        if let loaded, loaded.request.url == request.url, loaded.request.apiKey == request.apiKey { return loaded.image }
        return nil
    }
}

/// Strictly bounded image container that prevents irregular aspect-ratio images
/// (ultra-wide banners or tall portraits) from breaking card grid geometry.
struct BoundedAsyncImage<Placeholder: View>: View {
    let url: URL?
    var apiKey: String = ""
    let aspectRatio: CGFloat
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var original = false
    var prefetchURL: URL?
    @ViewBuilder let placeholder: () -> Placeholder

    var body: some View {
        SFTheme.surfaceElevated
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(alignment: alignment) {
                CachedAsyncImage(url: url, apiKey: apiKey, contentMode: contentMode, alignment: alignment,
                                 original: original, prefetchURL: prefetchURL, placeholder: placeholder)
            }
            .clipped()
    }
}
