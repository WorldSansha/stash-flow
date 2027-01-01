import SwiftUI
import UIKit

struct PlayerGestureSurface: UIViewRepresentable {
    enum Event {
        case tap
        case doubleTap(CGFloat)
        case hold(Bool)
        case drag(startX: CGFloat, translation: CGSize, ended: Bool)
        case pinch(center: CGPoint, scale: CGFloat)
        case pinchEnded
        case cancel
    }

    let inline: Bool
    let action: (Event, CGSize) -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface(frame: .zero)
        view.inline = inline
        view.action = action
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.inline = inline
        view.action = action
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.action = nil }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var inline = false
        var action: ((Event, CGSize) -> Void)?
        private var pinching = false
        private var trackingDrag = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            isExclusiveTouch = true
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            tap.require(toFail: doubleTap)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.45
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            pinch.delegate = self
            for gesture in [tap, doubleTap, hold, pan, pinch] as [UIGestureRecognizer] {
                addGestureRecognizer(gesture)
            }
        }

        required init?(coder: NSCoder) { return nil }

        // Reject vertical pans before recognition so the surrounding detail scroll view can take them.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard inline, gesture.view === self else { return super.gestureRecognizerShouldBegin(gesture) }
            if let pan = gesture as? UIPanGestureRecognizer {
                let delta = pan.translation(in: self)
                let motion = delta == .zero ? pan.velocity(in: self) : delta
                return PlayerGestureMath.isHorizontal(CGSize(width: motion.x, height: motion.y))
            }
            return gesture is UITapGestureRecognizer
        }

        // The scroll view waits only for the direction decision, not for the drag to finish.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard inline, gesture is UIPanGestureRecognizer, let scroll = other.view as? UIScrollView else {
                return false
            }
            return other === scroll.panGestureRecognizer && isDescendant(of: scroll)
        }

        // A second finger may arrive after a one-finger drag has already begun.
        // Pinch takes over that interaction and invalidates any pending seek.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gestureRecognizer is UIPinchGestureRecognizer && other.view === self &&
                (other is UIPanGestureRecognizer || other is UILongPressGestureRecognizer)
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            let event: Event = tap.numberOfTapsRequired == 2 ? .doubleTap(tap.location(in: self).x) : .tap
            action?(event, bounds.size)
        }

        @objc private func held(_ hold: UILongPressGestureRecognizer) {
            guard !pinching else { return }
            switch hold.state {
            case .began: action?(.hold(true), bounds.size)
            case .ended, .cancelled, .failed: action?(.hold(false), bounds.size)
            default: break
            }
        }

        @objc private func dragged(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began { trackingDrag = !pinching }
            guard trackingDrag else { return }
            switch pan.state {
            case .began, .changed, .ended:
                let delta = pan.translation(in: self)
                let origin = pan.location(in: self).x - delta.x
                let translation = CGSize(width: delta.x, height: delta.y)
                action?(.drag(startX: origin, translation: translation, ended: pan.state == .ended), bounds.size)
                if pan.state == .ended { trackingDrag = false }
            case .cancelled, .failed:
                trackingDrag = false
                action?(.cancel, bounds.size)
            default: break
            }
        }

        @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
            switch pinch.state {
            case .began, .changed:
                pinching = true
                trackingDrag = false
                action?(.pinch(center: pinch.location(in: self), scale: pinch.scale), bounds.size)
            case .ended, .cancelled, .failed:
                pinching = false
                action?(.pinchEnded, bounds.size)
            default: break
            }
        }
    }
}

// A zero-delay track supports tap and drag equally. UIKit also notifies us
// when the system takes the touch away, without committing a seek.
struct PlayerGestureTrack: UIViewRepresentable {
    let duration: Double
    let changed: (Double) -> Void
    let ended: (Double) -> Void
    let cancelled: () -> Void

    func makeUIView(context: Context) -> Track {
        let track = Track(frame: .zero)
        track.isExclusiveTouch = true
        track.isEnabled = context.environment.isEnabled
        track.handlers = self
        return track
    }

    func updateUIView(_ track: Track, context: Context) {
        track.handlers = self
        track.isEnabled = context.environment.isEnabled
    }

    static func dismantleUIView(_ track: Track, coordinator: ()) { track.handlers = nil }

    final class Track: UIControl {
        var handlers: PlayerGestureTrack?
        private var touchDownX: CGFloat = 0
        private var dragging = false

        private func time(_ touch: UITouch) -> Double {
            let x = touch.location(in: self).x
            if abs(x - touchDownX) > 3 { dragging = true }
            return PlayerGestureMath.scrub(x: dragging ? x : touchDownX, width: bounds.width,
                                           duration: handlers?.duration ?? 0)
        }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            touchDownX = touch.location(in: self).x
            dragging = false
            handlers?.changed(time(touch))
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            handlers?.changed(time(touch))
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            if let touch { handlers?.ended(time(touch)) }
            else { handlers?.cancelled() }
        }

        override func cancelTracking(with event: UIEvent?) {
            handlers?.cancelled()
        }
    }
}
