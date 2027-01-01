import AVKit
import SwiftUI
import UIKit

struct LibraryView: View {
    let title: String
    let initialFilter: SceneQueryFilter
    let initialSort: SceneSortField
    let isRootTab: Bool
    let header: AnyView?

    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings

    @State private var scenes: [StashScene] = []
    @State private var sceneIDs: Set<String> = []
    @State private var totalCount: Int = 0
    @State private var currentPage: Int = 1
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var pageError: String?
    @State private var actionError: String?

    @State private var searchText: String = ""
    @State private var matchingTags: [StashTag] = []
    @State private var sortField: String
    @State private var requestID = UUID()
    @State private var pageSort: String
    @State private var submittedQuery = ""
    @State private var loadedRequest: LibraryRequest?
    @State private var sortDescending: Bool = true
    @State private var activeFilter: SceneQueryFilter

    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var showSettingsSheet: Bool = false
    @State private var showAdvancedFilter: Bool = false

    private let api = StashAPI()
    private let perPage = 36

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: settings.cardDensity.sceneMinWidth, maximum: settings.cardDensity.sceneMaxWidth), spacing: 16)]
    }

    init(
        title: String = "视频",
        initialFilter: SceneQueryFilter = SceneQueryFilter(),
        initialSort: SceneSortField = .createdAt,
        isRootTab: Bool = true,
        header: AnyView? = nil
    ) {
        self.title = title
        self.initialFilter = initialFilter
        self.initialSort = initialSort
        self.isRootTab = isRootTab
        self.header = header
        _activeFilter = State(initialValue: initialFilter)
        _sortField = State(initialValue: initialSort.rawValue)
        _pageSort = State(initialValue: initialSort.rawValue)
    }

    private var activeSortLabel: String {
        SceneSortField(rawValue: sortField)?.label ?? "自定义"
    }

    private var canReset: Bool {
        activeFilter != initialFilter || !submittedQuery.isEmpty
    }

    private var errorAction: (() -> Void)? {
        if canReset { return resetFilters }
        if isRootTab { return { showSettingsSheet = true } }
        return nil
    }

    var body: some View {
        Group {
            if isLoading && scenes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let header { header }
                        SFSceneSkeletonGrid(columns: columns)
                    }
                }
                .background(SFTheme.canvas)
            } else if let errorMessage, scenes.isEmpty {
                SFErrorStateView(
                    title: activeFilter.saved == nil ? "无法加载 Stash 媒体库" : "无法应用已保存的筛选",
                    message: errorMessage,
                    secondaryTitle: canReset ? "清除筛选条件" : "打开设置",
                    secondaryAction: errorAction
                ) {
                    Task { await reload() }
                }
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let header {
                            header
                        }

                        if !matchingTags.isEmpty { relatedTags }
                        quickFilterBar

                        if scenes.isEmpty {
                            SFEmptyStateView(
                                icon: "film.stack",
                                title: "没有找到匹配的视频",
                                message: canReset ? "试试调整或清除当前筛选条件" : nil,
                                actionTitle: canReset ? "清除筛选条件" : nil,
                                action: canReset ? resetFilters : nil
                            )
                            .padding(.vertical, 48)
                        } else {
                            LazyVGrid(columns: columns, spacing: 18) {
                                ForEach(GridEntries(items: scenes, lookahead: 6)) { entry in
                                    sceneItemView(for: entry.item, ahead: entry.ahead)
                                        .onAppear {
                                            if entry.ahead == nil, destinationActive, pageError == nil,
                                               errorMessage == nil, !isLoadingMore, scenes.count < totalCount {
                                                Task { await loadMoreIfNeeded() }
                                            }
                                        }
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)

                            paginationFooter
                        }
                    }
                }
                .background(SFTheme.canvas)
                .refreshable {
                    await reload()
                }
            }
        }
        .navigationTitle("\(title) (\(totalCount))")
        .alert("未能保存视频更改", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("好") {}
        } message: { Text(actionError ?? "") }
        .searchable(text: $searchText, prompt: "搜索标题或文件名")
        .onSubmit(of: .search) {
            submittedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .task(id: searchText) {
            let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard submittedQuery != text else { return }
            if !text.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            if !Task.isCancelled { submittedQuery = text }
        }
        .task(id: submittedQuery) {
            matchingTags = []
            let query = submittedQuery
            guard isRootTab, !query.isEmpty else { return }
            if let result = try? await api.fetchTags(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                page: 1, perPage: 8, query: query
            ), !Task.isCancelled, submittedQuery == query {
                matchingTags = result.tags
            }
        }
        .task(id: destinationActive ? currentRequest : nil) {
            if destinationActive, loadedRequest != currentRequest { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged).receive(on: DispatchQueue.main)) { note in
            guard let scene = note.object as? StashScene else { return }
            if let index = scenes.firstIndex(where: { $0.id == scene.id }) { scenes[index] = scene }
            if activeFilter.hasResumeOnly || activeFilter.unwatchedOnly ||
                activeFilter.saved?.usesPlaybackHistory == true ||
                ["play_count", "last_played_at", "resume_time", "play_duration", "o_counter"].contains(sortField) {
                Task { await reload() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showAdvancedFilter = true
                } label: {
                    let count = activeFilter.activeAdvancedCount
                    Image(systemName: count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundColor(count > 0 ? settings.accentColor : SFTheme.ink)
                }

                Menu {
                    ForEach(SceneSortField.allCases) { field in
                        Button {
                            sortField = field.rawValue
                        } label: {
                            if sortField == field.rawValue {
                                Label(field.label, systemImage: "checkmark")
                            } else {
                                Text(field.label)
                            }
                        }
                    }
                    Divider()
                    Button {
                        sortDescending.toggle()
                    } label: {
                        Label(
                            sortDescending ? "当前：降序" : "当前：升序",
                            systemImage: sortDescending ? "arrow.down" : "arrow.up"
                        )
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }

                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新视频")
            }
        }
        .sheet(isPresented: $showSettingsSheet, onDismiss: {
            Task { await reload() }
        }) {
            SettingsView(isModal: true)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showAdvancedFilter) {
            AdvancedFilterSheet(
                filter: $activeFilter,
                onReset: resetFilters,
                onApplySavedFilter: { saved in
                    let ff = saved.findFilter
                    searchText = ff?.q?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    submittedQuery = searchText
                    sortField = ff?.sort ?? initialSort.rawValue
                    sortDescending = ff?.direction?.uppercased() != "ASC"
                    activeFilter = initialFilter
                    activeFilter.saved = saved
                }
            )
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
    private func sceneItemView(for scene: StashScene, ahead: StashScene?) -> some View {
        SceneCardView(
            scene: scene,
            thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
            prefetchURL: settings.resolveStashMediaURL(ahead?.paths.screenshot),
            onQuickPlay: {
                launchScene(scene, mode: nil)
            }
        )
        .contextMenu {
            Button {
                launchScene(scene, mode: nil)
            } label: {
                Label("立即播放", systemImage: "play.fill")
            }
            WatchlistButton(scene: scene)
            Divider()
            Menu {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        Task { await apply(.rate(star * 20), to: scene) }
                    } label: {
                        let current = Int(((Double(scene.rating100 ?? 0)) / 20.0).rounded())
                        if current == star {
                            Label("\(star) 星", systemImage: "checkmark")
                        } else {
                            Text("\(star) 星")
                        }
                    }
                }
                if (scene.rating100 ?? 0) > 0 {
                    Divider()
                    Button(role: .destructive) {
                        Task { await apply(.rate(nil), to: scene) }
                    } label: {
                        Label("清除评分", systemImage: "star.slash")
                    }
                }
            } label: {
                Label("快速评分", systemImage: "star")
            }
            Button {
                Task { await apply(.organize, to: scene) }
            } label: {
                Label(
                    scene.organized == true ? "取消已整理" : "标记已整理",
                    systemImage: scene.organized == true ? "checkmark.seal.fill" : "checkmark.seal"
                )
            }
            Button {
                Task { await apply(.increment, to: scene) }
            } label: {
                Label("O-Counter +1 (\(scene.oCounter ?? 0))", systemImage: "flame.fill")
            }
            Divider()
            DownloadButton(scene: scene)
        } preview: {
            CardPreviewPopup(
                scene: scene,
                previewURL: settings.resolveStashMediaURL(scene.paths.preview),
                screenshotURL: settings.resolveStashMediaURL(scene.paths.screenshot),
                apiKey: settings.stashAPIKey
            )
        }
    }

    private func launchScene(_ scene: StashScene, mode: PlaybackMode?) {
        launchRequest = PlaybackLaunchRequest(
            scene: scene,
            startAt: scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0,
            preferredMode: mode,
            playlist: scenes
        )
    }

    private enum SceneAction {
        case rate(Int?), organize, increment
    }

    private func apply(_ action: SceneAction, to scene: StashScene) async {
        let library = settings.libraryID
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        do {
            var updated = scene
            switch action {
            case .increment:
                updated.oCounter = try await api.incrementSceneO(baseURL: base, apiKey: key, id: scene.id)
            case .organize:
                updated = try await api.updateScene(baseURL: base, apiKey: key, id: scene.id,
                                                    organized: scene.organized != true)
            case .rate(let rating):
                updated = try await api.updateScene(baseURL: base, apiKey: key, id: scene.id,
                                                    rating100: rating, clearRating: rating == nil)
            }
            guard library == settings.libraryID else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if let index = scenes.firstIndex(where: { $0.id == scene.id }) { scenes[index] = updated }
            settings.mediaRevision += 1
        } catch {
            if library == settings.libraryID { actionError = error.localizedDescription }
        }
    }

    private var relatedTags: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("相关标签").font(.caption).foregroundColor(SFTheme.muted)
                ForEach(matchingTags) { tag in
                    NavigationLink {
                        TagDetailView(tag: tag)
                    } label: {
                        Label(tag.name, systemImage: "tag")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(SFTheme.skyBlue)
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(SFTheme.skyBlue.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var paginationFooter: some View {
        if !isLoading, let errorMessage, !scenes.isEmpty {
            VStack(spacing: 8) {
                Text(errorMessage).font(.caption).foregroundColor(SFTheme.muted)
                Button("重试") { Task { await reload() } }.buttonStyle(.bordered)
            }.padding(16)
        } else if !isLoading, scenes.count < totalCount {
            VStack(spacing: 8) {
                if isLoadingMore {
                    ProgressView()
                } else {
                    if let pageError {
                        Text(pageError).font(.caption).foregroundColor(SFTheme.muted)
                    }
                    Button(pageError == nil ? "加载更多" : "重试") {
                        Task { await loadMoreIfNeeded() }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(16)
        }
    }

    private var quickFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Current sort indicator pill
                Menu {
                    ForEach(SceneSortField.allCases) { field in
                        Button {
                            sortField = field.rawValue
                        } label: {
                            if sortField == field.rawValue {
                                Label(field.label, systemImage: "checkmark")
                            } else {
                                Text(field.label)
                            }
                        }
                    }
                    Divider()
                    Button {
                        sortDescending.toggle()
                    } label: {
                        Label(
                            sortDescending ? "当前：降序" : "当前：升序",
                            systemImage: sortDescending ? "arrow.down" : "arrow.up"
                        )
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: sortDescending ? "arrow.down" : "arrow.up")
                            .font(.system(size: 10, weight: .bold))
                        Text(activeSortLabel)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(SFTheme.inkSoft)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(SFTheme.surfaceElevated)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(SFTheme.topLitBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                if let saved = activeFilter.saved {
                    FilterToggleChip(label: saved.name, systemImage: "bookmark.fill", isActive: true) {
                        resetFilters()
                    }
                }
                FilterToggleChip(
                    label: "未观看",
                    systemImage: "eye.slash",
                    isActive: activeFilter.unwatchedOnly
                ) {
                    activeFilter.unwatchedOnly.toggle()
                }

                FilterToggleChip(
                    label: "1080p+",
                    systemImage: "tv",
                    isActive: activeFilter.resolution == .hd1080
                ) {
                    activeFilter.resolution = (activeFilter.resolution == .hd1080) ? .any : .hd1080
                }

                FilterToggleChip(
                    label: "4K",
                    systemImage: "4k.tv",
                    isActive: activeFilter.resolution == .uhd4k
                ) {
                    activeFilter.resolution = (activeFilter.resolution == .uhd4k) ? .any : .uhd4k
                }

                FilterToggleChip(
                    label: "已整理",
                    systemImage: "checkmark.seal.fill",
                    isActive: activeFilter.organizedOnly
                ) {
                    activeFilter.organizedOnly.toggle()
                }

                if initialFilter.performerId == nil {
                    FilterToggleChip(
                        label: "收藏演员",
                        systemImage: "heart.fill",
                        isActive: activeFilter.favoritePerformersOnly
                    ) {
                        activeFilter.favoritePerformersOnly.toggle()
                    }
                }

                FilterToggleChip(
                    label: "4★ 以上",
                    systemImage: "star.fill",
                    isActive: (activeFilter.minRating100 ?? 0) >= 79
                ) {
                    if (activeFilter.minRating100 ?? 0) >= 79 {
                        activeFilter.minRating100 = nil
                    } else {
                        activeFilter.unratedOnly = false
                        activeFilter.minRating100 = 79
                    }
                }

                if canReset {
                    Button {
                        resetFilters()
                    } label: {
                        Label("重置", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(SFTheme.gold)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(SFTheme.gold.opacity(0.14))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(SFTheme.gold.opacity(0.28), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
        }
    }

    private struct LibraryRequest: Equatable {
        let query: String
        let sort: String
        let descending: Bool
        let filter: SceneQueryFilter
        let revision: Int
    }

    private var currentRequest: LibraryRequest {
        LibraryRequest(query: submittedQuery, sort: sortField, descending: sortDescending,
                       filter: activeFilter, revision: settings.mediaRevision)
    }

    private func resetFilters() {
        searchText = ""
        submittedQuery = ""
        if activeFilter.saved != nil {
            sortField = initialSort.rawValue
            sortDescending = true
        }
        activeFilter = initialFilter
    }

    private func reload() async {
        let request = currentRequest
        let ticket = UUID()
        requestID = ticket
        let sort = request.sort == "random" ? "random_\(Int.random(in: 1...99_999_999))" : request.sort
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        pageError = nil
        defer { if ticket == requestID { isLoading = false } }
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: request.query,
                sortOverride: sort,
                descending: request.descending,
                sceneFilter: request.filter
            )
            guard !Task.isCancelled, ticket == requestID, request == currentRequest else { return }
            pageSort = sort
            loadedRequest = request
            currentPage = 1
            scenes = result.scenes
            sceneIDs = Set(result.scenes.map(\.id))
            totalCount = result.count
        } catch {
            guard !Task.isCancelled, ticket == requestID, request == currentRequest else { return }
            if loadedRequest?.query != request.query || loadedRequest?.sort != request.sort ||
                loadedRequest?.descending != request.descending || loadedRequest?.filter != request.filter {
                loadedRequest = nil
                scenes = []
                sceneIDs = []
                totalCount = 0
            }
            errorMessage = error.localizedDescription
        }
    }

    private func loadMoreIfNeeded() async {
        guard let request = loadedRequest, request == currentRequest, !isLoading,
              !isLoadingMore, scenes.count < totalCount else { return }
        let ticket = requestID
        isLoadingMore = true
        pageError = nil
        defer { if ticket == requestID { isLoadingMore = false } }
        let nextPage = currentPage + 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: request.query,
                sortOverride: pageSort,
                descending: request.descending,
                sceneFilter: request.filter
            )
            guard !Task.isCancelled, ticket == requestID, request == currentRequest else { return }
            let newItems = result.scenes.filter { sceneIDs.insert($0.id).inserted }
            scenes.append(contentsOf: newItems)
            totalCount = result.scenes.isEmpty ? scenes.count : result.count
            currentPage = nextPage
        } catch {
            guard !Task.isCancelled, ticket == requestID, request == currentRequest else { return }
            pageError = error.localizedDescription
        }
    }
}

// MARK: - Advanced Filter Sheet

private struct AdvancedFilterSheet: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @Binding var filter: SceneQueryFilter
    @State private var savedFilters: [StashSavedFilter]?
    @State private var savedError: String?
    let onReset: () -> Void
    let onApplySavedFilter: (StashSavedFilter) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Stash 已保存筛选器") {
                    if let savedError {
                        Text(savedError).font(.caption).foregroundColor(SFTheme.muted)
                        Button("重试") { Task { await loadSavedFilters() } }
                    } else if let savedFilters {
                        if savedFilters.isEmpty {
                            Text("暂无已保存的筛选").foregroundColor(SFTheme.muted)
                        }
                        ForEach(savedFilters) { sf in
                            Button {
                                onApplySavedFilter(sf)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "bookmark.circle.fill")
                                        .foregroundColor(SFTheme.gold)
                                    Text(sf.name)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    } else {
                        ProgressView()
                    }
                }

                Section("画质与时长") {
                    Toggle("仅看竖屏视频", isOn: $filter.verticalOnly)
                    Picker("最低分辨率", selection: $filter.resolution) {
                        ForEach(ResolutionFilter.allCases) { res in
                            Text(res.label).tag(res)
                        }
                    }

                    Picker("最小时长", selection: Binding(
                        get: { filter.minDurationMinutes ?? 0 },
                        set: { filter.minDurationMinutes = $0 == 0 ? nil : $0 }
                    )) {
                        Text("不限").tag(0)
                        Text("5 分钟以上").tag(5)
                        Text("15 分钟以上").tag(15)
                        Text("30 分钟以上").tag(30)
                        Text("60 分钟以上").tag(60)
                    }
                }

                Section("评分与状态") {
                    Toggle("仅看未评分视频", isOn: $filter.unratedOnly)
                        .onChange(of: filter.unratedOnly) { if $0 { filter.minRating100 = nil } }
                    Picker("最低评分", selection: Binding(
                        get: { filter.minRating100 ?? 0 },
                        set: { filter.minRating100 = $0 == 0 ? nil : $0 }
                    )) {
                        Text("不限").tag(0)
                        Text("3★ 以上").tag(59)
                        Text("4★ 以上").tag(79)
                        Text("5★ 满分").tag(99)
                    }
                    .disabled(filter.unratedOnly)

                    Toggle("仅看未播放视频", isOn: $filter.unwatchedOnly)
                    Toggle("仅看已整理视频", isOn: $filter.organizedOnly)
                    Toggle("仅看收藏演员作品", isOn: $filter.favoritePerformersOnly)
                }

                Section {
                    Button(role: .destructive) {
                        onReset()
                    } label: {
                        Text("重置所有筛选条件")
                    }
                }
            }
            .navigationTitle("高级筛选")
            .navigationBarTitleDisplayMode(.inline)
            .task { if savedFilters == nil { await loadSavedFilters() } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { dismiss() }
                }
            }
        }
    }

    private func loadSavedFilters() async {
        savedError = nil
        do {
            let filters = try await StashAPI().fetchSavedFilters(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey
            )
            if !Task.isCancelled { savedFilters = filters }
        } catch {
            if !Task.isCancelled { savedError = error.localizedDescription }
        }
    }
}

// MARK: - Long-Press Card Muted Preview Popup

private struct CardPreviewPopup: View {
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var settings: AppSettings
    let scene: StashScene
    let previewURL: URL?
    let screenshotURL: URL?
    let apiKey: String

    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Rectangle().fill(Color(white: 0.1))
                BoundedAsyncImage(url: screenshotURL, apiKey: apiKey, aspectRatio: 16 / 9) {
                    Image(systemName: "film")
                        .font(.title)
                        .foregroundColor(.secondary)
                }
                if let player {
                    PreviewVideoSurface(player: player)
                }
            }
            .frame(width: 360, height: 202)
            .clipped()

            VStack(alignment: .leading, spacing: 4) {
                Text(scene.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if let spec = scene.specBadge {
                        Text(spec)
                    }
                    if scene.durationSeconds > 0 {
                        Text(scene.formattedDuration)
                    }
                    if let studio = scene.studio?.name, !studio.isEmpty {
                        Text(studio)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .background(Color(white: 0.12))
        .task(id: mediaAllowed && phase == .active) {
            if mediaAllowed, phase == .active, let previewURL {
                let p = AVPlayer(playerItem: settings.mediaItem(for: previewURL))
                p.isMuted = true
                p.play()
                player = p
            } else {
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                player = nil
            }
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
        }
    }
}

private struct PreviewVideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspectFill
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: ()) {
        uiViewController.player = nil
    }
}

// MARK: - Filter Chip & Scene Card

private struct FilterToggleChip: View {
    @EnvironmentObject private var settings: AppSettings
    let label: String
    let systemImage: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundColor(isActive ? settings.accentInkColor : SFTheme.inkSoft)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isActive ? settings.accentColor : SFTheme.surface)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isActive ? Color.clear : SFTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(SFPressScaleStyle(scale: 0.96))
    }
}

struct SceneCardView: View {
    let scene: StashScene
    let thumbnailURL: URL?
    let apiKey: String
    var prefetchURL: URL? = nil
    var fixedWidth: CGFloat? = nil
    let onQuickPlay: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @State private var hovering = false
    @State private var showHoverPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Thumbnail: tapping opens Detail (or Plays directly based on setting), while play icon always plays
            Group {
                if settings.tapCardOpensDetail {
                    NavigationLink {
                        SceneDetailView(scene: scene)
                    } label: {
                        thumbnailBody
                    }
                    .buttonStyle(.plain)
                } else {
                    thumbnailBody
                        .onTapGesture {
                            onQuickPlay()
                        }
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if scene.organized == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundColor(SFTheme.success)
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Circle())
                    }
                    if let studio = scene.studio, !studio.name.isEmpty {
                        NavigationLink {
                            StudioDetailView(summary: studio)
                        } label: {
                            Group {
                                if let logoURL = settings.resolveStashMediaURL(studio.imagePath) {
                                    CachedAsyncImage(
                                        url: logoURL,
                                        apiKey: apiKey,
                                        contentMode: .fit,
                                        fixedSize: CGSize(width: 68, height: 22)
                                    ) {
                                        Text(studio.name)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(SFTheme.ink)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: 68, maxHeight: 22)
                                } else {
                                    Text(studio.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(SFTheme.ink)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.62))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }

            // Card Body (Title, clickable Studio, clickable Performer avatars, clickable Tag chips!)
            VStack(alignment: .leading, spacing: 6) {
                NavigationLink {
                    SceneDetailView(scene: scene)
                } label: {
                    Text(scene.displayTitle)
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundColor(SFTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    if let studio = scene.studio, !studio.name.isEmpty {
                        NavigationLink {
                            StudioDetailView(summary: studio)
                        } label: {
                            Text(studio.name)
                                .foregroundColor(SFTheme.gold)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    } else if let date = scene.date, !date.isEmpty {
                        Text(date)
                    }

                    Spacer(minLength: 4)
                    if let captions = scene.captions, !captions.isEmpty {
                        Image(systemName: "captions.bubble.fill")
                            .foregroundColor(SFTheme.inkSoft)
                    }
                    if let plays = scene.playCount, plays > 0 {
                        Label("\(plays)", systemImage: "play.circle")
                    }
                    if let o = scene.oCounter, o > 0 {
                        Label("\(o)", systemImage: "flame.fill")
                            .foregroundColor(SFTheme.gold)
                    }
                }
                .font(.caption2)
                .foregroundColor(SFTheme.muted)

                // AbyssStash Footer Strip: EVERY performer avatar & tag chip routes to its Detail view!
                let performers = scene.performers ?? []
                let tags = scene.tags ?? []
                if !performers.isEmpty || !tags.isEmpty {
                    Divider()
                        .background(Color.white.opacity(0.08))
                        .padding(.top, 2)

                    HStack(spacing: 8) {
                        if !performers.isEmpty {
                            HStack(spacing: -8) {
                                ForEach(performers.prefix(3)) { perf in
                                    NavigationLink {
                                        PerformerDetailView(summary: perf)
                                    } label: {
                                        SFTheme.surfaceElevated
                                            .frame(width: 28, height: 28)
                                            .overlay(alignment: .top) {
                                                CachedAsyncImage(
                                                    url: settings.resolveStashMediaURL(perf.imagePath),
                                                    apiKey: apiKey,
                                                    contentMode: .fill,
                                                    fixedSize: CGSize(width: 28, height: 28)
                                                ) {
                                                    Image(systemName: "person.fill")
                                                        .font(.caption2)
                                                        .foregroundColor(SFTheme.muted)
                                                }
                                            }
                                            .clipShape(Circle())
                                            .overlay(Circle().stroke(SFTheme.cardFill, lineWidth: 1.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Spacer(minLength: 4)

                        if !tags.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(tags.prefix(2)) { tag in
                                    NavigationLink {
                                        TagDetailView(entity: tag)
                                    } label: {
                                        Text(tag.name)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(SFTheme.skyBlue)
                                            .lineLimit(1)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3.5)
                                            .background(SFTheme.skyBlue.opacity(0.14))
                                            .clipShape(Capsule())
                                            .overlay(Capsule().stroke(SFTheme.skyBlue.opacity(0.28), lineWidth: 0.8))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if tags.count > 2 {
                                    NavigationLink {
                                        SceneDetailView(scene: scene)
                                    } label: {
                                        Text("+\(tags.count - 2)")
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                            .foregroundColor(SFTheme.inkSoft)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3.5)
                                            .background(SFTheme.surfaceElevated)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .sfCardChrome()
    }

    private var thumbnailBody: some View {
        BoundedAsyncImage(
            url: thumbnailURL,
            apiKey: apiKey,
            aspectRatio: 16 / 9,
            contentMode: .fill,
            prefetchURL: prefetchURL,
            fixedWidth: fixedWidth
        ) {
            Image(systemName: "film")
                .font(.title2)
                .foregroundColor(SFTheme.muted.opacity(0.6))
        }
        .overlay {
            if showHoverPreview, mediaAllowed,
               let previewURL = settings.resolveStashMediaURL(scene.paths.preview) {
                CardHoverPreview(url: previewURL)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .task(id: hovering && mediaAllowed) {
            if hovering && mediaAllowed {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !Task.isCancelled, hovering, mediaAllowed {
                    showHoverPreview = true
                }
            } else {
                showHoverPreview = false
            }
        }
        .onDisappear {
            hovering = false
            showHoverPreview = false
        }
        .overlay(alignment: .topLeading) {
            if let star = scene.starRating {
                let colors = SFTheme.ratingTierColors(for: star)
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9.5))
                    Text(String(format: "%.1f", star))
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                }
                .foregroundColor(colors.fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(colors.bg)
                .clipShape(Capsule())
                .padding(8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            let badgeParts: [String] = [
                scene.resolutionLabel?.uppercased(),
                scene.durationSeconds > 0 ? scene.formattedDuration : nil
            ].compactMap { $0 }
            if !badgeParts.isEmpty {
                Text(badgeParts.joined(separator: " · "))
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.72))
                    .foregroundColor(SFTheme.ink)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
                    .padding(.trailing, 8)
                    .padding(.bottom, scene.resumeProgress != nil ? 10 : 8)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress = scene.resumeProgress {
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(height: 3)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(SFTheme.accent.opacity(0.95))
                            .scaleEffect(x: max(0.02, min(1, progress)), y: 1, anchor: .leading)
                    }
            }
        }
    }
}

private struct CardHoverPreview: UIViewRepresentable {
    let url: URL
    @EnvironmentObject private var settings: AppSettings

    final class PreviewLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var readyObservation: NSKeyValueObservation?
        private var endObserver: NSObjectProtocol?
        private var currentURL: URL?

        func start(url: URL, settings: AppSettings) {
            guard currentURL != url else { return }
            stop()
            currentURL = url
            alpha = 0
            let item = settings.mediaItem(for: url)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = player
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self, self.currentURL == url else { return }
                    UIView.animate(withDuration: 0.2) { self.alpha = 1 }
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
            player.play()
        }

        func stop() {
            currentURL = nil
            readyObservation?.invalidate()
            readyObservation = nil
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            let player = playerLayer.player
            playerLayer.player = nil
            if let player {
                player.pause()
                DispatchQueue.global(qos: .utility).async {
                    player.replaceCurrentItem(with: nil)
                }
            }
        }
    }

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ uiView: PreviewLayerView, context: Context) {
        uiView.start(url: url, settings: settings)
    }

    static func dismantleUIView(_ uiView: PreviewLayerView, coordinator: ()) {
        uiView.stop()
    }
}
