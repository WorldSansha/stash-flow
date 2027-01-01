import CoreGraphics
import Foundation

enum ImageSizing {
    static let maxPixelLimit = 4096

    static func displayPixels(points: CGFloat, scale: CGFloat, maxLimit: Int = maxPixelLimit) -> Int {
        guard points.isFinite, scale.isFinite, points > 0, scale > 0 else { return 32 }
        let raw = points * scale
        guard raw.isFinite, raw > 0 else { return 32 }
        let upper = max(32, maxLimit)
        if raw >= CGFloat(upper) { return upper }
        return min(upper, max(32, Int(ceil(raw / 32 - 1e-9)) * 32))
    }

    static func thumbnailMaxPixel(
        imageWidth: Int,
        imageHeight: Int,
        orientation: Int,
        targetWidth: Int,
        targetHeight: Int,
        fill: Bool,
        maxLimit: Int = maxPixelLimit
    ) -> Int {
        let sourceMax = max(1, max(imageWidth, imageHeight))
        let hardCap = min(sourceMax, max(1, maxLimit))
        guard imageWidth > 0, imageHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return hardCap
        }
        let rotated = (5...8).contains(orientation)
        let x = Double(targetWidth) / Double(rotated ? imageHeight : imageWidth)
        let y = Double(targetHeight) / Double(rotated ? imageWidth : imageHeight)
        // Fill must cover BOTH axes after cropping. Allow for the hero's 1.08x zoom.
        let ratio = min(1.0, (fill ? max(x, y) : min(x, y)) * 1.10)
        let desired = Int(ceil(Double(sourceMax) * ratio - 1e-9))
        let effectiveCap: Int
        if fill {
            let targetMax = max(1, max(targetWidth, targetHeight))
            let (scaled, overflow) = targetMax.multipliedReportingOverflow(by: 3)
            effectiveCap = overflow ? hardCap : min(hardCap, scaled)
        } else {
            effectiveCap = hardCap
        }
        return min(max(1, desired), effectiveCap)
    }
}
