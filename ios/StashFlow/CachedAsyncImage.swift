import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

enum ImageTarget: Hashable {
    case original
    case display(width: Int, height: Int, fill: Bool, animateGIF: Bool = false)

    // Round up in device pixels. Small layout fluctuations reuse the same render.
    static func card(_ size: CGSize, scale: CGFloat, mode: ContentMode, animateGIF: Bool = false) -> ImageTarget {
        .display(
            width: ImageSizing.displayPixels(points: size.width, scale: scale),
            height: ImageSizing.displayPixels(points: size.height, scale: scale),
            fill: mode == .fill,
            animateGIF: animateGIF
        )
    }
}

private struct ImageAsset {
    let poster: UIImage
    var gifData: Data? = nil
}

private actor ImageDecoder {
    func decode(_ data: Data, for target: ImageTarget) -> ImageAsset? {
        guard !Task.isCancelled else { return nil }
        func fallback() -> ImageAsset? { UIImage(data: data).map { ImageAsset(poster: $0) } }
        guard case let .display(width, height, fill, animateGIF) = target,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return fallback() }
        // Stash serves logos at /studio/<id>/image, without a file extension.
        let count = CGImageSourceGetCount(source)
        if animateGIF, count > 1, CGImageSourceGetType(source) as String? == UTType.gif.identifier,
           let first = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return ImageAsset(poster: UIImage(cgImage: first), gifData: data)
        }
        guard count == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = info[kCGImagePropertyPixelHeight] as? Int, h > 0 else {
            return fallback()
        }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let longest = ImageSizing.thumbnailMaxPixel(
            imageWidth: w, imageHeight: h, orientation: orientation,
            targetWidth: width, targetHeight: height, fill: fill
        )
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return fallback() }
        return ImageAsset(poster: UIImage(cgImage: image))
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
        var images: [ImageTarget: ImageAsset] = [:]
        init(key: String) { self.key = key }
    }

    // A visible cell can join a prefetch or share its download with a larger view.
    private final class Batch {
        let download: Task<Data?, Never>
        var renders: [ImageTarget: Task<ImageAsset?, Never>] = [:]
        var consumers: [ImageTarget: Set<UUID>] = [:]

        init(download: Task<Data?, Never>) { self.download = download }

        func cancel() {
            download.cancel()
            for render in renders.values { render.cancel() }
            renders.removeAll()
            consumers.removeAll()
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
        configuration.timeoutIntervalForRequest = 25
        configuration.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: configuration)
    }

    func cachedImage(for url: URL, apiKey: String, target: ImageTarget) -> UIImage? {
        cachedAsset(for: url, apiKey: apiKey, target: target)?.poster
    }

    fileprivate func cachedAsset(for url: URL, apiKey: String, target: ImageTarget) -> ImageAsset? {
        guard let bucket = memory.object(forKey: url as NSURL), bucket.key == apiKey else { return nil }
        if let exact = bucket.images[target] { return exact }
        guard case let .display(width, height, fill, animateGIF) = target else { return nil }
        for (size, image) in bucket.images {
            if animateGIF, image.gifData != nil { return image }
            if case let .display(w, h, mode, animated) = size, animateGIF == animated,
               fill == mode, w >= width, h >= height {
                return image
            }
        }
        return nil
    }

    private func imageData(for source: Source, ignoreCache: Bool = false) async -> Data? {
        let now = ProcessInfo.processInfo.systemUptime
        if !ignoreCache, let hit = recent[source], now - hit.time < 60 {
            recent[source]?.time = now
            return hit.data
        }
        var request = URLRequest(url: source.url)
        if ignoreCache {
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        let key = source.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "ApiKey") }

        let backoffNanos: [UInt64] = [300_000_000, 900_000_000]
        for attempt in 0...backoffNanos.count {
            guard !Task.isCancelled else { return nil }
            do {
                let (data, response) = try await session.data(for: request)
                guard !Task.isCancelled else { return nil }
                if let http = response as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode), !data.isEmpty {
                        cacheRecent(data, for: source)
                        return data
                    }
                    // Do not retry permanent client errors (e.g. 401/403/404).
                    if (400...499).contains(http.statusCode) && http.statusCode != 408 && http.statusCode != 429 {
                        return nil
                    }
                } else if !data.isEmpty {
                    cacheRecent(data, for: source)
                    return data
                }
            } catch {
                if Task.isCancelled { return nil }
            }
            if attempt < backoffNanos.count {
                request.cachePolicy = .reloadIgnoringLocalCacheData
                try? await Task.sleep(nanoseconds: backoffNanos[attempt])
            }
        }
        return nil
    }

    private func cacheRecent(_ data: Data, for source: Source) {
        guard data.count <= 2 * 1024 * 1024 else { return }
        recent[source] = (data, ProcessInfo.processInfo.systemUptime)
        var cost = recent.values.reduce(0) { $0 + $1.data.count }
        while recent.count > 64 || cost > recentLimit {
            guard let oldest = recent.min(by: { $0.value.time < $1.value.time }) else { break }
            cost -= oldest.value.data.count
            recent.removeValue(forKey: oldest.key)
        }
    }

    func loadImage(from url: URL, apiKey: String, target: ImageTarget = .original) async -> UIImage? {
        await loadAsset(from: url, apiKey: apiKey, target: target)?.poster
    }

    fileprivate func loadAsset(from url: URL, apiKey: String, target: ImageTarget) async -> ImageAsset? {
        guard !Task.isCancelled else { return nil }
        if let hit = cachedAsset(for: url, apiKey: apiKey, target: target) { return hit }
        let source = Source(url: url, key: apiKey)
        let batch: Batch
        if let running = pending[source] {
            batch = running
        } else {
            batch = Batch(download: Task(priority: .utility) { await imageData(for: source) })
            pending[source] = batch
        }
        let ticket = UUID()
        batch.consumers[target, default: []].insert(ticket)
        let render: Task<ImageAsset?, Never>
        if let running = batch.renders[target] {
            render = running
        } else {
            let worker = decoders[nextDecoder]
            nextDecoder = (nextDecoder + 1) % decoders.count
            let download = batch.download
            render = Task(priority: .utility) {
                guard let data = await download.value, !Task.isCancelled else { return nil }
                if let decoded = await worker.decode(data, for: target) {
                    return decoded
                }
                // Cached bytes may be truncated or stale; purge and retry once from network.
                await MainActor.run {
                    self.recent.removeValue(forKey: source)
                    self.session.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: source.url))
                }
                guard let fresh = await self.imageData(for: source, ignoreCache: true), !Task.isCancelled else {
                    return nil
                }
                return await worker.decode(fresh, for: target)
            }
            batch.renders[target] = render
        }

        defer { release(ticket, target: target, source: source) }
        let result = await withTaskCancellationHandler {
            await render.value
        } onCancel: {
            Task { @MainActor in
                // A prefetch disappearing and its visible card appearing can straddle a frame.
                try? await Task.sleep(nanoseconds: 250_000_000)
                self.release(ticket, target: target, source: source)
            }
        }
        if let result {
            let existing = memory.object(forKey: url as NSURL)
            let bucket = existing.flatMap { $0.key == apiKey ? $0 : nil } ?? Variants(key: apiKey)
            if bucket.images[target] == nil {
                bucket.images[target] = result
                let cost = bucket.images.values.reduce(0) { cost, image in
                    guard let cg = image.poster.cgImage else { return cost }
                    return cost + cg.bytesPerRow * cg.height + (image.gifData?.count ?? 0)
                }
                memory.setObject(bucket, forKey: url as NSURL, cost: cost)
            }
        } else {
            recent.removeValue(forKey: source)
        }
        guard !Task.isCancelled, pending[source] === batch else { return nil }
        return result
    }

    private func release(_ ticket: UUID, target: ImageTarget, source: Source) {
        guard let batch = pending[source],
              batch.consumers[target]?.remove(ticket) != nil else { return }
        if batch.consumers[target]?.isEmpty == true {
            batch.consumers.removeValue(forKey: target)
            batch.renders.removeValue(forKey: target)?.cancel()
        }
        if batch.consumers.isEmpty {
            pending.removeValue(forKey: source)
            batch.cancel()
        }
    }

    func clearMemory() {
        recent.removeAll()
        memory.removeAllObjects()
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

private struct AnimatedGIF: View {
    let poster: UIImage
    let data: Data
    let contentMode: ContentMode
    @StateObject private var playback = Playback()

    var body: some View {
        Image(uiImage: playback.frame ?? poster)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .onAppear { playback.start(data) }
            .onDisappear { playback.stop() }
    }

    private final class Playback: ObservableObject {
        @Published private(set) var frame: UIImage?
        private var generation = 0

        func start(_ data: Data) {
            generation += 1
            // ImageIO delivers frames on the main queue using the GIF's own delays and loop count.
            CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self, generation] _, image, stop in
                guard let self, self.generation == generation else {
                    stop.pointee = true
                    return
                }
                self.frame = UIImage(cgImage: image)
            }
        }

        func stop() {
            generation += 1
            frame = nil
        }

        deinit {
            generation += 1
        }
    }
}

struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL?
    var apiKey: String = ""
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var original = false
    var animateGIF = false
    var prefetchURL: URL?
    var fixedSize: CGSize? = nil
    @ViewBuilder let placeholder: () -> Placeholder

    @Environment(\.displayScale) private var scale
    @Environment(\.stashDestinationActive) private var active
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @State private var loaded: (request: ImageRequest, asset: ImageAsset)?

    var body: some View {
        if let fixedSize {
            content(size: fixedSize)
        } else {
            GeometryReader { proxy in
                content(size: proxy.size)
            }
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        let target: ImageTarget = original ? .original : .card(size, scale: scale, mode: contentMode, animateGIF: animateGIF)
        let request = url.map { ImageRequest(url: $0, apiKey: apiKey, target: target) }
        let visible = active && mediaAllowed && phase == .active && size.width > 0 && size.height > 0
        Group {
            if let request, let asset = asset(for: request) {
                if visible, animateGIF, let data = asset.gifData {
                    AnimatedGIF(poster: asset.poster, data: data, contentMode: contentMode)
                        .id(ObjectIdentifier(asset.poster))
                } else {
                    Image(uiImage: asset.poster).resizable().aspectRatio(contentMode: contentMode)
                }
            } else {
                placeholder()
            }
        }
        .frame(width: size.width, height: size.height, alignment: alignment)
        .task(id: visible ? request : nil) {
            guard visible, let request, loaded?.request != request else { return }
            if let cached = ImageCacheManager.shared.cachedAsset(for: request.url, apiKey: apiKey, target: target) {
                loaded = (request, cached)
                return
            }
            let asset = await ImageCacheManager.shared.loadAsset(from: request.url, apiKey: apiKey, target: target)
            if !Task.isCancelled { loaded = asset.map { (request, $0) } }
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
    }

    private func asset(for request: ImageRequest) -> ImageAsset? {
        if let loaded, loaded.request == request { return loaded.asset }
        if let cached = ImageCacheManager.shared.cachedAsset(for: request.url, apiKey: apiKey, target: request.target) {
            return cached
        }
        // Keep the old size of this exact image on screen during rotation.
        if let loaded, loaded.request.url == request.url, loaded.request.apiKey == request.apiKey { return loaded.asset }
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
    var fixedWidth: CGFloat? = nil
    @ViewBuilder let placeholder: () -> Placeholder

    var body: some View {
        let fixedSize = fixedWidth.map { CGSize(width: $0, height: $0 / aspectRatio) }
        SFTheme.surfaceElevated
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(alignment: alignment) {
                CachedAsyncImage(url: url, apiKey: apiKey, contentMode: contentMode, alignment: alignment,
                                 original: original, prefetchURL: prefetchURL, fixedSize: fixedSize, placeholder: placeholder)
            }
            .clipped()
    }
}
