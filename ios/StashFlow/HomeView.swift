import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var stats: StashStats?
    @State private var spotlightScenes: [StashScene] = []
    @State private var continueWatching: [StashScene] = []
    @State private var recentlyAdded: [StashScene] = []
    @State private var randomPicks: [StashScene] = []
    @State private var mostPlayed: [StashScene] = []
    @State private var topPerformers: [StashPerformer] = []

    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var loadedRevision: Int?

    private let api = StashAPI()

    var body: some View {
        Group {
            if isLoading && stats == nil && recentlyAdded.isEmpty {
                ProgressView("正在加载首页仪表盘...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SFTheme.canvas)
            } else if let errorMessage, stats == nil && recentlyAdded.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 42))
                        .foregroundColor(.orange)
                    Text("无法连接 Stash 服务器")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button("重试") {
                        Task { await loadDashboard() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if !spotlightScenes.isEmpty {
                            SpotlightHeroView(
                                scenes: spotlightScenes,
                                onPlay: { scene, mode in
                                    launchRequest = PlaybackLaunchRequest(
                                        scene: scene,
                                        startAt: scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0,
                                        preferredMode: mode,
                                        playlist: spotlightScenes
                                    )
                                },
                                onShuffle: {
                                    Task { await refreshSpotlightOnly() }
                                }
                            )
                        }

                        if let stats {
                            statsRow(stats)
                        }

                        if !continueWatching.isEmpty {
                            sceneCarousel(
                                title: "继续观看",
                                icon: "play.circle.fill",
                                scenes: continueWatching,
                                destination: LibraryView(
                                    title: "继续观看",
                                    initialFilter: SceneQueryFilter(hasResumeOnly: true),
                                    isRootTab: false
                                )
                            )
                        }

                        if !recentlyAdded.isEmpty {
                            sceneCarousel(
                                title: "最新入库",
                                icon: "clock.fill",
                                scenes: recentlyAdded,
                                destination: LibraryView(title: "全部视频", isRootTab: true)
                            )
                        }

                        if !randomPicks.isEmpty {
                            randomCarousel
                        }

                        if !topPerformers.isEmpty {
                            performersCarousel
                        }

                        if !mostPlayed.isEmpty {
                            sceneCarousel(
                                title: "最常播放",
                                icon: "flame.fill",
                                scenes: mostPlayed,
                                destination: LibraryView(title: "全部视频", isRootTab: false)
                            )
                        }
                    }
                    .padding(.vertical, 16)
                }
                .background(SFTheme.canvas)
                .refreshable {
                    await loadDashboard()
                }
            }
        }
        .navigationTitle("首页")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await loadDashboard() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task(id: settings.mediaRevision) {
            if loadedRevision != settings.mediaRevision || (stats == nil && recentlyAdded.isEmpty) {
                loadedRevision = settings.mediaRevision
                await loadDashboard()
            }
        }
        .fullScreenCover(item: $launchRequest) { req in
            PlayerView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode,
                playlist: req.playlist
            )
            .environmentObject(settings)
        }
    }

    // MARK: - Library Stats Row

    private func statsRow(_ stats: StashStats) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                statTile(value: "\(stats.sceneCount)", label: "视频", icon: "film.stack", color: settings.accentColor)
                statTile(value: stats.formattedSize, label: "总容量", icon: "externaldrive.fill", color: .indigo)
                statTile(value: stats.formattedDurationHours, label: "总时长", icon: "clock.fill", color: .mint)
                statTile(value: "\(stats.performerCount)", label: "演员", icon: "person.2.fill", color: .pink)
                statTile(value: "\(stats.totalPlayCount)", label: "播放次", icon: "play.fill", color: .blue)
                statTile(value: "\(stats.totalOCount)", label: "O-Counter", icon: "flame.fill", color: .orange)
            }
            .padding(.horizontal, 20)
        }
    }

    private func statTile(value: String, label: String, icon: String, color: Color) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.15))
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.headline.monospacedDigit())
                    .foregroundColor(.primary)
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(SFTheme.surface)
        .cornerRadius(13)
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(SFTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Scene Carousel

    private func sceneCarousel<Dest: View>(
        title: String,
        icon: String,
        scenes: [StashScene],
        destination: Dest
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.title3.bold())
                    .foregroundColor(.primary)
                Spacer()
                NavigationLink {
                    destination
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
                    ForEach(scenes) { scene in
                        NavigationLink {
                            SceneDetailView(scene: scene)
                        } label: {
                            SceneCardView(
                                scene: scene,
                                thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
                                apiKey: settings.stashAPIKey,
                                onQuickPlay: {
                                    launchRequest = PlaybackLaunchRequest(
                                        scene: scene,
                                        startAt: scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0,
                                        preferredMode: nil,
                                        playlist: scenes
                                    )
                                }
                            )
                            .frame(width: 270)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var randomCarousel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("随机发现", systemImage: "shuffle")
                    .font(.title3.bold())
                    .foregroundColor(.primary)
                Spacer()
                Button {
                    Task { await refreshRandomOnly() }
                } label: {
                    Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline)
                        .foregroundColor(settings.accentColor)
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(randomPicks) { scene in
                        NavigationLink {
                            SceneDetailView(scene: scene)
                        } label: {
                            SceneCardView(
                                scene: scene,
                                thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
                                apiKey: settings.stashAPIKey,
                                onQuickPlay: {
                                    launchRequest = PlaybackLaunchRequest(
                                        scene: scene,
                                        startAt: 0,
                                        preferredMode: nil,
                                        playlist: randomPicks
                                    )
                                }
                            )
                            .frame(width: 270)
                        }
                        .buttonStyle(.plain)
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
                Label("热门演员", systemImage: "person.2.fill")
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
                                SFTheme.surfaceElevated
                                    .frame(width: 112, height: 152)
                                    .overlay(alignment: .top) {
                                        CachedAsyncImage(
                                            url: settings.resolveStashMediaURL(perf.imagePath),
                                            apiKey: settings.stashAPIKey,
                                            contentMode: .fill
                                        ) {
                                            Image(systemName: "person.fill")
                                                .font(.title)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .clipped()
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

    private func loadDashboard() async {
        isLoading = true
        errorMessage = nil
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey

        async let statsTask = try? api.fetchStats(baseURL: base, apiKey: key)
        async let resumeTask = try? api.fetchScenes(
            baseURL: base, apiKey: key, page: 1, perPage: 12,
            sort: .lastPlayedAt, descending: true,
            sceneFilter: SceneQueryFilter(hasResumeOnly: true)
        )
        async let recentTask = try? api.fetchScenes(
            baseURL: base, apiKey: key, page: 1, perPage: 12,
            sort: .createdAt, descending: true
        )
        async let randomTask = try? api.fetchScenes(
            baseURL: base, apiKey: key, page: 1, perPage: 12,
            sort: .random, descending: true
        )
        async let playedTask = try? api.fetchScenes(
            baseURL: base, apiKey: key, page: 1, perPage: 12,
            sort: .playCount, descending: true
        )
        async let perfTask = try? api.fetchPerformers(
            baseURL: base, apiKey: key, page: 1, perPage: 15,
            sort: .scenesCount, descending: true
        )

        let s = await statsTask
        let r = await resumeTask
        let rec = await recentTask
        let rnd = await randomTask
        let pl = await playedTask
        let pf = await perfTask

        if s == nil && rec == nil {
            errorMessage = "请检查设置中的 Stash 服务器地址 (\(base))"
        } else {
            stats = s
            continueWatching = r?.scenes ?? []
            recentlyAdded = rec?.scenes ?? []
            randomPicks = rnd?.scenes ?? []
            mostPlayed = pl?.scenes ?? []
            topPerformers = pf?.performers ?? []
            if spotlightScenes.isEmpty {
                spotlightScenes = Array((rnd?.scenes ?? rec?.scenes ?? []).prefix(8))
            }
        }
        isLoading = false
    }

    private func refreshSpotlightOnly() async {
        if let rnd = try? await api.fetchScenes(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            page: 1,
            perPage: 8,
            sort: .random,
            descending: true
        ) {
            spotlightScenes = rnd.scenes
        }
    }

    private func refreshRandomOnly() async {
        if let rnd = try? await api.fetchScenes(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            page: 1,
            perPage: 12,
            sort: .random,
            descending: true
        ) {
            randomPicks = rnd.scenes
        }
    }
}
