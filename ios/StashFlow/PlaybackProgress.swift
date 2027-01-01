import Foundation

extension Notification.Name {
    static let stashPlaybackChanged = Notification.Name("stashPlaybackChanged")
}

enum PlaybackProgress {
    static func start(time: Double, duration: Double) -> Double {
        // The file metadata can be absent. AVPlayer supplies the duration later.
        guard duration > 0 else { return max(0, time) }
        return max(0, min(time, max(0, duration - 2)))
    }

    static func position(time: Double, duration: Double, ended: Bool) -> Double? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        if ended || time >= duration - min(10, duration * 0.04) { return 0 }
        return time > 3 ? time : nil
    }
}
