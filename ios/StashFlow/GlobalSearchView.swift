import SwiftUI

struct GlobalSearchView: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.stashMediaAllowed) private var mediaAllowed

    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var isSearching: Bool = false
    @State private var isVisible = false
    @State private var searchedRevision = -1
    @State private var failedSources: [String] = []

    @State private var performers: [StashPerformer] = []
    @State private var studios: [StashStudio] = []
    @State private var tags: [StashTag] = []
    @State private var scenes: [StashScene] = []
    @State private var groups: GroupPage?
    @State private var markers: MarkerPage?
    @StateObject private var galleries = ImageLibrary()
    @StateObject private var images = ImageLibrary()
    @State private var selectedImage: ImageLibraryItem?
    @State private var launchRequest: PlaybackLaunchRequest?

    private let api = StashAPI()

    private var keyword: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasResults: Bool {
        !performers.isEmpty || !studios.isEmpty || !tags.isEmpty || !scenes.isEmpty
            || groups?.groups.isEmpty == false || markers?.markers.isEmpty == false
            || !galleries.items.isEmpty || !images.items.isEmpty
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: settings.cardDensity.sceneMinWidth, maximum: settings.cardDensity.sceneMaxWidth), spacing: 16)]
    }

    var body: some View {
        ZStack {
            if keyword.isEmpty {
                SFEmptyStateView(
                    icon: "magnifyingglass",
                    title: "全局搜索",
                    message: "查找视频、演员、工作室、标签、合集、图库、图片和场景标记"
                )
                .background(SFTheme.canvas)
            } else if isSearching {
                ProgressView("正在全库搜索 \"\(query)\"...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SFTheme.canvas)
            } else if !hasResults && !failedSources.isEmpty {
                SFErrorStateView(
                    title: "搜索未完成",
                    message: "未能搜索\(failedSources.joined(separator: "、"))，请检查连接后重试。",
                    retry: { search() }
                )
                .background(SFTheme.canvas)
            } else if !hasResults {
                SFEmptyStateView(
                    icon: "doc.text.magnifyingglass",
                    title: "没有找到相关结果",
                    message: "试试更短的关键词，或检查名称是否正确。",
                    actionTitle: "重新搜索", action: { search() }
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
                                                    BoundedAsyncImage(
                                                        url: settings.resolveStashMediaURL(perf.imagePath),
                                                        apiKey: settings.stashAPIKey,
                                                        aspectRatio: 96 / 132, alignment: .top
                                                    ) {
                                                        Image(systemName: "person.fill")
                                                            .foregroundColor(.secondary)
                                                            .frame(maxHeight: .infinity)
                                                    }
                                                    .frame(width: 96, height: 132)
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

                        mediaResults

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
        .onAppear {
            isVisible = true
            if isSearching || searchedRevision != settings.mediaRevision { search() }
        }
        .onDisappear {
            isVisible = false
            searchTask?.cancel()
        }
        .onChange(of: settings.mediaRevision) { _ in
            if isVisible, destinationActive, mediaAllowed { search() }
        }
        .onChange(of: destinationActive && mediaAllowed) { allowed in
            if !allowed { searchTask?.cancel() }
            else if isVisible, isSearching || searchedRevision != settings.mediaRevision { search() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let scene = note.object as? StashScene, let index = scenes.firstIndex(where: { $0.id == scene.id }) {
                scenes[index] = scene
            }
        }
        .searchable(text: $query, prompt: "搜索全部媒体、人物和标记…")
        .onSubmit(of: .search) { search() }
        .onChange(of: query) { _ in search(debounce: true) }
        .fullScreenCover(item: $selectedImage) { item in
            ImageLibraryReader(library: images, initialItem: item)
        }
        .playbackDestination(item: $launchRequest) { req in
            PlaybackDetailView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode,
                playlist: req.playlist
            )
            .environmentObject(settings)
        }
    }

    @ViewBuilder
    private var mediaResults: some View {
        if let groups, !groups.groups.isEmpty {
            shelf("合集", items: groups.groups, count: groups.count) { group in
                NavigationLink {
                    GroupDetailView(group: group)
                } label: {
                    card(group.name, path: group.frontImagePath ?? group.backImagePath, ratio: 2 / 3,
                         badge: "\(group.sceneCount) 部", icon: "film.stack")
                }
            } all: {
                GroupsView(initialQuery: keyword)
            }
        }
        if !galleries.items.isEmpty {
            shelf("图库", items: galleries.items, count: galleries.count) { gallery in
                NavigationLink {
                    ImageLibraryGrid(galleries: false, album: gallery)
                } label: {
                    card(gallery.name, path: gallery.paths.cover, ratio: 0.75,
                         badge: "\(gallery.image_count ?? 0)", icon: "photo.on.rectangle")
                }
            } all: {
                ImageLibraryGrid(galleries: true, initialQuery: keyword)
            }
        }
        if !images.items.isEmpty {
            shelf("图片", items: images.items, count: images.count) { item in
                Button { selectedImage = item } label: {
                    card(item.name, path: item.paths.thumbnail ?? item.paths.preview, ratio: 1,
                         badge: item.isVideo ? "视频" : nil, icon: item.isVideo ? "play.fill" : "photo")
                }
            } all: {
                ImageLibraryGrid(galleries: false, initialQuery: keyword)
            }
        }
        if let markers, !markers.markers.isEmpty {
            shelf("场景标记", items: markers.markers, count: markers.count) { highlight in
                Button {
                    launchRequest = PlaybackLaunchRequest(
                        scene: highlight.scene, startAt: highlight.startSeconds, preferredMode: nil
                    )
                } label: {
                    card(highlight.marker.displayTitle, path: highlight.marker.screenshot ?? highlight.scene.paths.screenshot,
                         ratio: 16 / 9, badge: formatTime(highlight.startSeconds), icon: "play.fill",
                         subtitle: highlight.scene.displayTitle)
                }
            } all: {
                MarkersView(search: keyword)
            }
        }
    }

    private func shelf<Item: Identifiable, Cell: View, Destination: View>(
        _ title: String, items: [Item], count: Int,
        @ViewBuilder cell: @escaping (Item) -> Cell,
        @ViewBuilder all: @escaping () -> Destination
    ) -> some View {
        let preview = items.prefix(12)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(title) (\(count))").font(.headline)
                Spacer()
                if count > preview.count {
                    NavigationLink {
                        all()
                    } label: {
                        HStack(spacing: 4) {
                            Text("查看全部")
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(SFTheme.skyBlue)
                    }
                }
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(preview, content: cell)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
            }
        }
    }

    private func card(_ title: String, path: String?, ratio: CGFloat, badge: String?,
                      icon: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BoundedAsyncImage(
                url: settings.resolveStashMediaURL(path), apiKey: settings.stashAPIKey,
                aspectRatio: ratio, alignment: ratio < 1 ? .top : .center
            ) {
                Image(systemName: icon).foregroundColor(SFTheme.muted).frame(maxHeight: .infinity)
            }
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Label(badge, systemImage: icon)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule()).padding(7)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundColor(SFTheme.muted)
                }
            }
            .lineLimit(1)
            .padding(10)
        }
        .frame(width: ratio > 1 ? 220 : 128)
        .foregroundColor(SFTheme.ink)
        .background(SFTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(SFTheme.border))
    }

    private func search(debounce: Bool = false) {
        searchTask?.cancel()
        let trimmed = keyword
        isSearching = !trimmed.isEmpty
        failedSources = []
        guard isSearching else {
            performers = []
            studios = []
            tags = []
            scenes = []
            groups = nil
            markers = nil
            return
        }
        guard isVisible, destinationActive, mediaAllowed else { return }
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
        async let groupTask = try? api.fetchGroups(baseURL: base, apiKey: key, query: trimmed, page: 1)
        async let markerTask = try? api.fetchMarkers(baseURL: base, apiKey: key, page: 1, perPage: 12, search: trimmed)
        async let galleryTask: Void = galleries.load(
            ImageLibraryQuery(galleries: true, galleryID: nil, search: trimmed), settings: settings, refresh: true
        )
        async let imageTask: Void = images.load(
            ImageLibraryQuery(galleries: false, galleryID: nil, search: trimmed), settings: settings, refresh: true
        )

        let (people, companies, labels, videos) = await (pTask, stTask, tTask, scTask)
        let (collections, highlights) = await (groupTask, markerTask)
        _ = await (galleryTask, imageTask)
        guard !Task.isCancelled, trimmed == keyword else { return }
        performers = people?.performers ?? []
        studios = companies?.studios ?? []
        tags = labels?.tags ?? []
        scenes = videos?.scenes ?? []
        groups = collections
        markers = highlights
        if people == nil { failedSources.append("演员") }
        if companies == nil { failedSources.append("工作室") }
        if labels == nil { failedSources.append("标签") }
        if videos == nil { failedSources.append("视频") }
        if collections == nil { failedSources.append("合集") }
        if highlights == nil { failedSources.append("场景标记") }
        if galleries.loadError != nil { failedSources.append("图库") }
        if images.loadError != nil { failedSources.append("图片") }
        searchedRevision = settings.mediaRevision
        isSearching = false
    }
}
