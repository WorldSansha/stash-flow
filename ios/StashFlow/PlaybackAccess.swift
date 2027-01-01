import Foundation

struct PlaybackAccess: Equatable {
    let foreground: Bool
    let allowed: Bool
    var pictureInPicture = false
    var protectedPlayer = false
    var original = true
    var background = false

    var canPlay: Bool {
        allowed && (foreground || (pictureInPicture && !protectedPlayer && original))
    }
}

// Regaining focus allows the play button, never a delayed auto-start from an old request.
struct PlaybackIntent {
    private(set) var allowed = true
    private(set) var userPaused = false
    var wantsPlayback: Bool { allowed && !userPaused }

    mutating func update(allowed: Bool) {
        self.allowed = allowed
        if !allowed { userPaused = true }
    }

    mutating func pause() { userPaused = true }
    mutating func play() { if allowed { userPaused = false } }
}
