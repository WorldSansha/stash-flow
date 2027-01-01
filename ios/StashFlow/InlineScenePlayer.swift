import AVFoundation
import SwiftUI

struct InlinePlayerControls<Info: View, Progress: View>: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var player: PlayerViewModel
    let scene: StashScene
    let rate: Float
    let showBar: Bool
    let info: Info
    let progress: Progress
    let scheduleAutoHide: () -> Void
    let openSettings: () -> Void
    let expand: () -> Void
    let close: () -> Void
    let capture: ((Double) -> Void)?

    @Binding var isMuted: Bool

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay {
                if !player.waitingForPlay && (player.isBuffering || player.isStartingGateway || !player.hasStartedPlaying) {
                    ProgressView().tint(.white).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if showBar { topBar.transition(.opacity) }
            }
            .overlay(alignment: .bottom) {
                if showBar { transport.transition(.opacity) }
            }
            .animation(.easeInOut(duration: 0.22), value: showBar)
            .foregroundColor(SFTheme.ink)
            .buttonStyle(.plain)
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
            info
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .allowsHitTesting(false)
            Button(action: openSettings) {
                Image(systemName: "slider.horizontal.3")
                    .sfGlassCircle(size: 36)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("播放器设置")
            Button(action: close) {
                Image(systemName: "xmark")
                    .sfGlassCircle(size: 36)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭内嵌播放器")
        }
        .font(.subheadline.bold())
        .padding(6)
        .background {
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }

    private var transport: some View {
        HStack(spacing: 4) {
            Button {
                player.togglePlayPause(rate: player.effects.usesGateway ? 1 : rate, scene: scene, settings: settings)
                scheduleAutoHide()
            } label: {
                Image(systemName: player.showsPause ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(player.showsPause ? "暂停" : "播放")

            progress
                .transaction { $0.disablesAnimations = true }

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

struct InlinePlayerTimeline: View, Equatable {
    @EnvironmentObject private var settings: AppSettings
    let player: PlayerViewModel
    let scene: StashScene
    let sprites: SpritePreviewManager
    let times: [Double]
    let active: Int?

    // Playback ticks between two thumbnail boundaries don't change this strip.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.player === rhs.player && lhs.sprites === rhs.sprites &&
        lhs.scene.id == rhs.scene.id && lhs.active == rhs.active && lhs.times == rhs.times
    }

    var body: some View {
        let showTenths = (times.last ?? 0) < 10
        if !times.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(times.indices, id: \.self) { i in
                        let time = times[i]
                        let label = showTenths ? String(format: "%.1fs", time) : formatTime(time)
                        Button {
                            player.seek(to: time, scene: scene, settings: settings)
                        } label: {
                            Color.black.frame(width: 104, height: 58)
                                .overlay {
                                    if let image = sprites.thumbnail(at: time) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    }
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
            .frame(height: 58)
            .id(scene.id)
        }
    }
}
