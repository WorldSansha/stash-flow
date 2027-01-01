import AVKit
import SwiftUI

struct InlineScenePlayer: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @StateObject private var sprites = SpritePreviewManager()
    @ObservedObject var player: PlayerViewModel
    let scene: StashScene
    let expand: () -> Void
    let close: () -> Void
    let capture: (Double) -> Void
    @State private var scrub: Double?
    @State private var showBar = true
    @State private var isMuted = false
    @State private var autoHideTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            Color.black.aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    VideoSurfaceView(player: player.player, videoGravity: .resizeAspect, allowsPiP: false)
                        .allowsHitTesting(false)
                }
                .overlay {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showBar.toggle()
                        }
                        if showBar { scheduleAutoHide() } else { autoHideTask?.cancel() }
                    }
                }
                .overlay {
                    if let error = player.errorMessage {
                        Text(error).font(.caption).padding()
                    } else if !player.waitingForPlay && (player.isBuffering || !player.hasStartedPlaying) {
                        ProgressView()
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showBar || player.errorMessage != nil {
                        Button(action: close) {
                            Image(systemName: "xmark").font(.subheadline.bold())
                                .frame(width: 34, height: 34).background(.ultraThinMaterial, in: Circle())
                        }
                        .padding(10)
                        .accessibilityLabel("关闭内嵌播放器")
                    }
                }
                .overlay(alignment: .bottom) {
                    if showBar { controls }
                }
                .foregroundColor(SFTheme.ink)
                .buttonStyle(.plain)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(SFTheme.border))
            if sprites.isReady {
                timeline
            }
        }
        .onAppear {
            isMuted = player.player.isMuted
            sprites.load(vttURL: settings.resolveStashMediaURL(scene.paths.vtt),
                         spriteURL: settings.resolveStashMediaURL(scene.paths.sprite),
                         apiKey: settings.stashAPIKey)
            scheduleAutoHide()
        }
        .onDisappear {
            autoHideTask?.cancel()
            sprites.cancel()
        }
        .onChange(of: phase == .active && mediaAllowed) { allowed in
            player.updateAccess(allowed: allowed, background: phase == .background)
            if !allowed {
                autoHideTask?.cancel()
                showBar = true
                scrub = nil
            }
        }
        .onChange(of: player.isPlaying) { playing in
            if playing { scheduleAutoHide() } else { showBar = true }
        }
        .onChange(of: player.didReachEndTick) { _ in
            autoHideTask?.cancel()
            showBar = true
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, scrub == nil, player.isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showBar = false
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                player.togglePlayPause(scene: scene, settings: settings)
                scheduleAutoHide()
            } label: {
                Image(systemName: player.showsPause ? "pause.fill" : "play.fill")
                    .frame(width: 32, height: 40)
            }
            .accessibilityLabel(player.showsPause ? "暂停" : "播放")
            Text(formatTime(scrub ?? player.currentTime)).font(.caption.monospacedDigit())
            Slider(value: Binding(get: { scrub ?? player.currentTime }, set: { scrub = $0 }),
                   in: 0...max(1, player.totalDuration), onEditingChanged: { dragging in
                if dragging {
                    autoHideTask?.cancel()
                } else if let position = scrub {
                    player.seek(to: position, scene: scene, settings: settings)
                    scrub = nil
                    scheduleAutoHide()
                }
            }).tint(SFTheme.accent)
            Button {
                isMuted.toggle()
                player.player.isMuted = isMuted
                scheduleAutoHide()
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 32, height: 40)
            }
            .accessibilityLabel(isMuted ? "取消静音" : "静音")
            Button {
                player.pauseForInterruption()
                capture(player.currentTime)
            } label: {
                Image(systemName: "camera").frame(width: 34, height: 40)
            }
            .disabled(!player.hasStartedPlaying)
            .accessibilityLabel("将当前画面设为封面")
            Button(action: expand) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 34, height: 40)
            }
            .accessibilityLabel("全屏播放")
            .disabled(!player.hasStartedPlaying)
        }
        .font(.body.weight(.semibold))
        .padding(.horizontal, 10)
        .sfGlassCapsule()
        .padding(10)
    }

    private var timeline: some View {
        let times = sprites.sampleTimes(duration: player.totalDuration)
        let position = scrub ?? player.currentTime
        let active = times.lastIndex { $0 <= position }
        let showTenths = (times.last ?? 0) < 10
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 4) {
                ForEach(times.indices, id: \.self) { i in
                    let time = times[i]
                    if let image = sprites.thumbnail(at: time) {
                        Button {
                            player.seek(to: time, scene: scene, settings: settings)
                            showBar = true
                        } label: {
                            Color.black.frame(width: 104, height: 58)
                                .overlay {
                                    Image(uiImage: image).resizable().scaledToFill()
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    Text(showTenths ? String(format: "%.1fs", time) : formatTime(time))
                                        .font(.caption2.monospacedDigit())
                                        .padding(3).background(.black.opacity(0.7)).cornerRadius(4).padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay {
                                    if active == i {
                                        RoundedRectangle(cornerRadius: 6).strokeBorder(SFTheme.accent, lineWidth: 2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(height: 58)
    }
}
