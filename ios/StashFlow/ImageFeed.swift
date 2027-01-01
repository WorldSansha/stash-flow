import SwiftUI

struct ImageFeed: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.stashDestinationActive) private var destinationActive
    @Environment(\.stashToggleSidebar) private var toggleSidebar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var library = ImageLibrary()
    @State private var query = ImageLibraryQuery(
        galleries: false, galleryID: nil, randomSort: "random_\(Int.random(in: 1...99_999_999))"
    )
    @State private var index = 0
    @State private var reader: ImageLibraryItem?
    @State private var advanceAfterLoad = false
    @State private var didLoad = false
    @State private var retry = 0
    @GestureState private var dragOffset: CGFloat = 0

    private var active: Bool {
        phase == .active && mediaAllowed && destinationActive && reader == nil
    }

    private var nearEnd: Bool {
        index >= library.items.count - 6 && library.items.count < library.count
    }

    var body: some View {
        ZStack {
            if active {
                if library.items.indices.contains(index) {
                    VStack(spacing: 10) {
                        photos
                        if nearEnd, library.loadError != nil {
                            Button("下一页加载失败，点此重试") { retry += 1 }
                                .font(.footnote).padding(10).sfGlassCapsule()
                        }
                        controls(library.items[index])
                    }
                } else if let error = library.loadError {
                    SFErrorStateView(title: "图片加载失败", message: error) { retry += 1 }
                } else if !didLoad || library.loading {
                    ProgressView().tint(SFTheme.ink)
                } else {
                    SFEmptyStateView(icon: "photo", title: "暂无图片", actionTitle: "刷新") {
                        retry += 1
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 64)
        .foregroundColor(SFTheme.ink)
        .task(id: [active ? 1 : 0, nearEnd ? library.items.count : 0, retry]) {
            guard active else { return }
            if library.items.isEmpty {
                await library.load(query, settings: settings, refresh: true)
                if !Task.isCancelled { didLoad = true }
            } else if nearEnd {
                await library.loadNext(settings)
            }
        }
        .onChange(of: library.items.count) { count in
            if advanceAfterLoad && index + 1 < count {
                advanceAfterLoad = false
                index += 1
            }
        }
        .onChange(of: active) { if !$0 { advanceAfterLoad = false } }
        .fullScreenCover(item: $reader) { item in
            ImageLibraryReader(library: library, initialItem: item)
        }
        .alert("保存失败", isPresented: Binding(
            get: { reader == nil && library.editError != nil },
            set: { if !$0 { library.editError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(library.editError ?? "") }
    }

    private var photos: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack {
                ForEach(max(0, index - 1)..<min(library.items.count, index + 2), id: \.self) { position in
                    let item = library.items[position]
                    ImageFeedPhoto(item: item, current: position == index) { reader = item }
                        .frame(width: proxy.size.width, height: height)
                        .allowsHitTesting(position == index)
                        .accessibilityHidden(position != index)
                        .offset(y: CGFloat(position - index) * height + dragOffset)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: index)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .updating($dragOffset) { value, offset, _ in
                        let delta = value.translation.height
                        guard !reduceMotion, value.startLocation.x >= 32,
                              abs(delta) > abs(value.translation.width) else { return }
                        let atEdge = delta > 0 ? index == 0 : index + 1 == library.items.count
                        offset = min(height, max(-height, delta)) * (atEdge ? 0.2 : 1)
                    }
                    .onEnded { value in
                        let delta = value.translation.height
                        if value.startLocation.x < 44,
                           value.translation.width > 40,
                           abs(value.translation.width) > abs(delta),
                           let toggleSidebar {
                            toggleSidebar()
                            return
                        }
                        guard value.startLocation.x >= 32,
                              abs(delta) > abs(value.translation.width),
                              abs(delta) > 64 || abs(value.predictedEndTranslation.height) > 150 else { return }
                        if delta > 0 { previous() } else { next() }
                    }
            )
        }
    }

    private func controls(_ item: ImageLibraryItem) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(index + 1) / \(library.count)")
                    .font(.caption.monospacedDigit()).foregroundColor(SFTheme.muted)
            }
            HStack(spacing: 10) {
                Button {
                    save(.favorite(!item.favorite), item: item)
                } label: {
                    Image(systemName: item.favorite ? "heart.fill" : "heart")
                        .foregroundColor(item.favorite ? .pink : SFTheme.ink).sfGlassCircle(size: 44)
                }
                .disabled(library.saving)
                .accessibilityLabel(item.favorite ? "取消收藏" : "收藏")
                Menu {
                    ImageRatingButtons(item: item) { save($0, item: item) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.rating100 == nil ? "star" : "star.fill")
                        if let score = item.rating100 {
                            Text(String(format: "%.1f", Double(score) / 20)).font(.subheadline.monospacedDigit())
                        }
                    }
                    .foregroundColor(item.rating100 == nil ? SFTheme.ink : SFTheme.gold)
                    .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44).sfGlassCapsule()
                }
                .disabled(library.saving)
                .accessibilityLabel("评分")
                Spacer(minLength: 0)
                Button { reader = item } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").sfGlassCircle(size: 44)
                }
                .accessibilityLabel("在阅读器中打开")
                Button(action: previous) {
                    Image(systemName: "chevron.up").sfGlassCircle(size: 44)
                }
                .disabled(index == 0)
                .accessibilityLabel("上一张")
                Button(action: next) {
                    if library.loading && index + 1 == library.items.count {
                        ProgressView().sfGlassCircle(size: 44)
                    } else {
                        Image(systemName: "chevron.down").sfGlassCircle(size: 44)
                    }
                }
                .disabled(library.count < 2)
                .accessibilityLabel("下一张")
            }
            .buttonStyle(SFPressScaleStyle())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func previous() {
        advanceAfterLoad = false
        index = max(0, index - 1)
    }

    private func next() {
        if index + 1 < library.items.count {
            index += 1
        } else if nearEnd {
            advanceAfterLoad = true
            if !library.loading { retry += 1 }
        } else {
            index = 0
        }
    }

    private func save(_ edit: ImageLibraryEdit, item: ImageLibraryItem) {
        Task { await library.save(edit, for: item, settings: settings) }
    }
}

private struct ImageFeedPhoto: View {
    @EnvironmentObject private var settings: AppSettings
    let item: ImageLibraryItem
    let current: Bool
    let open: () -> Void
    @State private var url: URL?
    @State private var ratio: CGFloat = 1
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ZStack {
            Button(action: open) {
                ZStack {
                    if let url {
                        BoundedAsyncImage(url: url, apiKey: settings.stashAPIKey, aspectRatio: ratio, contentMode: .fit, original: true) {
                            ProgressView()
                        }
                    } else if !failed && !item.isVideo {
                        ProgressView()
                    }
                    if item.isVideo {
                        Label("在阅读器中播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.medium)).padding(14).sfGlassCapsule()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isVideo ? "在阅读器中播放" : "在阅读器中查看")
            if failed && current && !item.isVideo {
                Button("图片加载失败，点此重试") { retry += 1 }
                    .font(.subheadline).padding(14).sfGlassCapsule()
            }
        }
        .task(id: [current ? 1 : 0, retry]) {
            failed = false
            // Only request the original for the current page. Video paths can point to a movie.
            let paths = current ? [item.fullSize, item.paths.thumbnail] : [item.paths.thumbnail]
            var tried = Set<URL>()
            for path in paths {
                guard let candidate = settings.resolveStashMediaURL(path), tried.insert(candidate).inserted else { continue }
                if let image = await ImageCacheManager.shared.loadImage(from: candidate, apiKey: settings.stashAPIKey) {
                    guard !Task.isCancelled else { return }
                    ratio = image.size.width / max(1, image.size.height)
                    url = candidate
                    return
                }
                guard !Task.isCancelled else { return }
                ImageCacheManager.shared.invalidate(candidate)
            }
            failed = url == nil
        }
    }
}
