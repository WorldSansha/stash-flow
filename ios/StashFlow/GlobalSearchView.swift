import SwiftUI

struct GlobalSearchView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var isSearching: Bool = false
    @State private var hasSearched: Bool = false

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
            if !hasSearched && query.isEmpty {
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
            } else if performers.isEmpty && studios.isEmpty && tags.isEmpty && scenes.isEmpty {
                SFEmptyStateView(
                    icon: "doc.text.magnifyingglass",
                    title: "没有找到相关结果",
                    message: "换个关键词试试，例如演员名、工作室或标签"
                )
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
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
        .onChange(of: settings.mediaRevision) { _ in
            if hasSearched { Task { await performSearch() } }
        }
        .searchable(text: $query, prompt: "搜索演员、工作室、标签、视频标题...")
        .onSubmit(of: .search) {
            searchTask?.cancel()
            Task { await performSearch() }
        }
        .onChange(of: query) { newVal in
            searchTask?.cancel()
            let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                hasSearched = false
                performers = []
                studios = []
                tags = []
                scenes = []
            } else {
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    await performSearch()
                }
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

    private func performSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        hasSearched = true

        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey

        async let pTask = try? api.fetchPerformers(baseURL: base, apiKey: key, page: 1, perPage: 12, query: trimmed)
        async let stTask = try? api.fetchStudios(baseURL: base, apiKey: key, page: 1, perPage: 12, query: trimmed)
        async let tTask = try? api.fetchTags(baseURL: base, apiKey: key, page: 1, perPage: 20, query: trimmed)
        async let scTask = try? api.fetchScenes(baseURL: base, apiKey: key, page: 1, perPage: 36, query: trimmed)

        performers = (await pTask)?.performers ?? []
        studios = (await stTask)?.studios ?? []
        tags = (await tTask)?.tags ?? []
        scenes = (await scTask)?.scenes ?? []
        isSearching = false
    }
}
