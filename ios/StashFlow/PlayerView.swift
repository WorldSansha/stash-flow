import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

struct PlayerView: View {
    let initialScene: StashScene
    var initialStartTime: Double = 0
    var initialMode: PlaybackMode? = nil
    var playlist: [StashScene] = []

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var vm = PlayerViewModel()
    @StateObject private var spriteManager = SpritePreviewManager()

    @State private var currentScene: StashScene
    @State private var showControls: Bool = true
    @State private var isLocked: Bool = false
    @State private var isAspectFill: Bool = false
    @State private var playbackRate: Float = 1.0
    @State private var isLongPressSpeedBoost: Bool = false
    @State private var hideControlsTask: Task<Void, Never>?

    // Gesture HUD state
    @State private var hudIcon: String?
    @State private var hudText: String?
    @State private var hudProgress: Double?
    @State private var hudDismissTask: Task<Void, Never>?
    @State private var dragMode: VerticalDragMode = .none
    @State private var dragStartValue: Float = 0.5

    // In-player Marker creation
    @State private var showAddMarkerSheet: Bool = false
    @State private var markerTimestamp: Double = 0

    private let rateOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    private enum VerticalDragMode {
        case none, brightness, volume
    }

    init(
        scene: StashScene,
        initialStartTime: Double = 0,
        initialMode: PlaybackMode? = nil,
        playlist: [StashScene] = []
    ) {
        self.initialScene = scene
        self.initialStartTime = initialStartTime
        self.initialMode = initialMode
        self.playlist = playlist
        _currentScene = State(initialValue: scene)
    }

    private var currentIndexInPlaylist: Int? {
        playlist.firstIndex(where: { $0.id == currentScene.id })
    }

    private var hasPreviousScene: Bool {
        guard let idx = currentIndexInPlaylist else { return false }
        return idx > 0
    }

    private var hasNextScene: Bool {
        guard let idx = currentIndexInPlaylist else { return false }
        return idx + 1 < playlist.count
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                VideoSurfaceView(
                    player: vm.player,
                    videoGravity: isAspectFill ? .resizeAspectFill : .resizeAspect,
                    allowsPiP: vm.mode == .original
                )
                .ignoresSafeArea()

                // Hidden MPVolumeView for smooth programmatic system volume control
                SystemVolumeBridge()
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .allowsHitTesting(false)

                // Gesture capture layer
                gestureLayer(in: geo.size)

                // Buffering / RIFE Startup Overlay
                if vm.isBuffering || vm.isStartingGateway {
                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.3)
                            .tint(.white)
                        Text(vm.statusMessage ?? "正在缓冲...")
                            .font(.callout.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65))
                            .clipShape(Capsule())
                    }
                    .allowsHitTesting(false)
                }

                // Long-press 2x Speed Indicator
                if isLongPressSpeedBoost {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill")
                            Text("2.0x 倍速播放中")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.cyan)
                        .clipShape(Capsule())
                        .padding(.top, 26)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Center Gesture HUD (Brightness / Volume / ±10s / O+1)
                if let icon = hudIcon, let text = hudText {
                    VStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundColor(.white)
                        Text(text)
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundColor(.white)
                        if let prog = hudProgress {
                            ProgressView(value: min(max(prog, 0), 1))
                                .tint(.cyan)
                                .frame(width: 120)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .background(.black.opacity(0.72))
                    .cornerRadius(14)
                    .allowsHitTesting(false)
                }

                // Error Card
                if let err = vm.errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        HStack(spacing: 12) {
                            Button("切回原画") {
                                vm.switchMode(to: .original, scene: currentScene, settings: settings)
                            }
                            .buttonStyle(.borderedProminent)
                            Button("关闭") {
                                dismissPlayer()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(24)
                    .background(.ultraThinMaterial)
                    .cornerRadius(16)
                }

                // Controls Overlay (or Lock Button Only)
                if showControls {
                    if isLocked {
                        lockedOverlay
                            .transition(.opacity)
                    } else {
                        controlsOverlay
                            .transition(.opacity)
                    }
                }
            }
        }
        .statusBarHidden(true)
        .task {
            startScene(currentScene, startAt: initialStartTime, preferredMode: initialMode)
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            hudDismissTask?.cancel()
            spriteManager.cancel()
            vm.cleanup(
                gatewayBaseURL: settings.normalizedGatewayURL,
                stashBaseURL: settings.normalizedStashURL,
                stashAPIKey: settings.stashAPIKey,
                sceneId: currentScene.id
            )
        }
        .sheet(isPresented: $showAddMarkerSheet) {
            AddMarkerSheet(
                sceneId: currentScene.id,
                seconds: markerTimestamp,
                onCreated: { newMarker in
                    var updated = currentScene
                    var existing = updated.sceneMarkers ?? []
                    existing.append(newMarker)
                    updated = StashScene(
                        id: updated.id,
                        title: updated.title,
                        date: updated.date,
                        details: updated.details,
                        rating100: updated.rating100,
                        oCounter: updated.oCounter,
                        organized: updated.organized,
                        playCount: updated.playCount,
                        resumeTime: updated.resumeTime,
                        createdAt: updated.createdAt,
                        files: updated.files,
                        paths: updated.paths,
                        studio: updated.studio,
                        performers: updated.performers,
                        tags: updated.tags,
                        sceneMarkers: existing
                    )
                    currentScene = updated
                    showHUD(icon: "bookmark.fill", text: "已添加标记 \(formatTime(newMarker.seconds))")
                }
            )
            .environmentObject(settings)
        }
    }

    // MARK: - Gesture Layer

    private func gestureLayer(in size: CGSize) -> some View {
        HStack(spacing: 0) {
            // Left zone (double tap -10s)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.jump(by: -10, scene: currentScene, settings: settings)
                    showHUD(icon: "gobackward.10", text: "-10 秒")
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }

            // Center zone (single tap toggle)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.togglePlayPause()
                    showHUD(
                        icon: vm.isPlaying ? "pause.fill" : "play.fill",
                        text: vm.isPlaying ? "已暂停" : "继续播放"
                    )
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }

            // Right zone (double tap +10s)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.jump(by: 10, scene: currentScene, settings: settings)
                    showHUD(icon: "goforward.10", text: "+10 秒")
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }
        }
        .ignoresSafeArea()
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard !isLocked, !vm.isDraggingSlider else { return }
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    if dragMode == .none {
                        guard dy > dx * 1.4 else { return }
                        if value.startLocation.x < size.width * 0.5 {
                            dragMode = .brightness
                            dragStartValue = Float(UIScreen.main.brightness)
                        } else {
                            dragMode = .volume
                            dragStartValue = AVAudioSession.sharedInstance().outputVolume
                        }
                    }

                    let delta = Float(-value.translation.height / max(220, size.height * 0.55))
                    let newVal = min(max(dragStartValue + delta, 0), 1)
                    if dragMode == .brightness {
                        UIScreen.main.brightness = CGFloat(newVal)
                        showHUD(
                            icon: newVal < 0.35 ? "sun.min.fill" : "sun.max.fill",
                            text: "亮度 \(Int((newVal * 100).rounded()))%",
                            progress: Double(newVal)
                        )
                    } else if dragMode == .volume {
                        SystemVolumeBridge.setVolume(newVal)
                        showHUD(
                            icon: newVal == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            text: "音量 \(Int((newVal * 100).rounded()))%",
                            progress: Double(newVal)
                        )
                    }
                }
                .onEnded { _ in
                    dragMode = .none
                }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard !isLocked, vm.mode == .original, vm.isPlaying else { return }
                    isLongPressSpeedBoost = true
                    vm.player.rate = 2.0
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onEnded { _ in
                    if isLongPressSpeedBoost {
                        isLongPressSpeedBoost = false
                        if vm.isPlaying {
                            vm.player.rate = playbackRate
                        }
                    }
                }
        )
    }

    // MARK: - Locked Overlay

    private var lockedOverlay: some View {
        VStack {
            Spacer()
            HStack {
                Button {
                    isLocked = false
                    scheduleAutoHide()
                } label: {
                    Label("解锁屏幕", systemImage: "lock.open.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.7))
                        .clipShape(Capsule())
                }
                .padding(.leading, 24)
                Spacer()
            }
            Spacer()
        }
    }

    // MARK: - Controls Overlay

    private var controlsOverlay: some View {
        VStack {
            // Top bar
            HStack(spacing: 12) {
                Button {
                    dismissPlayer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55))
                        .clipShape(Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(currentScene.displayTitle)
                        .font(.headline)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let telemetry = vm.telemetryLine {
                        Text(telemetry)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.green)
                    } else if let spec = currentScene.specBadge {
                        Text("原画 · \(spec)")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }

                Spacer()

                // Quick O-Counter +1
                Button {
                    Task { await quickIncrementO() }
                    scheduleAutoHide()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .foregroundColor(.orange)
                        Text("\(currentScene.oCounter ?? 0)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.55))
                    .clipShape(Capsule())
                }

                // Add Marker at current timestamp
                Button {
                    markerTimestamp = vm.currentTime
                    vm.player.pause()
                    showAddMarkerSheet = true
                } label: {
                    Image(systemName: "bookmark.fill")
                        .font(.subheadline)
                        .foregroundColor(.cyan)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.55))
                        .clipShape(Circle())
                }

                // Mode Picker
                Picker("模式", selection: Binding(
                    get: { vm.mode },
                    set: { newMode in
                        playbackRate = 1.0
                        vm.switchMode(to: newMode, scene: currentScene, settings: settings)
                        scheduleAutoHide()
                    }
                )) {
                    ForEach(PlaybackMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 270)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Center transport + side lock button
            ZStack {
                HStack {
                    Button {
                        isLocked = true
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.callout)
                            .foregroundColor(.white)
                            .frame(width: 40, height: 40)
                            .background(.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    .padding(.leading, 22)
                    Spacer()
                }

                if !vm.isStartingGateway {
                    HStack(spacing: 34) {
                        if hasPreviousScene {
                            Button {
                                switchToPlaylistOffset(-1)
                            } label: {
                                Image(systemName: "backward.end.fill")
                                    .font(.system(size: 24))
                                    .foregroundColor(.white.opacity(0.9))
                            }
                        }

                        Button {
                            vm.jump(by: -15, scene: currentScene, settings: settings)
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "gobackward.15")
                                .font(.system(size: 30))
                                .foregroundColor(.white)
                        }

                        Button {
                            vm.togglePlayPause(rate: vm.mode == .original ? playbackRate : 1.0)
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: vm.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 62))
                                .foregroundColor(.white)
                        }

                        Button {
                            vm.jump(by: 15, scene: currentScene, settings: settings)
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "goforward.15")
                                .font(.system(size: 30))
                                .foregroundColor(.white)
                        }

                        if hasNextScene {
                            Button {
                                switchToPlaylistOffset(1)
                            } label: {
                                Image(systemName: "forward.end.fill")
                                    .font(.system(size: 24))
                                    .foregroundColor(.white.opacity(0.9))
                            }
                        }
                    }
                }
            }

            Spacer()

            // Bottom Timeline + VTT Sprite Preview + Pro Tools
            VStack(spacing: 10) {
                if vm.isDraggingSlider {
                    VStack(spacing: 6) {
                        if let thumb = spriteManager.thumbnail(at: vm.sliderTime) {
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 210, height: 118)
                                .clipped()
                                .cornerRadius(10)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(Color.cyan, lineWidth: 2)
                                )
                                .shadow(color: .black.opacity(0.7), radius: 10)
                        }
                        Text(formatTime(vm.sliderTime))
                            .font(.caption.monospacedDigit().bold())
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75))
                            .clipShape(Capsule())
                    }
                    .transition(.opacity)
                }

                HStack(spacing: 12) {
                    Text(formatTime(vm.isDraggingSlider ? vm.sliderTime : vm.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white)
                        .frame(width: 64, alignment: .leading)

                    ZStack {
                        Slider(
                            value: Binding(
                                get: { vm.isDraggingSlider ? vm.sliderTime : vm.currentTime },
                                set: { newVal in
                                    vm.sliderTime = newVal
                                }
                            ),
                            in: 0...max(1.0, vm.totalDuration),
                            onEditingChanged: { editing in
                                if editing {
                                    vm.isDraggingSlider = true
                                    vm.sliderTime = vm.currentTime
                                    hideControlsTask?.cancel()
                                } else {
                                    vm.isDraggingSlider = false
                                    vm.seek(to: vm.sliderTime, scene: currentScene, settings: settings)
                                    scheduleAutoHide()
                                }
                            }
                        )
                        .tint(vm.mode == .original ? .white : .cyan)

                        // Scene Markers dots on timeline
                        if let markers = currentScene.sceneMarkers, !markers.isEmpty, vm.totalDuration > 1 {
                            GeometryReader { sliderGeo in
                                ForEach(markers) { marker in
                                    let ratio = min(max(marker.seconds / vm.totalDuration, 0), 1)
                                    Circle()
                                        .fill(Color.yellow)
                                        .frame(width: 7, height: 7)
                                        .position(x: sliderGeo.size.width * ratio, y: sliderGeo.size.height / 2)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }

                    Text(formatTime(vm.totalDuration))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 64, alignment: .trailing)
                }

                // Bottom Pro Controls Bar
                HStack(spacing: 16) {
                    // Aspect Fit / Fill
                    Button {
                        isAspectFill.toggle()
                        showHUD(
                            icon: isAspectFill ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                            text: isAspectFill ? "铺满屏幕" : "适应屏幕"
                        )
                        scheduleAutoHide()
                    } label: {
                        Label(isAspectFill ? "铺满" : "适应", systemImage: isAspectFill ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.white.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    // Playback Speed (original mode)
                    if vm.mode == .original {
                        Menu {
                            ForEach(rateOptions, id: \.self) { rate in
                                Button {
                                    playbackRate = rate
                                    if vm.isPlaying {
                                        vm.player.rate = rate
                                    }
                                    scheduleAutoHide()
                                } label: {
                                    if abs(playbackRate - rate) < 0.01 {
                                        Label(String(format: "%.2gx", rate), systemImage: "checkmark")
                                    } else {
                                        Text(String(format: "%.2gx", rate))
                                    }
                                }
                            }
                        } label: {
                            Label(String(format: "%.2gx", playbackRate), systemImage: "gauge.medium")
                                .font(.caption.weight(.medium))
                                .foregroundColor(abs(playbackRate - 1.0) > 0.01 ? .cyan : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }

                    Spacer()

                    if spriteManager.isReady {
                        Text("雪碧图预览就绪")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.55))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    // MARK: - Helpers

    private func startScene(_ scene: StashScene, startAt: Double, preferredMode: PlaybackMode?) {
        currentScene = scene
        playbackRate = 1.0
        spriteManager.load(
            vttURL: settings.resolveStashMediaURL(scene.paths.vtt),
            spriteURL: settings.resolveStashMediaURL(scene.paths.sprite),
            apiKey: settings.stashAPIKey
        )
        vm.startInitial(
            scene: scene,
            settings: settings,
            startAt: startAt,
            preferredMode: preferredMode
        )
    }

    private func switchToPlaylistOffset(_ offset: Int) {
        guard let idx = currentIndexInPlaylist else { return }
        let nextIdx = idx + offset
        guard nextIdx >= 0 && nextIdx < playlist.count else { return }
        let target = playlist[nextIdx]
        vm.cleanup(
            gatewayBaseURL: settings.normalizedGatewayURL,
            stashBaseURL: settings.normalizedStashURL,
            stashAPIKey: settings.stashAPIKey,
            sceneId: currentScene.id
        )
        let start = target.resumeProgress != nil ? (target.resumeTime ?? 0) : 0
        startScene(target, startAt: start, preferredMode: vm.mode)
        showHUD(icon: offset > 0 ? "forward.end.fill" : "backward.end.fill", text: target.displayTitle)
        scheduleAutoHide()
    }

    private func quickIncrementO() async {
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        if let count = try? await StashAPI().incrementSceneO(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: currentScene.id
        ) {
            currentScene.oCounter = count
            showHUD(icon: "flame.fill", text: "O-Counter: \(count)")
        }
    }

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHide()
        }
    }

    private func showHUD(icon: String, text: String, progress: Double? = nil) {
        hudIcon = icon
        hudText = text
        hudProgress = progress
        hudDismissTask?.cancel()
        hudDismissTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                hudIcon = nil
                hudText = nil
                hudProgress = nil
            }
        }
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, !vm.isDraggingSlider else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func dismissPlayer() {
        hideControlsTask?.cancel()
        hudDismissTask?.cancel()
        spriteManager.cancel()
        vm.cleanup(
            gatewayBaseURL: settings.normalizedGatewayURL,
            stashBaseURL: settings.normalizedStashURL,
            stashAPIKey: settings.stashAPIKey,
            sceneId: currentScene.id
        )
        dismiss()
    }
}

// MARK: - System Volume Bridge

private struct SystemVolumeBridge: UIViewRepresentable {
    static weak var slider: UISlider?

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        for subview in view.subviews {
            if let s = subview as? UISlider {
                Self.slider = s
                break
            }
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}

    static func setVolume(_ value: Float) {
        DispatchQueue.main.async {
            slider?.value = value
        }
    }
}

// MARK: - Add Marker Sheet

private struct AddMarkerSheet: View {
    let sceneId: String
    let seconds: Double
    let onCreated: (StashSceneMarker) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State private var title: String = ""
    @State private var searchText: String = ""
    @State private var tags: [StashTag] = []
    @State private var selectedTagId: String?
    @State private var isSaving: Bool = false
    @State private var errorMsg: String?

    private let api = StashAPI()

    var body: some View {
        NavigationStack {
            Form {
                Section("标记时间：\(formatTime(seconds))") {
                    TextField("标题（可选，默认使用主标签名）", text: $title)
                }

                Section("选择主标签（必选）") {
                    TextField("搜索标签...", text: $searchText)
                        .onChange(of: searchText) { _ in
                            Task { await loadTags() }
                        }

                    ForEach(tags.prefix(30)) { tag in
                        Button {
                            selectedTagId = tag.id
                        } label: {
                            HStack {
                                Image(systemName: selectedTagId == tag.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selectedTagId == tag.id ? .cyan : .secondary)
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

                if let errorMsg {
                    Section {
                        Text(errorMsg)
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("新增场景标记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        Task { await save() }
                    }
                    .disabled(selectedTagId == nil || isSaving)
                }
            }
            .task {
                await loadTags()
            }
        }
    }

    private func loadTags() async {
        if let res = try? await api.fetchTags(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            page: 1,
            perPage: 60,
            query: searchText,
            sort: .scenesCount,
            descending: true
        ) {
            tags = res.tags
        }
    }

    private func save() async {
        guard let tagId = selectedTagId else { return }
        isSaving = true
        errorMsg = nil
        do {
            let created = try await api.createSceneMarker(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                sceneId: sceneId,
                seconds: seconds,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                primaryTagId: tagId
            )
            onCreated(created)
            dismiss()
        } catch {
            errorMsg = error.localizedDescription
        }
        isSaving = false
    }
}

// MARK: - AVPlayer Surface

private struct VideoSurfaceView: UIViewControllerRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let allowsPiP: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = videoGravity
        vc.allowsPictureInPicturePlayback = allowsPiP
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.videoGravity != videoGravity {
            uiViewController.videoGravity = videoGravity
        }
        if uiViewController.allowsPictureInPicturePlayback != allowsPiP {
            uiViewController.allowsPictureInPicturePlayback = allowsPiP
        }
    }
}

// MARK: - PlayerViewModel

@MainActor
private final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()

    @Published var mode: PlaybackMode = .rife2x
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isStartingGateway: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var telemetryLine: String?

    @Published var totalDuration: Double = 1.0
    @Published var currentTime: Double = 0.0
    @Published var sliderTime: Double = 0.0
    @Published var isDraggingSlider: Bool = false

    private let gateway = RifeGatewayClient()
    private let stashAPI = StashAPI()
    private var activeSessionId: String?
    private var streamStartOffset: Double = 0.0
    private var timeObserverToken: Any?
    private var statusCancellable: AnyCancellable?
    private var rateCancellable: AnyCancellable?
    private var activeTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var sessionOpenedAt: Date = Date()
    private var hasCleanedUp: Bool = false

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        attachObservers()
    }

    private func attachObservers() {
        if timeObserverToken == nil {
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    self.currentTime = min(self.totalDuration, self.streamStartOffset + sec)
                }
            }
        }
        if rateCancellable == nil {
            rateCancellable = player.publisher(for: \.timeControlStatus)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] status in
                    guard let self else { return }
                    self.isPlaying = (status == .playing)
                    self.isBuffering = (status == .waitingToPlayAtSpecifiedRate)
                }
        }
    }

    func startInitial(
        scene: StashScene,
        settings: AppSettings,
        startAt: Double = 0.0,
        preferredMode: PlaybackMode? = nil
    ) {
        hasCleanedUp = false
        attachObservers()
        sessionOpenedAt = Date()
        totalDuration = max(1.0, scene.durationSeconds)
        let clampedStart = max(0.0, min(startAt, max(0.0, totalDuration - 2.0)))
        currentTime = clampedStart
        let initialMode = preferredMode ?? settings.defaultPlaybackMode
        mode = initialMode
        startPlayback(mode: initialMode, at: clampedStart, scene: scene, settings: settings)

        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        let sceneId = scene.id
        Task.detached { [stashAPI] in
            _ = try? await stashAPI.incrementScenePlay(baseURL: base, apiKey: key, id: sceneId)
        }
    }

    func switchMode(to newMode: PlaybackMode, scene: StashScene, settings: AppSettings) {
        guard newMode != mode else { return }
        let targetTime = currentTime
        mode = newMode
        startPlayback(mode: newMode, at: targetTime, scene: scene, settings: settings)
    }

    func seek(to target: Double, scene: StashScene, settings: AppSettings) {
        let clamped = max(0.0, min(target, max(0.0, totalDuration - 1.0)))
        currentTime = clamped
        if mode == .original {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            startPlayback(mode: mode, at: clamped, scene: scene, settings: settings)
        }
    }

    func jump(by delta: Double, scene: StashScene, settings: AppSettings) {
        seek(to: currentTime + delta, scene: scene, settings: settings)
    }

    func togglePlayPause(rate: Float = 1.0) {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.play()
            if mode == .original && abs(rate - 1.0) > 0.01 {
                player.rate = rate
            }
        }
    }

    private func startPlayback(mode: PlaybackMode, at startSec: Double, scene: StashScene, settings: AppSettings) {
        activeTask?.cancel()
        telemetryTask?.cancel()
        errorMessage = nil
        telemetryLine = nil

        let previousSession = activeSessionId
        activeSessionId = nil

        if mode == .original {
            isStartingGateway = false
            statusMessage = nil
            player.pause()

            activeTask = Task {
                if let previousSession {
                    await gateway.stopSession(baseURL: settings.normalizedGatewayURL, sessionId: previousSession)
                }
                guard !Task.isCancelled else { return }
                guard let url = settings.resolveStashMediaURL(scene.paths.stream)
                        ?? URL(string: "\(settings.normalizedStashURL)/scene/\(scene.id)/stream") else {
                    errorMessage = "无法解析原画播放地址"
                    return
                }
                streamStartOffset = 0.0
                let item = AVPlayerItem(url: url)
                observeItemErrors(item)
                player.replaceCurrentItem(with: item)
                if startSec > 0.5 {
                    await player.seek(to: CMTime(seconds: startSec, preferredTimescale: 600))
                }
                player.play()
            }
            return
        }

        // RIFE mode via Windows CUDA gateway
        isStartingGateway = true
        statusMessage = startSec > 0.5 ? "RIFE 跳帧重起流中..." : "正在启动 RIFE \(mode.multiplier)x 补帧..."
        player.pause()

        activeTask = Task {
            if let previousSession {
                await gateway.stopSession(baseURL: settings.normalizedGatewayURL, sessionId: previousSession)
            }
            guard !Task.isCancelled else { return }

            do {
                let rawStream = settings.resolveStashMediaURL(scene.paths.stream)?.absoluteString
                let res = try await gateway.startSession(
                    baseURL: settings.normalizedGatewayURL,
                    sceneId: scene.id,
                    streamUrl: rawStream,
                    startSec: startSec,
                    multiplier: mode.multiplier,
                    maxHeight: settings.rifeMaxHeight,
                    bitrateMbps: settings.rifeBitrateMbps
                )
                guard !Task.isCancelled else {
                    await gateway.stopSession(baseURL: settings.normalizedGatewayURL, sessionId: res.sessionId)
                    return
                }
                if res.duration > 0 {
                    totalDuration = max(totalDuration, res.duration)
                }
                activeSessionId = res.sessionId
                streamStartOffset = res.startSec
                currentTime = res.startSec

                guard let hlsURL = settings.resolveGatewayURL(res.hlsUrl) else {
                    throw GatewayError.invalidURL
                }
                let item = AVPlayerItem(url: hlsURL)
                item.preferredForwardBufferDuration = 4.0
                observeItemErrors(item)
                player.replaceCurrentItem(with: item)
                player.play()
                isStartingGateway = false
                statusMessage = nil

                startTelemetryLoop(
                    sessionId: res.sessionId,
                    gatewayURL: settings.normalizedGatewayURL,
                    outRes: "\(res.outHeight)p",
                    outFps: res.outFps
                )
            } catch {
                guard !Task.isCancelled else { return }
                isStartingGateway = false
                statusMessage = nil
                errorMessage = "RIFE 启动失败: \(error.localizedDescription)"
            }
        }
    }

    private func observeItemErrors(_ item: AVPlayerItem) {
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .failed {
                    self.errorMessage = item.error?.localizedDescription ?? "播放器加载流失败"
                    self.isStartingGateway = false
                }
            }
    }

    private func startTelemetryLoop(sessionId: String, gatewayURL: String, outRes: String, outFps: Double) {
        telemetryTask?.cancel()
        telemetryTask = Task {
            while !Task.isCancelled {
                if let t = try? await gateway.fetchTelemetry(baseURL: gatewayURL, sessionId: sessionId) {
                    telemetryLine = String(
                        format: "RIFE %@ · %.0ffps (实时生成 %.1f fps)",
                        outRes,
                        outFps,
                        t.avgOutFps
                    )
                    if let err = t.error, !err.isEmpty {
                        errorMessage = err
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func cleanup(
        gatewayBaseURL: String,
        stashBaseURL: String,
        stashAPIKey: String,
        sceneId: String
    ) {
        guard !hasCleanedUp else { return }
        hasCleanedUp = true

        activeTask?.cancel()
        telemetryTask?.cancel()
        statusCancellable?.cancel()
        rateCancellable?.cancel()
        rateCancellable = nil
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)

        let playedSeconds = Date().timeIntervalSince(sessionOpenedAt)
        let savedPos: Double? = {
            if currentTime >= max(0, totalDuration - 10) && totalDuration > 20 {
                return 0
            }
            return currentTime > 3 ? currentTime : nil
        }()

        if savedPos != nil || playedSeconds > 3 {
            Task.detached { [stashAPI] in
                _ = try? await stashAPI.saveSceneActivity(
                    baseURL: stashBaseURL,
                    apiKey: stashAPIKey,
                    id: sceneId,
                    resumeTime: savedPos,
                    playDuration: playedSeconds > 2 ? playedSeconds : nil
                )
            }
        }

        if let sid = activeSessionId {
            activeSessionId = nil
            Task.detached { [gateway] in
                await gateway.stopSession(baseURL: gatewayBaseURL, sessionId: sid)
            }
        }
    }
}
