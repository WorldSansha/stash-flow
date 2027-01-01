import AVFoundation
import Combine
import SwiftUI
import UIKit

// The privacy shield can remain the key window after the scene becomes active.
// Observe the window hosting this preview, including on a multitasking iPad.
struct PreviewWindowObserver: UIViewRepresentable {
    @Binding var hasFocus: Bool

    final class Probe: UIView {
        var report: ((Bool) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification] {
                    center.addObserver(self, selector: #selector(focusChanged(_:)), name: name, object: window)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.report?(self.window?.isKeyWindow == true)
            }
        }

        @objc private func focusChanged(_ notification: Notification) {
            report?(notification.name == UIWindow.didBecomeKeyNotification)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.report = { hasFocus = $0 }
        return probe
    }

    func updateUIView(_ uiView: Probe, context: Context) {}
}

struct SpotlightHeroView: View {
    let scenes: [StashScene]
    let onPlay: (StashScene, PlaybackMode?) -> Void
    let onShuffle: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashDestinationActive) private var destinationActive
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var currentIndex: Int = 0
    @State private var inViewport = false
    @State private var hasFocus = false

    private var heroHeight: CGFloat {
        let screenH = UIScreen.main.bounds.height
        if sizeClass == .regular {
            return min(max(screenH * 0.58, 460), 580)
        } else {
            return min(max(screenH * 0.56, 400), 520)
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
                        isActive: mediaAllowed && destinationActive && idx == currentIndex && inViewport && hasFocus && phase == .active && !reduceMotion,
                        onAdvance: {
                            guard scenes.count > 1, currentIndex == idx, hasFocus, inViewport else { return }
                            withAnimation(.easeInOut(duration: 0.45)) {
                                currentIndex = (idx + 1) % scenes.count
                            }
                        },
                        onPlay: onPlay,
                        onShuffle: {
                            onShuffle()
                            currentIndex = 0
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
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex - 1 + scenes.count) % scenes.count
                        }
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
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                            currentIndex = (currentIndex + 1) % scenes.count
                        }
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
                                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: currentIndex)
                                .onTapGesture {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                                        currentIndex = idx
                                    }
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
        .clipShape(RoundedRectangle(cornerRadius: sizeClass == .regular ? 18 : 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: sizeClass == .regular ? 18 : 14, style: .continuous)
                .stroke(SFTheme.topLitBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.32), radius: 18, x: 0, y: 10)
        .padding(.horizontal, 20)
        .background(PreviewWindowObserver(hasFocus: $hasFocus))
        .background {
            GeometryReader { proxy in
                let visible = proxy.frame(in: .global).intersection(UIScreen.main.bounds).height >= proxy.size.height * 0.5
                Color.clear
                    .onAppear { inViewport = visible }
                    .onChange(of: visible) { inViewport = $0 }
                    .onDisappear { inViewport = false }
            }
        }
        .onChange(of: scenes.count) { newCount in
            if currentIndex >= newCount {
                currentIndex = 0
            }
        }
    }
}

private enum SpotlightStage {
    case idle, cover, waiting, playing, tail, still
}

private struct SpotlightPreview: UIViewRepresentable {
    let url: URL
    let onStage: (SpotlightStage) -> Void
    @EnvironmentObject private var settings: AppSettings

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var observers = Set<AnyCancellable>()
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        guard let layer = surface.layer as? AVPlayerLayer else { return surface }
        let item = settings.mediaItem(for: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        layer.videoGravity = .resizeAspectFill
        layer.player = player

        // Do not soften the foreground until a video frame can actually be shown.
        layer.publisher(for: \.isReadyForDisplay)
            .combineLatest(player.publisher(for: \.timeControlStatus), item.publisher(for: \.status))
            .map { ready, playback, status -> SpotlightStage in
                if status == .failed { return .still }
                return ready && playback == .playing ? .playing : .waiting
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink(receiveValue: onStage)
            .store(in: &surface.observers)

        for name in [Notification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime] {
            NotificationCenter.default.publisher(for: name, object: item)
                .receive(on: RunLoop.main)
                .sink { _ in onStage(.tail) }
                .store(in: &surface.observers)
        }
        player.play()
        return surface
    }

    func updateUIView(_ uiView: Surface, context: Context) {}

    static func dismantleUIView(_ uiView: Surface, coordinator: ()) {
        uiView.observers.removeAll()
        if let layer = uiView.layer as? AVPlayerLayer {
            layer.player?.pause()
            layer.player?.replaceCurrentItem(with: nil)
            layer.player = nil
        }
    }
}

private struct AbyssSpotlightSlide: View {
    let scene: StashScene
    let heroHeight: CGFloat
    let isWide: Bool
    let isActive: Bool
    let onAdvance: () -> Void
    let onPlay: (StashScene, PlaybackMode?) -> Void
    let onShuffle: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kenBurnsExpanded = false
    @State private var stage = SpotlightStage.idle
    @GestureState private var dragging = false

    private var previewURL: URL? {
        settings.spotlightPreviewEnabled ? settings.resolveStashMediaURL(scene.paths.preview) : nil
    }

    private var transition: Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.42)
    }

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
            GeometryReader { proxy in
                BoundedAsyncImage(
                    url: settings.resolveStashMediaURL(scene.paths.screenshot),
                    apiKey: settings.stashAPIKey,
                    aspectRatio: max(1, proxy.size.width) / heroHeight
                ) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                }
                .scaleEffect(kenBurnsExpanded ? 1.08 : 1.01)
                .animation(kenBurnsExpanded && !reduceMotion ? .linear(duration: 9) : nil, value: kenBurnsExpanded)
            }

            if isActive, stage == .waiting || stage == .playing, let url = previewURL {
                SpotlightPreview(url: url) { next in
                    if stage == .waiting || stage == .playing { stage = next }
                }
                .id(url)
                .opacity(stage == .playing ? 1 : 0)
                .animation(transition, value: stage == .playing)
                .transition(.opacity.animation(transition))
                .allowsHitTesting(false)
            }

            // 2. Cinematic scrim with gentle bottom grounding
            ZStack {
                Color.black.opacity(stage == .playing ? 0.42 : 0.52)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.45)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }
            .animation(transition, value: stage == .playing)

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
                    fittingPills(metaPillsRow)
                    if let tags = scene.tags, !tags.isEmpty {
                        fittingPills(tagsPillsRow(tags))
                    }
                }
                .padding(.horizontal, isWide ? 0 : 36)
            }
            .padding(.horizontal, isWide ? 80 : 28)
            .padding(.bottom, 54)
            .opacity(stage == .playing ? 0.30 : 1)
            .animation(transition, value: stage == .playing)

            // 4. Bottom-Center Action Row (Pinned above pagination dots: 播放 + 更换)
            VStack {
                Spacer()
                HStack(spacing: 11) {
                    Button {
                        stage = .idle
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

                    Button {
                        resetSlide()
                        onShuffle()
                    } label: {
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
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .updating($dragging) { value, dragging, _ in
                    dragging = abs(value.translation.width) > abs(value.translation.height)
                }
        )
        .onAppear { resetSlide() }
        .onDisappear { stage = .idle }
        .onChange(of: isActive) { _ in resetSlide() }
        .onChange(of: previewURL) { _ in resetSlide() }
        .task(id: dragging ? .idle : stage) {
            guard isActive, !dragging else { return }
            // One clock owns both preview and paging. A playing preview advances on its end notification.
            switch stage {
            case .idle, .playing:
                return
            case .cover:
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, stage == .cover else { return }
                kenBurnsExpanded = true
                try? await Task.sleep(nanoseconds: 1_950_000_000)
                guard !Task.isCancelled, stage == .cover else { return }
                stage = previewURL == nil ? .still : .waiting
            case .waiting:
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, stage == .waiting else { return }
                stage = .tail
            case .still, .tail:
                try? await Task.sleep(nanoseconds: stage == .still ? 7_000_000_000 : 2_000_000_000)
                guard !Task.isCancelled, !dragging, stage == .still || stage == .tail else { return }
                onAdvance()
            }
        }
    }

    private func resetSlide() {
        kenBurnsExpanded = false
        stage = isActive ? .cover : .idle
    }

    // MARK: - AbyssStash Interactive Color-Coded Meta Pills

    private func fittingPills<Pills: View>(_ pills: Pills) -> some View {
        ViewThatFits(in: .horizontal) {
            pills.fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                pills.fixedSize()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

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

            // REAL clickable Studio pill -> StudioDetailView
            if let studio = scene.studio, !studio.name.isEmpty {
                NavigationLink {
                    StudioDetailView(summary: studio)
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

            // REAL clickable Performer pills -> PerformerDetailView
            if let performers = scene.performers, !performers.isEmpty {
                ForEach(performers.prefix(2)) { perf in
                    NavigationLink {
                        PerformerDetailView(summary: perf)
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
                    TagDetailView(entity: tag)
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
