import Combine
import SwiftUI

struct HomeView: View {
    var onNavigate: ((SidebarDestination) -> Void)? = nil

    @Environment(\.stashDestinationActive) private var destinationActive
    @Environment(\.stashToggleSidebar) private var toggleSidebar
    @EnvironmentObject private var settings: AppSettings
    @AppStorage("homeLayout") private var layoutData = Data()
    @State private var showLayout = false

    @State private var stats: StashStats?
    @State private var cards: [HomeSection: [StashScene]] = [:]
    @State private var topPerformers: [StashPerformer] = []
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var loaded: DashboardRequest?
    @State private var loadingID: UUID?
    @State private var errorMessage: String?

    private let api = StashAPI()

    private struct DashboardRequest: Equatable {
        let revision: Int
        let sections: Set<HomeSection>
    }

    private var visible: [HomeSection] { HomeLayout(data: layoutData).visible }

    private var request: DashboardRequest {
        DashboardRequest(revision: settings.mediaRevision, sections: Set(visible))
    }

    private func hasContent(_ section: HomeSection) -> Bool {
        switch section {
        case .stats: return stats != nil
        case .performers: return !topPerformers.isEmpty
        default: return cards[section]?.isEmpty == false
        }
    }

    @ViewBuilder
    private var homeActions: some View {
        Button { showLayout = true } label: {
            Label("自定义首页", systemImage: "slider.horizontal.3")
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        Button { Task { await loadDashboard(refresh: true) } } label: {
            Label("刷新首页", systemImage: "arrow.clockwise")
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(loadingID != nil || visible.isEmpty)
    }

    var body: some View {
        let sections = visible.filter(hasContent)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let errorMessage {
                    VStack(spacing: 12) {
                        Label(sections.isEmpty ? "首页加载失败" : "部分栏目加载失败", systemImage: "wifi.exclamationmark")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundColor(SFTheme.muted)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await loadDashboard(refresh: true) } }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
                if sections.isEmpty && errorMessage == nil {
                    VStack(spacing: 14) {
                        if loadingID != nil || loaded == nil {
                            ProgressView("正在加载首页…")
                        } else {
                            Label(visible.isEmpty ? "已隐藏全部栏目" : "当前栏目暂无内容", systemImage: "rectangle.grid.1x2")
                                .foregroundColor(SFTheme.muted)
                            Button("自定义首页") { showLayout = true }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 100)
                }
                ForEach(sections) { section in
                    homeSection(section)
                }
            }
            .padding(.vertical, 16)
        }
        .background(SFTheme.canvas)
        .refreshable { await loadDashboard(refresh: true) }
        .navigationTitle("首页")
        .safeAreaInset(edge: .top, spacing: 0) {
            if toggleSidebar != nil {
                PageBar(title: "首页") { homeActions }
                    .accessibilityIdentifier("home.bar")
            }
        }
        .toolbar {
            if toggleSidebar == nil {
                ToolbarItemGroup(placement: .navigationBarTrailing) { homeActions }
            }
        }
        .sheet(isPresented: $showLayout) { HomeLayoutEditor(data: $layoutData) }
        .task(id: destinationActive ? request : nil) {
            if destinationActive, loaded != request { await loadDashboard() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { notification in
            guard let scene = notification.object as? StashScene else { return }
            for section in visible {
                if section == .resume {
                    var resume = (cards[section] ?? []).filter { $0.id != scene.id }
                    if scene.resumeProgress != nil { resume.insert(scene, at: 0) }
                    cards[section] = Array(resume.prefix(12))
                } else if let index = cards[section]?.firstIndex(where: { $0.id == scene.id }) {
                    cards[section]?[index] = scene
                }
            }
        }
        .playbackDestination(item: $launchRequest) { req in
            PlaybackDetailView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode,
                playlist: req.playlist,
                returnTitle: "返回首页"
            )
            .environmentObject(settings)
        }
    }

    @ViewBuilder
    private func homeSection(_ section: HomeSection) -> some View {
        let scenes = cards[section] ?? []
        switch section {
        case .spotlight:
            SpotlightHeroView(
                scenes: scenes,
                onPlay: { scene, mode in
                    launchRequest = PlaybackLaunchRequest(
                        scene: scene,
                        startAt: scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0,
                        preferredMode: mode,
                        playlist: scenes
                    )
                },
                onShuffle: { await shuffle(.spotlight) }
            )
        case .stats:
            if let stats { statsRow(stats) }
        case .performers:
            performersCarousel
        case .resume:
            continueWatchingCarousel(scenes)
        default:
            sceneCarousel(section, scenes: scenes)
        }
    }

    // MARK: - Library Stats Row (Minimalist Clickable Capsules)

    private func statsRow(_ stats: StashStats) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                statPill(value: "\(stats.sceneCount)", label: "视频", icon: "film.stack", target: .scenes)
                statPill(value: "\(stats.performerCount)", label: "演员", icon: "person.2", target: .performers)
                statPill(value: "\(stats.studioCount)", label: "工作室", icon: "building.2", target: .studios)
                statPill(value: "\(stats.tagCount)", label: "标签", icon: "tag", target: .tags)
                statPill(value: stats.formattedSize, label: "总容量", icon: "externaldrive", target: nil)
                statPill(value: stats.formattedDurationHours, label: "总时长", icon: "clock", target: nil)
                statPill(value: "\(stats.totalPlayCount)", label: "播放次", icon: "play", target: nil)
                NavigationLink {
                    LibraryView(title: "O-Counter", initialSort: .oCounter, isRootTab: false)
                } label: {
                    statPill(value: "\(stats.totalOCount)", label: "O-Counter", icon: "flame", target: nil)
                }
                .buttonStyle(SFPressScaleStyle(scale: 0.96))
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private func statPill(value: String, label: String, icon: String, target: SidebarDestination?) -> some View {
        let content = HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundColor(SFTheme.inkSoft)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundColor(SFTheme.ink)
            Text(label)
                .font(.caption)
                .foregroundColor(SFTheme.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(SFTheme.surface, in: Capsule())
        .overlay(Capsule().stroke(SFTheme.topLitBorder, lineWidth: 1))

        if let target, let onNavigate {
            Button { onNavigate(target) } label: { content }
                .buttonStyle(SFPressScaleStyle(scale: 0.96))
        } else {
            content
        }
    }

    // MARK: - Infuse-Style Continue Watching Carousel

    private func continueWatchingCarousel(_ scenes: [StashScene]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(HomeSection.resume.title, systemImage: HomeSection.resume.icon)
                    .font(.title3.bold())
                    .foregroundColor(SFTheme.ink)
                Spacer()
                NavigationLink {
                    LibraryView(
                        title: HomeSection.resume.title,
                        initialFilter: SceneQueryFilter(hasResumeOnly: true),
                        initialSort: .lastPlayedAt,
                        isRootTab: false
                    )
                } label: {
                    HStack(spacing: 3) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundColor(settings.accentColor)
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 16) {
                    ForEach(scenes) { scene in
                        continueWatchingCard(scene, playlist: scenes)
                            .contextMenu { WatchlistButton(scene: scene) }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func continueWatchingCard(_ scene: StashScene, playlist: [StashScene]) -> some View {
        let progress = scene.resumeProgress ?? 0
        let remainingSec = max(0, scene.durationSeconds - (scene.resumeTime ?? 0))
        let remainingMin = max(1, Int((remainingSec / 60.0).rounded()))

        let resume = {
            launchRequest = PlaybackLaunchRequest(
                scene: scene, startAt: scene.resumeTime ?? 0, preferredMode: nil, playlist: playlist
            )
        }
        let cover = BoundedAsyncImage(
            url: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
            aspectRatio: 16 / 9,
            contentMode: .fill
        ) {
            Image(systemName: "film")
                .font(.title2)
                .foregroundColor(SFTheme.muted)
        }
        .overlay {
            LinearGradient(
                colors: [.clear, .black.opacity(0.18), .black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .contentShape(Rectangle())

        return Group {
            if settings.tapCardOpensDetail {
                NavigationLink { SceneDetailView(scene: scene) } label: { cover }
                    .accessibilityLabel("查看《\(scene.displayTitle)》详情")
            } else {
                Button(action: resume) { cover }
                    .accessibilityLabel("继续播放《\(scene.displayTitle)》")
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 10) {
                    NavigationLink {
                        SceneDetailView(scene: scene)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(scene.displayTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(SFTheme.ink)
                                .lineLimit(1)
                            Text("剩余约 \(remainingMin) 分钟 · \(formatTime(scene.resumeTime ?? 0)) / \(scene.formattedDuration)")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(SFTheme.inkSoft)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    Button(action: resume) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundColor(SFTheme.accentInk)
                            .frame(width: 34, height: 34)
                            .background(SFTheme.accent, in: Circle())
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SFPressScaleStyle(scale: 0.92))
                    .accessibilityLabel("继续播放")
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.24))
                        Capsule()
                            .fill(SFTheme.accent)
                            .frame(width: max(6, geo.size.width * progress))
                    }
                }
                .frame(height: 3.5)
            }
            .padding(12)
        }
        .frame(width: 320)
        .sfCardChrome()
    }

    // MARK: - Scene Carousel

    private func sceneCarousel(_ section: HomeSection, scenes: [StashScene]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(section.title, systemImage: section.icon)
                    .font(.title3.bold())
                    .foregroundColor(.primary)
                Spacer()
                if section == .random {
                    Button {
                        Task { await shuffle(.random) }
                    } label: {
                        Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                    }
                } else {
                    NavigationLink {
                        LibraryView(
                            title: section == .recent ? "全部视频" : section.title,
                            initialFilter: SceneQueryFilter(hasResumeOnly: section == .resume),
                            initialSort: section.sort,
                            isRootTab: section == .recent
                        )
                    } label: {
                        HStack(spacing: 3) {
                            Text("查看全部")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            .font(.subheadline)
            .foregroundColor(settings.accentColor)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(scenes) { scene in
                        SceneCardView(
                            scene: scene,
                            thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
                            apiKey: settings.stashAPIKey,
                            onQuickPlay: {
                                launchRequest = PlaybackLaunchRequest(
                                    scene: scene,
                                    startAt: section != .random && scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0,
                                    preferredMode: nil,
                                    playlist: scenes
                                )
                            }
                        )
                        .frame(width: 270)
                        .contextMenu { WatchlistButton(scene: scene) }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Performers Carousel

    private var performersCarousel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(HomeSection.performers.title, systemImage: HomeSection.performers.icon)
                    .font(.title3.bold())
                Spacer()
                NavigationLink {
                    PerformersView()
                } label: {
                    HStack(spacing: 3) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundColor(settings.accentColor)
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(topPerformers) { perf in
                        NavigationLink {
                            PerformerDetailView(performer: perf)
                        } label: {
                            VStack(spacing: 8) {
                                BoundedAsyncImage(
                                    url: settings.resolveStashMediaURL(perf.imagePath),
                                    apiKey: settings.stashAPIKey,
                                    aspectRatio: 2 / 3,
                                    alignment: .top
                                ) {
                                    Image(systemName: "person.fill")
                                        .font(.title)
                                        .foregroundColor(.secondary)
                                        .frame(maxHeight: .infinity)
                                }
                                .frame(width: 112)
                                .cornerRadius(12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )

                                Text(perf.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .frame(width: 112)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Data Loading

    private enum DashboardContent {
        case stats(StashStats)
        case performers([StashPerformer])
        case scenes([StashScene])
        case failure(String)
    }

    private func loadDashboard(refresh: Bool = false) async {
        let next = request
        let id = UUID()
        loadingID = id
        defer { if loadingID == id { loadingID = nil } }
        errorMessage = nil

        var needed = next.sections
        if let loaded, !refresh, loaded.revision == next.revision {
            needed.subtract(loaded.sections)
        }
        if loaded?.revision != next.revision {
            // A removed scene must not keep previewing while the new batch loads.
            cards[.spotlight] = nil
        }
        cards = cards.filter { next.sections.contains($0.key) }
        if !next.sections.contains(.stats) { stats = nil }
        if !next.sections.contains(.performers) { topPerformers = [] }

        // A single random batch can supply both rows. A manual shuffle affects its own row only.
        let shared = needed.contains(.spotlight) && needed.contains(.random)
        if shared { needed.remove(.spotlight) }
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        let results = await withTaskGroup(of: (HomeSection, DashboardContent).self) { group in
            for section in needed {
                group.addTask { [api] in
                    do {
                        switch section {
                        case .stats:
                            let stats = try await api.fetchStats(baseURL: base, apiKey: key)
                            return (section, .stats(stats))
                        case .performers:
                            let result = try await api.fetchPerformers(
                                baseURL: base, apiKey: key, page: 1, perPage: 15, sort: .scenesCount
                            )
                            return (section, .performers(result.performers))
                        default:
                            let result = try await api.fetchScenes(
                                baseURL: base, apiKey: key, page: 1, perPage: section == .spotlight ? 8 : 12,
                                sort: section.sort, sceneFilter: SceneQueryFilter(hasResumeOnly: section == .resume)
                            )
                            return (section, .scenes(result.scenes))
                        }
                    } catch {
                        return (section, .failure(error.localizedDescription))
                    }
                }
            }
            var fetched: [HomeSection: DashboardContent] = [:]
            for await (section, content) in group { fetched[section] = content }
            return fetched
        }
        guard !Task.isCancelled, loadingID == id, next == request else { return }
        for (section, result) in results {
            switch result {
            case .stats(let value):
                stats = value
            case .performers(let performers):
                topPerformers = performers
            case .scenes(let scenes):
                cards[section] = section == .resume ? scenes.filter { $0.resumeProgress != nil } : scenes
                if shared && section == .random { cards[.spotlight] = Array(scenes.prefix(8)) }
            case .failure(let message):
                errorMessage = message
                if loaded?.revision != next.revision {
                    cards[section] = nil
                    if shared && section == .random { cards[.spotlight] = nil }
                }
            }
        }
        loaded = next
    }

    private func shuffle(_ section: HomeSection) async {
        let revision = settings.mediaRevision
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                page: 1, perPage: section == .spotlight ? 8 : 12, sort: .random
            )
            guard revision == settings.mediaRevision, visible.contains(section) else { return }
            cards[section] = result.scenes
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
