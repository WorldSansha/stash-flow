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
        let screenH = UIScreen.main.bounds.height
        if sizeClass == .regular {
            return min(max(screenH * 0.78, 520), 760)
        } else {
            return min(max(screenH * 0.68, 460), 620)
        }
    }

    var body: some View {
        ZStack {
            TabView(selection: $currentIndex) {
                ForEach(Array(scenes.enumerated()), id: \.element.id) { idx, scene in
                    AbyssSpotlightSlide(
                        scene: scene,
                        heroHeight: heroHeight,
                        isWide: sizeClass == .regular,
                        isActive: idx == currentIndex,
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

            // Top-Center Eyebrow ("随机推荐")
            VStack {
                Text("随机推荐")
                    .font(.system(size: 13.5, weight: .bold))
                    .tracking(2.2)
                    .foregroundColor(Color(white: 0.78))
                    .padding(.top, sizeClass == .regular ? 32 : 22)
                Spacer()
            }
            .allowsHitTesting(false)

            // Left / Right Vertically Centered Circular Nav Arrows
            if scenes.count > 1 {
                HStack {
                    Button {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex - 1 + scenes.count) % scenes.count
                        }
                        restartAutoAdvance()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(white: 0.96))
                            .frame(width: 46, height: 46)
                            .background(Color(white: 0.18).opacity(0.56))
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.16), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex + 1) % scenes.count
                        }
                        restartAutoAdvance()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(white: 0.96))
                            .frame(width: 46, height: 46)
                            .background(Color(white: 0.18).opacity(0.56))
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.16), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }

            // Bottom-Center Frosted Pagination Dots Capsule (8 items)
            if scenes.count > 1 {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        ForEach(0..<scenes.count, id: \.self) { idx in
                            Capsule()
                                .fill(idx == currentIndex ? Color(white: 0.97) : Color(white: 0.96).opacity(0.55))
                                .frame(width: idx == currentIndex ? 20 : 7, height: 7)
                                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: currentIndex)
                                .onTapGesture {
                                    withAnimation(.easeInOut(duration: 0.35)) {
                                        currentIndex = idx
                                    }
                                    restartAutoAdvance()
                                }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(white: 0.18).opacity(0.56))
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .padding(.bottom, sizeClass == .regular ? 24 : 16)
                }
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: sizeClass == .regular ? 18 : 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: sizeClass == .regular ? 18 : 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.48), radius: 24, x: 0, y: 14)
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
                try? await Task.sleep(nanoseconds: 9_000_000_000)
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

private struct AbyssSpotlightSlide: View {
    let scene: StashScene
    let heroHeight: CGFloat
    let isWide: Bool
    let isActive: Bool
    let onPlay: (StashScene, PlaybackMode?) -> Void
    let onShuffle: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @State private var kenBurnsExpanded: Bool = false

    private var adaptiveTitleFontSize: CGFloat {
        let len = scene.displayTitle.count
        if isWide {
            if len <= 18 { return 54 }
            if len <= 32 { return 44 }
            if len <= 52 { return 34 }
            return 28
        } else {
            if len <= 18 { return 32 }
            if len <= 32 { return 26 }
            return 22
        }
    }

    var body: some View {
        ZStack {
            // 1. Full-bleed cover image with slow AbyssStash Ken Burns zoom
            Color.black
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
                    .scaleEffect(kenBurnsExpanded ? 1.08 : 1.01)
                    .animation(.linear(duration: 9.0), value: kenBurnsExpanded)
                }
                .clipped()

            // 2. Uniform solid black scrim
            Color.black.opacity(0.56)

            // 3. Dead-Center Content Stack — EVERY pill is an independent real NavigationLink!
            VStack(spacing: 16) {
                NavigationLink {
                    SceneDetailView(scene: scene)
                } label: {
                    VStack(spacing: 12) {
                        Text(scene.displayTitle)
                            .font(.system(size: adaptiveTitleFontSize, weight: .bold))
                            .foregroundColor(Color(white: 0.96))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .shadow(color: .black.opacity(0.58), radius: 14, x: 0, y: 6)
                            .frame(maxWidth: isWide ? 760 : .infinity)

                        if let details = scene.details?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !details.isEmpty {
                            Text(details)
                                .font(.system(size: isWide ? 15.5 : 14))
                                .foregroundColor(Color(white: 0.78))
                                .multilineTextAlignment(.center)
                                .lineSpacing(4)
                                .lineLimit(isWide ? 3 : 2)
                                .frame(maxWidth: 620)
                        }
                    }
                }
                .buttonStyle(.plain)

                // Attributes: Meta Pills Row (Studio & Performers clickable!) + Blue Tags Row (every tag clickable!)
                VStack(spacing: 8) {
                    metaPillsRow
                    if let tags = scene.tags, !tags.isEmpty {
                        tagsPillsRow(tags)
                    }
                }
            }
            .padding(.horizontal, isWide ? 80 : 28)
            .padding(.bottom, 54)

            // 4. Bottom-Center Action Row (播放 + 更换)
            VStack {
                Spacer()
                HStack(spacing: 11) {
                    Button {
                        onPlay(scene, nil)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text("播放")
                                .font(.system(size: 14.5, weight: .bold))
                        }
                        .foregroundColor(Color(red: 0.05, green: 0.05, blue: 0.055))
                        .frame(minWidth: 102, minHeight: 44)
                        .padding(.horizontal, 18)
                        .background(Color(red: 0.96, green: 0.96, blue: 0.97))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onShuffle) {
                        HStack(spacing: 8) {
                            Image(systemName: "shuffle")
                                .font(.system(size: 13, weight: .semibold))
                            Text("更换")
                                .font(.system(size: 14.5, weight: .bold))
                        }
                        .foregroundColor(Color(white: 0.96))
                        .frame(minWidth: 102, minHeight: 44)
                        .padding(.horizontal, 18)
                        .background(Color(white: 0.18).opacity(0.62))
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, isWide ? 74 : 62)
            }
        }
        .frame(height: heroHeight)
        .clipped()
        .onAppear {
            if isActive {
                kenBurnsExpanded = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    kenBurnsExpanded = true
                }
            }
        }
        .onChange(of: isActive) { active in
            if active {
                kenBurnsExpanded = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    kenBurnsExpanded = true
                }
            } else {
                kenBurnsExpanded = false
            }
        }
    }

    // MARK: - AbyssStash Interactive Color-Coded Meta Pills

    private var metaPillsRow: some View {
        let gold = SFTheme.gold
        let lavender = SFTheme.lavender

        return HStack(spacing: 8) {
            if let star = scene.starRating {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(gold)
                    Text(String(format: "%.1f", star))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundColor(Color(white: 0.96))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color(white: 0.18).opacity(0.70))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(gold.opacity(0.32), lineWidth: 1))
            }

            if let res = scene.resolutionLabel {
                defaultMetaPill(res)
            }

            if scene.durationSeconds > 0 {
                defaultMetaPill(scene.formattedDuration)
            }

            if let date = scene.date, !date.isEmpty {
                defaultMetaPill(date)
            }

            // REAL clickable Studio pill
            if let studio = scene.studio, !studio.name.isEmpty {
                NavigationLink {
                    LibraryView(
                        title: studio.name,
                        initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
                        isRootTab: false
                    )
                } label: {
                    Text(studio.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(gold)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(gold.opacity(0.15))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(gold.opacity(0.32), lineWidth: 1))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }

            // REAL clickable Performer pills
            if let performers = scene.performers, !performers.isEmpty {
                ForEach(performers.prefix(2)) { perf in
                    NavigationLink {
                        LibraryView(
                            title: perf.name,
                            initialFilter: SceneQueryFilter(performerId: perf.id, performerName: perf.name),
                            isRootTab: false
                        )
                    } label: {
                        Text(perf.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(lavender)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(lavender.opacity(0.15))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(lavender.opacity(0.32), lineWidth: 1))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func defaultMetaPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundColor(Color(white: 0.78))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color(white: 0.18).opacity(0.56))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
    }

    // MARK: - AbyssStash Interactive Blue Tag Pills

    private func tagsPillsRow(_ tags: [StashNamedEntity]) -> some View {
        let skyBlue = SFTheme.skyBlue
        let maxVisible = isWide ? 6 : 4
        let shown = Array(tags.prefix(maxVisible))
        let overflow = max(0, tags.count - shown.count)

        return HStack(spacing: 6.5) {
            ForEach(shown) { tag in
                NavigationLink {
                    LibraryView(
                        title: "#\(tag.name)",
                        initialFilter: SceneQueryFilter(tagId: tag.id, tagName: tag.name),
                        isRootTab: false
                    )
                } label: {
                    Text(tag.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(skyBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(skyBlue.opacity(0.16))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(skyBlue.opacity(0.32), lineWidth: 1))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }

            if overflow > 0 {
                NavigationLink {
                    SceneDetailView(scene: scene)
                } label: {
                    Text("+\(overflow)")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(Color(white: 0.78))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color(white: 0.18).opacity(0.42))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
