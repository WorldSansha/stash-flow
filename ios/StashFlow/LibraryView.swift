import AVKit
import SwiftUI
import UIKit

struct LibraryView: View {
    let title: String
    let initialFilter: SceneQueryFilter
    let isRootTab: Bool
    let header: AnyView?

    @EnvironmentObject private var settings: AppSettings

    @State private var scenes: [StashScene] = []
    @State private var totalCount: Int = 0
    @State private var currentPage: Int = 1
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var searchText: String = ""
    @State private var sortField = SceneSortField.createdAt.rawValue
    @State private var requestID = UUID()
    @State private var pageSort = SceneSortField.createdAt.rawValue
    @State private var submittedQuery = ""
    @State private var loadedRequest: LibraryRequest?
    @State private var sortDescending: Bool = true
    @State private var activeFilter: SceneQueryFilter
    @State private var savedFilters: [StashSavedFilter] = []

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
        isRootTab: Bool = true,
        header: AnyView? = nil
    ) {
        self.title = title
        self.initialFilter = initialFilter
        self.isRootTab = isRootTab
        self.header = header
        _activeFilter = State(initialValue: initialFilter)
    }

    var body: some View {
        Group {
            if isLoading && scenes.isEmpty {
                ProgressView("正在连接 Stash 媒体库...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, scenes.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 44))
                        .foregroundColor(.orange)
                    Text("无法加载 Stash 媒体库")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    HStack(spacing: 12) {
                        Button("重试") {
                            Task { await reload() }
                        }
                        .buttonStyle(.borderedProminent)
                        if isRootTab {
                            Button("打开设置") {
                                showSettingsSheet = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let header {
                            header
                        }

                        if isRootTab {
                            quickFilterBar
                        }

                        if scenes.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "film.stack")
                                    .font(.system(size: 40))
                                    .foregroundColor(.secondary)
                                Text("没有找到匹配的视频")
                                    .font(.headline)
                                if !activeFilter.isEmpty || !submittedQuery.isEmpty {
                                    Button("清除筛选条件") {
                                        resetFilters()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 80)
                        } else {
                            LazyVGrid(columns: columns, spacing: 18) {
                                ForEach(scenes) { scene in
                                    sceneItemView(for: scene)
                                        .onAppear {
                                            if scene.id == scenes.last?.id {
                                                Task { await loadMoreIfNeeded() }
                                            }
                                        }
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)

                            if isLoadingMore {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 20)
                            }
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
        .searchable(text: $searchText, prompt: "搜索标题 / 文件名 / 标签")
        .onSubmit(of: .search) {
            submittedQuery = searchText
        }
        .onChange(of: searchText) { newValue in
            if newValue.isEmpty { submittedQuery = "" }
        }
        .task(id: currentRequest) {
            if loadedRequest != currentRequest { await reload() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showAdvancedFilter = true
                } label: {
                    let count = activeFilter.activeAdvancedCount
                    Image(systemName: count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundColor(count > 0 ? .cyan : .primary)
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
            }
        }
        .task {
            if isRootTab && savedFilters.isEmpty {
                if let filters = try? await api.fetchSavedFilters(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey
                ) {
                    savedFilters = filters
                }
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
                initialFilter: initialFilter,
                savedFilters: savedFilters,
                onReset: resetFilters,
                onApplySavedFilter: { saved in
                    let ff = saved.findFilter
                    searchText = ff?.q ?? ""
                    submittedQuery = searchText
                    sortField = ff?.sort ?? SceneSortField.createdAt.rawValue
                    sortDescending = ff?.direction?.uppercased() != "ASC"
                    activeFilter = initialFilter
                    activeFilter.saved = saved
                }
            )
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

    @ViewBuilder
    private func sceneItemView(for scene: StashScene) -> some View {
        SceneCardView(
            scene: scene,
            thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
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
            Divider()
            Button {
                Task { await quickIncrementO(for: scene) }
            } label: {
                Label("O-Counter +1 (\(scene.oCounter ?? 0))", systemImage: "flame.fill")
            }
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

    private func quickIncrementO(for scene: StashScene) async {
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        if let newCount = try? await api.incrementSceneO(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: scene.id
        ), let idx = scenes.firstIndex(where: { $0.id == scene.id }) {
            scenes[idx].oCounter = newCount
        }
    }

    private var quickFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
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
                    isActive: activeFilter.resolution == .hd1080 || activeFilter.resolution == .uhd4k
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

                FilterToggleChip(
                    label: "收藏演员",
                    systemImage: "heart.fill",
                    isActive: activeFilter.favoritePerformersOnly
                ) {
                    activeFilter.favoritePerformersOnly.toggle()
                }

                FilterToggleChip(
                    label: "4★ 以上",
                    systemImage: "star.fill",
                    isActive: (activeFilter.minRating100 ?? 0) >= 79
                ) {
                    if (activeFilter.minRating100 ?? 0) >= 79 {
                        activeFilter.minRating100 = nil
                    } else {
                        activeFilter.minRating100 = 79
                    }
                }

                if !activeFilter.isEmpty {
                    Button {
                        resetFilters()
                    } label: {
                        Label("重置", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(Capsule())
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
            sortField = SceneSortField.createdAt.rawValue
            sortDescending = true
        }
        activeFilter = initialFilter
    }

    private func reload() async {
        let request = currentRequest
        let ticket = UUID()
        requestID = ticket
        pageSort = sortField == "random" ? "random_\(Int.random(in: 1...99_999_999))" : sortField
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: submittedQuery,
                sortOverride: pageSort,
                descending: sortDescending,
                sceneFilter: activeFilter
            )
            guard ticket == requestID else { return }
            loadedRequest = request
            currentPage = 1
            scenes = result.scenes
            totalCount = result.count
        } catch {
            guard ticket == requestID else { return }
            if Task.isCancelled {
                isLoading = false
                return
            }
            loadedRequest = nil
            scenes = []
            totalCount = 0
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreIfNeeded() async {
        guard loadedRequest == currentRequest, !isLoading, !isLoadingMore, scenes.count < totalCount else { return }
        let ticket = requestID
        isLoadingMore = true
        let nextPage = currentPage + 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: submittedQuery,
                sortOverride: pageSort,
                descending: sortDescending,
                sceneFilter: activeFilter
            )
            guard ticket == requestID else { return }
            let existingIDs = Set(scenes.map(\.id))
            let newItems = result.scenes.filter { !existingIDs.contains($0.id) }
            scenes.append(contentsOf: newItems)
            totalCount = result.count
            currentPage = nextPage
        } catch {
            // Ignore transient pagination errors; user can pull-to-refresh
        }
        if ticket == requestID { isLoadingMore = false }
    }
}

// MARK: - Advanced Filter Sheet

private struct AdvancedFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var filter: SceneQueryFilter
    let initialFilter: SceneQueryFilter
    let savedFilters: [StashSavedFilter]
    let onReset: () -> Void
    let onApplySavedFilter: (StashSavedFilter) -> Void

    var body: some View {
        NavigationStack {
            Form {
                if !savedFilters.isEmpty {
                    Section("Stash 已保存筛选器 (Saved Filters)") {
                        ForEach(savedFilters) { sf in
                            Button {
                                onApplySavedFilter(sf)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "bookmark.circle.fill")
                                        .foregroundColor(.cyan)
                                    Text(sf.name)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("画质与时长") {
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
                    Picker("最低评分", selection: Binding(
                        get: { filter.minRating100 ?? 0 },
                        set: { filter.minRating100 = $0 == 0 ? nil : $0 }
                    )) {
                        Text("不限").tag(0)
                        Text("3★ 以上").tag(59)
                        Text("4★ 以上").tag(79)
                        Text("5★ 满分").tag(99)
                    }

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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Long-Press Card Muted Preview Popup

private struct CardPreviewPopup: View {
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
        .onAppear {
            if let previewURL {
                let p = AVPlayer(playerItem: settings.mediaItem(for: previewURL))
                p.isMuted = true
                p.play()
                player = p
            }
        }
        .onDisappear {
            player?.pause()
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

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}
}

// MARK: - Filter Chip & Scene Card

private struct FilterToggleChip: View {
    let label: String
    let systemImage: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundColor(isActive ? .black : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isActive ? Color.cyan : Color(white: 0.16))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(isActive ? 0 : 0.1), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

struct SceneCardView: View {
    let scene: StashScene
    let thumbnailURL: URL?
    let apiKey: String
    let onQuickPlay: () -> Void

    @EnvironmentObject private var settings: AppSettings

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
                HStack(spacing: 5) {
                    if scene.organized == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundColor(SFTheme.success)
                            .padding(5)
                            .background(.black.opacity(0.72))
                            .clipShape(Circle())
                    }
                    Button(action: onQuickPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(SFTheme.ink)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.72))
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(9)
            }

            // Card Body (Title, clickable Studio, clickable Performer avatars, clickable Tag chips!)
            VStack(alignment: .leading, spacing: 6) {
                NavigationLink {
                    SceneDetailView(scene: scene)
                } label: {
                    Text(scene.displayTitle)
                        .font(.system(size: 15.5, weight: .bold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundColor(SFTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    if let studio = scene.studio, !studio.name.isEmpty {
                        NavigationLink {
                            LibraryView(
                                title: studio.name,
                                initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
                                isRootTab: false
                            )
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

                // AbyssStash Footer Strip: EVERY performer avatar & tag chip is a real NavigationLink!
                let performers = scene.performers ?? []
                let tags = scene.tags ?? []
                if !performers.isEmpty || !tags.isEmpty {
                    Divider()
                        .background(Color.white.opacity(0.12))
                        .padding(.top, 2)

                    HStack(spacing: 8) {
                        if !performers.isEmpty {
                            HStack(spacing: -8) {
                                ForEach(performers.prefix(3)) { perf in
                                    NavigationLink {
                                        LibraryView(
                                            title: perf.name,
                                            initialFilter: SceneQueryFilter(performerId: perf.id, performerName: perf.name),
                                            isRootTab: false
                                        )
                                    } label: {
                                        SFTheme.surfaceElevated
                                            .frame(width: 30, height: 30)
                                            .overlay(alignment: .top) {
                                                CachedAsyncImage(
                                                    url: settings.resolveStashMediaURL(perf.imagePath),
                                                    apiKey: apiKey,
                                                    contentMode: .fill
                                                ) {
                                                    Image(systemName: "person.fill")
                                                        .font(.caption2)
                                                        .foregroundColor(SFTheme.muted)
                                                }
                                            }
                                            .clipShape(Circle())
                                            .overlay(Circle().stroke(SFTheme.surfaceElevated, lineWidth: 1.5))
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
                                        LibraryView(
                                            title: "#\(tag.name)",
                                            initialFilter: SceneQueryFilter(tagId: tag.id, tagName: tag.name),
                                            isRootTab: false
                                        )
                                    } label: {
                                        Text(tag.name)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(SFTheme.accent)
                                            .lineLimit(1)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3.5)
                                            .background(SFTheme.accent.opacity(0.12))
                                            .clipShape(Capsule())
                                            .overlay(Capsule().stroke(SFTheme.accent.opacity(0.26), lineWidth: 0.8))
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
                                            .background(SFTheme.surface.opacity(0.7))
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
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }
        .background(SFTheme.cardFill)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(SFTheme.border, lineWidth: 1)
        )
    }

    private var thumbnailBody: some View {
        BoundedAsyncImage(
            url: thumbnailURL,
            apiKey: apiKey,
            aspectRatio: 16 / 9,
            contentMode: .fill
        ) {
            Image(systemName: "film")
                .font(.title2)
                .foregroundColor(SFTheme.muted.opacity(0.6))
        }
        .overlay(alignment: .topLeading) {
            if let star = scene.starRating {
                let colors = SFTheme.ratingTierColors(for: star)
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                    Text(String(format: "%.1f", star))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                .foregroundColor(colors.fg)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(colors.bg)
                .clipShape(Capsule())
                .padding(9)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 5) {
                if let res = scene.resolutionLabel {
                    Text(res.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.72))
                        .foregroundColor(SFTheme.ink)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                }
                if scene.durationSeconds > 0 {
                    Text(scene.formattedDuration)
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.72))
                        .foregroundColor(SFTheme.ink)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                }
            }
            .padding(.leading, 9)
            .padding(.bottom, scene.resumeProgress != nil ? 22 : 9)
        }
        .overlay(alignment: .bottom) {
            if let progress = scene.resumeProgress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.black.opacity(0.66))
                        Capsule()
                            .fill(SFTheme.ink.opacity(0.92))
                            .frame(width: max(6, geo.size.width * progress))
                    }
                }
                .frame(height: 5)
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
            }
        }
    }
}
