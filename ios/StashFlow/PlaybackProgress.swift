import Foundation

extension Notification.Name {
    static let stashPlaybackChanged = Notification.Name("stashPlaybackChanged")
}

enum PlaybackProgress {
    static func position(time: Double, duration: Double, ended: Bool) -> Double? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        if ended || time >= duration - min(10, duration * 0.04) { return 0 }
        return time > 3 ? time : nil
    }
}
