import SwiftUI
import UIKit

final class ImageCacheManager {
    static let shared = ImageCacheManager()

    private let memoryCache: NSCache<NSURL, UIImage>
    private let session: URLSession

    private init() {
        let mem = NSCache<NSURL, UIImage>()
        mem.countLimit = 180
        mem.totalCostLimit = 96 * 1024 * 1024
        self.memoryCache = mem

        let diskCache = URLCache(
            memoryCapacity: 24 * 1024 * 1024,
            diskCapacity: 200 * 1024 * 1024,
            diskPath: "StashFlowImageCache"
        )
        let config = URLSessionConfiguration.default
        config.urlCache = diskCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 8
        self.session = URLSession(configuration: config)
    }

    func cachedImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url as NSURL)
    }

    func loadImage(from url: URL, apiKey: String) async -> UIImage? {
        if let existing = memoryCache.object(forKey: url as NSURL) {
            return existing
        }

        var request = URLRequest(url: url)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue(trimmedKey, forHTTPHeaderField: "ApiKey")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let uiImage = UIImage(data: data) else { return nil }
            let cost = Int(uiImage.size.width * uiImage.size.height * uiImage.scale * uiImage.scale * 4)
            memoryCache.setObject(uiImage, forKey: url as NSURL, cost: cost)
            return uiImage
        } catch {
            return nil
        }
    }

    func invalidate(_ url: URL) {
        memoryCache.removeObject(forKey: url as NSURL)
        session.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: url))
    }

    func clearAll() {
        memoryCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL?
    let apiKey: String
    let contentMode: ContentMode
    let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var failed: Bool = false

    init(
        url: URL?,
        apiKey: String = "",
        contentMode: ContentMode = .fill,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.apiKey = apiKey
        self.contentMode = contentMode
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image = loadedImage ?? (url.flatMap { ImageCacheManager.shared.cachedImage(for: $0) }) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                failed = true
                return
            }
            if let cached = ImageCacheManager.shared.cachedImage(for: url) {
                loadedImage = cached
                failed = false
                return
            }
            loadedImage = nil
            failed = false
            let img = await ImageCacheManager.shared.loadImage(from: url, apiKey: apiKey)
            if !Task.isCancelled {
                loadedImage = img
                failed = (img == nil)
            }
        }
    }
}

/// Strictly bounded image container that prevents irregular aspect-ratio images
/// (ultra-wide banners or tall portraits) from breaking card grid geometry.
struct BoundedAsyncImage<Placeholder: View>: View {
    let url: URL?
    let apiKey: String
    let aspectRatio: CGFloat
    let contentMode: ContentMode
    let alignment: Alignment
    let placeholder: () -> Placeholder

    init(
        url: URL?,
        apiKey: String = "",
        aspectRatio: CGFloat,
        contentMode: ContentMode = .fill,
        alignment: Alignment = .center,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.apiKey = apiKey
        self.aspectRatio = aspectRatio
        self.contentMode = contentMode
        self.alignment = alignment
        self.placeholder = placeholder
    }

    var body: some View {
        SFTheme.surfaceElevated
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(alignment: alignment) {
                CachedAsyncImage(url: url, apiKey: apiKey, contentMode: contentMode, placeholder: placeholder)
            }
            .clipped()
    }
}
