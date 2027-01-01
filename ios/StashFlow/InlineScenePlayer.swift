import AVKit
import SwiftUI

struct InlineScenePlayer: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var phase
    @StateObject private var sprites = SpritePreviewManager()
    @ObservedObject var player: PlayerViewModel
    let scene: StashScene
    let expand: () -> Void
    let close: () -> Void
    let capture: (Double) -> Void
    @State private var scrub: Double?
    @State private var showBar = true

    var body: some View {
        VStack(spacing: 8) {
            Color.black.aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    VideoSurfaceView(player: player.player, videoGravity: .resizeAspect, allowsPiP: false)
                        .allowsHitTesting(false)
                }
                .overlay {
                    Color.clear.contentShape(Rectangle()).onTapGesture { showBar.toggle() }
                }
                .overlay {
                    if let error = player.errorMessage {
                        Text(error).font(.caption).padding()
                    } else if player.isBuffering || !player.hasStartedPlaying {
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
            sprites.load(vttURL: settings.resolveStashMediaURL(scene.paths.vtt),
                         spriteURL: settings.resolveStashMediaURL(scene.paths.sprite),
                         apiKey: settings.stashAPIKey)
        }
        .onDisappear { sprites.cancel() }
        .onChange(of: phase) { if $0 == .background { player.player.pause() } }
        .onChange(of: player.didReachEndTick) { _ in showBar = true }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                player.togglePlayPause(scene: scene, settings: settings)
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 32, height: 40)
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            Text(formatTime(scrub ?? player.currentTime)).font(.caption.monospacedDigit())
            Slider(value: Binding(get: { scrub ?? player.currentTime }, set: { scrub = $0 }),
                   in: 0...player.totalDuration, onEditingChanged: { dragging in
                if !dragging, let position = scrub {
                    player.seek(to: position, scene: scene, settings: settings)
                    scrub = nil
                }
            }).tint(SFTheme.accent)
            Button {
                player.player.pause()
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
        .padding(.horizontal, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(10)
    }

    private var timeline: some View {
        let count = min(60, max(1, Int(ceil(player.totalDuration / 10))))
        let step = player.totalDuration / Double(count)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { i in
                    let time = step * Double(i)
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
                                    Text(formatTime(time)).font(.caption2.monospacedDigit())
                                        .padding(3).background(.black.opacity(0.7)).cornerRadius(4).padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay {
                                    if player.currentTime >= time && player.currentTime < time + step {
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
