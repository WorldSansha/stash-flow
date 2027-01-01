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

struct SceneDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State var scene: StashScene
    @State private var selectedTab: DetailTab = .overview
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var isUpdating: Bool = false
    @State private var showTagPicker: Bool = false
    @State private var statusBanner: String?
    @State private var similarScenes: [StashScene] = []
    @State private var editing = false
    @State private var action: DetailAction?
    @State private var inlinePlayer: PlayerViewModel?
    @State private var expandedPlayer: PlayerViewModel?

    private let api = StashAPI()

    var body: some View {
        ScrollView {
            if sizeClass == .regular {
                // AbyssStash 2-Column Watch Layout: Main Left + "推荐视频" Right Rail
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 18) {
                        heroBanner
                        headerAndToolbarSection
                        tabPickerBar
                        tabContentSection
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    recommendationsRail
                        .frame(width: 336)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    heroBanner
                    headerAndToolbarSection
                    tabPickerBar
                    tabContentSection
                    if !similarScenes.isEmpty {
                        recommendationsRail
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .background(SFTheme.canvas)
        .navigationTitle("视频详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { editing = true } label: {
                        Label("编辑视频", systemImage: "pencil")
                    }
                    DownloadButton(scene: scene)
                    Button(role: .destructive) { action = .deleteScene } label: {
                        Label("从媒体库删除", systemImage: "trash")
                    }
                } label: {
                    if isUpdating { ProgressView() } else { Image(systemName: "ellipsis.circle") }
                }
                .disabled(isUpdating)
            }
        }
        .sheet(isPresented: $editing) {
            SceneEditor(scene: scene) { updated in
                scene = updated
                settings.mediaRevision += 1
                Task { await loadSimilarScenes() }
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
        .onDisappear { closeInline() }
        .task {
            await refreshScene()
            await loadSimilarScenes()
        }
        .fullScreenCover(item: $launchRequest, onDismiss: {
            expandedPlayer = nil
            Task { await refreshScene() }
        }) { req in
            PlayerView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode,
                playlist: req.playlist,
                continuing: expandedPlayer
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

    // MARK: - 16:9 Hero Player Poster

    @ViewBuilder
    private var heroBanner: some View {
        if let inlinePlayer {
            InlineScenePlayer(
                player: inlinePlayer, scene: scene,
                expand: {
                    expandedPlayer = inlinePlayer
                    self.inlinePlayer = nil
                    openFullscreen(at: inlinePlayer.currentTime)
                },
                close: closeInline,
                capture: { time in action = .cover(time) }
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
                let player = PlayerViewModel()
                player.startInitial(scene: scene, settings: settings, startAt: start, preferredMode: .original)
                inlinePlayer = player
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
                openFullscreen(at: scene.resumeProgress == nil ? 0 : (scene.resumeTime ?? 0))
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

    private var headerAndToolbarSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(scene.displayTitle)
                .font(.title2.bold())
                .foregroundColor(SFTheme.ink)

            HStack(alignment: .center, spacing: 14) {
                // Studio avatar + name + subheader
                if let studio = scene.studio {
                    NavigationLink {
                        LibraryView(
                            title: studio.name,
                            initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
                            isRootTab: false
                        )
                    } label: {
                        HStack(spacing: 10) {
                            SFTheme.surfaceElevated
                                .frame(width: 42, height: 42)
                                .overlay {
                                    CachedAsyncImage(
                                        url: settings.resolveStashMediaURL(studio.imagePath),
                                        apiKey: settings.stashAPIKey,
                                        contentMode: .fit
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

                Spacer(minLength: 8)

                // AbyssStash Frosted Pill Toolbars
                HStack(spacing: 8) {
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
                    .overlay(Capsule().stroke(SFTheme.border, lineWidth: 1))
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
                HStack(spacing: 10) {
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
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 90, maximum: 170), spacing: 8)],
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
                            Text(tag.name)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(SFTheme.skyBlue)
                                .lineLimit(1)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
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
                    closeInline()
                    openFullscreen(at: marker.seconds)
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
            if let file = scene.primaryFile {
                if let path = file.path { infoRow("文件路径", path) }
                if let w = file.width, let h = file.height { infoRow("分辨率", "\(w) × \(h)") }
                if let fps = file.frameRate { infoRow("帧率", String(format: "%.2f fps", fps)) }
                if let codec = file.videoCodec { infoRow("视频编码", codec) }
                if let br = file.formattedBitrate { infoRow("码率", br) }
                if let size = file.formattedSize { infoRow("文件大小", size) }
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
                    Task { await loadSimilarScenes() }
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
                                contentMode: .fill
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

    private func openFullscreen(at time: Double) {
        launchRequest = PlaybackLaunchRequest(
            scene: scene, startAt: time, preferredMode: nil, playlist: [scene] + similarScenes
        )
    }

    private func closeInline() {
        guard let player = inlinePlayer else { return }
        scene.resumeTime = player.currentTime
        player.cleanup(gatewayBaseURL: settings.normalizedGatewayURL,
                       stashBaseURL: settings.normalizedStashURL,
                       stashAPIKey: settings.stashAPIKey, sceneId: scene.id)
        inlinePlayer = nil
    }

    private func perform(_ pending: DetailAction) async {
        guard !isUpdating else { return }
        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        isUpdating = true
        statusBanner = nil
        defer { isUpdating = false }
        do {
            switch pending {
            case .deleteScene:
                closeInline()
                try await api.removeSceneRecord(baseURL: base, apiKey: key, id: scene.id, marker: false)
                dismiss()
            case .deleteMarker(let marker):
                try await api.removeSceneRecord(baseURL: base, apiKey: key, id: marker.id, marker: true)
                await refreshScene()
            case .cover(let time):
                try await api.generateCover(baseURL: base, apiKey: key, sceneID: scene.id, at: time)
                if let url = settings.resolveStashMediaURL(scene.paths.screenshot) {
                    ImageCacheManager.shared.invalidate(url)
                }
                await refreshScene()
                statusBanner = "封面已更新"
            }
            settings.mediaRevision += 1
        } catch {
            statusBanner = error.localizedDescription
        }
    }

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
                                .foregroundColor(selected ? SFTheme.skyBlue : .secondary)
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
