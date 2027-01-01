import AVFoundation
import AVKit
import Combine
import SwiftUI

struct PlayerView: View {
    let scene: StashScene

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var vm = PlayerViewModel()
    @State private var showControls: Bool = true
    @State private var hideControlsTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VideoSurfaceView(player: vm.player)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                    if showControls {
                        scheduleAutoHide()
                    }
                }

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
            }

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
                            vm.switchMode(to: .original, scene: scene, settings: settings)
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

            if showControls {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(true)
        .task {
            vm.startInitial(scene: scene, settings: settings)
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            vm.cleanup(gatewayBaseURL: settings.normalizedGatewayURL)
        }
    }

    private var controlsOverlay: some View {
        VStack {
            // Top bar
            HStack(spacing: 14) {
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
                    Text(scene.displayTitle)
                        .font(.headline)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let telemetry = vm.telemetryLine {
                        Text(telemetry)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.green)
                    } else if let spec = scene.specBadge {
                        Text("原画 · \(spec)")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }

                Spacer()

                Picker("模式", selection: Binding(
                    get: { vm.mode },
                    set: { newMode in
                        vm.switchMode(to: newMode, scene: scene, settings: settings)
                        scheduleAutoHide()
                    }
                )) {
                    ForEach(PlaybackMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 290)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .background(
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Center transport buttons
            if !vm.isStartingGateway {
                HStack(spacing: 42) {
                    Button {
                        vm.jump(by: -15, scene: scene, settings: settings)
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.system(size: 30))
                            .foregroundColor(.white)
                    }

                    Button {
                        vm.togglePlayPause()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: vm.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 62))
                            .foregroundColor(.white)
                    }

                    Button {
                        vm.jump(by: 15, scene: scene, settings: settings)
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.system(size: 30))
                            .foregroundColor(.white)
                    }
                }
            }

            Spacer()

            // Bottom timeline bar
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Text(formatTime(vm.isDraggingSlider ? vm.sliderTime : vm.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white)
                        .frame(width: 64, alignment: .leading)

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
                                vm.seek(to: vm.sliderTime, scene: scene, settings: settings)
                                scheduleAutoHide()
                            }
                        }
                    )
                    .tint(vm.mode == .original ? .white : .cyan)

                    Text(formatTime(vm.totalDuration))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 64, alignment: .trailing)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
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
        vm.cleanup(gatewayBaseURL: settings.normalizedGatewayURL)
        dismiss()
    }
}

private struct VideoSurfaceView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        vc.allowsPictureInPicturePlayback = false
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}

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
    private var activeSessionId: String?
    private var streamStartOffset: Double = 0.0
    private var timeObserverToken: Any?
    private var statusCancellable: AnyCancellable?
    private var rateCancellable: AnyCancellable?
    private var activeTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let sec = time.seconds
            if sec.isFinite && sec >= 0 {
                self.currentTime = min(self.totalDuration, self.streamStartOffset + sec)
            }
        }

        rateCancellable = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = (status == .playing)
                self.isBuffering = (status == .waitingToPlayAtSpecifiedRate)
            }
    }

    func startInitial(scene: StashScene, settings: AppSettings) {
        totalDuration = max(1.0, scene.durationSeconds)
        let initialMode = settings.defaultPlaybackMode
        mode = initialMode
        startPlayback(mode: initialMode, at: 0.0, scene: scene, settings: settings)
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

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.play()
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

    func cleanup(gatewayBaseURL: String) {
        activeTask?.cancel()
        telemetryTask?.cancel()
        statusCancellable?.cancel()
        rateCancellable?.cancel()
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
