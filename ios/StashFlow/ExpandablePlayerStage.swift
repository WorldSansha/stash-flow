import SwiftUI
import UIKit

/// The representable stays in the detail layout, even while the player covers the window.
struct ExpandablePlayerStage<Content: View>: UIViewControllerRepresentable {
    let expanded: Bool
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(expanded: Bool, content: Content) {
        self.expanded = expanded
        self.content = content
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(content: content, expanded: expanded, reduceMotion: reduceMotion)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(content: content, expanded: expanded, reduceMotion: reduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: width * 9 / 16)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.tearDown()
    }

    final class Controller: UIViewController {
        // Reparent this container, never the hosting controller or its player layer.
        private let container = UIViewController()
        private let host: UIHostingController<Content>
        private var expanded: Bool
        private var reduceMotion: Bool
        private var visible = true
        private var appeared = false
        private var disposed = false
        private var progress: CGFloat = 0
        private var displayLink: CADisplayLink?
        private var lastTick: CFTimeInterval = 0

        init(content: Content, expanded: Bool, reduceMotion: Bool) {
            host = UIHostingController(rootView: content)
            self.expanded = expanded
            self.reduceMotion = reduceMotion
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { return nil }

        deinit {
            displayLink?.invalidate()
        }

        override func loadView() {
            let anchor = PlayerStageAnchor()
            anchor.backgroundColor = .black
            anchor.clipsToBounds = true
            anchor.windowChanged = { [weak self] in
                guard let self else { return }
                if !self.expanded || self.appeared { self.place(animated: false) }
            }
            view = anchor
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            container.view.translatesAutoresizingMaskIntoConstraints = true
            container.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.view.clipsToBounds = true
            container.addChild(host)
            host.view.backgroundColor = .black
            host.view.clipsToBounds = true
            host.view.translatesAutoresizingMaskIntoConstraints = true
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.view.frame = container.view.bounds
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            visible = true
            if !expanded { place(animated: false) }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if container.parent == nil && (!expanded || appeared) { place(animated: false) }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
            if displayLink == nil { place(animated: false) }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            visible = false
            appeared = false
            place(animated: false)
        }

        func update(content: Content, expanded: Bool, reduceMotion: Bool) {
            guard !disposed else { return }
            host.rootView = content
            let changed = self.expanded != expanded
            self.expanded = expanded
            self.reduceMotion = reduceMotion
            if changed || (reduceMotion && displayLink != nil) {
                place(animated: changed && !reduceMotion)
            }
        }

        // A sheet presented by the player is never its parent. Stay below it and
        // use the anchor's actual window, even when a privacy window has focus.
        private func presentationRoot(in window: UIWindow) -> UIViewController? {
            guard var root = window.rootViewController else { return nil }
            // Nested covers can be siblings in the window's view hierarchy.
            var candidate = root.presentedViewController
            while let presented = candidate {
                if let surface = presented.viewIfLoaded, view.isDescendant(of: surface) {
                    root = presented
                }
                candidate = presented.presentedViewController
            }
            return root
        }

        private func place(animated: Bool) {
            guard !disposed, isViewLoaded else { return }
            guard visible, let window = view.window, let root = presentationRoot(in: window) else {
                stopAnimation()
                detach()
                return
            }
            if animated, container.parent != nil, !view.bounds.isEmpty, !root.view.bounds.isEmpty {
                attach(to: root)
                guard displayLink == nil else { return } // Reverse the current travel on the next tick.
                layoutPlayer()
                let proxy = DisplayLinkProxy(owner: self) { [weak self] link in
                    self?.step(link)
                }
                let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
                lastTick = CACurrentMediaTime()
                displayLink = link
                link.add(to: .main, forMode: .common)
            } else {
                stopAnimation()
                progress = expanded ? 1 : 0
                attach(to: expanded ? root : self)
                layoutPlayer()
            }
        }

        private func attach(to parent: UIViewController) {
            guard container.parent !== parent else { return }
            detach()
            parent.addChild(container)
            container.view.frame = parent.view.bounds
            container.view.accessibilityViewIsModal = parent !== self
            parent.view.addSubview(container.view)
            container.didMove(toParent: parent)
        }

        private func detach() {
            guard container.parent != nil else { return }
            container.willMove(toParent: nil)
            container.view.removeFromSuperview()
            container.removeFromParent()
        }

        private func step(_ link: CADisplayLink) {
            let delta = CGFloat(max(0, link.targetTimestamp - lastTick) / 0.28)
            lastTick = link.targetTimestamp
            progress = min(1, max(0, progress + (expanded ? delta : -delta)))
            if progress == (expanded ? 1 : 0) {
                place(animated: false)
            } else {
                layoutPlayer()
            }
        }

        // Move real bounds rather than stretching a snapshot or scaling the controls.
        // Both endpoints follow rotation, Split View resizing and a moving scroll anchor.
        private func layoutPlayer() {
            guard let surface = container.view else { return }
            let t = progress * progress * (3 - 2 * progress)
            let full = surface.bounds
            let small = view.convert(view.bounds, to: surface)
            let frame = CGRect(
                x: small.minX + (full.minX - small.minX) * t,
                y: small.minY + (full.minY - small.minY) * t,
                width: small.width + (full.width - small.width) * t,
                height: small.height + (full.height - small.height) * t
            )
            UIView.performWithoutAnimation {
                surface.backgroundColor = UIColor.black.withAlphaComponent(t)
                host.view.frame = frame
                host.view.layer.cornerRadius = 14 * (1 - t)
                host.view.layoutIfNeeded()
            }
        }

        private func stopAnimation() {
            displayLink?.invalidate()
            displayLink = nil
        }

        func tearDown() {
            disposed = true
            stopAnimation()
            if isViewLoaded {
                (view as? PlayerStageAnchor)?.windowChanged = nil
            }
            detach()
            if host.parent != nil {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }
    }
}

private final class DisplayLinkProxy: NSObject {
    private weak var owner: AnyObject?
    private let onTick: (CADisplayLink) -> Void

    init(owner: AnyObject, onTick: @escaping (CADisplayLink) -> Void) {
        self.owner = owner
        self.onTick = onTick
    }

    @objc func step(_ link: CADisplayLink) {
        guard owner != nil else {
            link.invalidate()
            return
        }
        onTick(link)
    }
}

private final class PlayerStageAnchor: UIView {
    var windowChanged: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        windowChanged?()
    }
}
