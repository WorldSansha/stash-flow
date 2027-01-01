import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

enum VideoAspectMode: String, CaseIterable, Identifiable {
    case fit = "适应"
    case fill = "铺满"
    case stretch = "拉伸"

    var id: String { rawValue }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }
}

enum SleepTimerOption: Int, CaseIterable, Identifiable {
    case off = 0
    case min15 = 15
    case min30 = 30
    case min60 = 60

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "关闭"
        case .min15: return "15 分钟"
        case .min30: return "30 分钟"
        case .min60: return "60 分钟"
        }
    }
}

struct PlayerView: View {
    let initialScene: StashScene
    var initialStartTime: Double = 0
    var initialMode: PlaybackMode? = nil
    var playlist: [StashScene] = []

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var vm = PlayerViewModel()
    @StateObject private var spriteManager = SpritePreviewManager()
    @StateObject private var subtitleManager = SubtitleManager()

    @State private var currentScene: StashScene
    @State private var showControls: Bool = true
    @State private var showSettingsDrawer: Bool = false
    @State private var isLocked: Bool = false
    @State private var aspectMode: VideoAspectMode = .fit
    @State private var isMirrored: Bool = false
    @State private var rotationDegrees: Int = 0
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var playbackRate: Float = 1.0
    @State private var seekStepSeconds: Double = 10
    @State private var isLongPressSpeedBoost: Bool = false
    @State private var hideControlsTask: Task<Void, Never>?

    // A-B Loop & Loop / Auto-Next
    @State private var loopStartA: Double? = nil
    @State private var loopEndB: Double? = nil
    @State private var loopSingleScene: Bool = false
    @State private var autoPlayNext: Bool = false

    // Sleep timer
    @State private var sleepTimerOption: SleepTimerOption = .off
    @State private var sleepTimerTask: Task<Void, Never>?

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

    private let rateOptions: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]
    private let seekStepOptions: [Double] = [5, 10, 15, 30]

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

    private var isABLoopActive: Bool {
        guard let a = loopStartA, let b = loopEndB else { return false }
        return b > a + 0.5
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                VideoSurfaceView(
                    player: vm.player,
                    videoGravity: aspectMode.gravity,
                    allowsPiP: vm.mode == .original
                )
                .scaleEffect(x: (isMirrored ? -1 : 1) * zoomScale, y: zoomScale)
                .offset(panOffset)
                .rotationEffect(.degrees(Double(rotationDegrees)))
                .ignoresSafeArea()

                // Hidden MPVolumeView for smooth programmatic system volume control
                SystemVolumeBridge()
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .allowsHitTesting(false)

                // Gesture capture layer
                gestureLayer(in: geo.size)

                // Live Subtitle Overlay (works in BOTH Original & RIFE modes!)
                if let subText = subtitleManager.activeText(at: vm.currentTime) {
                    VStack {
                        Spacer()
                        Text(subText)
                            .font(.system(size: subtitleManager.fontSize.pointSize, weight: .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.68))
                            .cornerRadius(8)
                            .padding(.horizontal, 40)
                            .padding(.bottom, showControls ? 132 : 34)
                    }
                    .allowsHitTesting(false)
                }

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

                // Pinch-to-Zoom Reset Pill
                if zoomScale > 1.02 && !isLongPressSpeedBoost {
                    VStack {
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                Text(String(format: "%.1fx · 点此复位", zoomScale))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(Color.cyan)
                            .clipShape(Capsule())
                        }
                        .padding(.top, showControls ? 72 : 22)
                        Spacer()
                    }
                }

                // Center Gesture HUD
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
                    .background(.black.opacity(0.75))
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
                if showControls && !showSettingsDrawer {
                    if isLocked {
                        lockedOverlay
                            .transition(.opacity)
                    } else {
                        controlsOverlay
                            .transition(.opacity)
                    }
                }

                // Right-Side Frosted Glass Settings Drawer
                if showSettingsDrawer {
                    Color.black.opacity(0.38)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                showSettingsDrawer = false
                            }
                            scheduleAutoHide()
                        }

                    HStack {
                        Spacer()
                        settingsDrawer
                            .frame(width: min(360, geo.size.width * 0.85))
                            .transition(.move(edge: .trailing))
                    }
                }
            }
        }
        .statusBarHidden(true)
        .onChange(of: vm.currentTime) { now in
            // Enforce A-B Loop
            if let a = loopStartA, let b = loopEndB, b > a + 0.5, !vm.isDraggingSlider {
                if now >= b {
                    vm.seek(to: a, scene: currentScene, settings: settings)
                }
            }
        }
        .onChange(of: vm.didReachEndTick) { _ in
            if loopSingleScene {
                vm.seek(to: 0, scene: currentScene, settings: settings)
                vm.player.play()
                if vm.mode == .original && abs(playbackRate - 1.0) > 0.01 {
                    vm.player.rate = playbackRate
                }
            } else if autoPlayNext && hasNextScene {
                switchToPlaylistOffset(1)
            }
        }
        .task {
            startScene(currentScene, startAt: initialStartTime, preferredMode: initialMode)
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            hudDismissTask?.cancel()
            sleepTimerTask?.cancel()
            spriteManager.cancel()
            subtitleManager.cancel()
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
                    var existing = currentScene.sceneMarkers ?? []
                    existing.append(newMarker)
                    currentScene = StashScene(
                        id: currentScene.id,
                        title: currentScene.title,
                        date: currentScene.date,
                        details: currentScene.details,
                        rating100: currentScene.rating100,
                        oCounter: currentScene.oCounter,
                        organized: currentScene.organized,
                        playCount: currentScene.playCount,
                        resumeTime: currentScene.resumeTime,
                        createdAt: currentScene.createdAt,
                        files: currentScene.files,
                        paths: currentScene.paths,
                        studio: currentScene.studio,
                        performers: currentScene.performers,
                        tags: currentScene.tags,
                        sceneMarkers: existing,
                        captions: currentScene.captions
                    )
                    showHUD(icon: "bookmark.fill", text: "已添加标记 \(formatTime(newMarker.seconds))")
                }
            )
            .environmentObject(settings)
        }
    }

    // MARK: - Gesture Layer

    private func gestureLayer(in size: CGSize) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.jump(by: -seekStepSeconds, scene: currentScene, settings: settings)
                    showHUD(icon: "gobackward", text: "-\(Int(seekStepSeconds)) 秒")
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.togglePlayPause(rate: vm.mode == .original ? playbackRate : 1.0)
                    showHUD(
                        icon: vm.isPlaying ? "pause.fill" : "play.fill",
                        text: vm.isPlaying ? "已暂停" : "继续播放"
                    )
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isLocked else { return }
                    vm.jump(by: seekStepSeconds, scene: currentScene, settings: settings)
                    showHUD(icon: "goforward", text: "+\(Int(seekStepSeconds)) 秒")
                }
                .onTapGesture(count: 1) {
                    toggleControlsVisibility()
                }
        }
        .ignoresSafeArea()
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    guard !isLocked, !showSettingsDrawer else { return }
                    let proposed = min(max(lastZoomScale * value, 1.0), 4.0)
                    zoomScale = proposed
                    if proposed <= 1.01 {
                        panOffset = .zero
                        lastPanOffset = .zero
                    }
                }
                .onEnded { _ in
                    lastZoomScale = zoomScale
                    if zoomScale <= 1.02 {
                        withAnimation(.easeOut(duration: 0.2)) {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                            panOffset = .zero
                            lastPanOffset = .zero
                        }
                    }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { value in
                    guard !isLocked, !vm.isDraggingSlider, !showSettingsDrawer else { return }
                    // When zoomed in, single-finger drag pans the video
                    if zoomScale > 1.05 {
                        panOffset = CGSize(
                            width: lastPanOffset.width + value.translation.width,
                            height: lastPanOffset.height + value.translation.height
                        )
                        return
                    }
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
                    if zoomScale > 1.05 {
                        lastPanOffset = panOffset
                    }
                    dragMode = .none
                }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard !isLocked, !showSettingsDrawer, vm.mode == .original, vm.isPlaying else { return }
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

    // MARK: - Main Controls Overlay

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

                // Add Marker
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

                // Subtle active RIFE badge (only shown when interpolation is active)
                if vm.mode != .original {
                    Button {
                        hideControlsTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showSettingsDrawer = true
                        }
                    } label: {
                        Text(vm.mode.title)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.cyan)
                            .clipShape(Capsule())
                    }
                }

                // Settings Drawer Toggle
                Button {
                    hideControlsTask?.cancel()
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showSettingsDrawer = true
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55))
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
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
                    HStack(spacing: 32) {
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
                            vm.jump(by: -seekStepSeconds, scene: currentScene, settings: settings)
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "gobackward")
                                .font(.system(size: 28))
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
                            vm.jump(by: seekStepSeconds, scene: currentScene, settings: settings)
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "goforward")
                                .font(.system(size: 28))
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
                        // A-B Loop Range Highlight
                        if let a = loopStartA, vm.totalDuration > 1 {
                            GeometryReader { sliderGeo in
                                let startX = sliderGeo.size.width * min(max(a / vm.totalDuration, 0), 1)
                                if let b = loopEndB, b > a {
                                    let endX = sliderGeo.size.width * min(max(b / vm.totalDuration, 0), 1)
                                    Capsule()
                                        .fill(Color.cyan.opacity(0.75))
                                        .frame(width: max(4, endX - startX), height: 6)
                                        .position(x: (startX + endX) / 2, y: sliderGeo.size.height / 2)
                                } else {
                                    Circle()
                                        .fill(Color.cyan)
                                        .frame(width: 10, height: 10)
                                        .position(x: startX, y: sliderGeo.size.height / 2)
                                }
                            }
                            .allowsHitTesting(false)
                        }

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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        // Quick A-B Loop Button
                        Button {
                            handleQuickABTap()
                            scheduleAutoHide()
                        } label: {
                            let labelText: String = {
                                if let a = loopStartA, let b = loopEndB {
                                    return "A-B \(formatTime(a))-\(formatTime(b))"
                                } else if let a = loopStartA {
                                    return "A \(formatTime(a)) · 点设B"
                                }
                                return "A-B 循环"
                            }()
                            Label(labelText, systemImage: "repeat")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(loopStartA != nil ? .black : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(loopStartA != nil ? Color.cyan : Color.white.opacity(0.15))
                                .clipShape(Capsule())
                        }

                        // Quick Subtitle Menu (if tracks exist)
                        if !subtitleManager.availableTracks.isEmpty {
                            Menu {
                                Button {
                                    subtitleManager.selectTrack(nil, scene: currentScene, settings: settings)
                                } label: {
                                    if subtitleManager.selectedTrackId == nil {
                                        Label("关闭字幕", systemImage: "checkmark")
                                    } else {
                                        Text("关闭字幕")
                                    }
                                }
                                ForEach(subtitleManager.availableTracks) { track in
                                    Button {
                                        subtitleManager.selectTrack(track, scene: currentScene, settings: settings)
                                    } label: {
                                        if subtitleManager.selectedTrackId == track.id {
                                            Label(track.displayLabel, systemImage: "checkmark")
                                        } else {
                                            Text(track.displayLabel)
                                        }
                                    }
                                }
                            } label: {
                                Label(
                                    subtitleManager.selectedTrackId == nil ? "字幕关" : "字幕开",
                                    systemImage: subtitleManager.selectedTrackId == nil ? "captions.bubble" : "captions.bubble.fill"
                                )
                                .font(.caption.weight(.medium))
                                .foregroundColor(subtitleManager.selectedTrackId != nil ? .cyan : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.15))
                                .clipShape(Capsule())
                            }
                        }

                        // Aspect Mode Cycle
                        Button {
                            let all = VideoAspectMode.allCases
                            if let idx = all.firstIndex(of: aspectMode) {
                                aspectMode = all[(idx + 1) % all.count]
                            }
                            showHUD(icon: "aspectratio", text: "画面：\(aspectMode.rawValue)")
                            scheduleAutoHide()
                        } label: {
                            Label(aspectMode.rawValue, systemImage: "aspectratio")
                                .font(.caption.weight(.medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.15))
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
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(.white.opacity(0.15))
                                    .clipShape(Capsule())
                            }

                            // Frame step when paused
                            if !vm.isPlaying {
                                Button {
                                    vm.player.currentItem?.step(byCount: -1)
                                    scheduleAutoHide()
                                } label: {
                                    Label("-1帧", systemImage: "backward.frame")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.white.opacity(0.15))
                                        .clipShape(Capsule())
                                }

                                Button {
                                    vm.player.currentItem?.step(byCount: 1)
                                    scheduleAutoHide()
                                } label: {
                                    Label("+1帧", systemImage: "forward.frame")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.white.opacity(0.15))
                                        .clipShape(Capsule())
                                }
                            }
                        }

                        // Single Loop Toggle
                        Button {
                            loopSingleScene.toggle()
                            showHUD(
                                icon: "repeat.1",
                                text: loopSingleScene ? "单集循环已开启" : "单集循环已关闭"
                            )
                            scheduleAutoHide()
                        } label: {
                            Label("单集循环", systemImage: "repeat.1")
                                .font(.caption.weight(.medium))
                                .foregroundColor(loopSingleScene ? .cyan : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    // MARK: - Right-Side Frosted Glass Settings Drawer

    private var settingsDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("播放器设置")
                    .font(.headline)
                    .foregroundColor(.white)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showSettingsDrawer = false
                    }
                    scheduleAutoHide()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)

            Divider().background(Color.white.opacity(0.12))

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 0. Frame Interpolation (RIFE) Section
                    drawerSection("画面补帧 (RIFE)") {
                        Picker("补帧模式", selection: Binding(
                            get: { vm.mode },
                            set: { newMode in
                                playbackRate = 1.0
                                vm.switchMode(to: newMode, scene: currentScene, settings: settings)
                            }
                        )) {
                            ForEach(PlaybackMode.allCases) { m in
                                Text(m.title).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)

                        if let telemetry = vm.telemetryLine {
                            Text(telemetry)
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.green)
                        } else {
                            Text("开启后由局域网电脑进行实时光流插帧推流")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    // 1. Subtitles Section
                    drawerSection("字幕设置") {
                        if subtitleManager.availableTracks.isEmpty {
                            Text("该视频暂无外挂字幕轨道（支持 Stash .vtt / .srt 字幕）")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Picker("字幕轨道", selection: Binding(
                                get: { subtitleManager.selectedTrackId ?? "" },
                                set: { newId in
                                    let track = subtitleManager.availableTracks.first(where: { $0.id == newId })
                                    subtitleManager.selectTrack(track, scene: currentScene, settings: settings)
                                }
                            )) {
                                Text("关闭").tag("")
                                ForEach(subtitleManager.availableTracks) { t in
                                    Text(t.displayLabel).tag(t.id)
                                }
                            }
                            .pickerStyle(.menu)

                            Picker("字幕大小", selection: $subtitleManager.fontSize) {
                                ForEach(SubtitleFontSize.allCases) { sz in
                                    Text(sz.rawValue).tag(sz)
                                }
                            }
                            .pickerStyle(.segmented)

                            HStack {
                                Text("字幕延迟")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button("-0.5s") { subtitleManager.timeOffset -= 0.5 }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                Text(String(format: "%+.1fs", subtitleManager.timeOffset))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 48)
                                Button("+0.5s") { subtitleManager.timeOffset += 0.5 }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }

                    // 2. A-B Loop Section
                    drawerSection("A-B 区间循环") {
                        HStack(spacing: 8) {
                            Button("设 A 点") {
                                loopStartA = vm.currentTime
                                if let b = loopEndB, b <= vm.currentTime { loopEndB = nil }
                            }
                            .buttonStyle(.bordered)
                            .tint(.cyan)

                            Button("设 B 点") {
                                if let a = loopStartA, vm.currentTime > a + 0.5 {
                                    loopEndB = vm.currentTime
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(.cyan)
                            .disabled(loopStartA == nil)

                            Button("清除") {
                                loopStartA = nil
                                loopEndB = nil
                            }
                            .buttonStyle(.bordered)
                            .tint(.orange)
                            .disabled(loopStartA == nil && loopEndB == nil)
                        }
                        if let a = loopStartA {
                            Text("A: \(formatTime(a))   B: \(loopEndB.map(formatTime) ?? "未设置")")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.cyan)
                        }
                    }

                    // 3. Video Display Section
                    drawerSection("画面显示") {
                        Picker("画面比例", selection: $aspectMode) {
                            ForEach(VideoAspectMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle("水平镜像翻转", isOn: $isMirrored)
                            .tint(.cyan)

                        HStack {
                            Text("画面旋转")
                                .font(.subheadline)
                            Spacer()
                            Picker("旋转", selection: $rotationDegrees) {
                                Text("0°").tag(0)
                                Text("90°").tag(90)
                                Text("180°").tag(180)
                                Text("270°").tag(270)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 185)
                        }
                    }

                    // 4. Playback & Timer Section
                    drawerSection("播放与定时") {
                        HStack {
                            Text("快进/快退步长")
                                .font(.subheadline)
                            Spacer()
                            Picker("步长", selection: $seekStepSeconds) {
                                ForEach(seekStepOptions, id: \.self) { s in
                                    Text("\(Int(s))s").tag(s)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 175)
                        }

                        Toggle("单集循环播放", isOn: $loopSingleScene)
                            .tint(.cyan)

                        if !playlist.isEmpty {
                            Toggle("播完自动播放下一部", isOn: $autoPlayNext)
                                .tint(.cyan)
                        }

                        HStack {
                            Text("睡眠定时暂停")
                                .font(.subheadline)
                            Spacer()
                            Picker("定时", selection: $sleepTimerOption) {
                                ForEach(SleepTimerOption.allCases) { opt in
                                    Text(opt.label).tag(opt)
                                }
                            }
                            .pickerStyle(.menu)
                            .onChange(of: sleepTimerOption) { newOpt in
                                configureSleepTimer(newOpt)
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
        .background(.ultraThinMaterial)
        .ignoresSafeArea(edges: .vertical)
    }

    private func drawerSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundColor(.cyan)
                .textCase(.uppercase)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.32))
            .cornerRadius(12)
        }
    }

    // MARK: - Helpers

    private func handleQuickABTap() {
        if loopStartA == nil {
            loopStartA = vm.currentTime
            loopEndB = nil
            showHUD(icon: "repeat", text: "已设 A 点 \(formatTime(vm.currentTime))")
        } else if loopEndB == nil {
            if let a = loopStartA, vm.currentTime > a + 0.5 {
                loopEndB = vm.currentTime
                showHUD(icon: "repeat", text: "A-B 循环已开启")
            } else {
                showHUD(icon: "exclamationmark.circle", text: "B 点需晚于 A 点")
            }
        } else {
            loopStartA = nil
            loopEndB = nil
            showHUD(icon: "repeat", text: "A-B 循环已关闭")
        }
    }

    private func configureSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        guard option != .off else { return }
        let seconds = UInt64(option.rawValue) * 60 * 1_000_000_000
        showHUD(icon: "moon.zzz.fill", text: "\(option.label)后自动暂停")
        sleepTimerTask = Task {
            try? await Task.sleep(nanoseconds: seconds)
            guard !Task.isCancelled else { return }
            vm.player.pause()
            sleepTimerOption = .off
            showHUD(icon: "moon.zzz.fill", text: "睡眠定时已暂停播放")
        }
    }

    private func startScene(_ scene: StashScene, startAt: Double, preferredMode: PlaybackMode?) {
        currentScene = scene
        playbackRate = 1.0
        loopStartA = nil
        loopEndB = nil
        spriteManager.load(
            vttURL: settings.resolveStashMediaURL(scene.paths.vtt),
            spriteURL: settings.resolveStashMediaURL(scene.paths.sprite),
            apiKey: settings.stashAPIKey
        )
        subtitleManager.configure(for: scene, settings: settings)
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
            guard !Task.isCancelled, !vm.isDraggingSlider, !showSettingsDrawer else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func dismissPlayer() {
        hideControlsTask?.cancel()
        hudDismissTask?.cancel()
        sleepTimerTask?.cancel()
        spriteManager.cancel()
        subtitleManager.cancel()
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
    @Published var didReachEndTick: Int = 0

    private let gateway = RifeGatewayClient()
    private let stashAPI = StashAPI()
    private var activeSessionId: String?
    private var streamStartOffset: Double = 0.0
    private var timeObserverToken: Any?
    private var statusCancellable: AnyCancellable?
    private var rateCancellable: AnyCancellable?
    private var endObserver: NSObjectProtocol?
    private var activeTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var activityReportTask: Task<Void, Never>?
    private var unreportedPlaySeconds: Double = 0.0
    private var lastPlayTickAt: Date?
    private var trackingSceneId: String?
    private var trackingStashBaseURL: String?
    private var trackingStashAPIKey: String?
    private var hasCleanedUp: Bool = false

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        attachObservers()
    }

    private func attachObservers() {
        if timeObserverToken == nil {
            let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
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
                    let nowPlaying = (status == .playing)
                    if nowPlaying && !self.isPlaying {
                        self.lastPlayTickAt = Date()
                    } else if !nowPlaying && self.isPlaying {
                        if let tick = self.lastPlayTickAt {
                            self.unreportedPlaySeconds += max(0, Date().timeIntervalSince(tick))
                            self.lastPlayTickAt = nil
                        }
                    }
                    self.isPlaying = nowPlaying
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
        unreportedPlaySeconds = 0.0
        lastPlayTickAt = nil
        trackingSceneId = scene.id
        trackingStashBaseURL = settings.normalizedStashURL
        trackingStashAPIKey = settings.stashAPIKey
        totalDuration = max(1.0, scene.durationSeconds)
        let clampedStart = max(0.0, min(startAt, max(0.0, totalDuration - 2.0)))
        currentTime = clampedStart
        let initialMode = preferredMode ?? settings.defaultPlaybackMode
        mode = initialMode
        startPlayback(mode: initialMode, at: clampedStart, scene: scene, settings: settings)
        startActivityReportLoop()

        let base = settings.normalizedStashURL
        let key = settings.stashAPIKey
        let sceneId = scene.id
        Task.detached { [stashAPI] in
            _ = try? await stashAPI.incrementScenePlay(baseURL: base, apiKey: key, id: sceneId)
        }
    }

    private func flushPlaySeconds(keepRunning: Bool) {
        if let tick = lastPlayTickAt {
            unreportedPlaySeconds += max(0, Date().timeIntervalSince(tick))
            lastPlayTickAt = keepRunning ? Date() : nil
        }
    }

    private func startActivityReportLoop() {
        activityReportTask?.cancel()
        activityReportTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self else { break }
                self.reportActivity(isFinal: false)
            }
        }
    }

    private func reportActivity(
        isFinal: Bool,
        overrideBaseURL: String? = nil,
        overrideAPIKey: String? = nil,
        overrideSceneId: String? = nil
    ) {
        flushPlaySeconds(keepRunning: !isFinal && isPlaying)

        let delta = unreportedPlaySeconds
        let baseURL = overrideBaseURL ?? trackingStashBaseURL
        let apiKey = overrideAPIKey ?? trackingStashAPIKey
        let sceneId = overrideSceneId ?? trackingSceneId
        guard let baseURL, let apiKey, let sceneId else { return }

        let savedPos: Double? = {
            if currentTime >= max(0, totalDuration - 10) && totalDuration > 20 {
                return 0
            }
            return currentTime > 3 ? currentTime : nil
        }()

        // Periodic tick: only send when there is meaningful playback duration
        if !isFinal && delta < 2.0 {
            return
        }
        // Final tick: skip if neither position nor duration is worth saving
        if isFinal && savedPos == nil && delta < 1.0 {
            return
        }

        let durationToSend: Double? = delta >= 1.0 ? delta : nil
        if durationToSend != nil {
            unreportedPlaySeconds = 0.0
        }

        Task.detached { [stashAPI] in
            _ = try? await stashAPI.saveSceneActivity(
                baseURL: baseURL,
                apiKey: apiKey,
                id: sceneId,
                resumeTime: savedPos,
                playDuration: durationToSend
            )
        }
    }

    func switchMode(to newMode: PlaybackMode, scene: StashScene, settings: AppSettings) {
        guard newMode != mode else { return }
        let targetTime = currentTime
        mode = newMode
        startPlayback(mode: newMode, at: targetTime, scene: scene, settings: settings)
    }

    func seek(to target: Double, scene: StashScene, settings: AppSettings) {
        let clamped = max(0.0, min(target, max(0.0, totalDuration - 0.5)))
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
        removeEndObserver()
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
                observeItem(item)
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
                    bitrateMbps: settings.rifeBitrateMbps,
                    enhance: settings.rifeEnhanceMode.rawValue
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
                observeItem(item)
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

    private func observeItem(_ item: AVPlayerItem) {
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .failed {
                    self.errorMessage = item.error?.localizedDescription ?? "播放器加载流失败"
                    self.isStartingGateway = false
                }
            }
        removeEndObserver()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.didReachEndTick += 1
            }
        }
    }

    private func removeEndObserver() {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
    }

    private func startTelemetryLoop(sessionId: String, gatewayURL: String, outRes: String, outFps: Double) {
        telemetryTask?.cancel()
        telemetryTask = Task {
            while !Task.isCancelled {
                if let t = try? await gateway.fetchTelemetry(baseURL: gatewayURL, sessionId: sessionId) {
                    let fxSuffix: String = {
                        if let label = t.enhanceLabel, !label.isEmpty {
                            return " · \(label)"
                        }
                        return ""
                    }()
                    telemetryLine = String(
                        format: "RIFE %@ · %.0ffps%@ (实时生成 %.1f fps)",
                        outRes,
                        outFps,
                        fxSuffix,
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
        activityReportTask?.cancel()
        activityReportTask = nil

        reportActivity(
            isFinal: true,
            overrideBaseURL: stashBaseURL,
            overrideAPIKey: stashAPIKey,
            overrideSceneId: sceneId
        )

        statusCancellable?.cancel()
        rateCancellable?.cancel()
        rateCancellable = nil
        removeEndObserver()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)

        if let sid = activeSessionId {
            activeSessionId = nil
            Task.detached { [gateway] in
                await gateway.stopSession(baseURL: gatewayBaseURL, sessionId: sid)
            }
        }
    }
}
