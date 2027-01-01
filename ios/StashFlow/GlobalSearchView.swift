import SwiftUI

struct GlobalSearchView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var isSearching: Bool = false
    @State private var failedSources: [String] = []

    @State private var performers: [StashPerformer] = []
    @State private var studios: [StashStudio] = []
    @State private var tags: [StashTag] = []
    @State private var scenes: [StashScene] = []
    @State private var launchRequest: PlaybackLaunchRequest?

    private let api = StashAPI()

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: settings.cardDensity.sceneMinWidth, maximum: settings.cardDensity.sceneMaxWidth), spacing: 16)]
    }

    var body: some View {
        Group {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SFEmptyStateView(
                    icon: "magnifyingglass",
                    title: "全局搜索",
                    message: "输入关键词自动同时查找演员、工作室、标签与视频"
                )
                .background(SFTheme.canvas)
            } else if isSearching {
                ProgressView("正在全库搜索 \"\(query)\"...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SFTheme.canvas)
            } else if failedSources.isEmpty && performers.isEmpty && studios.isEmpty && tags.isEmpty && scenes.isEmpty {
                SFEmptyStateView(
                    icon: "doc.text.magnifyingglass",
                    title: "没有找到相关结果",
                    message: "换个关键词试试，例如演员名、工作室或标签"
                )
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !failedSources.isEmpty {
                            HStack {
                                Text("未能搜索\(failedSources.joined(separator: "、"))")
                                    .foregroundColor(SFTheme.muted)
                                Spacer()
                                Button("重试") { search() }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.horizontal, 20)
                        }
                        if !performers.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("演员 (\(performers.count))")
                                    .font(.headline)
                                    .padding(.horizontal, 20)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 12) {
                                        ForEach(performers) { perf in
                                            NavigationLink {
                                                PerformerDetailView(performer: perf)
                                            } label: {
                                                VStack(spacing: 6) {
                                                    SFTheme.surfaceElevated
                                                        .frame(width: 96, height: 132)
                                                        .overlay(alignment: .top) {
                                                            CachedAsyncImage(
                                                                url: settings.resolveStashMediaURL(perf.imagePath),
                                                                apiKey: settings.stashAPIKey,
                                                                contentMode: .fill
                                                            ) {
                                                                Image(systemName: "person.fill")
                                                                    .foregroundColor(.secondary)
                                                            }
                                                        }
                                                        .clipped()
                                                        .cornerRadius(10)
                                                    Text(perf.name)
                                                        .font(.caption.weight(.semibold))
                                                        .lineLimit(1)
                                                        .frame(width: 96)
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                }
                            }
                        }

                        if !studios.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("工作室 (\(studios.count))")
                                    .font(.headline)
                                    .padding(.horizontal, 20)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(studios) { studio in
                                            NavigationLink {
                                                StudioDetailView(studio: studio)
                                            } label: {
                                                Label("\(studio.name) (\(studio.sceneCount))", systemImage: "building.2.fill")
                                                    .font(.subheadline.weight(.medium))
                                                    .padding(.horizontal, 14)
                                                    .padding(.vertical, 9)
                                                    .background(SFTheme.surface)
                                                    .cornerRadius(10)
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 10)
                                                            .stroke(SFTheme.border, lineWidth: 1)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                }
                            }
                        }

                        if !tags.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("标签 (\(tags.count))")
                                    .font(.headline)
                                    .padding(.horizontal, 20)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(tags) { tag in
                                            NavigationLink {
                                                TagDetailView(tag: tag)
                                            } label: {
                                                Text("#\(tag.name) (\(tag.sceneCount))")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundColor(SFTheme.skyBlue)
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 7)
                                                    .background(SFTheme.skyBlue.opacity(0.15))
                                                    .clipShape(Capsule())
                                                    .overlay(Capsule().stroke(SFTheme.skyBlue.opacity(0.30), lineWidth: 1))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                }
                            }
                        }

                        if !scenes.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("视频 (\(scenes.count))")
                                    .font(.headline)
                                    .padding(.horizontal, 20)

                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(scenes) { scene in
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
                                        .contextMenu { WatchlistButton(scene: scene) }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }
                    .padding(.vertical, 16)
                }
                .background(SFTheme.canvas)
            }
        }
        .navigationTitle("全局搜索")
        .onChange(of: settings.mediaRevision) { _ in search() }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let scene = note.object as? StashScene, let index = scenes.firstIndex(where: { $0.id == scene.id }) {
                scenes[index] = scene
            }
        }
        .searchable(text: $query, prompt: "搜索演员、工作室、标签、视频标题…")
        .onSubmit(of: .search) { search() }
        .onChange(of: query) { _ in search(debounce: true) }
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

    private func search(debounce: Bool = false) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = !trimmed.isEmpty
        failedSources = []
        guard isSearching else {
            performers = []
            studios = []
            tags = []
            scenes = []
            return
        }
        searchTask = Task {
            if debounce { try? await Task.sleep(nanoseconds: 350_000_000) }
            guard !Task.isCancelled else { return }
            await performSearch(trimmed)
        }
    }

    private func performSearch(_ trimmed: String) async {
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey

        async let pTask = try? api.fetchPerformers(baseURL: base, apiKey: key, page: 1, perPage: 12, query: trimmed)
        async let stTask = try? api.fetchStudios(baseURL: base, apiKey: key, page: 1, perPage: 12, query: trimmed)
        async let tTask = try? api.fetchTags(baseURL: base, apiKey: key, page: 1, perPage: 20, query: trimmed)
        async let scTask = try? api.fetchScenes(baseURL: base, apiKey: key, page: 1, perPage: 36, query: trimmed)

        let (people, companies, labels, videos) = await (pTask, stTask, tTask, scTask)
        guard !Task.isCancelled, trimmed == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        performers = people?.performers ?? []
        studios = companies?.studios ?? []
        tags = labels?.tags ?? []
        scenes = videos?.scenes ?? []
        if people == nil { failedSources.append("演员") }
        if companies == nil { failedSources.append("工作室") }
        if labels == nil { failedSources.append("标签") }
        if videos == nil { failedSources.append("视频") }
        isSearching = false
    }
}
