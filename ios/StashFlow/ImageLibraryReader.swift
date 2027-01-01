import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

struct ImageLibraryReader: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: ImageLibrary
    @AppStorage("imageDoublePage") private var doublePage = false
    @AppStorage("imageRightToLeft") private var rightToLeft = false
    @State private var index: Int
    @State private var showControls = true
    @State private var movie: ImageLibraryItem?

    init(library: ImageLibrary, initialItem: ImageLibraryItem) {
        self.library = library
        _index = State(initialValue: library.items.firstIndex { $0.id == initialItem.id } ?? 0)
    }

    private var step: Int { doublePage ? 2 : 1 }
    private var first: Int { index / step * step }
    private var spreadCount: Int { (library.items.count + step - 1) / step }
    private var spread: Binding<Int> {
        Binding(get: { index / step }, set: { page in
            let start = page * step
            if library.items.indices.contains(start), start != first { index = start }
        })
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: spread) {
                ForEach(0..<spreadCount, id: \.self) { page in
                    let start = page * step
                    let items = Array(library.items.dropFirst(start).prefix(step))
                    ZoomableSpread(
                        content: ImageSpread(items: items, settings: settings, rightToLeft: rightToLeft),
                        onTapZone: { zone in
                            switch zone {
                            case .center:
                                withAnimation(.easeInOut(duration: 0.16)) { showControls.toggle() }
                            case .leading:
                                stepPage(rightToLeft ? 1 : -1)
                            case .trailing:
                                stepPage(rightToLeft ? -1 : 1)
                            }
                        }
                    )
                    .id(items.map(\.id))
                    .tag(page)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .id([doublePage, rightToLeft])
            .ignoresSafeArea()
            if showControls, library.items.indices.contains(index) {
                let item = library.items[index]
                VStack(spacing: 14) {
                    topBar(item)
                    Spacer()
                    if library.loadError != nil {
                        Button("下一页加载失败，点此重试") { Task { await library.loadNext(settings) } }
                            .font(.footnote)
                            .padding(10)
                            .background(.ultraThinMaterial, in: Capsule())
                    } else if library.loading {
                        ProgressView()
                    }
                    bottomBar(item)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundColor(SFTheme.ink)
                .buttonStyle(.plain)
            } else if !library.items.indices.contains(index) {
                Button("返回图片列表") { dismiss() }.buttonStyle(.bordered)
            }
        }
        .statusBarHidden()
        .onAppear { prefetch() }
        .onChange(of: index) { _ in prefetch() }
        .onChange(of: library.items.count) { _ in prefetch() }
        .fullScreenCover(item: $movie) { item in
            ImageLibraryMovie(item: item)
        }
        .alert("保存失败", isPresented: Binding(
            get: { library.editError != nil },
            set: { if !$0 { library.editError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(library.editError ?? "") }
    }

    private func topBar(_ item: ImageLibraryItem) -> some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("关闭")
            Spacer(minLength: 0)
            Text(item.name)
                .lineLimit(1).font(.subheadline.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer(minLength: 0)
            if item.isVideo {
                Button { movie = item } label: {
                    Image(systemName: "play.fill").frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("播放当前视频")
            }
            Menu {
                Picker("阅读模式", selection: $doublePage) {
                    Label("单页", systemImage: "rectangle.portrait").tag(false)
                    Label("双页", systemImage: "book").tag(true)
                }
                Toggle("从右向左阅读", isOn: $rightToLeft)
            } label: {
                Image(systemName: doublePage ? "book" : "rectangle.portrait")
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("阅读模式")
        }
    }

    private func bottomBar(_ item: ImageLibraryItem) -> some View {
        VStack(spacing: 10) {
            if library.items.count > 1 {
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(SFTheme.inkSoft)
                        .frame(width: 32, alignment: .trailing)
                    Slider(
                        value: Binding(
                            get: { Double(index) },
                            set: { index = min(max(0, Int($0.rounded())), library.items.count - 1) }
                        ),
                        in: 0...Double(max(1, library.items.count - 1)),
                        step: 1
                    )
                    .tint(settings.accentColor)
                    .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                    Text("\(library.items.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(SFTheme.inkSoft)
                        .frame(width: 32, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .sfGlassCapsule()
                .frame(maxWidth: 420)
            }

            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(first..<min(first + step, library.items.count), id: \.self) { position in
                        Button { index = position } label: {
                            Text("\(position + 1)")
                                .frame(minWidth: 38, minHeight: 36)
                                .foregroundColor(position == index ? SFTheme.accentInk : SFTheme.ink)
                                .background(position == index ? SFTheme.accent : Color.clear, in: Capsule())
                        }
                        .accessibilityLabel("选中第 \(position + 1) 张")
                    }
                }
                .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                Text("/ \(library.count)").foregroundColor(SFTheme.inkSoft)
                Divider().frame(height: 18).padding(.horizontal, 4)
                Button { save(.favorite(!item.favorite), item: item) } label: {
                    Image(systemName: item.favorite ? "heart.fill" : "heart")
                        .foregroundColor(item.favorite ? .pink : SFTheme.ink)
                        .frame(width: 40, height: 42)
                }
                .accessibilityLabel(item.favorite ? "取消收藏" : "收藏")
                .disabled(library.saving)
                Menu {
                    ImageRatingButtons(item: item) { save($0, item: item) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.rating100 == nil ? "star" : "star.fill")
                        if let rating = item.rating100 {
                            Text(String(format: "%.1f", Double(rating) / 20)).font(.caption)
                        }
                    }
                    .foregroundColor(item.rating100 == nil ? SFTheme.ink : SFTheme.gold)
                    .frame(minWidth: 40, minHeight: 42)
                }
                .accessibilityLabel("评分")
                .disabled(library.saving)
            }
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .sfGlassCapsule()
        }
    }

    private func stepPage(_ delta: Int) {
        let target = index + delta * step
        guard library.items.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            index = target
        }
    }

    private func prefetch() {
        if library.items.count < library.count, index >= library.items.count - 8 {
            Task { await library.loadNext(settings) }
        }
    }

    private func save(_ edit: ImageLibraryEdit, item: ImageLibraryItem) {
        Task { await library.save(edit, for: item, settings: settings) }
    }
}

private struct ImageLibraryMovie: View {
    let item: ImageLibraryItem
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @State private var player = AVPlayer()
    @State private var media: AVPlayerItem?
    @State private var source: URL?
    @State private var mayAutoplay = true

    private var canPlay: Bool { mediaAllowed && phase == .active }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let media {
                ImageMovieSurface(player: player)
                    .onReceive(media.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        guard status == .failed, player.currentItem === media else { return }
                        if let preview = settings.resolveStashMediaURL(item.paths.preview), preview != source {
                            load(preview)
                        } else {
                            player.replaceCurrentItem(with: nil)
                            self.media = nil
                        }
                    }
            } else {
                Text("此视频暂时无法播放").foregroundColor(SFTheme.muted)
            }
        }
        .overlay(alignment: .top) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("关闭")
            .padding(14)
        }
        .onAppear {
            if !canPlay { mayAutoplay = false }
            if let url = settings.resolveStashMediaURL(item.paths.image) ?? settings.resolveStashMediaURL(item.paths.preview) {
                load(url)
            }
        }
        .onChange(of: canPlay) { if !$0 { interrupt() } }
        .onStashAudioInterruption { interrupt() }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
            guard status != .paused else { return }
            if !canPlay { interrupt() }
            // A fallback can start automatically only during uninterrupted initial loading.
            if status == .playing { mayAutoplay = false }
        }
        .onDisappear {
            interrupt()
            player.replaceCurrentItem(with: nil)
        }
    }

    private func interrupt() {
        mayAutoplay = false
        player.pause()
    }

    private func load(_ url: URL) {
        let video = settings.mediaItem(for: url)
        player.pause()
        source = url
        media = video
        player.replaceCurrentItem(with: video)
        if canPlay && mayAutoplay { player.play() }
    }
}

private struct ImageMovieSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = false
        controller.updatesNowPlayingInfoCenter = false
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player = nil
    }
}

private struct ImageSpread: View {
    let items: [ImageLibraryItem]
    let settings: AppSettings
    let rightToLeft: Bool

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(items) { item in
                    let width = geometry.size.width / CGFloat(items.count)
                    let height = geometry.size.height
                    let ratio = CGFloat(max(1, item.files.first?.width ?? 1)) / CGFloat(max(1, item.files.first?.height ?? 1))
                    let alignment: Alignment = items.count == 1 ? .center : (item.id == items.first?.id ? .trailing : .leading)
                    BoundedAsyncImage(
                        url: settings.resolveStashMediaURL(item.fullSize), apiKey: settings.stashAPIKey,
                        aspectRatio: ratio, contentMode: .fit, original: true
                    ) {
                        if item.isVideo {
                            Image(systemName: "film").foregroundColor(SFTheme.muted)
                        } else {
                            BoundedAsyncImage(
                                url: settings.resolveStashMediaURL(item.paths.thumbnail), apiKey: settings.stashAPIKey,
                                aspectRatio: ratio, contentMode: .fit
                            ) {
                                Image(systemName: "photo").foregroundColor(SFTheme.muted)
                            }
                        }
                    }
                    .frame(width: width, height: height, alignment: alignment)
                }
            }
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
        }
        .ignoresSafeArea()
    }
}

// Let the outer page view handle swipes until the reader zooms into a spread.
private enum ReaderTapZone {
    case leading, center, trailing
}

private struct ZoomableSpread: UIViewControllerRepresentable {
    let content: ImageSpread
    let onTapZone: (ReaderTapZone) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.host = UIHostingController(rootView: content)
        controller.onTapZone = onTapZone
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.host.rootView = content
        controller.onTapZone = onTapZone
    }

    final class Controller: UIViewController, UIScrollViewDelegate {
        var host: UIHostingController<ImageSpread>!
        var onTapZone: ((ReaderTapZone) -> Void)?
        private let scroll = UIScrollView()
        private var lastSize: CGSize = .zero

        override func viewDidLoad() {
            super.viewDidLoad()
            scroll.delegate = self
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.maximumZoomScale = 5
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            scroll.panGestureRecognizer.isEnabled = false
            view.addSubview(scroll)
            addChild(host)
            host.view.backgroundColor = .clear
            scroll.addSubview(host.view)
            host.didMove(toParent: self)

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(zoom(_:)))
            doubleTap.numberOfTapsRequired = 2
            singleTap.require(toFail: doubleTap)
            scroll.addGestureRecognizer(singleTap)
            scroll.addGestureRecognizer(doubleTap)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard view.bounds.size != lastSize else { return }
            lastSize = view.bounds.size
            scroll.frame = view.bounds
            scroll.setZoomScale(1, animated: false)
            host.view.frame = CGRect(origin: .zero, size: lastSize)
            scroll.contentSize = lastSize
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > 1
        }

        @objc private func handleSingleTap(_ tap: UITapGestureRecognizer) {
            if scroll.zoomScale > 1.05 {
                onTapZone?(.center)
                return
            }
            let x = tap.location(in: view).x
            let w = max(1, view.bounds.width)
            if x < w * 0.22 {
                onTapZone?(.leading)
            } else if x > w * 0.78 {
                onTapZone?(.trailing)
            } else {
                onTapZone?(.center)
            }
        }

        @objc private func zoom(_ tap: UITapGestureRecognizer) {
            if scroll.zoomScale > 1 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = tap.location(in: host.view)
                let size = CGSize(width: view.bounds.width / 2.5, height: view.bounds.height / 2.5)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                       width: size.width, height: size.height), animated: true)
            }
        }
    }
}
