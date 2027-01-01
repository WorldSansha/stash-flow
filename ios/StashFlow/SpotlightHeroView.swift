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

    private enum ShuffleState { case idle, loading, done }

    @State private var currentIndex = 0
    @State private var currentScene: StashScene?
    @State private var nextIndex: Int?
    @State private var shuffleState: ShuffleState = .idle
    @State private var shuffleResetTask: Task<Void, Never>?
    @State private var cycle = 0

    private var shuffling: Bool { shuffleState == .loading }
    @State private var rawVisible = false
    @State private var inViewport = false
    @State private var hasFocus = false
    @State private var covers: [SpotlightCover] = []
    @State private var loadedPoster: SpotlightImageRequest?
    @State private var prepared: SpotlightSource?
    @State private var stage = SpotlightStage.idle
    @State private var playing = false
    @State private var copyDimmed = false
    @State private var suppressLink = false
    @GestureState private var dragging = false

    private var isWide: Bool { sizeClass == .regular }
    private var heroHeight: CGFloat {
        let screenH = UIScreen.main.bounds.height
        if UIDevice.current.userInterfaceIdiom == .pad {
            return min(max(screenH * 0.68, 480), 656)
        }
        return min(max(screenH * 0.82, 544), 768)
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
            let targetID: String? = nextIndex.flatMap { scenes.indices.contains($0) ? scenes[$0].id : nil }
            GeometryReader { proxy in
                ZStack {
                    media(scene, size: proxy.size)

                    // Only the copy gets a new identity. The frame and controls survive each change.
                    SpotlightCopy(scene: scene, details: details, isWide: isWide,
                                  initial: cycle == 0, exiting: nextIndex != nil,
                                  linksDisabled: suppressLink || dragging)
                        .id(cycle)
                        .opacity(copyDimmed ? 0.30 : 1)
                        .animation(previewFade, value: copyDimmed)
                        .padding(.top, isWide ? 66 : 72)
                        .padding(.bottom, isWide ? 130 : 124)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(swipe)
                .overlay { controls(scene) }
            }
            .frame(height: heroHeight)
            .background(SFTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: isWide ? 18 : 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: isWide ? 18 : 14, style: .continuous)
                    .stroke(SFTheme.topLitBorder, lineWidth: 1)
            )
            .padding(.horizontal, 20)
            .background(PreviewWindowObserver(hasFocus: $hasFocus))
            .background {
                GeometryReader { proxy in
                    let visible = proxy.frame(in: .global).intersection(UIScreen.main.bounds).height >= proxy.size.height * 0.5
                    Color.clear
                        .onAppear {
                            rawVisible = visible
                            inViewport = visible
                        }
                        .onChange(of: visible) { rawVisible = $0 }
                        .onDisappear {
                            rawVisible = false
                            inViewport = false
                        }
                }
            }
            .task(id: rawVisible) {
                guard rawVisible != inViewport else { return }
                try? await Task.sleep(nanoseconds: 220_000_000)
                if !Task.isCancelled { inViewport = rawVisible }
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
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled, let nextIndex, scenes.indices.contains(nextIndex),
                      scenes[nextIndex].id == targetID else { return }
                present(nextIndex)
            }
            .onChange(of: reduceMotion) { reduced in
                if reduced, let nextIndex { present(nextIndex) }
            }
        }
    }

    private func controls(_ scene: StashScene) -> some View {
        ZStack {
            Text("随机推荐")
                .font(.system(size: 13.5, weight: .bold))
                .tracking(2.2)
                .foregroundColor(SFTheme.inkSoft)
                .padding(.top, isWide ? 32 : 20)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)

            actions(scene)
                .padding(.bottom, isWide ? 74 : 68)
                .frame(maxHeight: .infinity, alignment: .bottom)

            if scenes.count > 1 {
                arrows
                    .opacity(0.74)
                    .padding(.horizontal, isWide ? 16 : 13)
                    .padding(.top, isWide ? 0 : 16)
                    .frame(maxHeight: .infinity, alignment: isWide ? .center : .top)

                dots
                    .padding(.bottom, isWide ? 24 : 13)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private func select(_ index: Int, replacingBatch: Bool = false) {
        guard scenes.indices.contains(index),
              replacingBatch || (nextIndex == nil && index != currentIndex) else { return }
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
        DragGesture(minimumDistance: 10)
            .updating($dragging) { value, dragging, _ in
                dragging = abs(value.translation.width) > abs(value.translation.height)
            }
            .onChanged { _ in
                if !suppressLink { suppressLink = true }
            }
            .onEnded { value in
                let delta = value.translation
                if abs(delta.width) >= 50 && abs(delta.width) > abs(delta.height) {
                    step(delta.width < 0 ? 1 : -1)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    suppressLink = false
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
                .background(Color(white: 0.14).opacity(0.74))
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
                        .frame(width: 24, height: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("显示推荐 \(index + 1)")
                .accessibilityAddTraits(index == currentIndex ? .isSelected : [])
            }
        }
        .padding(.horizontal, 5)
        .background(Color(white: 0.14).opacity(0.74))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func actions(_ scene: StashScene) -> some View {
        HStack(spacing: 11) {
            Button {
                resetPreview()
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
            .accessibilityLabel("播放")

            Button {
                shuffleResetTask?.cancel()
                withAnimation(.easeInOut(duration: 0.18)) { shuffleState = .loading }
                Task {
                    await onShuffle()
                    let feedback = UINotificationFeedbackGenerator()
                    feedback.notificationOccurred(.success)
                    withAnimation(.easeInOut(duration: 0.2)) { shuffleState = .done }
                    shuffleResetTask = Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.22)) { shuffleState = .idle }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if shuffleState == .loading {
                        ProgressView()
                            .scaleEffect(0.75)
                            .tint(Color(white: 0.96))
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: shuffleState == .done ? "checkmark" : "shuffle")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(shuffleState == .loading ? "更换中" : (shuffleState == .done ? "已更换" : "更换"))
                        .font(.system(size: 14.5, weight: .bold))
                }
                .foregroundColor(shuffleState == .done ? SFTheme.success : Color(white: 0.96))
                .frame(minWidth: isWide ? 102 : 72, minHeight: 44)
                .padding(.horizontal, 18)
                .background(shuffleState == .done ? SFTheme.success.opacity(0.18) : Color(white: 0.16).opacity(0.78))
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(
                        shuffleState == .done ? SFTheme.success.opacity(0.45) : Color.white.opacity(0.18),
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shuffling ? "更换中" : "更换")
            .disabled(shuffling)
        }
        .allowsHitTesting(nextIndex == nil)
    }

    private func media(_ scene: StashScene, size: CGSize) -> some View {
        let source = SpotlightSource(id: scene.id, url: settings.resolveStashMediaURL(scene.paths.screenshot))
        let request = SpotlightImageRequest(source: source, target: .card(size, scale: displayScale, mode: .fill))
        let visible = canLoad && size.width > 0 && size.height > 0
        let previewURL = settings.spotlightPreviewEnabled ? settings.resolveStashMediaURL(scene.paths.preview) : nil
        let preview = SpotlightSource(id: scene.id, url: previewURL)
        let running = active && visible
        let clock = !running || dragging || shuffling || nextIndex != nil || prepared != preview ? SpotlightStage.idle : stage
        return ZStack {
            SFTheme.surface
            // Keep an opaque backing image until its replacement has faded all the way in.
            ForEach(covers) { cover in
                SpotlightPoster(image: cover.image, id: cover.request.source.id, size: size, isWide: isWide, active: active)
                    .transition(.opacity)
            }

            if running && settings.spotlightPreviewEnabled && stage != .idle {
                SpotlightPreview(
                    source: prepared,
                    fallback: stage == .still && loadedPoster == request,
                    advanceBeforeEnd: scenes.count > 1
                ) { source, event in
                    guard source == prepared else { return }
                    switch event {
                    case .playing:
                        stage = .playing
                        playing = true
                    case .tail:
                        stage = .tail
                    case .still:
                        stage = .still
                    default:
                        break
                    }
                }
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
            }

            Color.black.opacity(copyDimmed ? 0.48 : (covers.isEmpty ? 0 : 0.60))
                .animation(previewFade, value: copyDimmed)
        }
        .clipped()
        .task(id: "\(cycle)-\(playing)-\(stage == .playing)") {
            copyDimmed = false
            guard playing, stage == .playing else { return }
            if cycle > 0 {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled, playing, stage == .playing else { return }
            }
            copyDimmed = true
        }
        .task(id: visible ? request : nil) {
            guard visible, loadedPoster != request else { return }
            var image: UIImage?
            if let url = source.url {
                image = await ImageCacheManager.shared.loadImage(from: url, apiKey: settings.stashAPIKey, target: request.target)
            }
            guard !Task.isCancelled else { return }
            let animate = !reduceMotion && !playing
            withAnimation(animate ? .easeInOut(duration: 0.55) : nil) {
                if let image {
                    let cover = SpotlightCover(request: request, image: image)
                    covers = animate ? covers + [cover] : [cover]
                } else {
                    // Reveal the neutral backing instead of another scene's poster.
                    covers.removeAll()
                }
            }
            loadedPoster = request
        }
        .task(id: covers.last?.id) {
            guard covers.count > 1 else { return }
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let last = covers.last else { return }
            covers = [last]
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
        .task(id: running ? preview : nil) {
            guard running else { resetPreview(); return }
            // Only the first appearance has an intro. A selection never tears down
            // the current layer while its replacement is loading.
            if prepared == nil && cycle == 0 {
                stage = .cover
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, stage == .cover else { return }
            }
            prepared = preview
            stage = preview.url == nil ? .still : .waiting
        }
        .onDisappear { resetPreview() }
        .onChange(of: settings.spotlightPreviewEnabled) { if !$0 { playing = false } }
        .onChange(of: loadedPoster == request && stage == .still) { if $0 { playing = false } }
        .task(id: clock) {
            switch clock {
            case .idle, .playing, .cover:
                return
            case .tail:
                step(1)
            case .still:
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                if !Task.isCancelled { step(1) }
            case .waiting:
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled, stage == .waiting { stage = .still }
            }
        }
    }

    private func resetPreview() {
        prepared = nil
        playing = false
        copyDimmed = false
        stage = .idle
    }
}

private struct SpotlightCover: Identifiable {
    let id = UUID()
    let request: SpotlightImageRequest
    let image: UIImage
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
    let size: CGSize
    let isWide: Bool
    let active: Bool
    @State private var expanded = false

    var body: some View {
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
    let source: SpotlightSource?
    let fallback: Bool
    let advanceBeforeEnd: Bool
    let onStage: (SpotlightSource, SpotlightStage) -> Void
    @EnvironmentObject private var settings: AppSettings

    final class Video: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
        var observers = Set<AnyCancellable>()
        var boundary: Any?

        func stop() {
            observers.removeAll()
            let player = video.player
            if let boundary { player?.removeTimeObserver(boundary) }
            boundary = nil
            video.player = nil
            removeFromSuperview()
            if let player {
                player.pause()
                DispatchQueue.global(qos: .utility).async {
                    player.replaceCurrentItem(with: nil)
                }
            }
        }
    }

    final class Surface: UIView {
        private var source: SpotlightSource?
        private var front: Video?
        private var incoming: Video?
        private var fallback = false
        private var transitioning = false
        private var pending: SpotlightPreview?

        func update(_ input: SpotlightPreview) {
            guard let target = input.source else { return }
            // Once a dissolve is visible, finish it before starting the latest selection.
            // A player still waiting for its first frame can be replaced immediately.
            if transitioning {
                pending = input
                return
            }
            guard source != target || (!fallback && input.fallback) else { return }
            source = target
            fallback = input.fallback
            incoming?.stop()
            incoming = nil

            guard !fallback, let url = target.url else {
                // The replacement poster is already opaque beneath the outgoing video.
                guard fallback, let old = front else { return }
                transitioning = true
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self, self.front === old, self.fallback else { return }
                    old.stop()
                    self.front = nil
                    self.finishTransition()
                }
                let fadeOut = CABasicAnimation(keyPath: "opacity")
                fadeOut.fromValue = old.layer.presentation()?.opacity ?? old.layer.opacity
                fadeOut.toValue = 0
                fadeOut.duration = 0.55
                fadeOut.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                old.layer.opacity = 0
                old.layer.add(fadeOut, forKey: "spotlightFadeOut")
                CATransaction.commit()
                return
            }

            let next = Video(frame: bounds)
            next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            next.layer.opacity = 0
            addSubview(next)
            incoming = next
            let item = input.settings.mediaItem(for: url)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .pause
            next.video.videoGravity = .resizeAspectFill
            next.video.player = player

            // Keep the outgoing player (including its last decoded frame) fully
            // opaque until the incoming player has actually covered it.
            next.video.publisher(for: \.isReadyForDisplay)
                .combineLatest(player.publisher(for: \.timeControlStatus), item.publisher(for: \.status))
                .filter { ready, playback, status in
                    status == .failed || (ready && playback == .playing)
                }
                .first()
                .receive(on: RunLoop.main)
                .sink { [weak self, weak next] _, _, status in
                    guard let self, let next, self.incoming === next else { return }
                    guard status != .failed else { input.onStage(target, .still); return }
                    self.transitioning = true
                    input.onStage(target, .playing)
                    CATransaction.begin()
                    CATransaction.setCompletionBlock { [weak self, weak next] in
                        guard let self, let next, self.incoming === next else { return }
                        self.front?.stop()
                        self.front = next
                        self.incoming = nil
                        self.finishTransition()
                    }
                    let fadeIn = CABasicAnimation(keyPath: "opacity")
                    fadeIn.fromValue = 0
                    fadeIn.toValue = 1
                    fadeIn.duration = 0.60
                    fadeIn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    next.layer.opacity = 1
                    next.layer.add(fadeIn, forKey: "spotlightFadeIn")
                    CATransaction.commit()
                }
                .store(in: &next.observers)

            let finish = { [weak self, weak next] in
                guard let self, let next, (self.incoming ?? self.front) === next,
                      self.source == target, !self.fallback else { return }
                input.onStage(target, input.advanceBeforeEnd ? .tail : .still)
            }
            if input.advanceBeforeEnd {
                item.publisher(for: \.duration)
                    .filter { $0.seconds.isFinite && $0.seconds > 2 }
                    .first()
                    .receive(on: RunLoop.main)
                    .sink { [weak next, weak player] duration in
                        guard let next, let player else { return }
                        let nearEnd = CMTime(seconds: duration.seconds - 1.5, preferredTimescale: 600)
                        next.boundary = player.addBoundaryTimeObserver(
                            forTimes: [NSValue(time: nearEnd)], queue: .main, using: finish
                        )
                    }
                    .store(in: &next.observers)
            }
            NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
                .receive(on: RunLoop.main)
                .sink { _ in finish() }
                .store(in: &next.observers)
            NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
                .receive(on: RunLoop.main)
                .sink { [weak self, weak next] _ in
                    guard let self, let next, self.source == target,
                          (self.incoming ?? self.front) === next else { return }
                    input.onStage(target, .still)
                }
                .store(in: &next.observers)
            player.play()
        }

        private func finishTransition() {
            transitioning = false
            if let pending {
                self.pending = nil
                update(pending)
            }
        }

        func stop() {
            pending = nil
            transitioning = false
            incoming?.stop()
            front?.stop()
            incoming = nil
            front = nil
        }
    }

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ uiView: Surface, context: Context) {
        uiView.update(self)
    }

    static func dismantleUIView(_ uiView: Surface, coordinator: ()) {
        uiView.stop()
    }
}

// AbyssStash spotlight-motion.css. Only the three middle layers leave on a scene change.
private struct SpotlightLift: ViewModifier {
    let delay: Double
    var exitDelay: Double = 0
    var exiting = false
    var enter: Animation = .timingCurve(0.2, 0.72, 0.25, 1, duration: 0.52)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        let exit = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.20)
        content
            .opacity(reduceMotion || (appeared && !exiting) ? 1 : 0)
            .offset(y: reduceMotion ? 0 : (exiting ? -8 : (appeared ? 0 : 12)))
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
    var linksDisabled: Bool = false

    private func lift(_ intro: Double, _ enter: Double, _ exit: Double) -> SpotlightLift {
        SpotlightLift(delay: initial ? intro : enter, exitDelay: exit,
                      exiting: exiting, enter: .timingCurve(0.2, 0.72, 0.25, 1, duration: initial ? 0.48 : 0.42))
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
                        .minimumScaleFactor(0.72)
                        .shadow(color: .black.opacity(0.55), radius: 6, x: 0, y: 3)
                        .frame(maxWidth: isWide ? 760 : .infinity)
                        .modifier(lift(0.10, 0.04, 0.0))

                    if !details.isEmpty {
                        Text(details)
                            .font(.system(size: isWide ? 15.5 : 14))
                            .foregroundColor(Color(white: 0.78))
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                            .lineLimit(isWide ? 3 : 2)
                            .frame(maxWidth: 620)
                            .modifier(lift(0.18, 0.10, 0.04))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(linksDisabled)
            .accessibilityIdentifier("spotlight.details")

            VStack(spacing: 8) {
                metaPillsRow
                if let tags = scene.tags, !tags.isEmpty {
                    tagsPillsRow(tags)
                }
            }
            .modifier(details.isEmpty ? lift(0.18, 0.10, 0.04) : lift(0.26, 0.16, 0.08))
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
