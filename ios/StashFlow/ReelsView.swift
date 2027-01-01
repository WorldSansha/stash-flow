import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

// These players don't use PlayerViewModel, so they handle audio interruptions here.
extension View {
    func onStashAudioInterruption(_ pause: @escaping () -> Void) -> some View {
        let center = NotificationCenter.default
        return onReceive(center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began { pause() }
        }
        .onReceive(center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { note in
            if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { pause() }
        }
    }
}

private enum ReelMode: String, CaseIterable {
    case scenes = "随机"
    case vertical = "竖屏"
    case markers = "高光"
    case images = "图片"
}

struct ReelsView: View {
    @State private var mode: ReelMode = .scenes
    @State private var isMuted = false
    @State private var batch = UUID()

    var body: some View {
        ZStack(alignment: .top) {
            SFTheme.canvasDeep.ignoresSafeArea()
            Group {
                if mode == .images {
                    ImageFeed()
                } else {
                    ReelFeed(mode: mode, isMuted: $isMuted)
                }
            }
                .id(mode)
                .id(batch)
            HStack {
                Picker("探索类型", selection: $mode) {
                    ForEach(ReelMode.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9))

                Spacer(minLength: 8)

                Button {
                    batch = UUID()
                } label: {
                    Label("换一批", systemImage: "shuffle").labelStyle(.iconOnly)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(SFTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }
}

private struct ReelEntry: Identifiable {
    var scene: StashScene
    let highlight: SceneHighlight?
    var id: String { highlight?.id ?? scene.id }
}

private struct ReelFeed: View {
    let mode: ReelMode
    @Binding var isMuted: Bool
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.stashDestinationActive) private var destinationActive
    @Environment(\.stashToggleSidebar) private var toggleSidebar

    @State private var entries: [ReelEntry] = []
    @State private var index = 0
    @State private var total = 0
    @State private var page = 0
    @State private var randomSort = "random_\(Int.random(in: 1...99_999_999))"
    @State private var loadedRevision: Int?
    @State private var advanceAfterLoad = false
    @State private var visible = false
    @State private var hasFocus = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var counterError = false
    @State private var paused = false
    @State private var dragOffsetY: CGFloat = 0
    @State private var settlingTask: Task<Void, Never>?
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var drilldownFilter: ReelsDrilldown?

    private struct ReelsDrilldown: Identifiable {
        let id = UUID()
        let title: String
        let filter: SceneQueryFilter
        var markerTagID: String? = nil
    }

    private let api = StashAPI()
    private let pageSize = 25

    private var canPreview: Bool {
        destinationActive && mediaAllowed && visible && hasFocus && phase == .active && launchRequest == nil && drilldownFilter == nil
    }

    private func pausePreview() {
        paused = true
        advanceAfterLoad = false
    }

    private func neighborIndex(for slot: Int) -> Int? {
        guard entries.indices.contains(index) else { return nil }
        switch slot {
        case 0:
            return index
        case -1:
            return index > 0 ? index - 1 : nil
        case 1:
            if index + 1 < entries.count { return index + 1 }
            if entries.count > 1 && entries.count >= total { return 0 }
            return nil
        default:
            return nil
        }
    }

    private func commitSlide(delta: Int, pageHeight: CGFloat) {
        guard canPreview, settlingTask == nil else { return }
        if delta > 0 && neighborIndex(for: 1) == nil {
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) { dragOffsetY = 0 }
            goNext()
            return
        }
        if delta < 0 && neighborIndex(for: -1) == nil {
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) { dragOffsetY = 0 }
            return
        }
        let target: CGFloat = delta > 0 ? -pageHeight : pageHeight
        withAnimation(.easeOut(duration: 0.24)) {
            dragOffsetY = target
        }
        settlingTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if delta > 0 { goNext() } else { goPrevious() }
                dragOffsetY = 0
            }
            settlingTask = nil
        }
    }

    @ViewBuilder
    private func reelPage(_ entry: ReelEntry, position: Int, isCurrent: Bool, pageHeight: CGFloat) -> some View {
        ZStack {
            Color.black
            BoundedAsyncImage(
                url: settings.resolveStashMediaURL(entry.highlight?.marker.screenshot ?? entry.scene.paths.screenshot),
                apiKey: settings.stashAPIKey,
                aspectRatio: 16 / 9,
                contentMode: .fit
            ) {
                Color.black
            }
            .opacity(isCurrent ? 0.68 : 0.88)
            .allowsHitTesting(false)

            if isCurrent && canPreview {
                ReelPlayback(entry: entry, isMuted: isMuted, paused: $paused)
                    .id(entry.id)
            }

            VStack {
                LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 96)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 240)
            }
            .allowsHitTesting(false)

            if isCurrent {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard canPreview else { return }
                        if paused { paused = false } else { pausePreview() }
                    }

                if paused {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 68))
                        .foregroundColor(.white.opacity(0.85))
                        .allowsHitTesting(false)
                }
            }

            VStack {
                Spacer()
                HStack(alignment: .bottom, spacing: 16) {
                    details(entry)
                    Spacer(minLength: 0)
                    controls(entry.scene, displayIndex: position, pageHeight: pageHeight)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
            }
        }
        .clipped()
        .allowsHitTesting(isCurrent && settlingTask == nil)
        .accessibilityHidden(!isCurrent)
    }

    var body: some View {
        GeometryReader { geo in
            let pageH = max(geo.size.height, 1)
            ZStack {
                if entries.indices.contains(index) {
                    ZStack {
                        ForEach([-1, 0, 1], id: \.self) { slot in
                            if let pos = neighborIndex(for: slot) {
                                reelPage(entries[pos], position: pos, isCurrent: slot == 0, pageHeight: pageH)
                                    .frame(width: geo.size.width, height: pageH)
                                    .offset(y: CGFloat(slot) * pageH + dragOffsetY)
                                    .id(entries[pos].id)
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: pageH)
                    .clipped()
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 14)
                            .onChanged { value in
                                guard settlingTask == nil,
                                      value.startLocation.x >= 32,
                                      abs(value.translation.height) > abs(value.translation.width) else { return }
                                let delta = value.translation.height
                                let blocked = (delta > 0 && neighborIndex(for: -1) == nil) ||
                                              (delta < 0 && neighborIndex(for: 1) == nil)
                                let clamped = min(pageH, max(-pageH, delta))
                                dragOffsetY = blocked ? clamped * 0.22 : clamped
                            }
                            .onEnded { value in
                                guard settlingTask == nil else { return }
                                let delta = value.translation.height
                                let predicted = value.predictedEndTranslation.height
                                if value.startLocation.x < 44,
                                   value.translation.width > 40,
                                   abs(value.translation.width) > abs(delta),
                                   let toggleSidebar {
                                    dragOffsetY = 0
                                    toggleSidebar()
                                    return
                                }
                                guard value.startLocation.x >= 32,
                                      abs(delta) > abs(value.translation.width) else {
                                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                                        dragOffsetY = 0
                                    }
                                    return
                                }
                                if (delta < -pageH * 0.18 || predicted < -pageH * 0.35),
                                   neighborIndex(for: 1) != nil {
                                    commitSlide(delta: 1, pageHeight: pageH)
                                } else if (delta > pageH * 0.18 || predicted > pageH * 0.35),
                                          neighborIndex(for: -1) != nil {
                                    commitSlide(delta: -1, pageHeight: pageH)
                                } else {
                                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                                        dragOffsetY = 0
                                    }
                                    if delta < -70 && neighborIndex(for: 1) == nil { goNext() }
                                }
                            }
                    )
                } else if isLoading {
                    ProgressView().tint(SFTheme.ink)
                } else if errorMessage == nil {
                    VStack(spacing: 12) {
                        Image(systemName: mode == .markers ? "bookmark" : "film").font(.largeTitle)
                        Text(mode == .markers ? "暂无高光标记" : "暂无视频").font(.headline)
                        if mode == .markers {
                            Text("播放视频时，轻点顶栏的书签图标添加高光。")
                                .font(.subheadline).foregroundColor(SFTheme.muted)
                        }
                    }
                }

                if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage).multilineTextAlignment(.center)
                        Button("重试") { Task { await loadBatch() } }
                            .buttonStyle(.bordered)
                    }
                    .padding(18)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundColor(SFTheme.ink)
        .background(PreviewWindowObserver(hasFocus: $hasFocus))
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            settlingTask?.cancel()
            settlingTask = nil
            dragOffsetY = 0
            pausePreview()
        }
        .onChange(of: canPreview) { if !$0 { pausePreview() } }
        .onStashAudioInterruption { pausePreview() }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            guard let scene = note.object as? StashScene else { return }
            for position in entries.indices where entries[position].scene.id == scene.id {
                entries[position].scene = scene
            }
        }
        .task(id: destinationActive ? settings.mediaRevision : nil) {
            guard destinationActive, loadedRevision != settings.mediaRevision else { return }
            entries.removeAll()
            page = 0
            total = 0
            index = 0
            isLoading = false
            advanceAfterLoad = false
            await loadBatch()
        }
        .alert("未能更新计数，请稍后重试。", isPresented: $counterError) {
            Button("好", role: .cancel) {}
        }
        .playbackDestination(item: $launchRequest) { request in
            PlaybackDetailView(
                scene: request.scene, initialStartTime: request.startAt,
                initialMode: request.preferredMode, playlist: request.playlist
            )
            .environmentObject(settings)
        }
        .sheet(item: $drilldownFilter) { target in
            NavigationStack {
                Group {
                    if let tagID = target.markerTagID {
                        MarkersView(initialTagID: tagID)
                    } else {
                        LibraryView(title: target.title, initialFilter: target.filter, isRootTab: false)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { drilldownFilter = nil }
                    }
                }
            }
            .environment(\.stashToggleSidebar, nil)
            .environmentObject(settings)
        }
    }

    private func details(_ entry: ReelEntry) -> some View {
        let scene = entry.scene
        let marker = entry.highlight?.marker
        let tags = entry.highlight?.tags ?? scene.tags ?? []
        return VStack(alignment: .leading, spacing: 8) {
            if let marker {
                Label(formatTime(marker.seconds), systemImage: "bookmark.fill")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundColor(SFTheme.gold)
                Text(marker.displayTitle)
                    .font(.title3.bold())
                    .lineLimit(1)
            }
            Text(scene.displayTitle)
                .font(marker == nil ? .title3.bold() : .subheadline)
                .lineLimit(2)
            HStack(spacing: 10) {
                if let spec = scene.specBadge {
                    Text(spec)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.18), in: Capsule())
                }
                if scene.durationSeconds > 0 {
                    Text(scene.formattedDuration).font(.caption2.monospacedDigit())
                }
                if let studio = scene.studio, !studio.name.isEmpty {
                    Button {
                        drilldownFilter = ReelsDrilldown(
                            title: studio.name,
                            filter: SceneQueryFilter(studioId: studio.id, studioName: studio.name)
                        )
                    } label: {
                        Text(studio.name)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(SFTheme.gold)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            let performers = scene.performers ?? []
            if !performers.isEmpty || !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(performers) { performer in
                            Button {
                                drilldownFilter = ReelsDrilldown(
                                    title: performer.name,
                                    filter: SceneQueryFilter(performerId: performer.id, performerName: performer.name)
                                )
                            } label: {
                                Text(performer.name)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(SFTheme.lavender)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(SFTheme.lavender.opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(tags) { tag in
                            Button {
                                drilldownFilter = ReelsDrilldown(
                                    title: "#\(tag.name)",
                                    filter: SceneQueryFilter(tagId: tag.id, tagName: tag.name),
                                    markerTagID: marker == nil ? nil : tag.id
                                )
                            } label: {
                                Text("#\(tag.name)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(SFTheme.skyBlue)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(SFTheme.skyBlue.opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Button {
                launchRequest = PlaybackLaunchRequest(
                    scene: scene, startAt: entry.highlight?.startSeconds ?? 0, preferredMode: nil,
                    playlist: marker == nil ? entries.map(\.scene) : []
                )
            } label: {
                Label(marker == nil ? "播放完整版" : "从标记处播放", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(settings.accentInkColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(settings.accentColor, in: Capsule())
            }
            .padding(.top, 2)
        }
    }

    private func controls(_ scene: StashScene, displayIndex: Int, pageHeight: CGFloat) -> some View {
        VStack(spacing: 12) {
            Text("\(displayIndex + 1) / \(total)")
                .font(.caption2.monospacedDigit())
            Button { commitSlide(delta: -1, pageHeight: pageHeight) } label: { Image(systemName: "chevron.up") }
                .disabled(displayIndex == 0)
                .opacity(displayIndex == 0 ? 0.35 : 1)
                .accessibilityLabel("上一条")
            Button { commitSlide(delta: 1, pageHeight: pageHeight) } label: {
                if isLoading { ProgressView() } else { Image(systemName: "chevron.down") }
            }
            .accessibilityLabel("下一条")
            Button {
                isMuted.toggle()
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .accessibilityLabel(isMuted ? "取消静音" : "静音")
            WatchlistButton(scene: scene).labelStyle(.iconOnly)
            Button {
                Task { await incrementO(sceneID: scene.id) }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "flame.fill").foregroundColor(SFTheme.gold)
                    Text("\(scene.oCounter ?? 0)").font(.caption2.monospacedDigit().bold())
                }
            }
        }
        .buttonStyle(ReelControlStyle())
    }

    private func loadBatch() async {
        guard !isLoading else { return }
        let revision = settings.mediaRevision
        let nextPage = page + 1
        isLoading = true
        errorMessage = nil
        defer { if revision == settings.mediaRevision { isLoading = false } }
        do {
            let batch: [ReelEntry]
            let count: Int
            switch mode {
            case .scenes, .vertical:
                let result = try await api.fetchScenes(
                    baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                    page: nextPage, perPage: pageSize, sortOverride: randomSort,
                    sceneFilter: SceneQueryFilter(verticalOnly: mode == .vertical)
                )
                batch = result.scenes.map { ReelEntry(scene: $0, highlight: nil) }
                count = result.count
            case .markers:
                let result = try await api.fetchMarkers(
                    baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                    page: nextPage, perPage: pageSize, sort: randomSort
                )
                batch = result.markers.map { ReelEntry(scene: $0.scene, highlight: $0) }
                count = result.count
            case .images: return
            }
            guard !Task.isCancelled, revision == settings.mediaRevision else { return }
            loadedRevision = revision
            page = nextPage
            let existing = Set(entries.map(\.id))
            entries.append(contentsOf: batch.filter { !existing.contains($0.id) })
            total = page * pageSize >= count || batch.isEmpty ? entries.count : count
            if advanceAfterLoad, canPreview, !entries.isEmpty {
                index = (index + 1) % entries.count
                paused = false
            }
            advanceAfterLoad = false
        } catch {
            if !Task.isCancelled, revision == settings.mediaRevision { errorMessage = error.localizedDescription }
        }
    }

    private func goNext() {
        guard canPreview else { return }
        if index + 1 < entries.count {
            index += 1
            paused = false
            if index == entries.count - 3, entries.count < total {
                Task { await loadBatch() }
            }
        } else if entries.count >= total {
            index = 0
            paused = false
        } else {
            advanceAfterLoad = true
            if !isLoading { Task { await loadBatch() } }
        }
    }

    private func goPrevious() {
        guard canPreview, index > 0 else { return }
        advanceAfterLoad = false
        index -= 1
        paused = false
    }

    private func incrementO(sceneID: String) async {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        do {
            let count = try await api.incrementSceneO(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, id: sceneID
            )
            for position in entries.indices where entries[position].scene.id == sceneID {
                entries[position].scene.oCounter = count
            }
        } catch {
            if !Task.isCancelled { counterError = true }
        }
    }
}

private struct ReelControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(width: 46, height: 46)
            .background(.ultraThinMaterial, in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// A generated marker stream already begins at its marker. For the original video
// seek explicitly, and bound a point marker to a short, repeatable excerpt.
private struct ReelPlayback: View {
    let entry: ReelEntry
    let isMuted: Bool
    @Binding var paused: Bool
    @EnvironmentObject private var settings: AppSettings
    @State private var player = AVPlayer()
    @State private var item: AVPlayerItem?
    @State private var fallback = false
    @State private var failed = false
    @State private var start = CMTime.zero
    @State private var started = false
    @State private var seeking = false
    @State private var readyForDisplay = false

    var body: some View {
        ZStack {
            if failed {
                Text("预览不可用，请尝试播放原片").font(.subheadline)
            } else if let item {
                ReelsVideoSurface(player: player)
                    .opacity(readyForDisplay ? 1 : 0)
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        guard player.currentItem === item else { return }
                        if status == .failed {
                            tryFallback()
                        } else if status == .readyToPlay, !started {
                            started = true
                            if start == .zero {
                                readyForDisplay = true
                                playIfReady()
                            } else {
                                restart()
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)) { _ in
                        if player.currentItem === item { restart() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)) { _ in
                        if player.currentItem === item { tryFallback() }
                    }
                if !readyForDisplay { ProgressView().tint(SFTheme.ink) }
            }
        }
        .onAppear {
            failed = false
            fallback = false
            configure()
        }
        .onChange(of: isMuted) { muted in
            player.isMuted = muted
            if !muted { playIfReady() }
        }
        .onChange(of: paused) { paused in
            if paused { player.pause() } else { playIfReady() }
        }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
            item = nil
            readyForDisplay = false
        }
    }

    private func playIfReady() {
        guard !paused, readyForDisplay, !seeking, let item, player.currentItem === item else { return }
        if !player.isMuted {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
        player.play()
    }

    private func configure() {
        let source: String?
        if let highlight = entry.highlight {
            source = fallback ? highlight.marker.stream : entry.scene.paths.stream
        } else {
            source = fallback ? entry.scene.paths.stream : entry.scene.paths.preview
        }
        guard let url = settings.resolveStashMediaURL(source) else {
            tryFallback()
            return
        }
        let next = settings.mediaItem(for: url)
        start = .zero
        if let highlight = entry.highlight {
            if !fallback {
                guard highlight.previewEnd > highlight.startSeconds else {
                    tryFallback()
                    return
                }
                start = CMTime(seconds: highlight.startSeconds, preferredTimescale: 600)
                next.forwardPlaybackEndTime = CMTime(seconds: highlight.previewEnd, preferredTimescale: 600)
            } else if highlight.previewEnd > highlight.startSeconds {
                let duration = highlight.previewEnd - highlight.startSeconds
                next.forwardPlaybackEndTime = CMTime(seconds: duration, preferredTimescale: 600)
            }
        }
        player.isMuted = isMuted
        player.pause()
        started = false
        seeking = false
        readyForDisplay = false
        player.replaceCurrentItem(with: next)
        item = next
    }

    private func restart() {
        guard let item, !seeking else { return }
        seeking = true
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            Task { @MainActor in
                guard player.currentItem === item else { return }
                seeking = false
                guard finished else {
                    tryFallback()
                    return
                }
                readyForDisplay = true
                playIfReady()
            }
        }
    }

    private func tryFallback() {
        if fallback {
            failed = true
            player.pause()
            player.replaceCurrentItem(with: nil)
        } else {
            fallback = true
            configure()
        }
    }
}

private struct ReelsVideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.allowsPictureInPicturePlayback = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
