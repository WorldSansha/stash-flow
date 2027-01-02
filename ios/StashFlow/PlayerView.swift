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

struct DetailPlayerPresentation {
    let scene: Binding<StashScene>
    let expanded: Binding<Bool>
    let markerJump: PlaybackLaunchRequest?
    let capture: (Double) -> Void
    let close: (Double?) -> Void
}

struct PlayerView: View {
    private let presentation: DetailPlayerPresentation?
    @EnvironmentObject private var watchlist: WatchlistStore
    @Binding private var expanded: Bool
    var initialStartTime: Double = 0
    var initialMode: PlaybackMode? = nil
    @State private var playlist: [StashScene]
    var localFileURL: URL? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var vm: PlayerViewModel
    @StateObject private var pip = PlayerPictureInPicture()
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @State private var sleepDeadline: Date?
    @Environment(\.scenePhase) private var phase
    @AppStorage("privacyLockEnabled") private var privacyLockEnabled = false
    private let continuingPlayback: Bool
    @StateObject private var spriteManager = SpritePreviewManager()
    @StateObject private var subtitleManager = SubtitleManager()

    @Binding private var currentScene: StashScene
    @State private var showControls: Bool = true
    @State private var showSettingsDrawer: Bool = false
    @State private var showQueueDrawer: Bool = false
    @State private var isMuted = false
    @State private var isLocked: Bool = false
    @State private var aspectMode: VideoAspectMode = .fit
    @State private var isMirrored: Bool = false
    @State private var rotationDegrees: Int = 0
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var pinchStart: CGPoint?
    @State private var gestureGeneration = 0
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
    @State private var dragMode = PlayerGestureMath.DragMode.undecided
    @State private var dragStartValue: Float = 0.5
    @State private var horizontalSeekStart: Double = 0
    @State private var horizontalSeekTarget: Double = 0
    @State private var isHorizontalSeeking: Bool = false

    // In-player Marker creation
    @State private var showAddMarkerSheet: Bool = false
    @State private var markerTimestamp: Double = 0

    private let rateOptions: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]
    private let seekStepOptions: [Double] = [5, 10, 15, 30]

    init(
        scene: StashScene,
        initialStartTime: Double = 0,
        initialMode: PlaybackMode? = nil,
        playlist: [StashScene] = [],
        autoPlayNext: Bool = false,
        continuing player: PlayerViewModel? = nil,
        localFileURL: URL? = nil,
        presentation: DetailPlayerPresentation? = nil
    ) {
        _vm = StateObject(wrappedValue: player ?? PlayerViewModel())
        continuingPlayback = player != nil
        self.presentation = presentation
        _expanded = presentation?.expanded ?? .constant(true)
        self.initialStartTime = initialStartTime
        self.initialMode = initialMode
        _playlist = State(initialValue: playlist)
        self.localFileURL = localFileURL
        _currentScene = presentation?.scene ?? .constant(scene)
        _autoPlayNext = State(initialValue: autoPlayNext)
    }

    private var isOfflineMode: Bool { localFileURL != nil }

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

    private var access: PlaybackAccess {
        PlaybackAccess(foreground: phase == .active, allowed: mediaAllowed, pictureInPicture: pip.active,
                       protectedPlayer: privacyLockEnabled || isOfflineMode, original: !vm.effects.usesGateway,
                       background: phase == .background)
    }

    private var isABLoopActive: Bool {
        guard let a = loopStartA, let b = loopEndB else { return false }
        return b > a + 0.5
    }

    private var picture: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                let turned = rotationDegrees % 180 != 0
                FullPlayerSurface(player: vm.player, gravity: aspectMode.gravity, pip: pip)
                .frame(width: turned ? geo.size.height : geo.size.width,
                       height: turned ? geo.size.width : geo.size.height)
                .scaleEffect(x: (isMirrored ? -1 : 1) * zoomScale, y: zoomScale)
                .rotationEffect(.degrees(Double(rotationDegrees)))
                .offset(panOffset)
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(false)

                // Hidden MPVolumeView for smooth programmatic system volume control
                SystemVolumeBridge()
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .allowsHitTesting(false)

                // Gesture capture layer
                gestureLayer(in: geo.size)

                // Live subtitles for direct and gateway playback.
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
                            .padding(.bottom, expanded ? (showControls ? 132 : 34) : 56)
                    }
                    .allowsHitTesting(false)
                }

                // Instant Backdrop Cover while initial stream is loading (no blank black wait)
                if !vm.hasStartedPlaying {
                    CachedAsyncImage(
                        url: settings.resolveStashMediaURL(currentScene.paths.screenshot),
                        apiKey: settings.stashAPIKey,
                        contentMode: .fit
                    ) {
                        Color.black
                    }
                    .opacity(0.45)
                    .blur(radius: 6)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                // Buffering / gateway startup overlay
                if expanded && (vm.isBuffering || vm.isStartingGateway || !vm.hasStartedPlaying) && !vm.waitingForPlay && vm.errorMessage == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.3)
                            .tint(.white)
                        Text(vm.statusMessage ?? (vm.hasStartedPlaying ? "正在缓冲..." : "正在加载视频..."))
                            .font(.callout.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65))
                            .clipShape(Capsule())
                    }
                    .offset(y: expanded && showControls && !isLocked ? -78 : 0)
                    .allowsHitTesting(false)
                }

                // Horizontal Swipe Seek HUD (with live VTT Sprite Preview!)
                if isHorizontalSeeking {
                    let delta = horizontalSeekTarget - horizontalSeekStart
                    let sign = delta >= 0 ? "+" : "-"
                    VStack(spacing: 10) {
                        if (expanded || geo.size.height >= 340), let thumb = spriteManager.thumbnail(at: horizontalSeekTarget) {
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 224, height: 126)
                                .clipped()
                                .cornerRadius(10)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(Color.white.opacity(0.35), lineWidth: 1.5)
                                )
                        }
                        HStack(spacing: 8) {
                            Text(formatTime(horizontalSeekTarget))
                                .font(.title3.monospacedDigit().bold())
                                .foregroundColor(.white)
                            Text("/ \(formatTime(vm.totalDuration))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundColor(.white.opacity(0.65))
                            Text("(\(sign)\(formatTime(abs(delta))))")
                                .font(.subheadline.monospacedDigit().bold())
                                .foregroundColor(SFTheme.skyBlue)
                        }
                        ProgressView(value: min(max(horizontalSeekTarget / max(1, vm.totalDuration), 0), 1))
                            .tint(.white)
                            .frame(width: 210)
                    }
                    .padding(16)
                    .background(.black.opacity(0.78))
                    .background(.ultraThinMaterial)
                    .cornerRadius(16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .allowsHitTesting(false)
                    .zIndex(10)
                }

                // Long-press 2x Speed Indicator
                if isLongPressSpeedBoost {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill")
                            Text("2.0x 倍速播放中")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundColor(settings.accentInkColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(settings.accentColor)
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                        .padding(.top, 26)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Pinch-to-Zoom Reset Pill
                if zoomScale > 1.02 && !isLongPressSpeedBoost && !isLocked && !gestureBlocked {
                    VStack {
                        Button {
                            resetTransientGestures()
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                resetZoom()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                Text(String(format: "%.1fx · 点此复位", zoomScale))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                            }
                            .foregroundColor(settings.accentInkColor)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(settings.accentColor)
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
                                .tint(settings.accentColor)
                                .frame(width: 120)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .background(Color(white: 0.14).opacity(0.75))
                    .background(.ultraThinMaterial)
                    .cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(SFTheme.topLitBorder, lineWidth: 1))
                    .allowsHitTesting(false)
                    .zIndex(10)
                }

                // Error Card
                if let err = vm.errorMessage, !showSettingsDrawer {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        HStack(spacing: 10) {
                            if vm.effects.usesGateway {
                                Button("切回原画") {
                                    vm.switchEffects(to: .direct, scene: currentScene, settings: settings)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            Button("播放器设置") {
                                openPlayerSettings()
                            }
                            .buttonStyle(.bordered)
                            Button("重试") {
                                vm.togglePlayPause(rate: playbackRate, scene: currentScene, settings: settings)
                            }
                            .buttonStyle(.bordered)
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
                if !expanded, let presentation {
                    InlinePlayerControls(
                        player: vm, scene: currentScene, rate: playbackRate,
                        showBar: showControls || vm.errorMessage != nil, info: playbackInfo, progress: progressControls,
                        scheduleAutoHide: scheduleAutoHide, openSettings: openPlayerSettings,
                        expand: { expanded = true }, close: dismissPlayer,
                        capture: isOfflineMode ? nil : presentation.capture, isMuted: $isMuted
                    )
                } else if expanded && (showControls || vm.errorMessage != nil) && !showSettingsDrawer && !showQueueDrawer {
                    if isLocked {
                        lockedOverlay
                            .transition(.opacity)
                    } else {
                        controlsOverlay(width: geo.size.width)
                            .transition(.opacity)
                        if vm.errorMessage == nil {
                            transport(width: geo.size.width)
                                .offset(x: (geo.safeAreaInsets.trailing - geo.safeAreaInsets.leading) / 2,
                                        y: (geo.safeAreaInsets.bottom - geo.safeAreaInsets.top) / 2)
                                .transition(.opacity)
                        }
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

                // Right-Side Frosted Glass Queue Drawer
                if showQueueDrawer {
                    Color.black.opacity(0.38)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                showQueueDrawer = false
                            }
                            scheduleAutoHide()
                        }

                    HStack {
                        Spacer()
                        queueDrawer
                            .frame(width: min(360, geo.size.width * 0.85))
                            .transition(.move(edge: .trailing))
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            if presentation != nil {
                ExpandablePlayerStage(
                    expanded: expanded,
                    content: picture.environmentObject(settings).environmentObject(watchlist)
                        .preferredColorScheme(.dark)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
                if spriteManager.isReady {
                    let times = spriteManager.sampleTimes(duration: vm.totalDuration)
                    InlinePlayerTimeline(player: vm, scene: currentScene, sprites: spriteManager,
                                         times: times, active: times.lastIndex { $0 <= vm.currentTime })
                        .equatable()
                }
            } else {
                picture
            }
        }
        .statusBarHidden(expanded)
        .onChange(of: expanded) { full in
            resetTransientGestures()
            isMuted = vm.player.isMuted
            withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
            if !full {
                pip.stop()
                hudDismissTask?.cancel()
                hudIcon = nil
                hudText = nil
                resetZoom()
            }
            scheduleAutoHide()
        }
        .onChange(of: presentation?.markerJump?.id) { _ in
            guard let jump = presentation?.markerJump, jump.scene.id == currentScene.id else { return }
            loopStartA = nil
            loopEndB = nil
            vm.seek(to: jump.startAt, scene: currentScene, settings: settings)
            if !vm.wantsPlayback {
                vm.togglePlayPause(rate: playbackRate, scene: currentScene, settings: settings)
            }
        }
        .onChange(of: access) { next in updatePlaybackAccess(next) }
        .onChange(of: pip.failure) { failure in
            if let failure {
                showHUD(icon: "exclamationmark.circle", text: failure)
                pip.failure = nil
            }
        }
        .onChange(of: vm.isPlaying) { playing in
            if playing && !access.canPlay { vm.pauseForInterruption() }
            else if !playing { withAnimation(.easeInOut(duration: 0.2)) { showControls = true } }
            else { scheduleAutoHide() }
        }
        .onChange(of: vm.currentTime) { now in
            // Enforce A-B Loop
            if let a = loopStartA, let b = loopEndB, b > a + 0.5, !vm.isDraggingSlider {
                if now >= b && vm.wantsPlayback {
                    vm.seek(to: a, scene: currentScene, settings: settings)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let fresh = note.object as? StashScene,
               let index = playlist.firstIndex(where: { $0.id == fresh.id }) {
                playlist[index] = fresh
            }
        }
        .onChange(of: loopSingleScene) { if $0 { autoPlayNext = false } }
        .onChange(of: autoPlayNext) { if $0 { loopSingleScene = false } }
        .onChange(of: vm.didReachEndTick) { _ in
            if !expanded { showControls = true }
            guard access.canPlay, vm.wantsPlayback else { return }
            if loopSingleScene {
                vm.seek(to: 0, scene: currentScene, settings: settings)
                if !vm.effects.usesGateway { vm.playWhenReady(rate: playbackRate) }
            } else if autoPlayNext && hasNextScene && !showAddMarkerSheet {
                switchToPlaylistOffset(1)
            }
        }
        .task {
            updatePlaybackAccess(access)
            if let localFileURL {
                vm.startLocalFile(url: localFileURL, startAt: initialStartTime > 0 ? initialStartTime : nil)
            } else if continuingPlayback {
                isMuted = vm.player.isMuted
                configureOverlays(for: currentScene)
            } else {
                let effects = PlaybackEffects(
                    interpolation: initialMode ?? settings.defaultPlaybackMode,
                    enhancement: initialMode == .original ? .off : settings.rifeEnhanceMode,
                    frameGenQuality: settings.frameGenQuality,
                    hdr: initialMode == .original ? false : settings.rtxTrueHDR,
                    deinterlace: initialMode == .original ? .off : settings.rtxDeinterlaceMode,
                    temporalDenoise: initialMode == .original ? .off : settings.rtxTemporalDenoiseMode
                )
                startScene(currentScene, startAt: initialStartTime, effects: effects)
            }
            scheduleAutoHide()
        }
        .onDisappear {
            pip.detach()
            resetTransientGestures()
            hideControlsTask?.cancel()
            hudDismissTask?.cancel()
            sleepTimerTask?.cancel()
            spriteManager.cancel()
            subtitleManager.cancel()
            vm.cleanup()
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
                    settings.mediaRevision += 1
                    showHUD(icon: "bookmark.fill", text: "已添加标记 \(formatTime(newMarker.seconds))")
                }
            )
            .environmentObject(settings)
        }
    }

    // MARK: - Gesture Layer

    private var gestureBlocked: Bool {
        showSettingsDrawer || showQueueDrawer || showAddMarkerSheet || vm.errorMessage != nil
    }

    private func gestureLayer(in size: CGSize) -> some View {
        ZStack {
            if phase != .active || !mediaAllowed {
                // Detach the old UIKit recognizers while the window is inactive.
                // New recognizers are bound to the foreground view on return.
                Color.clear.allowsHitTesting(false)
            } else if isLocked {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { toggleControlsVisibility() }
            } else {
                PlayerGestureSurface(inline: !expanded, action: handleGesture)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(gestureGeneration)
                    .allowsHitTesting(!gestureBlocked && !vm.isDraggingSlider)
            }
        }
        .ignoresSafeArea()
        .onChange(of: gestureBlocked || isLocked) { blocked in
            if blocked { resetTransientGestures() }
        }
        .onChange(of: currentScene.id) { _ in resetZoom() }
        .onChange(of: size) { updateZoomBounds(in: $0) }
        .onChange(of: aspectMode) { _ in updateZoomBounds(in: size) }
        .onChange(of: rotationDegrees) { _ in updateZoomBounds(in: size) }
    }

    private func handleGesture(_ event: PlayerGestureSurface.Event, size: CGSize) {
        guard vm.canInteract, !isLocked, !gestureBlocked, !vm.isDraggingSlider else { return }
        switch event {
        case .tap:
            toggleControlsVisibility()
        case .doubleTap(let x):
            triggerHaptic(.light)
            if x < size.width / 3 || x > size.width * 2 / 3 {
                guard vm.hasStartedPlaying, !vm.isStartingGateway else { return }
                let forward = x > size.width / 2
                vm.jump(by: forward ? seekStepSeconds : -seekStepSeconds, scene: currentScene, settings: settings)
                let sign = forward ? "+" : "-"
                showHUD(icon: seekIconName(forward: forward), text: "\(sign)\(Int(seekStepSeconds)) 秒")
            } else {
                let wasPlaying = vm.showsPause
                vm.togglePlayPause(rate: vm.effects.usesGateway ? 1 : playbackRate, scene: currentScene, settings: settings)
                showHUD(icon: wasPlaying ? "pause.fill" : "play.fill", text: wasPlaying ? "已暂停" : "继续播放")
            }
            if showControls { scheduleAutoHide() }

        case .hold(let began):
            if began {
                guard !vm.effects.usesGateway, vm.wantsPlayback, vm.player.timeControlStatus == .playing,
                      vm.player.rate > 0, vm.player.rate < 2 else { return }
                hideControlsTask?.cancel()
                triggerHaptic(.medium)
                isLongPressSpeedBoost = true
                vm.player.rate = 2
            } else if isLongPressSpeedBoost {
                finishSurfaceGesture()
            }

        case let .drag(startX, translation, ended):
            if dragMode == .undecided {
                dragMode = PlayerGestureMath.dragMode(
                    startX: startX, translation: translation, width: size.width, zoom: zoomScale, inline: !expanded
                )
                switch dragMode {
                case .undecided: return
                case .horizontalSeek:
                    guard vm.hasStartedPlaying, !vm.isStartingGateway else {
                        dragMode = .undecided
                        return
                    }
                    horizontalSeekStart = vm.currentTime
                    isHorizontalSeeking = true
                    triggerHaptic(.light)
                case .brightness: dragStartValue = Float(UIScreen.main.brightness)
                case .volume: dragStartValue = AVAudioSession.sharedInstance().outputVolume
                case .pan: lastPanOffset = panOffset
                }
                hideControlsTask?.cancel()
            }
            switch dragMode {
            case .undecided: return
            case .pan:
                panOffset = boundPan(CGSize(width: lastPanOffset.width + translation.width,
                                           height: lastPanOffset.height + translation.height), in: size)
            case .horizontalSeek:
                horizontalSeekTarget = PlayerGestureMath.seek(
                    start: horizontalSeekStart, translation: translation.width,
                    width: size.width, duration: vm.totalDuration
                )
                if ended {
                    vm.seek(to: horizontalSeekTarget, scene: currentScene, settings: settings)
                    triggerHaptic(.light)
                }
            case .brightness, .volume:
                let level = PlayerGestureMath.level(
                    start: dragStartValue, translation: translation.height, height: size.height
                )
                let percent = Int((level * 100).rounded())
                if dragMode == .brightness {
                    UIScreen.main.brightness = CGFloat(level)
                    showHUD(icon: level < 0.35 ? "sun.min.fill" : "sun.max.fill",
                            text: "亮度 \(percent)%", progress: Double(level))
                } else if SystemVolumeBridge.slider?.isEnabled == true {
                    SystemVolumeBridge.setVolume(level)
                    showHUD(icon: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            text: "音量 \(percent)%", progress: Double(level))
                } else {
                    showHUD(icon: "speaker.slash.fill", text: "当前输出不支持调节音量")
                }
            }
            if ended { finishSurfaceGesture() }

        case let .pinch(center, scale):
            if pinchStart == nil {
                finishSurfaceGesture(scheduleHide: false)
                hideControlsTask?.cancel()
                pinchStart = center
            }
            guard let pinchStart else { return }
            zoomScale = min(4, max(1, lastZoomScale * scale))
            let proposed = PlayerGestureMath.pinchOffset(
                start: pinchStart, center: center, offset: lastPanOffset,
                ratio: zoomScale / lastZoomScale, viewport: size
            )
            panOffset = boundPan(proposed, in: size)
        case .pinchEnded, .cancel:
            finishSurfaceGesture()
        }
    }

    private func boundPan(_ proposed: CGSize, in size: CGSize) -> CGSize {
        PlayerGestureMath.boundedPan(
            proposed, zoom: zoomScale, viewport: size,
            video: vm.player.currentItem?.presentationSize ?? .zero,
            fit: aspectMode == .fit, quarterTurn: rotationDegrees % 180 != 0
        )
    }

    private func updateZoomBounds(in size: CGSize) {
        resetTransientGestures()
        panOffset = boundPan(panOffset, in: size)
        lastPanOffset = panOffset
    }

    private func resetZoom() {
        zoomScale = 1
        lastZoomScale = 1
        panOffset = .zero
        lastPanOffset = .zero
    }

    private func finishSurfaceGesture(scheduleHide: Bool = true) {
        // The published playback flag can lag behind pause(), especially when
        // locking the device. Assigning a nonzero rate would restart playback.
        if isLongPressSpeedBoost, !vm.effects.usesGateway, vm.wantsPlayback,
           vm.player.timeControlStatus != .paused, vm.player.rate == 2 {
            vm.player.rate = playbackRate
        }
        isLongPressSpeedBoost = false
        isHorizontalSeeking = false
        dragMode = .undecided
        pinchStart = nil
        if zoomScale <= 1.02 {
            resetZoom()
        } else {
            lastZoomScale = zoomScale
            lastPanOffset = panOffset
        }
        if scheduleHide && showControls && !gestureBlocked { scheduleAutoHide() }
    }

    private func resetTransientGestures() {
        // Invalidate pending single taps and any touches already in progress.
        gestureGeneration &+= 1
        if dragMode == .brightness || dragMode == .volume {
            hudDismissTask?.cancel()
            hudIcon = nil
            hudText = nil
            hudProgress = nil
        }
        if vm.isDraggingSlider {
            vm.isDraggingSlider = false
            vm.sliderTime = vm.currentTime
        }
        finishSurfaceGesture(scheduleHide: false)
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

    private var progressControls: some View {
        let timeWidth: CGFloat = vm.totalDuration >= 3600 ? 64 : 42
        return HStack(spacing: expanded ? 10 : 5) {
            Text(formatTime(vm.isDraggingSlider ? vm.sliderTime : vm.currentTime))
                .accessibilityIdentifier("player.elapsed")
                .frame(width: timeWidth, alignment: .leading)

            InteractiveProgressBar(
                currentTime: vm.isDraggingSlider ? vm.sliderTime : vm.currentTime,
                totalDuration: max(1, vm.totalDuration),
                isDragging: vm.isDraggingSlider,
                accentColor: settings.accentColor,
                loopStartA: loopStartA,
                loopEndB: loopEndB,
                markers: currentScene.sceneMarkers ?? [],
                seekStep: seekStepSeconds,
                onScrubChanged: { time in
                    guard vm.canInteract, !isLocked, !gestureBlocked else { return }
                    if !vm.isDraggingSlider {
                        finishSurfaceGesture(scheduleHide: false)
                        vm.isDraggingSlider = true
                        hideControlsTask?.cancel()
                        triggerHaptic(.light)
                    }
                    vm.sliderTime = time
                },
                onScrubEnded: { time in
                    guard vm.isDraggingSlider, vm.canInteract, !isLocked, !gestureBlocked else { return }
                    vm.isDraggingSlider = false
                    vm.sliderTime = time
                    vm.seek(to: time, scene: currentScene, settings: settings)
                    triggerHaptic(.light)
                    scheduleAutoHide()
                },
                onScrubCancelled: {
                    guard vm.isDraggingSlider else { return }
                    vm.isDraggingSlider = false
                    vm.sliderTime = vm.currentTime
                    scheduleAutoHide()
                }
            )
            .id(gestureGeneration)
            .frame(height: 44)
            .disabled(!vm.hasStartedPlaying || vm.isStartingGateway || vm.totalDuration <= 0)

            Text(formatTime(vm.totalDuration))
                .accessibilityIdentifier("player.duration")
                .foregroundColor(.white.opacity(0.85))
                .frame(width: timeWidth, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundColor(.white)
        .overlay(alignment: .bottom) {
            if vm.isDraggingSlider {
                VStack(spacing: 6) {
                    if let thumb = spriteManager.thumbnail(at: vm.sliderTime) {
                        Image(uiImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: expanded ? 210 : 128, height: expanded ? 118 : 72)
                            .clipped()
                            .cornerRadius(10)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(settings.accentColor, lineWidth: 2)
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
                .fixedSize()
                .offset(y: -44)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private var playbackInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(currentScene.displayTitle)
                .font(expanded ? .headline : .subheadline.bold())
                .foregroundColor(SFTheme.ink)
                .accessibilityIdentifier("player.title")
            if isOfflineMode {
                Text("离线本地原片")
            } else if let telemetry = vm.telemetryLine {
                Text(telemetry)
            } else if vm.effects.usesGateway {
                Text(vm.effects.title)
            } else if let spec = currentScene.specBadge {
                Text("原画 · \(spec)")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundColor(SFTheme.inkSoft)
        .lineLimit(1)
    }

    private var lockButton: some View {
        Button {
            triggerHaptic(.light)
            isLocked = true
            scheduleAutoHide()
        } label: {
            Image(systemName: "lock.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(SFTheme.ink)
                .frame(width: 44, height: 44)
                .background(Color(white: 0.18).opacity(0.58))
                .background(.ultraThinMaterial)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(TactilePressStyle())
        .accessibilityLabel("锁定手势")
    }

    // Both sides reserve the same space even at either end of a queue.
    private func transport(width: CGFloat) -> some View {
        ZStack {
            if width >= 540 {
                HStack {
                    lockButton.padding(.leading, 22)
                    Spacer()
                }
            }
            HStack(spacing: width < 380 ? 8 : (width < 540 ? 16 : 26)) {
                if hasPreviousScene {
                    Button {
                        triggerHaptic(.light)
                        switchToPlaylistOffset(-1)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(SFTheme.ink)
                            .frame(width: 46, height: 46)
                            .background(Color(white: 0.18).opacity(0.58))
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(TactilePressStyle())
                    .accessibilityLabel("上一部")
                } else if hasNextScene {
                    Color.clear.frame(width: 46, height: 46).allowsHitTesting(false)
                }

                Button {
                    triggerHaptic(.light)
                    vm.jump(by: -seekStepSeconds, scene: currentScene, settings: settings)
                    showHUD(icon: seekIconName(forward: false), text: "-\(Int(seekStepSeconds)) 秒")
                    scheduleAutoHide()
                } label: {
                    Image(systemName: seekIconName(forward: false))
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(SFTheme.ink)
                        .frame(width: 54, height: 54)
                        .background(Color(white: 0.18).opacity(0.58))
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(TactilePressStyle())
                .disabled(!vm.hasStartedPlaying)

                Button {
                    triggerHaptic(.medium)
                    vm.togglePlayPause(rate: vm.effects.usesGateway ? 1.0 : playbackRate, scene: currentScene, settings: settings)
                    scheduleAutoHide()
                } label: {
                    Image(systemName: vm.showsPause ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundColor(SFTheme.accentInk)
                        .frame(width: 68, height: 68)
                        .background(SFTheme.accent)
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.45), radius: 14, x: 0, y: 6)
                }
                .buttonStyle(TactilePressStyle())
                .accessibilityLabel(vm.showsPause ? "暂停" : "播放")

                Button {
                    triggerHaptic(.light)
                    vm.jump(by: seekStepSeconds, scene: currentScene, settings: settings)
                    showHUD(icon: seekIconName(forward: true), text: "+\(Int(seekStepSeconds)) 秒")
                    scheduleAutoHide()
                } label: {
                    Image(systemName: seekIconName(forward: true))
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(SFTheme.ink)
                        .frame(width: 54, height: 54)
                        .background(Color(white: 0.18).opacity(0.58))
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(TactilePressStyle())
                .disabled(!vm.hasStartedPlaying)

                if hasNextScene {
                    Button {
                        triggerHaptic(.light)
                        switchToPlaylistOffset(1)
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(SFTheme.ink)
                            .frame(width: 46, height: 46)
                            .background(Color(white: 0.18).opacity(0.58))
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(TactilePressStyle())
                    .accessibilityLabel("下一部")
                } else if hasPreviousScene {
                    Color.clear.frame(width: 46, height: 46).allowsHitTesting(false)
                }
            }
        }
    }

    private func controlsOverlay(width: CGFloat) -> some View {
        VStack {
            // Top bar
            HStack(spacing: width < 500 ? 6 : 12) {
                Button(action: dismissPlayer) {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundColor(SFTheme.ink)
                        .sfGlassCircle(size: 40)
                }
                .buttonStyle(TactilePressStyle())
                .accessibilityLabel("关闭播放")

                playbackInfo

                Spacer()

                if !isOfflineMode {
                    // Quick O-Counter +1
                    Button {
                        Task { await quickIncrementO() }
                        scheduleAutoHide()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill")
                                .foregroundColor(SFTheme.gold)
                            Text("\(currentScene.oCounter ?? 0)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundColor(SFTheme.ink)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .sfGlassCapsule()
                    }
                    .buttonStyle(TactilePressStyle())

                    // Add Marker
                    Button {
                        markerTimestamp = vm.currentTime
                        vm.pauseForInterruption()
                        showAddMarkerSheet = true
                    } label: {
                        Image(systemName: "bookmark.fill")
                            .font(.subheadline)
                            .foregroundColor(SFTheme.gold)
                            .sfGlassCircle(size: 38)
                    }
                    .buttonStyle(TactilePressStyle())
                }

                // Playlist Queue Drawer Toggle
                if playlist.count > 1 {
                    Button {
                        hideControlsTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showQueueDrawer = true
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(SFTheme.ink)
                            .sfGlassCircle(size: 38)
                    }
                    .buttonStyle(TactilePressStyle())
                }

                if !isOfflineMode && vm.effects.usesGateway && width >= 540 {
                    Button(action: openPlayerSettings) {
                        Text(vm.effects.title)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .foregroundColor(settings.accentInkColor)
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(settings.accentColor, in: Capsule())
                    }
                    .buttonStyle(TactilePressStyle())
                }

                // Settings Drawer Toggle
                Button(action: openPlayerSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(SFTheme.ink)
                        .sfGlassCircle(size: 38)
                }
                .buttonStyle(TactilePressStyle())
                .accessibilityLabel("播放器设置")

                if presentation != nil {
                    Button {
                        triggerHaptic(.light)
                        expanded = false
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.headline)
                            .foregroundColor(SFTheme.ink)
                            .sfGlassCircle(size: 40)
                    }
                    .buttonStyle(TactilePressStyle())
                    .accessibilityLabel("缩回视频详情")
                }
            }
            .padding(.horizontal, width < 500 ? 10 : 20)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Bottom Timeline + VTT Sprite Preview + Pro Tools
            VStack(spacing: 10) {
                progressControls

                // Bottom Pro Controls Bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        if width < 540 { lockButton }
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
                                .foregroundColor(loopStartA != nil ? settings.accentInkColor : SFTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(loopStartA != nil ? settings.accentColor : Color(white: 0.14).opacity(0.56))
                                .background(loopStartA != nil ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.ultraThinMaterial))
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(loopStartA != nil ? AnyShapeStyle(Color.clear) : AnyShapeStyle(SFTheme.topLitBorder), lineWidth: 1))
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
                                .foregroundColor(subtitleManager.selectedTrackId != nil ? settings.accentColor : SFTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .sfGlassCapsule()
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
                                .foregroundColor(SFTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .sfGlassCapsule()
                        }

                        // Playback Speed (original mode)
                        if !vm.effects.usesGateway {
                            Menu {
                                ForEach(rateOptions, id: \.self) { rate in
                                    Button {
                                        playbackRate = rate
                                        vm.changeRate(rate)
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
                                    .foregroundColor(abs(playbackRate - 1.0) > 0.01 ? settings.accentColor : SFTheme.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .sfGlassCapsule()
                            }

                            // Frame step when paused
                            if !vm.showsPause {
                                Button {
                                    vm.player.currentItem?.step(byCount: -1)
                                    scheduleAutoHide()
                                } label: {
                                    Label("-1帧", systemImage: "backward.frame")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(SFTheme.ink)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                        .sfGlassCapsule()
                                }

                                Button {
                                    vm.player.currentItem?.step(byCount: 1)
                                    scheduleAutoHide()
                                } label: {
                                    Label("+1帧", systemImage: "forward.frame")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(SFTheme.ink)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                        .sfGlassCapsule()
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
                                .foregroundColor(loopSingleScene ? settings.accentColor : SFTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .sfGlassCapsule()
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

    private func openPlayerSettings() {
        hideControlsTask?.cancel()
        withAnimation(.easeInOut(duration: 0.22)) { showSettingsDrawer = true }
    }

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
                .accessibilityLabel("关闭播放器设置")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)

            Divider().background(Color.white.opacity(0.12))

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !isOfflineMode {
                        playbackEffectsSection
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
                            .tint(settings.accentColor)

                            Button("设 B 点") {
                                if let a = loopStartA, vm.currentTime > a + 0.5 {
                                    loopEndB = vm.currentTime
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(settings.accentColor)
                            .disabled(loopStartA == nil)

                            Button("清除") {
                                loopStartA = nil
                                loopEndB = nil
                            }
                            .buttonStyle(.bordered)
                            .tint(SFTheme.gold)
                            .disabled(loopStartA == nil && loopEndB == nil)
                        }
                        if let a = loopStartA {
                            Text("A: \(formatTime(a))   B: \(loopEndB.map(formatTime) ?? "未设置")")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(settings.accentColor)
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
                            .tint(settings.accentColor)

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
                        if expanded && !privacyLockEnabled && !isOfflineMode && !vm.effects.usesGateway &&
                            AVPictureInPictureController.isPictureInPictureSupported() {
                            Button {
                                showSettingsDrawer = false
                                pip.toggle()
                            } label: {
                                Label(pip.active ? "退出画中画" : "开启画中画",
                                      systemImage: pip.active ? "pip.exit" : "pip.enter")
                            }
                            .disabled(!pip.possible && !pip.active)
                        }
                        if !isOfflineMode { WatchlistButton(scene: currentScene) }
                        Toggle("静音", isOn: $isMuted)
                            .onChange(of: isMuted) { vm.player.isMuted = $0 }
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
                            .tint(settings.accentColor)

                        if playlist.count > 1 {
                            Toggle("播完自动播放下一部", isOn: $autoPlayNext)
                                .tint(settings.accentColor)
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

    private var playbackEffectsSection: some View {
        let selection = Binding<PlaybackEffects>(
            get: { vm.effects },
            set: { next in
                playbackRate = 1
                vm.switchEffects(to: next, scene: currentScene, settings: settings)
            }
        )
        return drawerSection("播放画质") {
            Text("NV 补帧").font(.subheadline.weight(.medium))
            Picker("NV 补帧", selection: selection.interpolation) {
                ForEach(PlaybackMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if vm.effects.interpolation != .original {
                Text("补帧画质").font(.caption.weight(.medium)).foregroundColor(SFTheme.inkSoft)
                Picker("补帧画质", selection: selection.frameGenQuality) {
                    ForEach(FrameGenQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("player.nvfg.quality")
            }

            Divider()
            Text("RTX 画质增强").font(.subheadline.weight(.medium))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(EnhanceMode.allCases) { mode in
                    let selected = vm.effects.enhancement == mode
                    Button {
                        selection.enhancement.wrappedValue = mode
                    } label: {
                        Text(mode.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundColor(selected ? settings.accentInkColor : SFTheme.ink)
                            .background(selected ? settings.accentColor : Color.white.opacity(0.09),
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player.rtx.\(mode.id)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if let telemetry = vm.telemetryLine {
                Text(telemetry)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(SFTheme.inkSoft)
            } else {
                Text(vm.effects.usesGateway ? "由电脑处理画面，选择会同步到设置。" : "当前为原画直连，可单独开启任一项。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if vm.effects.enhancement == .superres {
                let qualityBinding = Binding<Int>(
                    get: { settings.rtxVsrQuality },
                    set: { next in
                        guard next != settings.rtxVsrQuality else { return }
                        settings.rtxVsrQuality = next
                        playbackRate = 1
                        vm.startPlaybackForSettingsChange(scene: currentScene, settings: settings)
                    }
                )
                Text("超分档位").font(.subheadline.weight(.medium))
                Picker("超分档位", selection: qualityBinding) {
                    Text("自动").tag(0)
                    Text("Q4").tag(4)
                    Text("Q3").tag(3)
                    Text("Q2").tag(2)
                }
                .pickerStyle(.segmented)
                Text("自动：≤1440p 或 4K60 用 Q4，4K120 用 Q3。达到分辨率上限时只去噪。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("时序 AI 去噪").font(.subheadline.weight(.medium))
                Text("利用帧间状态去除暗光/胶片噪点（≤1080p）").font(.caption2).foregroundColor(.secondary)
            }
            Picker("时序 AI 去噪", selection: selection.temporalDenoise) {
                ForEach(TemporalDenoiseMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("player.rtx.temporalDenoise")

            Divider()
            Toggle(isOn: selection.hdr) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("RTX TrueHDR").font(.subheadline.weight(.medium))
                    Text("SDR 实时转 10-bit PQ HDR10 (HEVC)").font(.caption2).foregroundColor(.secondary)
                }
            }
            .tint(settings.accentColor)
            .accessibilityIdentifier("player.rtx.hdr")

            if vm.effects.hdr {
                let lumBinding = Binding<Int>(
                    get: { settings.rtxTrueHDRLuminance },
                    set: { next in
                        guard next != settings.rtxTrueHDRLuminance else { return }
                        settings.rtxTrueHDRLuminance = next
                        playbackRate = 1
                        vm.startPlaybackForSettingsChange(scene: currentScene, settings: settings)
                    }
                )
                let contrastBinding = Binding<Int>(
                    get: { settings.rtxTrueHDRContrast },
                    set: { next in
                        guard next != settings.rtxTrueHDRContrast else { return }
                        settings.rtxTrueHDRContrast = next
                        playbackRate = 1
                        vm.startPlaybackForSettingsChange(scene: currentScene, settings: settings)
                    }
                )
                let satBinding = Binding<Int>(
                    get: { settings.rtxTrueHDRSaturation },
                    set: { next in
                        guard next != settings.rtxTrueHDRSaturation else { return }
                        settings.rtxTrueHDRSaturation = next
                        playbackRate = 1
                        vm.startPlaybackForSettingsChange(scene: currentScene, settings: settings)
                    }
                )
                let debandBinding = Binding<Bool>(
                    get: { settings.rtxTrueHDRDebanding },
                    set: { next in
                        guard next != settings.rtxTrueHDRDebanding else { return }
                        settings.rtxTrueHDRDebanding = next
                        playbackRate = 1
                        vm.startPlaybackForSettingsChange(scene: currentScene, settings: settings)
                    }
                )
                Text("峰值亮度 (nits)").font(.caption.weight(.medium)).foregroundColor(SFTheme.inkSoft)
                Picker("峰值亮度", selection: lumBinding) {
                    Text("650").tag(650)
                    Text("1000").tag(1000)
                    Text("1600").tag(1600)
                }
                .pickerStyle(.segmented)

                Text("对比度 / 饱和度").font(.caption.weight(.medium)).foregroundColor(SFTheme.inkSoft)
                HStack(spacing: 6) {
                    Picker("对比度", selection: contrastBinding) {
                        Text("柔和").tag(85)
                        Text("标准").tag(100)
                        Text("增强").tag(120)
                    }
                    .pickerStyle(.segmented)
                    Picker("饱和度", selection: satBinding) {
                        Text("自然").tag(85)
                        Text("标准").tag(100)
                        Text("鲜艳").tag(120)
                    }
                    .pickerStyle(.segmented)
                }

                Toggle("AI 去色带 (DL-Debander)", isOn: debandBinding)
                    .font(.caption.weight(.medium))
                    .tint(settings.accentColor)
            }

            Divider()
            Text("AI 反交错").font(.subheadline.weight(.medium))
            Picker("AI 反交错", selection: selection.deinterlace) {
                ForEach(DeinterlaceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("player.rtx.deinterlace")
        }
    }

    private func drawerSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundColor(SFTheme.inkSoft)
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

    // MARK: - Right-Side Frosted Glass Queue Drawer

    private var queueDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("播放队列 (\(playlist.count))")
                    .font(.headline)
                    .foregroundColor(SFTheme.ink)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showQueueDrawer = false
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
                LazyVStack(spacing: 10) {
                    ForEach(Array(playlist.enumerated()), id: \.element.id) { idx, item in
                        let isCurrent = item.id == currentScene.id
                        Button {
                            guard !isCurrent else { return }
                            vm.cleanup()
                            let start = item.resumeProgress != nil ? (item.resumeTime ?? 0) : 0
                            startScene(item, startAt: start, effects: vm.effects)
                            withAnimation(.easeInOut(duration: 0.22)) {
                                showQueueDrawer = false
                            }
                            showHUD(icon: "play.fill", text: item.displayTitle)
                            scheduleAutoHide()
                        } label: {
                            HStack(spacing: 10) {
                                BoundedAsyncImage(
                                    url: settings.resolveStashMediaURL(item.paths.screenshot),
                                    apiKey: settings.stashAPIKey,
                                    aspectRatio: 16 / 9
                                ) {
                                    Image(systemName: "film").foregroundColor(SFTheme.muted)
                                }
                                .frame(width: 96)
                                .cornerRadius(7)
                                .overlay {
                                    if isCurrent {
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(settings.accentColor, lineWidth: 2)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.displayTitle)
                                        .font(.caption.weight(isCurrent ? .bold : .semibold))
                                        .foregroundColor(isCurrent ? settings.accentColor : SFTheme.ink)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    HStack(spacing: 6) {
                                        Text("#\(idx + 1)")
                                        if item.durationSeconds > 0 {
                                            Text("· \(item.formattedDuration)")
                                        }
                                        if isCurrent {
                                            Text("· 播放中")
                                                .foregroundColor(settings.accentColor)
                                        }
                                    }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(SFTheme.muted)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(isCurrent ? SFTheme.surfaceElevated.opacity(0.9) : Color.black.opacity(0.28))
                            .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
        .background(.ultraThinMaterial)
        .ignoresSafeArea(edges: .vertical)
    }

    // MARK: - Helpers

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.impactOccurred()
    }

    private func seekIconName(forward: Bool) -> String {
        let prefix = forward ? "goforward" : "gobackward"
        switch Int(seekStepSeconds) {
        case 5: return "\(prefix).5"
        case 10: return "\(prefix).10"
        case 15: return "\(prefix).15"
        case 30: return "\(prefix).30"
        default: return prefix
        }
    }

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

    private func updatePlaybackAccess(_ next: PlaybackAccess) {
        if !next.allowed || next.protectedPlayer || !next.original { pip.stop() }
        vm.updateAccess(allowed: next.canPlay, background: next.background)
        resetTransientGestures()
        if !next.canPlay || !next.foreground {
            hideControlsTask?.cancel()
            showControls = true
        }
        if let sleepDeadline, Date() >= sleepDeadline { finishSleepTimer() }
    }

    private func finishSleepTimer() {
        guard sleepDeadline != nil else { return }
        sleepDeadline = nil
        vm.pauseForInterruption()
        sleepTimerOption = .off
        showHUD(icon: "moon.zzz.fill", text: "睡眠定时已暂停播放")
    }

    private func configureSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepDeadline = nil
        guard option != .off else { return }
        sleepDeadline = Date().addingTimeInterval(TimeInterval(option.rawValue * 60))
        let seconds = UInt64(option.rawValue) * 60 * 1_000_000_000
        showHUD(icon: "moon.zzz.fill", text: "\(option.label)后自动暂停")
        sleepTimerTask = Task {
            try? await Task.sleep(nanoseconds: seconds)
            guard !Task.isCancelled else { return }
            finishSleepTimer()
        }
    }

    private func startScene(_ scene: StashScene, startAt: Double, effects: PlaybackEffects) {
        resetTransientGestures()
        if currentScene.id != scene.id { currentScene = scene }
        playbackRate = 1.0
        loopStartA = nil
        loopEndB = nil
        configureOverlays(for: scene)
        vm.startInitial(
            scene: scene,
            settings: settings,
            startAt: startAt,
            effects: effects
        )
    }

    private func configureOverlays(for scene: StashScene) {
        spriteManager.load(
            vttURL: settings.resolveStashMediaURL(scene.paths.vtt),
            spriteURL: settings.resolveStashMediaURL(scene.paths.sprite),
            apiKey: settings.stashAPIKey
        )
        subtitleManager.configure(for: scene, settings: settings)
    }

    private func switchToPlaylistOffset(_ offset: Int) {
        guard let idx = currentIndexInPlaylist else { return }
        let nextIdx = idx + offset
        guard nextIdx >= 0 && nextIdx < playlist.count else { return }
        let target = playlist[nextIdx]
        vm.cleanup()
        let start = target.resumeProgress != nil ? (target.resumeTime ?? 0) : 0
        startScene(target, startAt: start, effects: vm.effects)
        showHUD(icon: offset > 0 ? "forward.end.fill" : "backward.end.fill", text: target.displayTitle)
        scheduleAutoHide()
    }

    private func quickIncrementO() async {
        let sceneID = currentScene.id
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        if let count = try? await StashAPI().incrementSceneO(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: sceneID
        ) {
            guard currentScene.id == sceneID else { return }
            currentScene.oCounter = count
            showHUD(icon: "flame.fill", text: "O-Counter: \(count)")
        } else if currentScene.id == sceneID {
            showHUD(icon: "exclamationmark.circle", text: "计数未能保存，请重试")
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
        guard showControls, !vm.isDraggingSlider else { return }
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, vm.isPlaying, access.canPlay, !vm.isDraggingSlider,
                  !gestureBlocked, !isLongPressSpeedBoost, !isHorizontalSeeking else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func dismissPlayer() {
        pip.detach()
        resetTransientGestures()
        hideControlsTask?.cancel()
        hudDismissTask?.cancel()
        sleepTimerTask?.cancel()
        spriteManager.cancel()
        subtitleManager.cancel()
        let progress = vm.hasStartedPlaying ? vm.currentTime : nil
        vm.cleanup()
        if let presentation { presentation.close(progress) }
        else { dismiss() }
    }
}

// MARK: - Tactile Button Style & Tap-to-Seek Progress Bar

private struct TactilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

struct InteractiveProgressBar: View {
    let currentTime: Double
    let totalDuration: Double
    let isDragging: Bool
    let accentColor: Color
    let loopStartA: Double?
    let loopEndB: Double?
    let markers: [StashSceneMarker]
    let seekStep: Double
    let onScrubChanged: (Double) -> Void
    let onScrubEnded: (Double) -> Void
    let onScrubCancelled: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let progress = min(max(currentTime / max(1, totalDuration), 0), 1)
            let barHeight: CGFloat = isDragging ? 8 : 5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: barHeight)

                if let a = loopStartA, totalDuration > 1 {
                    let startX = width * min(max(a / totalDuration, 0), 1)
                    if let b = loopEndB, b > a {
                        let endX = width * min(max(b / totalDuration, 0), 1)
                        Capsule()
                            .fill(accentColor.opacity(0.72))
                            .frame(width: max(4, endX - startX), height: barHeight + 2)
                            .offset(x: startX)
                    } else {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 10, height: 10)
                            .offset(x: max(0, startX - 5))
                    }
                }

                Capsule()
                    .fill(accentColor)
                    .frame(width: max(barHeight, width * progress), height: barHeight)

                ForEach(markers) { marker in
                    let ratio = min(max(marker.seconds / max(1, totalDuration), 0), 1)
                    Circle()
                        .fill(SFTheme.gold)
                        .frame(width: 7, height: 7)
                        .offset(x: min(max(0, width * ratio - 3.5), max(0, width - 7)))
                }

                Circle()
                    .fill(Color.white)
                    .frame(width: isDragging ? 18 : 13, height: isDragging ? 18 : 13)
                    .shadow(color: .black.opacity(0.45), radius: 4, x: 0, y: 1)
                    .offset(x: min(max(width * progress - (isDragging ? 9 : 6.5), 0), max(0, width - (isDragging ? 18 : 13))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay {
                PlayerGestureTrack(duration: totalDuration, changed: onScrubChanged,
                                   ended: onScrubEnded, cancelled: onScrubCancelled)
            }
            .transaction { $0.animation = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityIdentifier("player.progress")
        .accessibilityValue("\(formatTime(currentTime)) / \(formatTime(totalDuration))")
        .accessibilityAdjustableAction { direction in
            let target = min(max(0, currentTime + (direction == .increment ? seekStep : -seekStep)), totalDuration)
            onScrubChanged(target)
            onScrubEnded(target)
        }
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
    @State private var selectedTag: StashTag?
    @State private var isSaving: Bool = false
    @State private var errorMsg: String?

    private let api = StashAPI()

    var body: some View {
        NavigationStack {
            Form {
                Section("标记时间：\(formatTime(seconds))") {
                    TextField("标题（可选，默认使用主标签名）", text: $title)
                }

                Section(selectedTag.map { "主标签 · \($0.name)" } ?? "选择主标签（必选）") {
                    TextField("搜索标签或别名", text: $searchText)
                    TagSelectionRows(query: searchText, selectedIDs: selectedTag.map { [$0.id] } ?? []) { tag in
                        selectedTag = tag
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
                    .disabled(selectedTag == nil || isSaving)
                }
            }
            .disabled(isSaving)
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() async {
        guard !isSaving, let tagId = selectedTag?.id else { return }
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

// MARK: - PlayerViewModel

@MainActor
final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var effects: PlaybackEffects = .direct
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var hasStartedPlaying: Bool = false
    @Published private(set) var waitingForPlay = false
    private var intent = PlaybackIntent()
    var canInteract: Bool { intent.allowed && !hasCleanedUp }
    @Published private(set) var isOpening = false
    var wantsPlayback: Bool { intent.wantsPlayback && !hasCleanedUp }
    var showsPause: Bool {
        wantsPlayback && !hasReachedEnd && errorMessage == nil &&
            (isOpening || isStartingGateway || isPlaying || isBuffering)
    }
    private var requestedRate: Float = 1
    // The single-stream gateway can replace a newer stream when a slow probe
    // finishes late. Wait for the previous start even when its owner cancelled.
    private static var gatewayStart: Task<Void, Never>?
    private var localFile: URL?
    private var interruptionObservers = Set<AnyCancellable>()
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
    private var lastDebugSample: TimeInterval = 0
    private var pendingSeek: UUID?
    private var statusCancellable: AnyCancellable?
    private var keepUpCancellable: AnyCancellable?
    private var rateCancellable: AnyCancellable?
    private var endObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var stallRecoveryTask: Task<Void, Never>?
    private var directHLSFallbackURL: URL?
    private var directFallbackStartSec: Double = 0
    private var activeTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var activityReportTask: Task<Void, Never>?
    private var unreportedPlaySeconds: Double = 0.0
    private var lastPlayTickAt: Date?
    private var pendingActivity: Task<Void, Never>?
    private weak var trackingSettings: AppSettings?
    private var trackingLibraryID: UUID?
    private var trackingSceneId: String?
    private var trackingStashBaseURL: String?
    private var trackingStashAPIKey: String?
    private var trackingGatewayURL = ""
    private var hasCleanedUp: Bool = false
    @Published private var hasReachedEnd: Bool = false

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        attachObservers()
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.localFile != nil, !self.hasCleanedUp else { return }
                self.pauseForInterruption()
                self.reportActivity(isFinal: true)
                self.dropStream()
            }.store(in: &interruptionObservers)
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
                self?.pauseForInterruption()
            }.store(in: &interruptionObservers)
        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                self?.pauseForInterruption()
            }.store(in: &interruptionObservers)
    }

    deinit {
        activeTask?.cancel()
        telemetryTask?.cancel()
        activityReportTask?.cancel()
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
    }

    func pauseForInterruption() {
        guard !hasCleanedUp else { return }
        intent.pause()
        player.pause()
        waitingForPlay = true
        flushPlaySeconds(keepRunning: false)
    }

    func updateAccess(allowed: Bool, background: Bool) {
        let lostFocus = intent.allowed && !allowed
        intent.update(allowed: allowed)
        guard !allowed, !hasCleanedUp else { return }
        pauseForInterruption()
        if lostFocus { reportActivity(isFinal: true) }
        // Keep an ordinary paused AVPlayerItem attached on app switches. Only
        // a device lock invalidates protected local files. A gateway stream
        // may expire in the background, so release it on suspension.
        if background && effects.usesGateway { dropStream() }
    }

    private func dropStream() {
        activeTask?.cancel()
        telemetryTask?.cancel()
        releaseGateway()
        statusCancellable?.cancel()
        removeEndObserver()
        player.replaceCurrentItem(with: nil)
        pendingSeek = nil
        isOpening = false
        isStartingGateway = false
        statusMessage = nil
        telemetryLine = nil
    }

    private func releaseGateway() {
        guard let id = activeSessionId else { return }
        activeSessionId = nil
        let base = trackingGatewayURL
        Task { [gateway] in await gateway.stopSession(baseURL: base, sessionId: id) }
    }

    func changeRate(_ rate: Float) {
        requestedRate = rate
        if wantsPlayback && player.timeControlStatus != .paused { player.rate = rate }
    }

    func playWhenReady(rate: Float? = nil) {
        guard wantsPlayback else { return }
        let rate = rate ?? requestedRate
        waitingForPlay = false
        try? AVAudioSession.sharedInstance().setActive(true)
        if rate == 1 { player.play() }
        else { player.playImmediately(atRate: rate) }
    }

    private func recordPlayerStats(_ item: AVPlayerItem, at seconds: Double) {
        guard WirelessDebug.recording else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDebugSample >= 5 else { return }
        lastDebugSample = now
        let end = item.loadedTimeRanges.lazy.map { $0.timeRangeValue }.first {
            $0.start.seconds <= seconds && $0.end.seconds >= seconds
        }?.end.seconds ?? seconds
        var stats = [
            "position_ms": Self.milliseconds(currentTime),
            "buffer_ms": Self.milliseconds(end - seconds)
        ]
        if let event = item.accessLog()?.events.last {
            stats["dropped"] = event.numberOfDroppedVideoFrames
            stats["stalls"] = event.numberOfStalls
        }
        WirelessDebug.record(.playerStats, values: stats)
    }

    private static func milliseconds(_ seconds: Double) -> Int {
        Int(exactly: (seconds * 1000).rounded()) ?? 0
    }

    private func attachObservers() {
        if timeObserverToken == nil {
            let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    // A notification queued before a tap may run after the seek.
                    // Read the current item clock, never the timestamp of that old notification.
                    guard let self, self.canInteract, !self.isOpening, self.pendingSeek == nil,
                          let item = self.player.currentItem, item.status == .readyToPlay else { return }
                    let sec = item.currentTime().seconds
                    guard sec.isFinite, sec >= 0 else { return }
                    let position = self.streamStartOffset + sec
                    self.currentTime = self.totalDuration > 0 ? min(self.totalDuration, position) : position
                    self.recordPlayerStats(item, at: sec)
                }
            }
        }
        if rateCancellable == nil {
            rateCancellable = player.publisher(for: \.timeControlStatus)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] status in
                    guard let self, !self.hasCleanedUp else { return }
                    WirelessDebug.record(.playerState, values: ["state": status.rawValue])
                    if status == .playing && !self.intent.wantsPlayback {
                        self.player.pause()
                        return
                    }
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
                    if nowPlaying && !self.hasStartedPlaying && !self.hasCleanedUp {
                        self.hasStartedPlaying = true
                        self.countPlayback()
                    }
                }
        }
    }

    func startLocalFile(url: URL, startAt: Double? = nil) {
        localFile = url
        pendingSeek = nil
        isOpening = true
        let resume = startAt ?? UserDefaults.standard.double(forKey: "offline.position." + url.lastPathComponent)
        WirelessDebug.record(.playback, values: ["mode": 0, "position_ms": Self.milliseconds(resume)])
        intent.play()
        waitingForPlay = !intent.wantsPlayback
        currentTime = resume
        hasCleanedUp = false
        hasStartedPlaying = false
        hasReachedEnd = false
        attachObservers()
        unreportedPlaySeconds = 0.0
        lastPlayTickAt = nil
        trackingSceneId = nil
        trackingStashBaseURL = nil
        trackingStashAPIKey = nil
        trackingGatewayURL = ""
        effects = .direct
        streamStartOffset = 0.0
        errorMessage = nil
        statusMessage = "正在打开本地原片..."
        startActivityReportLoop()

        let item = AVPlayerItem(url: url)
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.player.currentItem === item, !self.hasCleanedUp else { return }
                switch status {
                case .readyToPlay:
                    let dur = item.duration.seconds
                    if dur.isFinite && dur > 0 {
                        self.totalDuration = dur
                    }
                    guard self.isOpening else { return }
                    self.isOpening = false
                    self.statusMessage = nil
                    if resume > 0 && resume < self.totalDuration {
                        self.seekOriginal(to: resume) { [weak self] in
                            self?.playWhenReady()
                        }
                    } else {
                        self.playWhenReady()
                    }
                case .failed:
                    self.isOpening = false
                    WirelessDebug.record(.playerError, values: ["code": (item.error as NSError?)?.code ?? 0])
                    self.errorMessage = item.error?.localizedDescription ?? "无法播放本地原片"
                default:
                    break
                }
            }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item, !self.hasCleanedUp else { return }
                self.hasReachedEnd = true
                self.didReachEndTick += 1
            }
        }
        player.replaceCurrentItem(with: item)
    }

    func startInitial(
        scene: StashScene,
        settings: AppSettings,
        startAt: Double = 0.0,
        effects: PlaybackEffects
    ) {
        hasCleanedUp = false
        hasStartedPlaying = false
        hasReachedEnd = false
        attachObservers()
        unreportedPlaySeconds = 0.0
        lastPlayTickAt = nil
        intent.play()
        waitingForPlay = !intent.wantsPlayback
        localFile = nil
        trackingSettings = settings
        trackingLibraryID = settings.libraryID
        trackingSceneId = scene.id
        trackingStashBaseURL = settings.normalizedStashURL
        trackingStashAPIKey = settings.stashAPIKey
        trackingGatewayURL = settings.normalizedGatewayURL
        requestedRate = 1
        totalDuration = max(0, scene.durationSeconds)
        let clampedStart = PlaybackProgress.start(time: startAt, duration: totalDuration)
        currentTime = clampedStart
        self.effects = effects
        startPlayback(at: clampedStart, scene: scene, settings: settings)
        startActivityReportLoop()
    }

    private func countPlayback() {
        guard let base = trackingStashBaseURL, let key = trackingStashAPIKey,
              let id = trackingSceneId else { return }
        pendingActivity = Task { [stashAPI, previous = pendingActivity] in
            await previous?.value
            _ = try? await stashAPI.incrementScenePlay(baseURL: base, apiKey: key, id: id)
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

    private func reportActivity(isFinal: Bool) {
        flushPlaySeconds(keepRunning: !isFinal && isPlaying)

        if let localFile, hasStartedPlaying {
            let key = "offline.position." + localFile.lastPathComponent
            let position = PlaybackProgress.position(time: currentTime, duration: totalDuration, ended: hasReachedEnd)
            UserDefaults.standard.set(position ?? 0, forKey: key)
            return
        }
        let delta = unreportedPlaySeconds
        guard hasStartedPlaying, let baseURL = trackingStashBaseURL, let apiKey = trackingStashAPIKey,
              let sceneId = trackingSceneId, let libraryID = trackingLibraryID,
              isFinal || delta >= 2 else { return }

        let position = PlaybackProgress.position(time: currentTime, duration: totalDuration, ended: hasReachedEnd)
        let duration = delta >= 1 ? delta : nil
        if duration != nil { unreportedPlaySeconds = 0 }

        // Finish a pending periodic save before the final one. Refresh from the confirmed server state.
        pendingActivity = Task { [stashAPI, previous = pendingActivity, weak settings = trackingSettings] in
            await previous?.value
            if position != nil || duration != nil {
                _ = try? await stashAPI.saveSceneActivity(
                    baseURL: baseURL, apiKey: apiKey, id: sceneId, resumeTime: position, playDuration: duration
                )
            }
            guard isFinal,
                  let fresh = try? await stashAPI.fetchScene(baseURL: baseURL, apiKey: apiKey, id: sceneId),
                  settings?.libraryID == libraryID else { return }
            NotificationCenter.default.post(name: .stashPlaybackChanged, object: fresh)
        }
    }

    func switchEffects(to next: PlaybackEffects, scene: StashScene, settings: AppSettings) {
        guard next != effects, canInteract, localFile == nil else { return }
        waitingForPlay = !intent.wantsPlayback
        requestedRate = 1
        effects = next
        settings.defaultPlaybackMode = next.interpolation
        settings.frameGenQuality = next.frameGenQuality
        settings.rifeEnhanceMode = next.enhancement
        settings.rtxTrueHDR = next.hdr
        settings.rtxDeinterlaceMode = next.deinterlace
        settings.rtxTemporalDenoiseMode = next.temporalDenoise
        startPlayback(at: currentTime, scene: scene, settings: settings, keepLastFrame: true, showStartBanner: true)
    }

    func startPlaybackForSettingsChange(scene: StashScene, settings: AppSettings) {
        guard effects.usesGateway, canInteract, localFile == nil else { return }
        waitingForPlay = !intent.wantsPlayback
        requestedRate = 1
        startPlayback(at: currentTime, scene: scene, settings: settings, keepLastFrame: true, showStartBanner: true)
    }

    private func seekOriginal(to seconds: Double, completion: (() -> Void)? = nil) {
        currentTime = seconds
        guard let item = player.currentItem else {
            completion?()
            return
        }
        let request = UUID()
        pendingSeek = request
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, self.pendingSeek == request, self.player.currentItem === item else { return }
                self.pendingSeek = nil
                completion?()
            }
        }
    }

    func seek(to target: Double, scene: StashScene, settings: AppSettings) {
        guard intent.allowed, !hasCleanedUp else { return }
        hasReachedEnd = false
        let clamped = max(0.0, min(target, max(0.0, totalDuration - 0.5)))
        WirelessDebug.record(.seek, values: ["position_ms": Self.milliseconds(clamped)])
        if !effects.usesGateway {
            seekOriginal(to: clamped)
        } else {
            startPlayback(at: clamped, scene: scene, settings: settings, keepLastFrame: true, showStartBanner: false)
        }
    }

    func jump(by delta: Double, scene: StashScene, settings: AppSettings) {
        seek(to: currentTime + delta, scene: scene, settings: settings)
    }

    func togglePlayPause(rate: Float = 1.0, scene: StashScene, settings: AppSettings) {
        guard intent.allowed, !hasCleanedUp else { return }
        WirelessDebug.record(.action, values: ["action": showsPause ? 2 : 3])
        if showsPause {
            pauseForInterruption()
            return
        }
        intent.play()
        requestedRate = rate
        waitingForPlay = false
        if isStartingGateway || isOpening { return }
        let replay = hasReachedEnd || (totalDuration > 2 && currentTime >= totalDuration - 0.5)
        hasReachedEnd = false
        if replay { currentTime = 0 }
        if errorMessage != nil || player.currentItem == nil || player.currentItem?.status == .failed || (replay && effects.usesGateway) {
            if let localFile { startLocalFile(url: localFile, startAt: currentTime) }
            else { startPlayback(at: currentTime, scene: scene, settings: settings) }
        } else {
            if replay { seekOriginal(to: 0) }
            playWhenReady(rate: rate)
        }
    }

    private func startPlayback(
        at startSec: Double,
        scene: StashScene,
        settings: AppSettings,
        keepLastFrame: Bool = false,
        showStartBanner: Bool = true
    ) {
        let selection = effects
        WirelessDebug.record(.playback, values: ["mode": selection.interpolation.multiplier, "position_ms": Self.milliseconds(startSec)])
        activeTask?.cancel()
        telemetryTask?.cancel()
        removeEndObserver()
        errorMessage = nil
        telemetryLine = nil

        releaseGateway()
        let gatewayURL = trackingGatewayURL
        statusCancellable?.cancel()
        player.pause()
        if !keepLastFrame {
            player.replaceCurrentItem(with: nil)
        }
        pendingSeek = nil
        currentTime = startSec
        isOpening = !selection.usesGateway

        if !selection.usesGateway {
            isStartingGateway = false
            statusMessage = nil
            player.pause()

            let streamURL = settings.resolveStashMediaURL(scene.paths.stream)
                ?? StashAPI.endpointURL(baseURL: settings.normalizedStashURL, path: "/scene/\(scene.id)/stream")
            let hlsFallback = StashAPI.endpointURL(baseURL: settings.normalizedStashURL, path: "/scene/\(scene.id)/stream.m3u8")
            directHLSFallbackURL = (hlsFallback != streamURL) ? hlsFallback : nil
            directFallbackStartSec = startSec
            activeTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                guard let url = streamURL else {
                    self?.isOpening = false
                    self?.errorMessage = "无法解析原画播放地址"
                    WirelessDebug.record(.playerError, values: ["code": NSURLErrorBadURL])
                    return
                }
                guard let player = self?.player else { return }
                self?.streamStartOffset = 0.0
                let item = settings.mediaItem(for: url)
                self?.observeItem(item)
                player.replaceCurrentItem(with: item)
                if startSec > 0.5 {
                    await player.seek(to: CMTime(seconds: startSec, preferredTimescale: 600))
                }
                guard let self, !Task.isCancelled, self.player.currentItem === item else { return }
                self.isOpening = false
                if item.status != .failed { self.playWhenReady() }
            }
            return
        }

        directHLSFallbackURL = nil

        isStartingGateway = true
        statusMessage = showStartBanner ? "正在启动 \(selection.title)…" : nil
        player.pause()

        let previousStart = Self.gatewayStart
        let gateway = self.gateway
        let rawStream = settings.resolveStashMediaURL(scene.paths.stream)?.absoluteString
        let height = settings.rifeMaxHeight
        let bitrate = settings.rifeBitrateMbps
        let vsrQuality = settings.rtxVsrQuality
        let hdrLuminance = settings.rtxTrueHDRLuminance
        let hdrContrast = settings.rtxTrueHDRContrast
        let hdrSaturation = settings.rtxTrueHDRSaturation
        let hdrDebanding = settings.rtxTrueHDRDebanding
        let targetWidth = height < 0 ? DisplayNativeMetrics.longEdge : 0
        let targetHeight = height < 0 ? DisplayNativeMetrics.shortEdge : 0
        activeTask = Task { [weak self] in
            await previousStart?.value
            guard !Task.isCancelled, self != nil else { return }

            do {
                // The server may already be transcoding when the view disappears.
                // Finish the start request to obtain the ID needed for the matching stop.
                let request = Task {
                    try await gateway.startSession(
                        baseURL: gatewayURL, sceneId: scene.id, streamUrl: rawStream,
                        startSec: startSec, effects: selection,
                        maxHeight: height, bitrateMbps: bitrate,
                        vsrQuality: vsrQuality,
                        hdrLuminance: hdrLuminance,
                        hdrContrast: hdrContrast,
                        hdrSaturation: hdrSaturation,
                        hdrDebanding: hdrDebanding,
                        targetWidth: targetWidth,
                        targetHeight: targetHeight
                    )
                }
                let res = try await request.value
                guard let self, !Task.isCancelled, !self.hasCleanedUp else {
                    await gateway.stopSession(baseURL: gatewayURL, sessionId: res.sessionId)
                    return
                }
                if res.duration > 0 {
                    self.totalDuration = max(self.totalDuration, res.duration)
                }
                self.activeSessionId = res.sessionId
                self.streamStartOffset = res.startSec
                self.currentTime = res.startSec
                self.telemetryLine = self.outputSummary(height: res.outHeight, fps: res.outFps,
                                                        engine: res.interpEngine, label: res.enhanceLabel)

                guard let hlsURL = settings.resolveGatewayURL(res.hlsUrl) else {
                    throw GatewayError.invalidURL
                }
                let item = AVPlayerItem(url: hlsURL)
                item.preferredForwardBufferDuration = 4.0
                self.observeItem(item)
                self.player.replaceCurrentItem(with: item)
                self.playWhenReady()
                self.isStartingGateway = false
                self.statusMessage = nil

                self.startTelemetryLoop(sessionId: res.sessionId, gatewayURL: gatewayURL)
            } catch {
                guard let self, !Task.isCancelled, !self.hasCleanedUp else { return }
                self.isStartingGateway = false
                self.statusMessage = nil
                self.errorMessage = "\(selection.title) 启动失败，\(error.localizedDescription)"
                WirelessDebug.record(.playerError, values: ["code": (error as NSError).code])
            }
        }
        Self.gatewayStart = activeTask
    }

    private func observeItem(_ item: AVPlayerItem) {
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.player.currentItem === item, !self.hasCleanedUp else { return }
                if status == .readyToPlay {
                    if !self.effects.usesGateway {
                        let duration = item.duration.seconds
                        if duration.isFinite && duration > 0 { self.totalDuration = duration }
                    }
                    if self.wantsPlayback && self.player.timeControlStatus == .paused {
                        self.playWhenReady()
                    }
                } else if status == .failed {
                    if !self.effects.usesGateway, let fallbackURL = self.directHLSFallbackURL, let settings = self.trackingSettings {
                        self.directHLSFallbackURL = nil
                        let startAt = self.directFallbackStartSec
                        self.isOpening = true
                        let fallbackItem = settings.mediaItem(for: fallbackURL)
                        self.observeItem(fallbackItem)
                        self.player.replaceCurrentItem(with: fallbackItem)
                        self.activeTask?.cancel()
                        self.activeTask = Task { [weak self] in
                            if startAt > 0.5 {
                                await self?.player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600))
                            }
                            guard let self, !Task.isCancelled, self.player.currentItem === fallbackItem else { return }
                            self.isOpening = false
                            if fallbackItem.status != .failed { self.playWhenReady() }
                        }
                        return
                    }
                    self.isOpening = false
                    WirelessDebug.record(.playerError, values: ["code": (item.error as NSError?)?.code ?? 0])
                    self.errorMessage = item.error?.localizedDescription ?? "播放器加载流失败"
                    self.isStartingGateway = false
                }
            }
        keepUpCancellable = item.publisher(for: \.isPlaybackLikelyToKeepUp)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] likely in
                guard let self, likely, self.effects.usesGateway, self.player.currentItem === item,
                      !self.hasCleanedUp, self.wantsPlayback, self.player.timeControlStatus != .playing else { return }
                self.playWhenReady()
            }
        removeEndObserver()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item, !self.hasCleanedUp else { return }
                self.hasReachedEnd = true
                self.didReachEndTick += 1
            }
        }
        stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.effects.usesGateway, self.player.currentItem === item,
                      !self.hasCleanedUp, self.wantsPlayback else { return }
                self.stallRecoveryTask?.cancel()
                self.stallRecoveryTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard let self, !Task.isCancelled, self.player.currentItem === item,
                          !self.hasCleanedUp, self.wantsPlayback,
                          self.player.timeControlStatus != .playing else { return }
                    self.playWhenReady()
                }
            }
        }
    }

    private func removeEndObserver() {
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        if let obs = stalledObserver {
            NotificationCenter.default.removeObserver(obs)
            stalledObserver = nil
        }
    }

    private func outputSummary(height: Int, fps: Double, engine: String?, label: String?) -> String {
        var parts = ["\(height)p", String(format: "%.0f fps", fps)]
        if let requested = effects.requestedInterpEngine {
            let tag = "\(effects.frameGenQuality.label) \(effects.interpolation.title)"
            parts.append(engine == requested ? tag : "网关未确认 \(effects.frameGenQuality.label)")
        }
        // A gateway can deliver interpolated frames without the requested RTX effect.
        if let label, !label.isEmpty { parts.append(label) }
        else if effects.enhancement != .off { parts.append(label == nil ? "网关未确认 RTX" : "RTX 未生效") }
        return parts.joined(separator: " · ")
    }

    private func startTelemetryLoop(sessionId: String, gatewayURL: String) {
        telemetryTask?.cancel()
        let gateway = self.gateway
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                if let t = try? await gateway.fetchTelemetry(baseURL: gatewayURL, sessionId: sessionId) {
                    guard let self, !Task.isCancelled else { break }
                    let output = self.outputSummary(height: t.outHeight, fps: t.outFps,
                                                    engine: t.interpEngine, label: t.enhanceLabel)
                    self.telemetryLine = output + String(format: "（实时生成 %.1f fps）", t.avgOutFps)
                    if let err = t.error, !err.isEmpty {
                        self.errorMessage = err
                        WirelessDebug.record(.playerError, values: ["mode": self.effects.interpolation.multiplier])
                        break
                    }
                }
                guard self != nil else { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func cleanup() {
        guard !hasCleanedUp else { return }
        WirelessDebug.record(.action, values: ["action": 4])
        hasCleanedUp = true
        pendingSeek = nil

        activeTask?.cancel()
        telemetryTask?.cancel()
        activityReportTask?.cancel()
        activityReportTask = nil

        reportActivity(isFinal: true)
        isPlaying = false
        isOpening = false
        isBuffering = false
        isDraggingSlider = false

        statusCancellable?.cancel()
        keepUpCancellable?.cancel()
        keepUpCancellable = nil
        rateCancellable?.cancel()
        rateCancellable = nil
        removeEndObserver()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)

        releaseGateway()
    }
}
