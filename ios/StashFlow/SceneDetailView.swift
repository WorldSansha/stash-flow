import SwiftUI
import UIKit

private enum DetailTab: String, CaseIterable, Identifiable {
    case overview = "简介"
    case markers = "标记"
    case fileInfo = "文件信息"

    var id: String { rawValue }
}

private enum DetailAction {
    case deleteScene
    case deleteMarker(StashSceneMarker)
    case cover(Double)

    var title: String {
        switch self {
        case .deleteScene: return "从媒体库删除这个视频？"
        case .deleteMarker: return "删除这条高光标记？"
        case .cover: return "替换当前封面？"
        }
    }
}

// Present direct playback in a full-screen cover so iPadOS 16/17 never hits
// NavigationStack's navigationDestination(isPresented:) push hang, while the
// collapsed detail view still returns cleanly to the originating page.
private struct PlaybackDestination<Item: Identifiable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let destination: (Item) -> Destination

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $item, content: destination)
    }
}

extension View {
    func playbackDestination<Item: Identifiable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Destination
    ) -> some View {
        modifier(PlaybackDestination(item: item, destination: content))
    }
}

// A direct launch starts in the expanded state of the same detail page.
struct PlaybackDetailView: View {
    let scene: StashScene
    var initialStartTime: Double = 0
    var initialMode: PlaybackMode?
    var playlist: [StashScene] = []
    var autoPlayNext = false
    var localFileURL: URL?
    var returnTitle = "返回"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { detail }
            .background(CrossDissolveModal())
    }

    private var detail: some View {
        SceneDetailView(
            scene: scene,
            launch: PlaybackLaunchRequest(scene: scene, startAt: initialStartTime,
                                          preferredMode: initialMode, playlist: playlist),
            autoPlayNext: autoPlayNext, localFileURL: localFileURL,
            returnTitle: returnTitle,
            returnToSource: { dismiss() }
        )
    }
}

private struct CrossDissolveModal: UIViewControllerRepresentable {
    final class Probe: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }
        private func apply() {
            var current: UIViewController? = self
            while let vc = current {
                if vc.presentingViewController != nil {
                    vc.modalTransitionStyle = .crossDissolve
                    break
                }
                current = vc.parent
            }
        }
    }

    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ uiViewController: Probe, context: Context) {}
}

struct SceneDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State var scene: StashScene
    @State private var selectedTab: DetailTab = .overview
    @EnvironmentObject private var watchlist: WatchlistStore
    @Environment(\.stashDestinationActive) private var destinationActive
    @State private var playback: PlaybackLaunchRequest?
    @State private var expanded: Bool
    @State private var markerJump: PlaybackLaunchRequest?
    private let autoPlayNext: Bool
    private let localFileURL: URL?
    private let returnTitle: String
    private let returnToSource: (() -> Void)?

    init(scene: StashScene, launch: PlaybackLaunchRequest? = nil, autoPlayNext: Bool = false,
         localFileURL: URL? = nil, returnTitle: String = "返回", returnToSource: (() -> Void)? = nil) {
        _scene = State(initialValue: scene)
        _playback = State(initialValue: launch)
        _expanded = State(initialValue: launch != nil)
        self.autoPlayNext = autoPlayNext
        self.localFileURL = localFileURL
        self.returnTitle = returnTitle
        self.returnToSource = returnToSource
    }

    @State private var isUpdating: Bool = false
    @State private var showTagPicker: Bool = false
    @State private var statusBanner: String?
    @State private var similarScenes: [StashScene] = []
    @State private var similarTask: Task<Void, Never>?
    @State private var editing = false
    @State private var action: DetailAction?

    private let api = StashAPI()

    private var detailMenu: some View {
        Menu {
            Button { editing = true } label: {
                Label("编辑视频", systemImage: "pencil")
            }
            WatchlistButton(scene: scene)
            DownloadButton(scene: scene)
            Button(role: .destructive) { action = .deleteScene } label: {
                Label("从媒体库删除", systemImage: "trash")
            }
        } label: {
            if isUpdating { ProgressView() } else { Image(systemName: "ellipsis.circle") }
        }
        .accessibilityLabel("视频操作")
        .disabled(isUpdating)
    }

    var body: some View {
        GeometryReader { proxy in
            // The available column can be much narrower than the iPad screen with the sidebar open.
            let wide = proxy.size.width >= 840
            let mainWidth = proxy.size.width - (wide ? 398 : 32)
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 22))
                              : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            ScrollViewReader { scroll in
                ScrollView {
                    layout {
                        VStack(alignment: .leading, spacing: 18) {
                            heroBanner.id("video")
                            if localFileURL != nil {
                                Text(scene.displayTitle).font(.title2.bold())
                                Label("离线原片", systemImage: "arrow.down.circle")
                                    .font(.subheadline).foregroundColor(SFTheme.muted)
                                if let file = scene.primaryFile {
                                    if let size = file.formattedSize { infoRow("大小", size) }
                                    if let path = file.path { infoRow("格式", (path as NSString).pathExtension.uppercased()) }
                                }
                            } else {
                                headerAndToolbarSection(wide: mainWidth >= 570)
                                tabPickerBar
                                tabContentSection
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if localFileURL == nil && (wide || !similarScenes.isEmpty) {
                            recommendationsRail
                                .frame(width: wide ? 336 : nil)
                        }
                    }
                    .padding(.horizontal, wide ? 20 : 16)
                    .padding(.vertical, wide ? 16 : 14)
                }
                .onChange(of: expanded) { full in
                    if full { scroll.scrollTo("video", anchor: .top) }
                }
                .onChange(of: scene.id) { _ in
                    similarTask?.cancel()
                    similarTask = nil
                    selectedTab = .overview
                    similarScenes = []
                    statusBanner = nil
                    scroll.scrollTo("video", anchor: .top)
                }
            }
        }
        .statusBarHidden(expanded)
        .overlay {
            Color.black
                .ignoresSafeArea()
                .opacity(expanded ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: expanded)
                .allowsHitTesting(false)
        }
        .background {
            ZStack(alignment: .top) {
                SFTheme.canvas.ignoresSafeArea()
                // This backdrop only supplies diffuse color. Blur at quarter
                // resolution and scale the result, not the full-size screenshot.
                GeometryReader { area in
                    CachedAsyncImage(
                        url: settings.resolveStashMediaURL(scene.paths.screenshot),
                        apiKey: settings.stashAPIKey,
                        contentMode: .fill
                    ) {
                        Color.clear
                    }
                    .frame(width: area.size.width / 4, height: area.size.height / 4)
                    .blur(radius: 16)
                    .scaleEffect(4, anchor: .topLeading)
                }
                .frame(height: 360)
                .opacity(0.12)
                .mask(
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipped()
                .allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
        .navigationTitle("视频详情")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(returnToSource != nil)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let returnToSource {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: returnToSource) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward").accessibilityHidden(true)
                            Text(returnTitle)
                        }
                    }
                    .accessibilityLabel(Text(returnTitle))
                    .accessibilityIdentifier("detail.return")
                }
            }
            if localFileURL == nil {
                ToolbarItem(placement: .navigationBarTrailing) { detailMenu }
            }
        }
        .sheet(isPresented: $editing) {
            SceneEditor(scene: scene) { updated in
                scene = updated
                settings.mediaRevision += 1
                reloadSimilarScenes()
            }
        }
        .alert(action?.title ?? "", isPresented: Binding(
            get: { action != nil }, set: { if !$0 { action = nil } }
        ), presenting: action) { pending in
            if case .cover = pending {
                Button("设为封面") { Task { await perform(pending) } }
            } else {
                Button("删除", role: .destructive) { Task { await perform(pending) } }
            }
            Button("取消", role: .cancel) {}
        } message: { pending in
            switch pending {
            case .deleteScene:
                Text("将删除《\(scene.displayTitle)》的场景记录和关联信息，保留原片与生成文件。")
            case .deleteMarker(let marker):
                Text("\(marker.displayTitle) · \(formatTime(marker.seconds))")
            case .cover(let time):
                Text("使用原片 \(formatTime(time)) 处的画面，替换服务器上的视频封面。")
            }
        }
        .onDisappear {
            similarTask?.cancel()
            similarTask = nil
            closeInline()
        }
        .onChange(of: destinationActive) { if !$0 { closeInline() } }
        .task(id: scene.id) {
            guard localFileURL == nil else { return }
            await refreshScene()
            if !Task.isCancelled { await loadSimilarScenes() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged).receive(on: DispatchQueue.main)) { note in
            guard localFileURL == nil, let fresh = note.object as? StashScene else { return }
            if scene.id == fresh.id {
                scene.resumeTime = fresh.resumeTime
                scene.playCount = fresh.playCount
                scene.oCounter = fresh.oCounter
            }
            if let index = similarScenes.firstIndex(where: { $0.id == fresh.id }) { similarScenes[index] = fresh }
        }
        .sheet(isPresented: $showTagPicker) {
            TagPickerSheet(
                selectedTagIds: Set((scene.tags ?? []).map(\.id)),
                onSave: saveTags
            )
            .environmentObject(settings)
        }
    }

    // MARK: - 16:9 Hero Player Poster

    @ViewBuilder
    private var heroBanner: some View {
        if let playback {
            PlayerView(
                scene: scene, initialStartTime: playback.startAt, initialMode: playback.preferredMode,
                playlist: playback.playlist, autoPlayNext: autoPlayNext, localFileURL: localFileURL,
                presentation: DetailPlayerPresentation(
                    scene: $scene, expanded: $expanded, markerJump: markerJump,
                    capture: { time in action = .cover(time) },
                    close: { progress in
                        if let progress { scene.resumeTime = progress }
                        let exit = expanded
                        closeInline()
                        if exit { returnToSource?() }
                    }
                )
            )
        } else {
            poster
        }
    }

    private var poster: some View {
        BoundedAsyncImage(
            url: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
            aspectRatio: 16 / 9,
            contentMode: .fill
        ) {
            Image(systemName: "film")
                .font(.largeTitle)
                .foregroundColor(SFTheme.muted)
        }
        .overlay {
            Color.black.opacity(0.28)
        }
        .overlay {
            Button {
                let start = scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0
                beginPlayback(at: start, fullscreen: false)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.bold))
                    Text(scene.resumeProgress != nil ? "继续播放 \(formatTime(scene.resumeTime ?? 0))" : "播放")
                        .font(.headline.weight(.bold))
                }
                .foregroundColor(SFTheme.accentInk)
                .padding(.horizontal, 26)
                .padding(.vertical, 13)
                .background(SFTheme.accent)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.55), radius: 14, x: 0, y: 6)
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                beginPlayback(at: scene.resumeProgress == nil ? 0 : (scene.resumeTime ?? 0), fullscreen: true)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.bold())
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("全屏播放")
            .buttonStyle(.plain)
            .padding(10)
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 6) {
                if let res = scene.resolutionLabel {
                    Text(res.uppercased())
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.75))
                        .foregroundColor(SFTheme.ink)
                        .clipShape(Capsule())
                }
                if scene.durationSeconds > 0 {
                    Text(scene.formattedDuration)
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.75))
                        .foregroundColor(SFTheme.ink)
                        .clipShape(Capsule())
                }
            }
            .padding(.leading, 14)
            .padding(.bottom, scene.resumeProgress != nil ? 22 : 12)
        }
        .overlay(alignment: .bottom) {
            if let progress = scene.resumeProgress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.66))
                        Capsule()
                            .fill(SFTheme.ink.opacity(0.92))
                            .frame(width: max(6, geo.size.width * progress))
                    }
                }
                .frame(height: 5)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        .background(Color.black)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(SFTheme.border, lineWidth: 1)
        )
    }

    // MARK: - AbyssStash Title, Studio Row & Glass Pill Toolbars

    private func headerAndToolbarSection(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 14))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return VStack(alignment: .leading, spacing: 14) {
            Text(scene.displayTitle)
                .font(.title2.bold())
                .foregroundColor(SFTheme.ink)

            layout {
                // Studio avatar + name + subheader
                if let studio = scene.studio {
                    NavigationLink {
                        StudioDetailView(summary: studio)
                    } label: {
                        HStack(spacing: 10) {
                            SFTheme.surfaceElevated
                                .frame(width: 42, height: 42)
                                .overlay {
                                    CachedAsyncImage(
                                        url: settings.resolveStashMediaURL(studio.imagePath),
                                        apiKey: settings.stashAPIKey,
                                        contentMode: .fit,
                                        animateGIF: true
                                    ) {
                                        Image(systemName: "building.2.fill")
                                            .font(.callout)
                                            .foregroundColor(SFTheme.gold)
                                    }
                                    .padding(4)
                                }
                                .clipShape(Circle())
                                .overlay(Circle().stroke(SFTheme.borderStrong, lineWidth: 1))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(studio.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(SFTheme.ink)
                                subheaderMetaText
                            }
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    subheaderMetaText
                }

                if wide { Spacer(minLength: 8) }

                // AbyssStash Frosted Pill Toolbars
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    // 5-Star Rating Pill
                    HStack(spacing: 3) {
                        let currentStars = Int(((Double(scene.rating100 ?? 0)) / 20.0).rounded())
                        ForEach(1...5, id: \.self) { star in
                            Button {
                                let newRating100: Int? = (star == currentStars) ? nil : star * 20
                                Task { await updateRating(newRating100) }
                            } label: {
                                Image(systemName: star <= currentStars ? "star.fill" : "star")
                                    .font(.subheadline)
                                    .foregroundColor(star <= currentStars ? SFTheme.gold : SFTheme.muted)
                            }
                            .buttonStyle(.plain)
                            .disabled(isUpdating)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(SFTheme.surfaceElevated.opacity(0.82))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))

                    // Action Pill (Play Count, O-Counter +1, Organized)
                    HStack(spacing: 12) {
                        if let plays = scene.playCount {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.caption2)
                                Text("\(plays)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                            }
                            .foregroundColor(SFTheme.inkSoft)
                        }

                        Button {
                            Task { await incrementO() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "flame.fill")
                                    .foregroundColor(SFTheme.gold)
                                Text("\(scene.oCounter ?? 0)")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundColor(SFTheme.ink)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdating)

                        Button {
                            Task { await toggleOrganized() }
                        } label: {
                            let org = scene.organized == true
                            Image(systemName: org ? "checkmark.seal.fill" : "checkmark.seal")
                                .foregroundColor(org ? SFTheme.success : SFTheme.muted)
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdating)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(SFTheme.surfaceElevated.opacity(0.82))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(SFTheme.topLitBorder, lineWidth: 1))

                    DownloadCircleButton(scene: scene)
                }
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }

    private var subheaderMetaText: some View {
        let parts: [String] = [
            scene.date,
            scene.fpsLabel,
            scene.resolutionLabel
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return Text(parts.joined(separator: " · "))
            .font(.caption)
            .foregroundColor(SFTheme.inkSoft)
    }

    // MARK: - AbyssStash Centered Glass Segmented Tabs

    private var tabPickerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(DetailTab.allCases) { tab in
                    let active = selectedTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedTab = tab
                        }
                    } label: {
                        let countSuffix: String = {
                            if tab == .markers, let c = scene.sceneMarkers?.count, c > 0 {
                                return " (\(c))"
                            }
                            return ""
                        }()
                        Text("\(tab.rawValue)\(countSuffix)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(active ? SFTheme.accentInk : SFTheme.inkSoft)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(active ? SFTheme.accent : Color.clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(SFTheme.surfaceElevated.opacity(0.82))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))

            Spacer(minLength: 0)

            Button {
                editing = true
            } label: {
                Label("编辑", systemImage: "pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(SFTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(SFTheme.surfaceElevated.opacity(0.82))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(isUpdating)
        }
    }

    // MARK: - Tab Content

    @ViewBuilder
    private var tabContentSection: some View {
        switch selectedTab {
        case .overview:
            VStack(alignment: .leading, spacing: 18) {
                if let details = scene.details?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !details.isEmpty {
                    Text(details)
                        .font(.subheadline)
                        .foregroundColor(SFTheme.inkSoft)
                        .lineSpacing(4)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SFTheme.surface)
                        .cornerRadius(12)
                }

                if let performers = scene.performers, !performers.isEmpty {
                    performersSection(performers)
                }

                tagsSection
            }
        case .markers:
            if let markers = scene.sceneMarkers, !markers.isEmpty {
                markersSection(markers)
            } else {
                Text("暂无场景标记（可在播放器顶栏点击书签图标添加）")
                    .font(.subheadline)
                    .foregroundColor(SFTheme.muted)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(SFTheme.surface)
                    .cornerRadius(12)
            }
        case .fileInfo:
            fileInfoSection
        }
    }

    private func performersSection(_ performers: [StashPerformerSummary]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演员 (\(performers.count))")
                .font(.subheadline.weight(.bold))
                .foregroundColor(SFTheme.inkSoft)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(performers) { perf in
                        NavigationLink {
                            PerformerDetailView(summary: perf)
                        } label: {
                            HStack(spacing: 10) {
                                SFTheme.surfaceElevated
                                    .frame(width: 40, height: 40)
                                    .overlay(alignment: .top) {
                                        CachedAsyncImage(
                                            url: settings.resolveStashMediaURL(perf.imagePath),
                                            apiKey: settings.stashAPIKey,
                                            contentMode: .fill
                                        ) {
                                            Image(systemName: "person.fill")
                                                .foregroundColor(SFTheme.muted)
                                        }
                                    }
                                    .clipShape(Circle())

                                Text(perf.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(SFTheme.lavender)
                            }
                            .padding(.trailing, 14)
                            .padding(.leading, 5)
                            .padding(.vertical, 5)
                            .background(SFTheme.lavender.opacity(0.14))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(SFTheme.lavender.opacity(0.30), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var tagsSection: some View {
        let tags = scene.tags ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("标签 (\(tags.count))")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(SFTheme.inkSoft)
                Spacer()
                Button {
                    showTagPicker = true
                } label: {
                    Label("管理标签", systemImage: "plus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(SFTheme.skyBlue)
                }
            }

            if tags.isEmpty {
                Text("暂无标签")
                    .font(.caption)
                    .foregroundColor(SFTheme.muted)
            } else {
                FlowLayout(spacing: 8, lineSpacing: 8, alignment: .leading) {
                    ForEach(tags) { tag in
                        NavigationLink {
                            TagDetailView(entity: tag)
                        } label: {
                            Text(tag.name)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(SFTheme.skyBlue)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(SFTheme.skyBlue.opacity(0.15))
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(SFTheme.skyBlue.opacity(0.30), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func markersSection(_ markers: [StashSceneMarker]) -> some View {
        let sorted = markers.sorted { $0.seconds < $1.seconds }
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 12)],
            spacing: 12
        ) {
            ForEach(sorted) { marker in
                Button {
                    beginPlayback(at: marker.seconds, fullscreen: true)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        BoundedAsyncImage(
                            url: settings.resolveStashMediaURL(marker.screenshot),
                            apiKey: settings.stashAPIKey,
                            aspectRatio: 16 / 9,
                            contentMode: .fill
                        ) {
                            Image(systemName: "bookmark.fill")
                                .foregroundColor(SFTheme.muted)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            Text(formatTime(marker.seconds))
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.82))
                                .foregroundColor(SFTheme.ink)
                                .cornerRadius(4)
                                .padding(6)
                        }
                        .cornerRadius(9)

                        Text(marker.displayTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(SFTheme.ink)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .overlay(alignment: .topTrailing) {
                    Button { action = .deleteMarker(marker) } label: {
                        Image(systemName: "trash").font(.caption.bold())
                            .frame(width: 32, height: 32).background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("删除标记")
                    .buttonStyle(.plain)
                    .padding(5)
                    .disabled(isUpdating)
                }
            }
        }
    }

    private var fileInfoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("视频与文件元数据")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(SFTheme.inkSoft)
                Spacer()
                Button {
                    editing = true
                } label: {
                    Label("编辑信息", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(SFTheme.skyBlue)
                }
                .buttonStyle(.plain)
                .disabled(isUpdating)
            }
            Divider().background(SFTheme.border)
            if let file = scene.primaryFile {
                if let path = file.path { infoRow("文件路径", path) }
                if let w = file.width, let h = file.height { infoRow("分辨率", "\(w) × \(h)") }
                if scene.durationSeconds > 0 { infoRow("时长", scene.formattedDuration) }
                if let fps = file.frameRate { infoRow("帧率", String(format: "%.2f fps", fps)) }
                if let codec = file.videoCodec { infoRow("视频编码", codec) }
                if let br = file.formattedBitrate { infoRow("码率", br) }
                if let size = file.formattedSize { infoRow("文件大小", size) }
                if let date = scene.date, !date.isEmpty { infoRow("发布日期", date) }
                if let created = scene.createdAt { infoRow("入库时间", created) }
            } else {
                Text("无文件元数据")
                    .font(.caption)
                    .foregroundColor(SFTheme.muted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SFTheme.surface)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SFTheme.border, lineWidth: 1))
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key)
                .font(.caption)
                .foregroundColor(SFTheme.muted)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .foregroundColor(SFTheme.ink)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: - AbyssStash Right Rail ("推荐视频" + "换一批")

    private var recommendationsRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("推荐视频")
                    .font(.headline.bold())
                    .foregroundColor(SFTheme.ink)
                Spacer()
                Button {
                    reloadSimilarScenes()
                } label: {
                    Label("换一批", systemImage: "shuffle")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(SFTheme.inkSoft)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(SFTheme.surfaceElevated.opacity(0.85))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            LazyVStack(spacing: 10) {
                ForEach(similarScenes) { item in
                    NavigationLink {
                        SceneDetailView(scene: item)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            BoundedAsyncImage(
                                url: settings.resolveStashMediaURL(item.paths.screenshot),
                                apiKey: settings.stashAPIKey,
                                aspectRatio: 16 / 9,
                                contentMode: .fill,
                                fixedWidth: 136
                            ) {
                                Image(systemName: "film")
                                    .foregroundColor(SFTheme.muted)
                            }
                            .frame(width: 136)
                            .overlay(alignment: .bottomTrailing) {
                                if item.durationSeconds > 0 {
                                    Text(item.formattedDuration)
                                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.black.opacity(0.86))
                                        .foregroundColor(SFTheme.ink)
                                        .cornerRadius(4)
                                        .padding(4)
                                }
                            }
                            .cornerRadius(8)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.displayTitle)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(SFTheme.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if let sub = item.studio?.name ?? item.performers?.first?.name {
                                    Text(sub)
                                        .font(.caption2)
                                        .foregroundColor(SFTheme.muted)
                                        .lineLimit(1)
                                }

                                HStack(spacing: 4) {
                                    if let res = item.resolutionLabel {
                                        Text(res)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(SFTheme.inkSoft)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.white.opacity(0.08))
                                            .cornerRadius(4)
                                    }
                                    if let firstTag = item.tags?.first {
                                        Text(firstTag.name)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundColor(SFTheme.inkSoft)
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(SFTheme.surfaceElevated.opacity(0.85))
                                            .clipShape(Capsule())
                                            .overlay(Capsule().stroke(SFTheme.border, lineWidth: 0.8))
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(SFTheme.surface.opacity(0.65))
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(SFTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - API Actions

    private func beginPlayback(at time: Double, fullscreen: Bool) {
        let request = PlaybackLaunchRequest(scene: scene, startAt: time,
                                            preferredMode: nil,
                                            playlist: [scene] + similarScenes.filter { $0.id != scene.id })
        if playback == nil { playback = request }
        else { markerJump = request }
        expanded = fullscreen
    }

    private func closeInline() {
        playback = nil
        markerJump = nil
        expanded = false
    }

    private func reloadSimilarScenes() {
        similarTask?.cancel()
        similarTask = Task { await loadSimilarScenes() }
    }

    private func perform(_ pending: DetailAction) async {
        guard !isUpdating else { return }
        let library = settings.libraryID
        let sourceID = scene.id
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        do {
            switch pending {
            case .deleteScene:
                closeInline()
                try await api.removeSceneRecord(baseURL: base, apiKey: key, id: sourceID, marker: false)
                guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
                watchlist.remove(sourceID)
                settings.mediaRevision += 1
                if let returnToSource { returnToSource() } else { dismiss() }
                return
            case .deleteMarker(let marker):
                try await api.removeSceneRecord(baseURL: base, apiKey: key, id: marker.id, marker: true)
                guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
                await refreshScene()
                guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
                settings.mediaRevision += 1
            case .cover(let time):
                let screenshotPath = scene.paths.screenshot
                try await api.generateCover(baseURL: base, apiKey: key, sceneID: sourceID, at: time)
                guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
                if let url = settings.resolveStashMediaURL(screenshotPath) {
                    ImageCacheManager.shared.invalidate(url)
                }
                await refreshScene()
                guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
                statusBanner = "封面已更新"
                settings.mediaRevision += 1
            }
        } catch {
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
            statusBanner = error.localizedDescription
        }
    }

    private func loadSimilarScenes() async {
        let library = settings.libraryID
        let sourceID = scene.id
        if let list = try? await api.fetchSimilarScenes(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            scene: scene,
            limit: 12
        ), !Task.isCancelled, settings.libraryID == library, scene.id == sourceID {
            similarScenes = list
        }
    }

    private func refreshScene() async {
        let library = settings.libraryID
        let sourceID = scene.id
        if let fresh = try? await api.fetchScene(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: sourceID
        ), !Task.isCancelled, settings.libraryID == library, scene.id == sourceID, fresh.id == sourceID {
            scene = fresh
        }
    }

    private func updateRating(_ newRating100: Int?) async {
        guard !isUpdating else { return }
        let library = settings.libraryID
        let sourceID = scene.id
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        do {
            let updated = try await api.updateScene(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: sourceID,
                rating100: newRating100,
                clearRating: (newRating100 == nil)
            )
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID, updated.id == sourceID else { return }
            scene = updated
            settings.mediaRevision += 1
        } catch {
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
            statusBanner = "评分更新失败: \(error.localizedDescription)"
        }
    }

    private func incrementO() async {
        guard !isUpdating else { return }
        let library = settings.libraryID
        let sourceID = scene.id
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        do {
            let newCount = try await api.incrementSceneO(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: sourceID
            )
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
            scene.oCounter = newCount
            settings.mediaRevision += 1
        } catch {
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
            statusBanner = "O-Counter 更新失败: \(error.localizedDescription)"
        }
    }

    private func toggleOrganized() async {
        guard !isUpdating else { return }
        let library = settings.libraryID
        let sourceID = scene.id
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        let target = !(scene.organized == true)
        do {
            let updated = try await api.updateScene(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: sourceID,
                organized: target
            )
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID, updated.id == sourceID else { return }
            scene = updated
            settings.mediaRevision += 1
        } catch {
            guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID else { return }
            statusBanner = "状态更新失败: \(error.localizedDescription)"
        }
    }

    private func saveTags(_ tagIds: [String]) async throws {
        guard !isUpdating else { return }
        let library = settings.libraryID
        let sourceID = scene.id
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        let updated = try await api.updateScene(baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                                                id: sourceID, tagIds: tagIds)
        guard !Task.isCancelled, settings.libraryID == library, scene.id == sourceID, updated.id == sourceID else { return }
        scene = updated
        settings.mediaRevision += 1
        reloadSimilarScenes()
    }
}

private struct TagPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var selectedTagIds: Set<String>
    let onSave: ([String]) async throws -> Void
    @State private var searchText = ""
    @State private var isSaving = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                TagSelectionRows(query: searchText, selectedIDs: selectedTagIds) { tag in
                    if !selectedTagIds.insert(tag.id).inserted { selectedTagIds.remove(tag.id) }
                }
            }
            .disabled(isSaving)
            .navigationTitle("管理标签 · 已选 \(selectedTagIds.count)")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索名称或别名")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        guard !isSaving else { return }
                        isSaving = true
                        Task {
                            defer { isSaving = false }
                            do {
                                try await onSave(selectedTagIds.sorted())
                                dismiss()
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("标签保存失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") {}
            } message: { Text(failure ?? "") }
        }
        .interactiveDismissDisabled(isSaving)
    }
}
