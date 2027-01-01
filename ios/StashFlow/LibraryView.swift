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
    @State private var sortField: SceneSortField = .createdAt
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
                                if !activeFilter.isEmpty {
                                    Button("清除筛选条件") {
                                        activeFilter = initialFilter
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
            Task { await reload() }
        }
        .onChange(of: searchText) { newValue in
            if newValue.isEmpty {
                Task { await reload() }
            }
        }
        .onChange(of: sortField) { _ in
            Task { await reload() }
        }
        .onChange(of: sortDescending) { _ in
            Task { await reload() }
        }
        .onChange(of: activeFilter) { _ in
            Task { await reload() }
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
                            sortField = field
                        } label: {
                            if sortField == field {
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
            if scenes.isEmpty {
                await reload()
            }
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
                onApplySavedFilter: { saved in
                    if let ff = saved.findFilter {
                        if let q = ff.q { searchText = q }
                        if let s = ff.sort, let parsed = SceneSortField(rawValue: s) {
                            sortField = parsed
                        }
                        if let dir = ff.direction {
                            sortDescending = (dir.uppercased() != "ASC")
                        }
                    }
                    Task { await reload() }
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
        let card = SceneCardView(
            scene: scene,
            thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
            onQuickPlay: {
                launchScene(scene, mode: nil)
            }
        )
        .contextMenu {
            Button {
                launchScene(scene, mode: .original)
            } label: {
                Label("原画直连播放", systemImage: "play.fill")
            }
            Button {
                launchScene(scene, mode: .rife2x)
            } label: {
                Label("RIFE 2x 补帧播放", systemImage: "bolt.fill")
            }
            Button {
                launchScene(scene, mode: .rife4x)
            } label: {
                Label("RIFE 4x 补帧播放", systemImage: "sparkles")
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

        if settings.tapCardOpensDetail {
            NavigationLink {
                SceneDetailView(scene: scene)
            } label: {
                card
            }
            .buttonStyle(.plain)
        } else {
            card
                .onTapGesture {
                    launchScene(scene, mode: nil)
                }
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
                        activeFilter = initialFilter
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

    private func reload() async {
        isLoading = true
        errorMessage = nil
        currentPage = 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending,
                sceneFilter: activeFilter
            )
            scenes = result.scenes
            totalCount = result.count
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore, scenes.count < totalCount else { return }
        isLoadingMore = true
        let nextPage = currentPage + 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending,
                sceneFilter: activeFilter
            )
            let existingIDs = Set(scenes.map(\.id))
            let newItems = result.scenes.filter { !existingIDs.contains($0.id) }
            scenes.append(contentsOf: newItems)
            totalCount = result.count
            currentPage = nextPage
        } catch {
            // Ignore transient pagination errors; user can pull-to-refresh
        }
        isLoadingMore = false
    }
}

// MARK: - Advanced Filter Sheet

private struct AdvancedFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var filter: SceneQueryFilter
    let initialFilter: SceneQueryFilter
    let savedFilters: [StashSavedFilter]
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
                        filter = initialFilter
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
    let scene: StashScene
    let previewURL: URL?
    let screenshotURL: URL?
    let apiKey: String

    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Rectangle().fill(Color(white: 0.1))
                CachedAsyncImage(url: screenshotURL, apiKey: apiKey, contentMode: .fill) {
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
                let p = AVPlayer(url: previewURL)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoundedAsyncImage(
                url: thumbnailURL,
                apiKey: apiKey,
                aspectRatio: 16 / 9,
                contentMode: .fill
            ) {
                Image(systemName: "film")
                    .font(.title2)
                    .foregroundColor(.secondary.opacity(0.55))
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 5) {
                    if let star = scene.starRating {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundColor(.yellow)
                            Text(String(format: "%.1f", star))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.72))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                    if scene.organized == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundColor(.cyan)
                            .padding(4)
                            .background(.black.opacity(0.72))
                            .clipShape(Circle())
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                if let badge = scene.specBadge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.72))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Button(action: onQuickPlay) {
                    Image(systemName: "play.fill")
                        .font(.caption2)
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.72))
                        .clipShape(Circle())
                        .overlay(
                            Circle().stroke(Color.white.opacity(0.28), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                if scene.durationSeconds > 0 {
                    Text(scene.formattedDuration)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.78))
                        .foregroundColor(.white)
                        .cornerRadius(5)
                        .padding(8)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = scene.resumeProgress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.white.opacity(0.25))
                            Rectangle()
                                .fill(Color.cyan)
                                .frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 3)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(scene.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundColor(.primary)

                HStack(spacing: 8) {
                    if let studio = scene.studio?.name, !studio.isEmpty {
                        Text(studio)
                            .lineLimit(1)
                    } else if let firstPerf = scene.performers?.first?.name, !firstPerf.isEmpty {
                        Text(firstPerf)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if let captions = scene.captions, !captions.isEmpty {
                        Image(systemName: "captions.bubble.fill")
                            .foregroundColor(.cyan.opacity(0.85))
                    }
                    if let plays = scene.playCount, plays > 0 {
                        Label("\(plays)", systemImage: "play.circle")
                            .labelStyle(.titleAndIcon)
                    }
                    if let o = scene.oCounter, o > 0 {
                        Label("\(o)", systemImage: "flame.fill")
                            .foregroundColor(.orange.opacity(0.9))
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }
        .background(SFTheme.surface)
        .cornerRadius(13)
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(SFTheme.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}
