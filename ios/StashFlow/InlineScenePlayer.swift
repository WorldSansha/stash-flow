import AVFoundation
import SwiftUI

struct InlinePlayerControls: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var player: PlayerViewModel
    let scene: StashScene
    let rate: Float
    let expand: () -> Void
    let close: () -> Void
    let capture: ((Double) -> Void)?

    @State private var scrub: Double?
    @State private var showBar = true
    @State private var isMuted = false
    @State private var autoHideTask: Task<Void, Never>?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) { showBar.toggle() }
                scheduleAutoHide()
            }
            .overlay {
                Group {
                    if let error = player.errorMessage {
                        Text(error).font(.caption).lineLimit(3).multilineTextAlignment(.center)
                            .padding(8).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.horizontal, 12)
                    } else if !player.waitingForPlay && (player.isBuffering || player.isStartingGateway || !player.hasStartedPlaying) {
                        ProgressView().tint(.white)
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                if showBar || player.errorMessage != nil { topBar }
            }
            .overlay(alignment: .bottom) {
                if showBar { transport }
            }
            .foregroundColor(SFTheme.ink)
            .buttonStyle(.plain)
            .onAppear {
                isMuted = player.player.isMuted
                scheduleAutoHide()
            }
            .onDisappear {
                autoHideTask?.cancel()
                scrub = nil
            }
            .onChange(of: scene.id) { _ in
                scrub = nil
                showBar = true
                scheduleAutoHide()
            }
            .onChange(of: player.isPlaying) { playing in
                if !playing { showBar = true }
                scheduleAutoHide()
            }
            .onChange(of: player.didReachEndTick) { _ in
                autoHideTask?.cancel()
                showBar = true
            }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard showBar, player.isPlaying, scrub == nil else { return }
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, scrub == nil, player.isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.2)) { showBar = false }
        }
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            Button {
                player.player.isMuted.toggle()
                isMuted = player.player.isMuted
                scheduleAutoHide()
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .sfGlassCircle(size: 36)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(isMuted ? "取消静音" : "静音")
            if let capture {
                Button {
                    player.pauseForInterruption()
                    capture(player.currentTime)
                } label: {
                    Image(systemName: "camera")
                        .sfGlassCircle(size: 36)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(!player.hasStartedPlaying || player.isStartingGateway)
                .accessibilityLabel("将当前画面设为封面")
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .sfGlassCircle(size: 36)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭内嵌播放器")
        }
        .font(.subheadline.bold())
        .padding(6)
    }

    private var transport: some View {
        let position = scrub ?? player.currentTime
        return HStack(spacing: 4) {
            Button {
                player.togglePlayPause(rate: player.mode == .original ? rate : 1, scene: scene, settings: settings)
                scheduleAutoHide()
            } label: {
                Image(systemName: player.showsPause ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(player.showsPause ? "暂停" : "播放")

            // Neither a wider timestamp nor an optional capture button may shift the track.
            Text(formatTime(position))
                .font(.caption.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(width: 60, alignment: .leading)
                .accessibilityIdentifier("player.elapsed")

            InteractiveProgressBar(
                currentTime: position,
                totalDuration: max(1, player.totalDuration),
                isDragging: scrub != nil,
                accentColor: settings.accentColor,
                loopStartA: nil, loopEndB: nil,
                markers: scene.sceneMarkers ?? [],
                seekStep: 10,
                onScrubChanged: { time in
                    guard player.canInteract else { return }
                    if scrub == nil { autoHideTask?.cancel() }
                    scrub = time
                },
                onScrubEnded: { time in
                    if player.canInteract {
                        player.seek(to: time, scene: scene, settings: settings)
                    }
                    scrub = nil
                    scheduleAutoHide()
                },
                onScrubCancelled: {
                    scrub = nil
                    scheduleAutoHide()
                }
            )
            .id(scene.id)
            .transaction { $0.disablesAnimations = true }
            .frame(height: 44)
            .disabled(!player.hasStartedPlaying || player.isStartingGateway || player.totalDuration <= 0)

            Button(action: expand) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("全屏播放")
            .disabled(!player.hasStartedPlaying)
        }
        .font(.body.weight(.semibold))
        .padding(.horizontal, 6)
        .sfGlassCapsule()
        .padding(8)
    }
}

struct InlinePlayerTimeline: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var player: PlayerViewModel
    let scene: StashScene
    @ObservedObject var sprites: SpritePreviewManager

    var body: some View {
        let times = sprites.sampleTimes(duration: player.totalDuration)
        let active = times.lastIndex { $0 <= player.currentTime }
        let showTenths = (times.last ?? 0) < 10
        if !times.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(times.indices, id: \.self) { i in
                        let time = times[i]
                        if let image = sprites.thumbnail(at: time) {
                            let label = showTenths ? String(format: "%.1fs", time) : formatTime(time)
                            Button {
                                player.seek(to: time, scene: scene, settings: settings)
                            } label: {
                                Color.black.frame(width: 104, height: 58)
                                    .overlay {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    }
                                    .overlay(alignment: .bottomTrailing) {
                                        Text(label).font(.caption2.monospacedDigit())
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
                            .accessibilityLabel("跳转到 \(label)")
                        }
                    }
                }
            }
            .frame(height: 58)
            .id(scene.id)
        }
    }
}
