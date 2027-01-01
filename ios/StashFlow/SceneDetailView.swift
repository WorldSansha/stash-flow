import SwiftUI
import UIKit

struct SceneDetailView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State var scene: StashScene
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var isUpdating: Bool = false
    @State private var showTagPicker: Bool = false
    @State private var showFileDetails: Bool = false
    @State private var statusBanner: String?
    @State private var similarScenes: [StashScene] = []

    private let api = StashAPI()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if sizeClass == .regular {
                    HStack(alignment: .top, spacing: 22) {
                        heroBanner
                            .frame(maxWidth: 520)
                        VStack(alignment: .leading, spacing: 14) {
                            titleAndActionsSection
                            playLaunchBar
                        }
                    }
                    .padding(18)
                    .background(SFTheme.surface)
                    .cornerRadius(16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(SFTheme.border, lineWidth: 1)
                    )
                } else {
                    VStack(spacing: 12) {
                        heroBanner
                        playLaunchBar
                    }
                    titleAndActionsSection
                }
                if let performers = scene.performers, !performers.isEmpty {
                    performersSection(performers)
                }
                tagsSection
                if let markers = scene.sceneMarkers, !markers.isEmpty {
                    markersSection(markers)
                }
                if let details = scene.details?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !details.isEmpty {
                    detailsSection(details)
                }
                fileInfoSection
                if !similarScenes.isEmpty {
                    similarScenesSection
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(SFTheme.canvas)
        .navigationTitle("视频详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshScene()
            await loadSimilarScenes()
        }
        .fullScreenCover(item: $launchRequest, onDismiss: {
            Task { await refreshScene() }
        }) { req in
            PlayerView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode
            )
            .environmentObject(settings)
        }
        .sheet(isPresented: $showTagPicker) {
            TagPickerSheet(
                selectedTagIds: Set((scene.tags ?? []).map(\.id)),
                onSave: { newIds in
                    Task { await saveTags(newIds) }
                }
            )
            .environmentObject(settings)
        }
    }

    // MARK: - Hero Banner & Play Actions

    private var heroBanner: some View {
        BoundedAsyncImage(
            url: settings.resolveStashMediaURL(scene.paths.screenshot),
            apiKey: settings.stashAPIKey,
            aspectRatio: 16 / 9,
            contentMode: .fill
        ) {
            Image(systemName: "film")
                .font(.largeTitle)
                .foregroundColor(.secondary)
        }
        .overlay {
            LinearGradient(
                colors: [.clear, .black.opacity(0.65)],
                startPoint: .center,
                endPoint: .bottom
            )
        }
        .overlay {
            Button {
                let start = scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0
                launchRequest = PlaybackLaunchRequest(scene: scene, startAt: start, preferredMode: nil)
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 62))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.65), radius: 10)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let badge = scene.specBadge {
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.75))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .padding(12)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if scene.durationSeconds > 0 {
                Text(scene.formattedDuration)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.8))
                    .foregroundColor(.white)
                    .cornerRadius(6)
                    .padding(12)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress = scene.resumeProgress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.25))
                        Rectangle()
                            .fill(Color.cyan)
                            .frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 4)
            }
        }
        .cornerRadius(14)
    }

    private var playLaunchBar: some View {
        // Play Mode Launch Bar
        HStack(spacing: 10) {
                if let resume = scene.resumeTime, scene.resumeProgress != nil {
                    Button {
                        launchRequest = PlaybackLaunchRequest(scene: scene, startAt: resume, preferredMode: nil)
                    } label: {
                        Label("继续 \(formatTime(resume))", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .foregroundColor(.black)

                    Button {
                        launchRequest = PlaybackLaunchRequest(scene: scene, startAt: 0, preferredMode: nil)
                    } label: {
                        Label("从头播放", systemImage: "backward.end.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        launchRequest = PlaybackLaunchRequest(scene: scene, startAt: 0, preferredMode: .original)
                    } label: {
                        Label("原画播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .foregroundColor(.black)
                }

                Button {
                    let start = scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0
                    launchRequest = PlaybackLaunchRequest(scene: scene, startAt: start, preferredMode: .rife2x)
                } label: {
                    Text("RIFE 2x")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.cyan)

                Button {
                    let start = scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0
                    launchRequest = PlaybackLaunchRequest(scene: scene, startAt: start, preferredMode: .rife4x)
                } label: {
                    Text("RIFE 4x")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.purple)
            }
    }

    // MARK: - Title, Studio, Rating, O-Counter, Organized

    private var titleAndActionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(scene.displayTitle)
                .font(.title2.bold())
                .foregroundColor(.primary)

            HStack(spacing: 12) {
                if let studio = scene.studio {
                    NavigationLink {
                        LibraryView(
                            title: studio.name,
                            initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
                            isRootTab: false
                        )
                    } label: {
                        Label(studio.name, systemImage: "building.2.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.cyan.opacity(0.18))
                            .foregroundColor(.cyan)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if let date = scene.date, !date.isEmpty {
                    Label(date, systemImage: "calendar")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let plays = scene.playCount {
                    Label("\(plays) 次播放", systemImage: "play.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            // Interactive Stash Controls
            HStack(spacing: 14) {
                // 5-Star Rating
                HStack(spacing: 4) {
                    let currentStars = Int(((Double(scene.rating100 ?? 0)) / 20.0).rounded())
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            let newRating100: Int? = (star == currentStars) ? nil : star * 20
                            Task { await updateRating(newRating100) }
                        } label: {
                            Image(systemName: star <= currentStars ? "star.fill" : "star")
                                .font(.title3)
                                .foregroundColor(star <= currentStars ? .yellow : .secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdating)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(white: 0.14))
                .cornerRadius(10)

                // O-Counter +1
                Button {
                    Task { await incrementO() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "flame.fill")
                            .foregroundColor(.orange)
                        Text("O: \(scene.oCounter ?? 0)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                        Text("+1")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.25))
                            .foregroundColor(.orange)
                            .clipShape(Capsule())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(white: 0.14))
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .disabled(isUpdating)

                // Organized toggle
                Button {
                    Task { await toggleOrganized() }
                } label: {
                    let org = scene.organized == true
                    Label(org ? "已整理" : "未整理", systemImage: org ? "checkmark.seal.fill" : "checkmark.seal")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(org ? .cyan : .secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(org ? Color.cyan.opacity(0.16) : Color(white: 0.14))
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .disabled(isUpdating)

                Spacer(minLength: 0)
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }

    // MARK: - Performers

    private func performersSection(_ performers: [StashPerformerSummary]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演员 (\(performers.count))")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(performers) { perf in
                        NavigationLink {
                            LibraryView(
                                title: perf.name,
                                initialFilter: SceneQueryFilter(
                                    performerId: perf.id,
                                    performerName: perf.name
                                ),
                                isRootTab: false
                            )
                        } label: {
                            HStack(spacing: 10) {
                                CachedAsyncImage(
                                    url: settings.resolveStashMediaURL(perf.imagePath),
                                    apiKey: settings.stashAPIKey,
                                    contentMode: .fill
                                ) {
                                    Image(systemName: "person.fill")
                                        .foregroundColor(.secondary)
                                }
                                .frame(width: 44, height: 44)
                                .background(Color(white: 0.18))
                                .clipShape(Circle())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(perf.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                    if perf.favorite == true {
                                        Label("收藏", systemImage: "heart.fill")
                                            .font(.caption2)
                                            .foregroundColor(.pink)
                                    }
                                }
                            }
                            .padding(.trailing, 14)
                            .padding(.leading, 6)
                            .padding(.vertical, 6)
                            .background(Color(white: 0.14))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Tags

    private var tagsSection: some View {
        let tags = scene.tags ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("标签 (\(tags.count))")
                    .font(.headline)
                Spacer()
                Button {
                    showTagPicker = true
                } label: {
                    Label("管理标签", systemImage: "plus.circle")
                        .font(.subheadline)
                        .foregroundColor(.cyan)
                }
            }

            if tags.isEmpty {
                Text("暂无标签，点击右上角添加")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 95, maximum: 180), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(tags) { tag in
                        NavigationLink {
                            LibraryView(
                                title: "#\(tag.name)",
                                initialFilter: SceneQueryFilter(tagId: tag.id, tagName: tag.name),
                                isRootTab: false
                            )
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tag.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.cyan)
                                Text(tag.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(white: 0.14))
                            .foregroundColor(.primary)
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Scene Markers

    private func markersSection(_ markers: [StashSceneMarker]) -> some View {
        let sorted = markers.sorted { $0.seconds < $1.seconds }
        return VStack(alignment: .leading, spacing: 10) {
            Text("场景标记 (\(sorted.count))")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(sorted) { marker in
                        Button {
                            launchRequest = PlaybackLaunchRequest(
                                scene: scene,
                                startAt: marker.seconds,
                                preferredMode: nil
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    Rectangle().fill(Color(white: 0.16))
                                    CachedAsyncImage(
                                        url: settings.resolveStashMediaURL(marker.screenshot),
                                        apiKey: settings.stashAPIKey,
                                        contentMode: .fill
                                    ) {
                                        Image(systemName: "bookmark.fill")
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .frame(width: 170, height: 96)
                                .clipped()
                                .overlay(alignment: .bottomTrailing) {
                                    Text(formatTime(marker.seconds))
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.black.opacity(0.8))
                                        .foregroundColor(.cyan)
                                        .cornerRadius(4)
                                        .padding(6)
                                }
                                .cornerRadius(9)

                                Text(marker.displayTitle)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .frame(width: 170, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Details & File Info

    private func detailsSection(_ details: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("简介")
                .font(.headline)
            Text(details)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    private var fileInfoSection: some View {
        DisclosureGroup("文件与编码信息", isExpanded: $showFileDetails) {
            if let file = scene.primaryFile {
                VStack(alignment: .leading, spacing: 8) {
                    if let path = file.path {
                        infoRow("路径", path)
                    }
                    if let w = file.width, let h = file.height {
                        infoRow("分辨率", "\(w) × \(h)")
                    }
                    if let fps = file.frameRate {
                        infoRow("帧率", String(format: "%.2f fps", fps))
                    }
                    if let codec = file.videoCodec {
                        infoRow("视频编码", codec)
                    }
                    if let br = file.formattedBitrate {
                        infoRow("码率", br)
                    }
                    if let size = file.formattedSize {
                        infoRow("文件大小", size)
                    }
                }
                .padding(.top, 8)
            } else {
                Text("无文件元数据")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color(white: 0.12))
        .cornerRadius(12)
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .foregroundColor(.primary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Similar Scenes

    private var similarScenesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相似推荐")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(similarScenes) { item in
                        NavigationLink {
                            SceneDetailView(scene: item)
                        } label: {
                            SceneCardView(
                                scene: item,
                                thumbnailURL: settings.resolveStashMediaURL(item.paths.screenshot),
                                apiKey: settings.stashAPIKey,
                                onQuickPlay: {
                                    launchRequest = PlaybackLaunchRequest(
                                        scene: item,
                                        startAt: item.resumeProgress != nil ? (item.resumeTime ?? 0) : 0,
                                        preferredMode: nil,
                                        playlist: similarScenes
                                    )
                                }
                            )
                            .frame(width: 250)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - API Actions

    private func loadSimilarScenes() async {
        if let list = try? await api.fetchSimilarScenes(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            scene: scene,
            limit: 12
        ) {
            similarScenes = list
        }
    }

    private func refreshScene() async {
        if let fresh = try? await api.fetchScene(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: scene.id
        ) {
            scene = fresh
        }
    }

    private func updateRating(_ newRating100: Int?) async {
        isUpdating = true
        statusBanner = nil
        do {
            let updated = try await api.updateScene(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: scene.id,
                rating100: newRating100,
                clearRating: (newRating100 == nil)
            )
            scene = updated
        } catch {
            statusBanner = "评分更新失败: \(error.localizedDescription)"
        }
        isUpdating = false
    }

    private func incrementO() async {
        isUpdating = true
        statusBanner = nil
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        do {
            let newCount = try await api.incrementSceneO(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: scene.id
            )
            scene.oCounter = newCount
        } catch {
            statusBanner = "O-Counter 更新失败: \(error.localizedDescription)"
        }
        isUpdating = false
    }

    private func toggleOrganized() async {
        isUpdating = true
        statusBanner = nil
        let target = !(scene.organized == true)
        do {
            let updated = try await api.updateScene(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: scene.id,
                organized: target
            )
            scene = updated
        } catch {
            statusBanner = "状态更新失败: \(error.localizedDescription)"
        }
        isUpdating = false
    }

    private func saveTags(_ tagIds: [String]) async {
        isUpdating = true
        statusBanner = nil
        do {
            let updated = try await api.updateScene(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: scene.id,
                tagIds: tagIds
            )
            scene = updated
        } catch {
            statusBanner = "标签更新失败: \(error.localizedDescription)"
        }
        isUpdating = false
    }
}

// MARK: - Tag Picker Sheet

private struct TagPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State var selectedTagIds: Set<String>
    let onSave: ([String]) -> Void

    @State private var tags: [StashTag] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false

    private let api = StashAPI()

    var body: some View {
        NavigationStack {
            List {
                ForEach(tags) { tag in
                    let selected = selectedTagIds.contains(tag.id)
                    Button {
                        if selected {
                            selectedTagIds.remove(tag.id)
                        } else {
                            selectedTagIds.insert(tag.id)
                        }
                    } label: {
                        HStack {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(selected ? .cyan : .secondary)
                            Text(tag.name)
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(tag.sceneCount)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if isLoading && tags.isEmpty {
                    ProgressView("加载标签列表...")
                }
            }
            .navigationTitle("管理标签 (已选 \(selectedTagIds.count))")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索标签")
            .onSubmit(of: .search) {
                Task { await loadTags() }
            }
            .onChange(of: searchText) { newValue in
                if newValue.isEmpty {
                    Task { await loadTags() }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(Array(selectedTagIds))
                        dismiss()
                    }
                }
            }
            .task {
                await loadTags()
            }
        }
    }

    private func loadTags() async {
        isLoading = true
        if let res = try? await api.fetchTags(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            page: 1,
            perPage: 200,
            query: searchText,
            sort: .scenesCount,
            descending: true
        ) {
            tags = res.tags
        }
        isLoading = false
    }
}
