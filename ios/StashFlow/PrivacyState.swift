import Foundation

// One state per UIWindowScene. Only the enabled preference is shared.
struct PrivacyState: Equatable {
    enum Action: Equatable {
        case unlock
        case setEnabled(Bool)
    }

    struct Attempt: Equatable {
        let id = UUID()
        let action: Action
    }

    private(set) var enabled: Bool
    private(set) var opened = false
    private(set) var active = false
    private(set) var dataAvailable = false
    private(set) var pending: Attempt?
    private var authenticated = false
    private var approved = false
    private var automatic = true

    init(enabled: Bool) {
        self.enabled = enabled
    }

    var locked: Bool { enabled && !authenticated }
    var checking: Bool { pending != nil }
    var covered: Bool {
        !opened || !dataAvailable || locked || (!active && (enabled || checking))
    }
    // Keep Picture in Picture available when the user has not enabled the lock.
    var mediaAllowed: Bool { !covered && !checking }
    var shouldPrompt: Bool { automatic && locked && active && dataAvailable && !checking }

    mutating func activate() {
        active = true
        settle()
    }

    mutating func deactivate() {
        // System authentication can temporarily deactivate this scene.
        active = false
    }

    mutating func background() {
        active = false
        reset(prompt: true)
    }

    mutating func setDataAvailable(_ available: Bool) {
        dataAvailable = available
        if available { settle() } else { reset(prompt: true) }
    }

    mutating func lockNow() {
        if enabled { reset(prompt: false) }
    }

    mutating func preferenceChanged(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        // An existing secondary window may be temporarily inactive during authentication.
        // It stays locked without immediately asking for the same confirmation again.
        reset(prompt: !opened)
        settle()
    }

    mutating func begin(_ action: Action) -> Attempt? {
        guard active, dataAvailable, !checking else { return nil }
        switch action {
        case .unlock:
            guard locked else { return nil }
        case .setEnabled(let value):
            guard opened, !locked, enabled != value else { return nil }
        }
        automatic = false
        pending = Attempt(action: action)
        return pending
    }

    mutating func finish(_ attempt: Attempt, success: Bool) {
        guard attempt == pending, !approved else { return }
        if success {
            approved = true
            settle()
        } else {
            pending = nil
        }
    }

    private mutating func settle() {
        guard active, dataAvailable else { return }
        if approved, let pending {
            if case .setEnabled(let value) = pending.action { enabled = value }
            authenticated = enabled
            self.pending = nil
            approved = false
        }
        // Once content is mounted, preserve drafts and navigation across locks.
        if !locked { opened = true }
    }

    private mutating func reset(prompt: Bool) {
        authenticated = false
        approved = false
        pending = nil
        automatic = prompt
    }
}
