import SwiftUI

struct QuickRatingView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.stashDestinationActive) private var active
    @Environment(\.stashMediaAllowed) private var allowed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var batch: [StashScene]?
    @State private var index = 0
    @State private var skipped = Set<String>()
    @State private var launch: StashScene?
    @State private var pendingStars: Int?
    @State private var saveError: String?
    @State private var loadError: String?
    private let api = StashAPI()
    private let batchSize = 10

    private var needsBatch: Bool {
        active && allowed && batch == nil && loadError == nil
    }

    private var current: StashScene? {
        guard let batch, batch.indices.contains(index) else { return nil }
        return batch[index]
    }

    var body: some View {
        ZStack {
            SFTheme.canvas.ignoresSafeArea()
            if let loadError {
                SFErrorStateView(title: "无法读取待评分视频", message: loadError, retry: { self.loadError = nil })
            } else if let batch {
                if batch.isEmpty {
                    SFEmptyStateView(
                        icon: "star.circle", title: skipped.isEmpty ? "暂无待评分视频" : "只剩上组跳过的视频",
                        actionTitle: skipped.isEmpty ? "重新检查" : "再看一次",
                        action: {
                            skipped.removeAll()
                            self.batch = nil
                        }
                    )
                } else if let current {
                    if active && allowed { ratingCard(current, count: batch.count) }
                } else {
                    SFEmptyStateView(
                        icon: "checkmark.circle", title: "本组已完成",
                        message: "已评分 \(batch.count - skipped.count) 部，跳过 \(skipped.count) 部",
                        actionTitle: "下一组", action: { self.batch = nil }
                    )
                }
            } else {
                ProgressView("正在抽取待评分视频…")
            }
        }
        .navigationTitle("快速评分")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: needsBatch) {
            if needsBatch { await loadBatch() }
        }
        .playbackDestination(item: $launch) { scene in
            PlaybackDetailView(scene: scene, initialStartTime: scene.resumeProgress != nil ? (scene.resumeTime ?? 0) : 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let scene = note.object as? StashScene, let i = batch?.firstIndex(where: { $0.id == scene.id }) {
                batch?[i] = scene
            }
        }
    }

    private func ratingCard(_ scene: StashScene, count: Int) -> some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 640 && geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 18))
            ScrollView {
                layout {
                    Button { launch = scene } label: {
                        BoundedAsyncImage(
                            url: settings.resolveStashMediaURL(scene.paths.screenshot),
                            apiKey: settings.stashAPIKey, aspectRatio: 16 / 9
                        ) {
                            Image(systemName: "film").foregroundColor(SFTheme.muted)
                        }
                        .id(scene.id)
                        .transition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: scene.id)
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.title2).sfGlassCircle(size: 60)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if scene.durationSeconds > 0 {
                                Text(scene.formattedDuration)
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(.black.opacity(0.68), in: Capsule()).padding(12)
                            }
                        }
                        .sfCardChrome()
                    }
                    .accessibilityLabel("全屏播放 \(scene.displayTitle)")
                    .buttonStyle(SFPressScaleStyle())

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("第 \(index + 1) / \(count) 部")
                            Spacer()
                            Text("已评 \(index - skipped.count) · 跳过 \(skipped.count)")
                                .foregroundColor(SFTheme.muted)
                        }
                        .font(.subheadline.monospacedDigit())
                        ProgressView(value: Double(index + 1), total: Double(count)).tint(SFTheme.gold)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(scene.displayTitle).font(.title3.weight(.semibold)).lineLimit(2)
                            let details = [scene.studio?.name, scene.date, scene.specBadge]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                            if !details.isEmpty {
                                Text(details).font(.caption).foregroundColor(SFTheme.inkSoft).lineLimit(1)
                            }
                        }
                        actions(scene)
                    }
                    .padding(16)
                    .sfCardChrome()
                    .frame(width: wide ? 300 : nil)
                }
                .foregroundColor(SFTheme.ink)
                .disabled(pendingStars != nil)
                .frame(maxWidth: wide ? 1060 : 640)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
    }

    private func actions(_ scene: StashScene) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { stars in
                    Button {
                        rate(scene, stars: stars)
                    } label: {
                        Image(systemName: stars <= (pendingStars ?? 0) ? "star.fill" : "star")
                            .font(.title2).foregroundColor(SFTheme.gold)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("评 \(stars) 星")
                    .buttonStyle(SFPressScaleStyle(scale: 0.88))
                }
            }
            if let saveError {
                Text(saveError).font(.footnote).foregroundColor(SFTheme.gold)
            }
            HStack {
                if let pendingStars {
                    ProgressView().controlSize(.small)
                    Text("正在保存 \(pendingStars) 星…")
                } else {
                    Text("点星级保存并切换")
                }
                Spacer()
                Button("跳过") {
                    guard pendingStars == nil, current?.id == scene.id else { return }
                    skipped.insert(scene.id)
                    saveError = nil
                    index += 1
                }
                .frame(minHeight: 44)
                .buttonStyle(.bordered)
                .foregroundColor(SFTheme.ink)
            }
            .font(.subheadline)
            .foregroundColor(SFTheme.muted)
        }
    }

    private func loadBatch() async {
        do {
            // Reserve enough candidates to avoid repeating the previous round's skips.
            let page = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                page: 1, perPage: batchSize + skipped.count, sort: .random,
                sceneFilter: SceneQueryFilter(unratedOnly: true)
            )
            guard !Task.isCancelled else { return }
            let next = page.scenes.filter { !skipped.contains($0.id) }
            index = 0
            if !next.isEmpty || page.scenes.isEmpty { skipped.removeAll() }
            batch = Array(next.prefix(batchSize))
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func rate(_ scene: StashScene, stars: Int) {
        guard pendingStars == nil, current?.id == scene.id else { return }
        pendingStars = stars
        saveError = nil
        let libraryID = settings.libraryID
        Task {
            defer { pendingStars = nil }
            guard libraryID == settings.libraryID else { return }
            do {
                let updated = try await api.updateScene(
                    baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                    id: scene.id, rating100: stars * 20
                )
                guard libraryID == settings.libraryID else { return }
                guard updated.id == scene.id, updated.rating100 == stars * 20 else {
                    saveError = "服务器未确认评分，请重新点选星级。"
                    return
                }
                settings.mediaRevision += 1
                index += 1
            } catch {
                saveError = "未能保存 \(stars) 星，请重新点选星级。"
            }
        }
    }
}
