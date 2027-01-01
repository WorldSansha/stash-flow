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
                        toggleControls: { withAnimation(.easeInOut(duration: 0.16)) { showControls.toggle() } }
                    )
                    .id(items.map(\.id))
                    .tag(page)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .id(doublePage)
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
            }
        }
        .statusBarHidden()
        .onAppear { prefetch() }
        .onChange(of: index) { _ in prefetch() }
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
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func prefetch() {
        if index >= library.items.count - 8 {
            Task { await library.loadNext(settings) }
        }
    }

    private func save(_ edit: ImageLibraryEdit, item: ImageLibraryItem) {
        Task { await library.save(edit, for: item, settings: settings) }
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
                        aspectRatio: ratio, contentMode: .fit
                    ) {
                        BoundedAsyncImage(
                            url: settings.resolveStashMediaURL(item.paths.thumbnail), apiKey: settings.stashAPIKey,
                            aspectRatio: ratio, contentMode: .fit
                        ) {
                            Image(systemName: "photo").foregroundColor(SFTheme.muted)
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
private struct ZoomableSpread: UIViewControllerRepresentable {
    let content: ImageSpread
    let toggleControls: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.host = UIHostingController(rootView: content)
        controller.toggleControls = toggleControls
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.host.rootView = content
        controller.toggleControls = toggleControls
    }

    final class Controller: UIViewController, UIScrollViewDelegate {
        var host: UIHostingController<ImageSpread>!
        var toggleControls: (() -> Void)?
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

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(toggle))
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

        @objc private func toggle() { toggleControls?() }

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
