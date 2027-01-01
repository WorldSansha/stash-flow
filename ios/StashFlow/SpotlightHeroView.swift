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
    let onShuffle: () async -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashDestinationActive) private var destinationActive
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var currentIndex = 0
    @State private var currentScene: StashScene?
    @State private var nextIndex: Int?
    @State private var shuffling = false
    @State private var cycle = 0
    @State private var inViewport = false
    @State private var hasFocus = false
    @State private var cover: (request: SpotlightImageRequest, image: UIImage?)?
    @State private var stage = SpotlightStage.idle
    @GestureState private var dragging = false

    private var isWide: Bool { sizeClass == .regular }
    private var heroHeight: CGFloat {
        let screenH = UIScreen.main.bounds.height
        return isWide ? min(max(screenH * 0.86, 544), 832) : min(max(screenH * 0.82, 544), 768)
    }

    private var canLoad: Bool {
        mediaAllowed && destinationActive && phase == .active
    }

    private var active: Bool {
        canLoad && inViewport && hasFocus && !reduceMotion
    }

    private var previewFade: Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.42)
    }

    var body: some View {
        if !scenes.isEmpty, let scene = currentScene ?? scenes.first {
            let details = scene.details?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasDetails = !details.isEmpty
            let targetID: String? = nextIndex.flatMap { scenes.indices.contains($0) ? scenes[$0].id : nil }
            SpotlightCopy(scene: scene, details: details, isWide: isWide,
                          initial: cycle == 0, exiting: nextIndex != nil)
                .id(cycle)
                .opacity(stage == .playing ? 0.30 : 1)
                .animation(previewFade, value: stage == .playing)
                .padding(.vertical, isWide ? 128 : 124)
                .frame(maxWidth: .infinity, minHeight: heroHeight)
                .background {
                    GeometryReader { proxy in
                        media(scene, size: proxy.size)
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(swipe)
                .overlay { controls(scene, hasDetails: hasDetails) }
                .background(SFTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: isWide ? 18 : 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: isWide ? 18 : 14, style: .continuous)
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
                .onAppear { if currentScene == nil { currentScene = scene } }
                .onChange(of: scenes.map(\.id)) { _ in select(0, replacingBatch: true) }
                .onChange(of: scenes) { updated in
                    // Playback notifications can update metadata in place without changing the batch.
                    if updated.indices.contains(currentIndex), updated[currentIndex].id == currentScene?.id {
                        currentScene = updated[currentIndex]
                    }
                }
                .task(id: targetID) {
                    guard let targetID else { return }
                    try? await Task.sleep(nanoseconds: 460_000_000)
                    guard !Task.isCancelled, let nextIndex, scenes.indices.contains(nextIndex),
                          scenes[nextIndex].id == targetID else { return }
                    present(nextIndex)
                }
                .onChange(of: reduceMotion) { reduced in
                    if reduced, let nextIndex { present(nextIndex) }
                }
        }
    }

    private func controls(_ scene: StashScene, hasDetails: Bool) -> some View {
        ZStack {
            Text("随机推荐")
                .font(.system(size: 13.5, weight: .bold))
                .tracking(2.2)
                .foregroundColor(SFTheme.inkSoft)
                .modifier(SpotlightLift(delay: 0.04))
                .padding(.top, isWide ? 32 : 20)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)

            actions(scene)
                .modifier(SpotlightLift(delay: hasDetails ? 0.44 : 0.34))
                .padding(.bottom, isWide ? 74 : 68)
                .frame(maxHeight: .infinity, alignment: .bottom)

            if scenes.count > 1 {
                arrows
                    .modifier(SpotlightLift(delay: 0.25, distance: 0,
                                            enter: .timingCurve(0.16, 1, 0.3, 1, duration: 0.42)))
                    .opacity(0.74)
                    .padding(.horizontal, isWide ? 16 : 13)
                    .padding(.top, isWide ? 0 : 16)
                    .frame(maxHeight: .infinity, alignment: isWide ? .center : .top)

                dots
                    .modifier(SpotlightLift(delay: hasDetails ? 0.54 : 0.44, distance: 10,
                                            enter: .timingCurve(0.16, 1, 0.3, 1, duration: 0.62)))
                    .padding(.bottom, isWide ? 24 : 13)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private func select(_ index: Int, replacingBatch: Bool = false) {
        guard scenes.indices.contains(index),
              replacingBatch || (nextIndex == nil && index != currentIndex) else { return }
        stage = .idle
        if reduceMotion { present(index) }
        else { nextIndex = index }
    }

    private func present(_ index: Int) {
        guard scenes.indices.contains(index) else { return }
        currentIndex = index
        currentScene = scenes[index]
        nextIndex = nil
        cycle += 1
    }

    private func step(_ delta: Int) {
        guard scenes.count > 1 else { return }
        select((currentIndex + delta + scenes.count) % scenes.count)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($dragging) { value, dragging, _ in
                dragging = abs(value.translation.width) > abs(value.translation.height)
            }
            .onEnded { value in
                let delta = value.translation
                if abs(delta.width) >= 50 && abs(delta.width) > abs(delta.height) {
                    step(delta.width < 0 ? 1 : -1)
                }
            }
    }

    private var arrows: some View {
        HStack {
            arrow(-1)
            Spacer()
            arrow(1)
        }
    }

    private func arrow(_ delta: Int) -> some View {
        Button { step(delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(SFTheme.ink)
                .frame(width: isWide ? 46 : 44, height: isWide ? 46 : 44)
                .background(Color(white: 0.18).opacity(0.54))
                .background(.ultraThinMaterial)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "上一项推荐" : "下一项推荐")
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(scenes.indices, id: \.self) { index in
                Button { select(index) } label: {
                    Capsule()
                        .fill(index == currentIndex ? SFTheme.accent : SFTheme.ink.opacity(0.61))
                        .frame(width: index == currentIndex ? 20 : 7, height: 7)
                        .padding(7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("显示推荐 \(index + 1)")
                .accessibilityAddTraits(index == currentIndex ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.35), value: currentIndex)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Color(white: 0.18).opacity(0.56))
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func actions(_ scene: StashScene) -> some View {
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
                .frame(minWidth: isWide ? 102 : 72, minHeight: 44)
                .padding(.horizontal, 18)
                .background(Color(red: 0.96, green: 0.96, blue: 0.97))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                shuffling = true
                Task {
                    await onShuffle()
                    shuffling = false
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13, weight: .semibold))
                    Text(shuffling ? "更换中" : "更换")
                        .font(.system(size: 14.5, weight: .bold))
                }
                .foregroundColor(Color(white: 0.96))
                .frame(minWidth: isWide ? 102 : 72, minHeight: 44)
                .padding(.horizontal, 18)
                .background(Color(white: 0.18).opacity(0.62))
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(shuffling)
        }
        .allowsHitTesting(nextIndex == nil)
    }

    private func media(_ scene: StashScene, size: CGSize) -> some View {
        let source = SpotlightSource(id: scene.id, url: settings.resolveStashMediaURL(scene.paths.screenshot))
        let request = SpotlightImageRequest(source: source, target: .card(size, scale: displayScale, mode: .fill))
        let visible = canLoad && size.width > 0 && size.height > 0
        let ready = active && !shuffling && nextIndex == nil && cover?.request.source == source
        let previewURL = settings.spotlightPreviewEnabled ? settings.resolveStashMediaURL(scene.paths.preview) : nil
        let preview = SpotlightSource(id: scene.id, url: previewURL)
        return ZStack {
            if let cover, let image = cover.image {
                SpotlightPoster(image: image, id: cover.request.source.id, isWide: isWide, active: active)
                    .id(cover.request.source)
                    .transition(.opacity)
            }

            if ready, stage == .waiting || stage == .playing, let url = previewURL {
                SpotlightPreview(url: url) { next in
                    if stage == .waiting || stage == .playing { stage = next }
                }
                .id(preview)
                .opacity(stage == .playing ? 1 : 0)
                .animation(previewFade, value: stage == .playing)
                .transition(.opacity.animation(previewFade))
                .allowsHitTesting(false)
            }

            Color.black.opacity(stage == .playing ? 0.48 : (cover?.image == nil ? 0 : 0.60))
                .animation(previewFade, value: stage == .playing)
        }
        .clipped()
        .task(id: visible ? request : nil) {
            // Leave the last decoded poster underneath the incoming one until it is ready.
            guard visible, cover?.request != request else { return }
            var image: UIImage?
            if let url = source.url {
                image = await ImageCacheManager.shared.loadImage(from: url, apiKey: settings.stashAPIKey, target: request.target)
            }
            guard !Task.isCancelled else { return }
            let fade: Animation = cycle == 0
                ? .timingCurve(0.2, 0.72, 0.25, 1, duration: 0.62)
                : .timingCurve(0.42, 0, 0.58, 1, duration: 0.35)
            withAnimation(reduceMotion ? nil : fade) { cover = (request, image) }
        }
        .task(id: visible && inViewport ? request : nil, priority: .utility) {
            guard visible, inViewport, scenes.count > 1 else { return }
            for delta in [1, -1] {
                let index = (currentIndex + delta + scenes.count) % scenes.count
                if let url = settings.resolveStashMediaURL(scenes[index].paths.screenshot) {
                    _ = await ImageCacheManager.shared.loadImage(from: url, apiKey: settings.stashAPIKey, target: request.target)
                }
                if Task.isCancelled || scenes.count == 2 { break }
            }
        }
        .task(id: ready ? preview : nil) {
            stage = ready ? .cover : .idle
        }
        .onDisappear { stage = .idle }
        .task(id: dragging ? .idle : stage) {
            guard ready, !dragging else { return }
            // Keep one clock for preview and automatic changes. Playing ends via AVPlayer.
            switch stage {
            case .idle, .playing:
                return
            case .cover:
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, stage == .cover else { return }
                stage = previewURL == nil ? .still : .waiting
            case .waiting:
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, stage == .waiting else { return }
                stage = .tail
            case .still, .tail:
                try? await Task.sleep(nanoseconds: stage == .still ? 7_000_000_000 : 2_000_000_000)
                guard !Task.isCancelled, stage == .still || stage == .tail else { return }
                step(1)
            }
        }
    }
}

private struct SpotlightSource: Hashable {
    let id: String
    let url: URL?
}

private struct SpotlightImageRequest: Equatable {
    let source: SpotlightSource
    let target: ImageTarget
}

private struct SpotlightPoster: View {
    let image: UIImage
    let id: String
    let isWide: Bool
    let active: Bool
    @State private var expanded = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let height = size.width * image.size.height / max(image.size.width, 1)
            let degrees = id.utf16.reduce(0) { ($0 * 33 + Int($1)) % 360 }
            let angle = CGFloat(degrees) * .pi / 180
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height, alignment: .top)
                .offset(y: -max(0, height - size.height) * (isWide ? 0.24 : 0.18))
                .clipped()
                .offset(x: expanded ? cos(angle) * size.width * 0.015 : 0,
                        y: expanded ? sin(angle) * size.height * 0.015 : 0)
                .scaleEffect(expanded ? 1.09 : (active ? 1.01 : 1), anchor: UnitPoint(x: 0.52, y: 0.46))
                .animation(expanded ? .linear(duration: 9) : nil, value: expanded)
        }
        .task(id: active) {
            if active { await Task.yield() }
            if !Task.isCancelled { expanded = active }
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

// AbyssStash spotlight-motion.css. Only the three middle layers leave on a scene change.
private struct SpotlightLift: ViewModifier {
    let delay: Double
    var exitDelay: Double = 0
    var exiting = false
    var distance: CGFloat = 12
    var enter: Animation = .timingCurve(0.2, 0.72, 0.25, 1, duration: 0.52)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        let exit = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.20)
        content
            .opacity(reduceMotion || (appeared && !exiting) ? 1 : 0)
            .offset(y: reduceMotion ? 0 : (exiting ? -8 : (appeared ? 0 : distance)))
            .animation(reduceMotion ? nil : exit.delay(exitDelay), value: exiting)
            .task(id: exiting) {
                guard !appeared, !exiting else { return }
                // Let the new layer render at +12 before starting its own entrance.
                if !reduceMotion { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : enter) { appeared = true }
            }
    }
}

private struct SpotlightCopy: View {
    let scene: StashScene
    let details: String
    let isWide: Bool
    let initial: Bool
    let exiting: Bool

    private func lift(_ intro: Double, _ enter: Double, _ exit: Double) -> SpotlightLift {
        SpotlightLift(delay: initial ? intro : enter, exitDelay: exit,
                      exiting: exiting, enter: .timingCurve(0.2, 0.72, 0.25, 1, duration: initial ? 0.52 : 0.48))
    }

    private var adaptiveTitleFontSize: CGFloat {
        let units = scene.displayTitle.unicodeScalars.reduce(0.0) { $0 + ($1.value > 255 ? 1 : 0.56) }
        let scale: CGFloat = units > 46 ? 0.58 : (units > 32 ? 0.68 : (units > 20 ? 0.88 : 1))
        let width = UIScreen.main.bounds.width
        if isWide {
            return max(32, min(83.2, width * 0.054) * scale)
        }
        return max(27.2, min(54.4, width * 0.11) * scale)
    }

    var body: some View {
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
                        .modifier(lift(0.14, 0.05, 0.02))

                    if !details.isEmpty {
                        Text(details)
                            .font(.system(size: isWide ? 15.5 : 14))
                            .foregroundColor(Color(white: 0.78))
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                            .lineLimit(isWide ? 3 : 2)
                            .frame(maxWidth: 620)
                            .modifier(lift(0.24, 0.14, 0.10))
                    }
                }
            }
            .buttonStyle(.plain)

            VStack(spacing: 8) {
                metaPillsRow
                if let tags = scene.tags, !tags.isEmpty {
                    tagsPillsRow(tags)
                }
            }
            .modifier(details.isEmpty ? lift(0.24, 0.14, 0.10) : lift(0.34, 0.25, 0.22))
        }
        .padding(.horizontal, isWide ? 80 : 18)
        .allowsHitTesting(!exiting)
    }

    // MARK: - AbyssStash Interactive Color-Coded Meta Pills

    private var metaPillsRow: some View {
        let gold = SFTheme.gold
        let lavender = SFTheme.lavender

        return FlowLayout(spacing: 8, lineSpacing: 8, alignment: .center) {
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

            if let performers = scene.performers, !performers.isEmpty {
                ForEach(performers) { perf in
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
        let shown = Array(tags.prefix(7))
        let overflow = max(0, tags.count - shown.count)

        return FlowLayout(spacing: 6.5, lineSpacing: 6.5, alignment: .center) {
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
                    Text("…")
                        .accessibilityLabel("另有 \(overflow) 个标签")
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
