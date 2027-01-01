import SwiftUI

struct SpotlightHeroView: View {
    let scenes: [StashScene]
    let onPlay: (StashScene, PlaybackMode?) -> Void
    let onShuffle: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var currentIndex: Int = 0
    @State private var autoAdvanceTask: Task<Void, Never>?

    private var heroHeight: CGFloat {
        sizeClass == .regular ? 500 : 380
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $currentIndex) {
                ForEach(Array(scenes.enumerated()), id: \.element.id) { idx, scene in
                    SpotlightSlideView(
                        scene: scene,
                        heroHeight: heroHeight,
                        isWide: sizeClass == .regular,
                        onPlay: onPlay,
                        onShuffle: {
                            onShuffle()
                            currentIndex = 0
                            restartAutoAdvance()
                        }
                    )
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: heroHeight)

            // Centered Pagination Indicator Dots at Very Bottom
            if scenes.count > 1 {
                HStack(spacing: 7) {
                    ForEach(0..<scenes.count, id: \.self) { idx in
                        Capsule()
                            .fill(idx == currentIndex ? Color.white : Color.white.opacity(0.35))
                            .frame(width: idx == currentIndex ? 22 : 7, height: 7)
                            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: currentIndex)
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    currentIndex = idx
                                }
                                restartAutoAdvance()
                            }
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(SFTheme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 18, x: 0, y: 10)
        .padding(.horizontal, 20)
        .onAppear {
            restartAutoAdvance()
        }
        .onDisappear {
            autoAdvanceTask?.cancel()
            autoAdvanceTask = nil
        }
        .onChange(of: scenes.count) { newCount in
            if currentIndex >= newCount {
                currentIndex = 0
            }
            restartAutoAdvance()
        }
    }

    private func restartAutoAdvance() {
        autoAdvanceTask?.cancel()
        guard scenes.count > 1 else { return }
        autoAdvanceTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                guard !Task.isCancelled, scenes.count > 1 else { break }
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        currentIndex = (currentIndex + 1) % scenes.count
                    }
                }
            }
        }
    }
}

private struct SpotlightSlideView: View {
    let scene: StashScene
    let heroHeight: CGFloat
    let isWide: Bool
    let onPlay: (StashScene, PlaybackMode?) -> Void
    let onShuffle: () -> Void

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ZStack(alignment: .bottom) {
            // Strictly bounded full-bleed backdrop image
            SFTheme.surfaceElevated
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)
                .overlay {
                    CachedAsyncImage(
                        url: settings.resolveStashMediaURL(scene.paths.screenshot),
                        apiKey: settings.stashAPIKey,
                        contentMode: .fill
                    ) {
                        Image(systemName: "film")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                    }
                }
                .clipped()

            // Balanced bottom-up cinema gradient for crisp centered typography
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.08), location: 0.0),
                    .init(color: .black.opacity(0.30), location: 0.42),
                    .init(color: .black.opacity(0.76), location: 0.76),
                    .init(color: SFTheme.canvas.opacity(0.96), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // All-Centered Foreground Stack
            VStack(spacing: 12) {
                // Centered Metadata Row
                HStack(spacing: 8) {
                    if let studio = scene.studio?.name, !studio.isEmpty {
                        Text(studio)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(settings.accentColor)
                    }
                    if let spec = scene.specBadge {
                        Text(spec)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.16))
                            .clipShape(Capsule())
                    }
                    if scene.durationSeconds > 0 {
                        Text(scene.formattedDuration)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundColor(.white.opacity(0.9))
                    }
                    if let star = scene.starRating {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.yellow)
                            Text(String(format: "%.1f", star))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundColor(.white)
                        }
                    }
                }

                // Centered Bold Title
                Text(scene.displayTitle)
                    .font(isWide ? .largeTitle.bold() : .title2.bold())
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.7), radius: 8, x: 0, y: 2)
                    .frame(maxWidth: isWide ? 680 : .infinity)

                // Centered Performers / Tags Subtitle
                if let performers = scene.performers, !performers.isEmpty {
                    Text(performers.prefix(4).map(\.name).joined(separator: "  ·  "))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                } else if let tags = scene.tags, !tags.isEmpty {
                    Text(tags.prefix(5).map { "#\($0.name)" }.joined(separator: "   "))
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.78))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                }

                // Centered Action Buttons (Play + Shuffle + Details)
                HStack(spacing: 12) {
                    Button {
                        onPlay(scene, nil)
                    } label: {
                        let playLabel: String = {
                            if let r = scene.resumeTime, scene.resumeProgress != nil {
                                return "继续播放 \(formatTime(r))"
                            }
                            return "播放"
                        }()
                        Label(playLabel, systemImage: "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 26)
                            .padding(.vertical, 12)
                            .background(Color.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onShuffle) {
                        Label("随机", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        SceneDetailView(scene: scene)
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.title3)
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.25), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.bottom, 44)
        }
        .frame(height: heroHeight)
        .clipped()
    }
}
