import SwiftUI
import Charts

struct ActivityView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.stashDestinationActive) private var active
    @Environment(\.stashMediaAllowed) private var allowed
    @State private var overview: LibraryActivity?
    @State private var events: [LibraryActivity.Event] = []
    @State private var day: Date?
    @State private var counter = false
    @State private var loading = false
    @State private var failure: String?
    @State private var ticket = UUID()
    @State private var revision = 0
    private let api = StashAPI()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let failure {
                    Text(failure).foregroundColor(SFTheme.muted)
                    Button("重试") { Task { await reload() } }.buttonStyle(.bordered)
                }
                if let overview {
                    totals(overview)
                    shortcuts
                    activity
                } else if loading {
                    ProgressView("正在读取统计…").frame(maxWidth: .infinity)
                }
            }
            .padding(18)
        }
        .background(SFTheme.canvas)
        .navigationTitle("媒体库统计")
        .refreshable { await reload() }
        .task(id: [settings.mediaRevision, revision, active && allowed ? 1 : 0]) {
            if active && allowed { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { _ in revision += 1 }
    }

    private func totals(_ data: LibraryActivity) -> some View {
        let s = data.stats
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(s.scenes_played.formatted()) / \(s.scene_count.formatted())")
                    .font(.title.weight(.semibold).monospacedDigit())
                Spacer()
                Text("已观看").foregroundColor(SFTheme.muted)
            }
            ProgressView(value: Double(min(s.scenes_played, s.scene_count)), total: Double(max(1, s.scene_count)))
                .tint(SFTheme.skyBlue)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 12)], alignment: .leading, spacing: 16) {
                metric("播放次数", s.total_play_count.formatted())
                metric("观看时间", hours(s.total_play_duration))
                metric("O-Counter", s.total_o_count.formatted())
                metric("原片时长", hours(s.scenes_duration))
                metric("视频空间", bytes(s.scenes_size))
                metric("图片空间", bytes(s.images_size))
                metric("图片", s.image_count.formatted())
                metric("图库", s.gallery_count.formatted())
                metric("合集", s.group_count.formatted())
                metric("高光标记", data.findSceneMarkers.count.formatted())
                metric("演员", s.performer_count.formatted())
                metric("工作室", s.studio_count.formatted())
                metric("标签", s.tag_count.formatted())
            }
        }
        .padding(18).sfCardChrome()
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundColor(SFTheme.muted).font(.caption)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hours(_ seconds: Double) -> String {
        (seconds / 3600).formatted(.number.precision(.fractionLength(1))) + " 小时"
    }

    private func bytes(_ size: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private var shortcuts: some View {
        FlowLayout(spacing: 10) {
            NavigationLink {
                QuickRatingView()
            } label: { Label("连续评分", systemImage: "star.leadinghalf.filled") }
            NavigationLink {
                LibraryView(title: "待评分", initialFilter: SceneQueryFilter(unratedOnly: true),
                            initialSort: .random, isRootTab: false)
            } label: { Label("随机待评分", systemImage: "star") }
            NavigationLink {
                LibraryView(title: "最近播放", initialSort: .lastPlayedAt, isRootTab: false)
            } label: { Label("最近播放", systemImage: "clock.arrow.circlepath") }
            NavigationLink {
                LibraryView(title: "最常播放", initialSort: .playCount, isRootTab: false)
            } label: { Label("最常播放", systemImage: "play.square.stack") }
        }
        .buttonStyle(.bordered)
    }

    private var activity: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let days = (-83...0).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
        let records = events.filter { $0.counter == counter }
        let counts = Dictionary(grouping: records, by: { cal.startOfDay(for: $0.date) }).mapValues(\.count)
        let color = counter ? SFTheme.gold : SFTheme.skyBlue
        let visible = day.map { date in records.filter { cal.isDate($0.date, inSameDayAs: date) } } ?? records
        return VStack(alignment: .leading, spacing: 16) {
            Picker("记录类型", selection: $counter) {
                Text("播放").tag(false)
                Text("O-Counter").tag(true)
            }
            .pickerStyle(.segmented)
            Text("近 14 天").font(.headline)
            Chart(Array(days.suffix(14)), id: \.self) { date in
                BarMark(x: .value("日期", date, unit: .day), y: .value("次数", counts[date, default: 0]))
                    .foregroundStyle(color)
                    .cornerRadius(3)
            }
            .frame(height: 138)
            Text("近 12 周 · 点选日期查看记录").font(.subheadline).foregroundColor(SFTheme.muted)
            heatmap(days: days, counts: counts, color: color)
            HStack {
                Text(day?.formatted(date: .long, time: .omitted) ?? "全部记录").font(.headline)
                Text("\(visible.count) 次").font(.caption).foregroundColor(SFTheme.muted)
                Spacer()
                if day != nil { Button("显示全部") { day = nil } }
            }
            ActivityTimeline(events: visible)
                .id((day?.description ?? "all") + (counter ? ".counter" : ".plays"))
        }
        .padding(16).sfCardChrome()
    }

    private func heatmap(days: [Date], counts: [Date: Int], color: Color) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(Array(days.prefix(7)), id: \.self) { date in
                Text(date, format: .dateTime.weekday(.abbreviated)).font(.caption2).foregroundColor(SFTheme.muted)
            }
            ForEach(days, id: \.self) { date in
                let value = counts[date, default: 0]
                Button { day = day == date ? nil : date } label: {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(value == 0 ? SFTheme.surfaceElevated : color.opacity(min(1, 0.28 + Double(value) * 0.1)))
                        .frame(height: 25)
                        .overlay {
                            if value > 0 { Text("\(value)").font(.caption2.monospacedDigit()).foregroundColor(value > 5 ? .black : .white) }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(day == date ? SFTheme.ink : .clear, lineWidth: 2))
                }.buttonStyle(.plain)
                .accessibilityLabel("\(date.formatted(date: .abbreviated, time: .omitted)) · \(value) 次")
            }
        }
    }

    private func reload() async {
        let id = UUID()
        ticket = id
        loading = true
        failure = nil
        defer { if ticket == id { loading = false } }
        do {
            let (result, history) = try await api.activity(baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey)
            guard ticket == id, !Task.isCancelled else { return }
            overview = result
            events = history
        } catch {
            if ticket == id && !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct ActivityTimeline: View {
    @EnvironmentObject private var settings: AppSettings
    let events: [LibraryActivity.Event]
    @State private var limit = 20
    @State private var scenes: [String: StashScene] = [:]
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        let shown = Array(events.prefix(limit))
        let ids = Array(Set(shown.map(\.sceneID))).sorted()
        return LazyVStack(spacing: 12) {
            if shown.isEmpty { Text("暂无记录").foregroundColor(SFTheme.muted) }
            if let failure {
                Text(failure).font(.caption)
                Button("重试") { retry += 1 }
            }
            ForEach(shown.indices, id: \.self) { index in
                let event = shown[index]
                if let scene = scenes[event.sceneID] {
                    NavigationLink { SceneDetailView(scene: scene) } label: {
                        HStack(spacing: 12) {
                            BoundedAsyncImage(url: settings.resolveStashMediaURL(scene.paths.screenshot),
                                              apiKey: settings.stashAPIKey, aspectRatio: 16 / 9) {
                                Color.black
                            }
                            .frame(width: 94)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(scene.displayTitle).font(.subheadline.bold()).lineLimit(2)
                                Text(event.date.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption).foregroundColor(SFTheme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundColor(SFTheme.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { WatchlistButton(scene: scene) }
                }
            }
            if scenes.isEmpty && !shown.isEmpty && failure == nil { ProgressView() }
            if events.count > limit { Button("载入更多记录") { limit += 20 }.buttonStyle(.bordered) }
        }
        .task(id: [String(retry)] + ids) {
            failure = nil
            do {
                let values = try await StashAPI().fetchWatchlist(
                    baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, ids: ids.filter { scenes[$0] == nil }
                )
                guard !Task.isCancelled else { return }
                for value in values { scenes[value.id] = value }
                if !ids.isEmpty && scenes.isEmpty { failure = "这些视频已不在媒体库中。" }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
