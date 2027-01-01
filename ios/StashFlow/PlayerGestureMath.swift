import CoreGraphics
import Foundation

enum PlayerGestureMath {
    enum DragMode {
        case undecided, horizontalSeek, brightness, volume, pan
    }

    static func isHorizontal(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height) * 1.25
    }

    static func dragMode(startX: CGFloat, translation: CGSize, width: CGFloat, zoom: CGFloat,
                         inline: Bool = false) -> DragMode {
        if !inline && zoom > 1.02 { return .pan }
        if isHorizontal(translation) { return .horizontalSeek }
        if !inline && abs(translation.height) > abs(translation.width) * 1.25 {
            return startX < width / 2 ? .brightness : .volume
        }
        return .undecided
    }

    static func seek(start: Double, translation: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard duration > 0, width > 0 else { return 0 }
        // A short film should not reach the end on a tiny swipe.
        let span = min(duration, min(240, max(60, duration * 0.35)))
        return min(max(0, start + Double(translation / width) * span), max(0, duration - 0.5))
    }

    static func level(start: Float, translation: CGFloat, height: CGFloat) -> Float {
        min(max(start - Float(translation / max(220, height * 0.55)), 0), 1)
    }

    static func scrub(x: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1)) * duration
    }

    // Keep the point beneath the fingers stationary as the pinch expands.
    static func pinchOffset(start: CGPoint, center: CGPoint, offset: CGSize,
                            ratio: CGFloat, viewport: CGSize) -> CGSize {
        CGSize(
            width: center.x - viewport.width / 2 - (start.x - viewport.width / 2 - offset.width) * ratio,
            height: center.y - viewport.height / 2 - (start.y - viewport.height / 2 - offset.height) * ratio
        )
    }

    static func boundedPan(_ offset: CGSize, zoom: CGFloat, viewport: CGSize, video: CGSize,
                           fit: Bool, quarterTurn: Bool) -> CGSize {
        guard zoom > 1.02 else { return .zero }
        var rendered = viewport
        if fit, video.width > 0, video.height > 0 {
            let oriented = quarterTurn ? CGSize(width: video.height, height: video.width) : video
            let scale = min(viewport.width / oriented.width, viewport.height / oriented.height)
            rendered = CGSize(width: oriented.width * scale, height: oriented.height * scale)
        }
        let dx = max(0, (rendered.width * zoom - viewport.width) / 2)
        let dy = max(0, (rendered.height * zoom - viewport.height) / 2)
        return CGSize(width: min(max(offset.width, -dx), dx), height: min(max(offset.height, -dy), dy))
    }
}
