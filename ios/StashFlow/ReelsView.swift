import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct ReelsView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var scenes: [StashScene] = []
    @State private var currentIndex: Int = 0
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var isMuted: Bool = false
    @State private var isPlaying: Bool = true
    @State private var dragOffsetY: CGFloat = 0

    @State private var player = AVPlayer()
    @State private var loopObserver: NSObjectProtocol?
    @State private var launchRequest: PlaybackLaunchRequest?

    private let api = StashAPI()

    private var currentScene: StashScene? {
        guard currentIndex >= 0 && currentIndex < scenes.count else { return nil }
        return scenes[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading && scenes.isEmpty {
                ProgressView("正在随机抽取探索视频流...")
                    .tint(.cyan)
                    .foregroundColor(.white)
            } else if let errorMessage, scenes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.tv")
                        .font(.system(size: 44))
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button("重试") {
                        Task { await loadBatch(reset: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if let scene = currentScene {
                ZStack {
                    ReelsVideoSurface(player: player)
                        .ignoresSafeArea()
                        .offset(y: dragOffsetY)

                    // Gradient scrim for readability
                    VStack {
                        LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 110)
                        Spacer()
                        LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 240)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    // Tap to play/pause + vertical swipe to next/prev
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isPlaying {
                                player.pause()
                                isPlaying = false
                            } else {
                                player.play()
                                isPlaying = true
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 30)
                                .onChanged { value in
                                    dragOffsetY = value.translation.height * 0.35
                                }
                                .onEnded { value in
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        dragOffsetY = 0
                                    }
                                    if value.translation.height < -70 {
                                        goNext()
                                    } else if value.translation.height > 70 {
                                        goPrevious()
                                    }
                                }
                        )

                    if !isPlaying {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 68))
                            .foregroundColor(.white.opacity(0.85))
                            .allowsHitTesting(false)
                    }

                    // Overlay UI
                    VStack {
                        // Top bar
                        HStack {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .foregroundColor(.cyan)
                                Text("随机探索 (\(currentIndex + 1)/\(scenes.count))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55))
                            .clipShape(Capsule())

                            Spacer()

                            Button {
                                Task { await loadBatch(reset: true) }
                            } label: {
                                Label("换一批", systemImage: "shuffle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(.black.opacity(0.55))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 14)

                        Spacer()

                        // Bottom info + right action rail
                        HStack(alignment: .bottom, spacing: 16) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(scene.displayTitle)
                                    .font(.title3.bold())
                                    .foregroundColor(.white)
                                    .lineLimit(2)

                                HStack(spacing: 10) {
                                    if let spec = scene.specBadge {
                                        Text(spec)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(.white.opacity(0.18))
                                            .clipShape(Capsule())
                                    }
                                    if scene.durationSeconds > 0 {
                                        Text(scene.formattedDuration)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(.white.opacity(0.85))
                                    }
                                    if let studio = scene.studio?.name, !studio.isEmpty {
                                        Text(studio)
                                            .font(.caption)
                                            .foregroundColor(.cyan)
                                            .lineLimit(1)
                                    }
                                }
                                .foregroundColor(.white)

                                if let tags = scene.tags, !tags.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(tags.prefix(6)) { tag in
                                                Text("#\(tag.name)")
                                                    .font(.caption2)
                                                    .foregroundColor(.white.opacity(0.9))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(.black.opacity(0.45))
                                                    .clipShape(Capsule())
                                            }
                                        }
                                    }
                                }

                                HStack(spacing: 10) {
                                    Button {
                                        player.pause()
                                        isPlaying = false
                                        launchRequest = PlaybackLaunchRequest(
                                            scene: scene,
                                            startAt: 0,
                                            preferredMode: .original,
                                            playlist: scenes
                                        )
                                    } label: {
                                        Label("看完整版", systemImage: "play.fill")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.cyan)
                                    .foregroundColor(.black)

                                    Button {
                                        player.pause()
                                        isPlaying = false
                                        launchRequest = PlaybackLaunchRequest(
                                            scene: scene,
                                            startAt: 0,
                                            preferredMode: .rife2x,
                                            playlist: scenes
                                        )
                                    } label: {
                                        Text("RIFE 2x")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.cyan)
                                }
                                .padding(.top, 2)
                            }

                            Spacer(minLength: 8)

                            // Right vertical action rail
                            VStack(spacing: 18) {
                                Button {
                                    goPrevious()
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.headline)
                                        .foregroundColor(currentIndex > 0 ? .white : .white.opacity(0.3))
                                        .frame(width: 44, height: 44)
                                        .background(.black.opacity(0.55))
                                        .clipShape(Circle())
                                }
                                .disabled(currentIndex <= 0)

                                Button {
                                    goNext()
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .frame(width: 44, height: 44)
                                        .background(.black.opacity(0.55))
                                        .clipShape(Circle())
                                }

                                Button {
                                    isMuted.toggle()
                                    player.isMuted = isMuted
                                } label: {
                                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .frame(width: 44, height: 44)
                                        .background(.black.opacity(0.55))
                                        .clipShape(Circle())
                                }

                                Button {
                                    Task { await incrementCurrentO() }
                                } label: {
                                    VStack(spacing: 2) {
                                        Image(systemName: "flame.fill")
                                            .font(.title3)
                                            .foregroundColor(.orange)
                                        Text("\(scene.oCounter ?? 0)")
                                            .font(.caption2.monospacedDigit().bold())
                                            .foregroundColor(.white)
                                    }
                                    .frame(width: 48, height: 48)
                                    .background(.black.opacity(0.55))
                                    .clipShape(Circle())
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 22)
                    }
                }
            }
        }
        .task {
            if scenes.isEmpty {
                await loadBatch(reset: true)
            } else {
                playCurrent()
            }
        }
        .onDisappear {
            player.pause()
            isPlaying = false
            removeLoopObserver()
        }
        .fullScreenCover(item: $launchRequest, onDismiss: {
            playCurrent()
        }) { req in
            PlayerView(
                scene: req.scene,
                initialStartTime: req.startAt,
                initialMode: req.preferredMode,
                playlist: req.playlist
            )
            .environmentObject(settings)
        }
    }

    private func loadBatch(reset: Bool) async {
        isLoading = true
        errorMessage = nil
        do {
            let res = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: 25,
                sort: .random,
                descending: true
            )
            if reset {
                scenes = res.scenes
                currentIndex = 0
            } else {
                let existing = Set(scenes.map(\.id))
                scenes.append(contentsOf: res.scenes.filter { !existing.contains($0.id) })
            }
            playCurrent()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func goNext() {
        guard !scenes.isEmpty else { return }
        if currentIndex + 1 < scenes.count {
            currentIndex += 1
            playCurrent()
            if currentIndex >= scenes.count - 3 {
                Task { await loadBatch(reset: false) }
            }
        } else {
            Task { await loadBatch(reset: false) }
        }
    }

    private func goPrevious() {
        guard currentIndex > 0 else { return }
        currentIndex -= 1
        playCurrent()
    }

    private func playCurrent() {
        removeLoopObserver()
        guard let scene = currentScene else { return }
        let url = settings.resolveStashMediaURL(scene.paths.preview)
            ?? settings.resolveStashMediaURL(scene.paths.stream)
        guard let url else { return }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.isMuted = isMuted
        player.play()
        isPlaying = true

        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            player.seek(to: .zero)
            player.play()
        }
    }

    private func removeLoopObserver() {
        if let obs = loopObserver {
            NotificationCenter.default.removeObserver(obs)
            loopObserver = nil
        }
    }

    private func incrementCurrentO() async {
        guard currentIndex >= 0 && currentIndex < scenes.count else { return }
        let sceneId = scenes[currentIndex].id
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        if let newCount = try? await api.incrementSceneO(
            baseURL: settings.normalizedStashURL,
            apiKey: settings.stashAPIKey,
            id: sceneId
        ) {
            scenes[currentIndex].oCounter = newCount
        }
    }
}

private struct ReelsVideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
