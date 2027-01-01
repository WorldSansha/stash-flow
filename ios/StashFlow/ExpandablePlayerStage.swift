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
        private var animationGeneration = 0

        init(content: Content, expanded: Bool, reduceMotion: Bool) {
            host = UIHostingController(rootView: content)
            self.expanded = expanded
            self.reduceMotion = reduceMotion
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { return nil }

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
            place(animated: false)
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
            if changed {
                place(animated: !reduceMotion)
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
                animationGeneration += 1
                detach()
                return
            }
            animationGeneration += 1
            let generation = animationGeneration
            let expanding = expanded

            if animated, container.parent != nil, !view.bounds.isEmpty, !root.view.bounds.isEmpty {
                attach(to: root)
                guard let surface = container.view else { return }
                surface.isUserInteractionEnabled = expanding
                let small = view.convert(view.bounds, to: surface)
                let full = surface.bounds
                UIView.performWithoutAnimation {
                    surface.backgroundColor = UIColor.black.withAlphaComponent(expanding ? 0 : 1)
                    host.view.frame = expanding ? small : full
                    host.view.layer.cornerRadius = expanding ? 14 : 0
                    host.view.layoutIfNeeded()
                }
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.92,
                    initialSpringVelocity: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    surface.backgroundColor = UIColor.black.withAlphaComponent(expanding ? 1 : 0)
                    self.host.view.frame = expanding ? full : small
                    self.host.view.layer.cornerRadius = expanding ? 0 : 14
                } completion: { [weak self] _ in
                    guard let self, !self.disposed else { return }
                    if !self.expanded {
                        self.attach(to: self)
                        self.applyRestingLayout()
                    } else if self.animationGeneration == generation {
                        self.container.view.isUserInteractionEnabled = true
                        self.host.view.frame = self.container.view.bounds
                    }
                }
            } else {
                attach(to: expanding ? root : self)
                applyRestingLayout()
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

        private func applyRestingLayout() {
            guard let surface = container.view else { return }
            UIView.performWithoutAnimation {
                surface.isUserInteractionEnabled = true
                surface.backgroundColor = expanded ? .black : .clear
                host.view.frame = surface.bounds
                host.view.layer.cornerRadius = expanded ? 0 : 14
                host.view.layoutIfNeeded()
            }
        }

        func tearDown() {
            disposed = true
            animationGeneration += 1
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

private final class PlayerStageAnchor: UIView {
    var windowChanged: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        windowChanged?()
    }
}
