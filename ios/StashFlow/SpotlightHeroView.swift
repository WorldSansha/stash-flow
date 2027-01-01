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
        sizeClass == .regular ? 390 : 285
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $currentIndex) {
                ForEach(Array(scenes.enumerated()), id: \.element.id) { idx, scene in
                    SpotlightSlideView(
                        scene: scene,
                        heroHeight: heroHeight,
                        isWide: sizeClass == .regular,
                        onPlay: onPlay
                    )
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: heroHeight)

            // Bottom-Right Pagination Pills + Quick Arrows + Shuffle
            HStack(spacing: 10) {
                Spacer()

                if sizeClass == .regular && scenes.count > 1 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex - 1 + scenes.count) % scenes.count
                        }
                        restartAutoAdvance()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.5))
                            .clipShape(Circle())
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex + 1) % scenes.count
                        }
                        restartAutoAdvance()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.5))
                            .clipShape(Circle())
                    }
                }

                Button {
                    onShuffle()
                    currentIndex = 0
                    restartAutoAdvance()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.5))
                        .clipShape(Circle())
                }

                HStack(spacing: 6) {
                    ForEach(0..<scenes.count, id: \.self) { idx in
                        Capsule()
                            .fill(idx == currentIndex ? settings.accentColor : Color.white.opacity(0.38))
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
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.45))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(SFTheme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 8)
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

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Strictly bounded backdrop image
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

            // Cinematic multi-stop vignette scrim
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.12), location: 0.0),
                    .init(color: .black.opacity(0.42), location: 0.48),
                    .init(color: SFTheme.canvas.opacity(0.95), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                colors: [.black.opacity(0.72), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Foreground Content
            VStack(alignment: .leading, spacing: 10) {
                // Eyebrow + Metadata Pills
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                        Text("SPOTLIGHT")
                            .font(.caption2.weight(.heavy))
                            .tracking(1.1)
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(settings.accentColor)
                    .clipShape(Capsule())

                    if let spec = scene.specBadge {
                        Text(spec)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.58))
                            .clipShape(Capsule())
                    }

                    if scene.durationSeconds > 0 {
                        Text(scene.formattedDuration)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.58))
                            .clipShape(Capsule())
                    }

                    if let star = scene.starRating {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundColor(.yellow)
                            Text(String(format: "%.1f", star))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.58))
                        .clipShape(Capsule())
                    }
                }

                // Title
                Text(scene.displayTitle)
                    .font(isWide ? .title.bold() : .title3.bold())
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.65), radius: 6, x: 0, y: 2)
                    .frame(maxWidth: isWide ? 620 : .infinity, alignment: .leading)

                // Performers / Studio / Tags row
                HStack(spacing: 8) {
                    if let studio = scene.studio?.name, !studio.isEmpty {
                        Label(studio, systemImage: "building.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(settings.accentColor)
                    }
                    if let performers = scene.performers, !performers.isEmpty {
                        let names = performers.prefix(3).map(\.name).joined(separator: " · ")
                        Label(names, systemImage: "person.fill")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                    if isWide, let tags = scene.tags, !tags.isEmpty {
                        ForEach(tags.prefix(3)) { tag in
                            Text("#\(tag.name)")
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.white.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                }

                // Action Buttons
                HStack(spacing: 10) {
                    Button {
                        onPlay(scene, nil)
                    } label: {
                        let playLabel: String = {
                            if let r = scene.resumeTime, scene.resumeProgress != nil {
                                return "继续 \(formatTime(r))"
                            }
                            return "立即播放"
                        }()
                        Label(playLabel, systemImage: "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(settings.accentColor)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        onPlay(scene, .rife2x)
                    } label: {
                        Label("RIFE 2x", systemImage: "bolt.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(settings.accentColor.opacity(0.65), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        SceneDetailView(scene: scene)
                    } label: {
                        Label("详情", systemImage: "info.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.48))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.22), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, isWide ? 24 : 52)
        }
        .frame(height: heroHeight)
        .clipped()
    }
}
