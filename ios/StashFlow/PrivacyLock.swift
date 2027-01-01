import SwiftUI
import LocalAuthentication
import UIKit

private struct StashMediaAllowedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var stashMediaAllowed: Bool {
        get { self[StashMediaAllowedKey.self] }
        set { self[StashMediaAllowedKey.self] = newValue }
    }
}

struct PrivacyGate<Content: View>: View {
    @StateObject private var lock = PrivacyLock()
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            SFTheme.canvas.ignoresSafeArea()
            if lock.state.opened {
                content()
                    .environmentObject(lock)
                    .environment(\.stashMediaAllowed, lock.state.mediaAllowed)
                    .disabled(lock.state.covered)
                    .allowsHitTesting(!lock.state.covered)
                    .accessibilityHidden(lock.state.covered)
            }
        }
        .overlay {
            // Cover the first frame without changing the layout of the navigation stack.
            if lock.state.covered { lock.cover }
        }
        .background(PrivacySceneAnchor(lock: lock))
    }
}

struct PrivacyLockSection: View {
    @EnvironmentObject private var lock: PrivacyLock

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { lock.state.enabled },
                set: { lock.authenticate(.setEnabled($0)) }
            )) {
                Label("隐私锁", systemImage: "lock.shield")
            }
            .disabled(lock.state.checking)
            if lock.state.enabled {
                Button { lock.lockAllWindows() } label: {
                    Label("立即锁定", systemImage: "lock.fill")
                }
                .disabled(lock.state.checking)
            }
            if let message = lock.settingsError {
                Text(message).font(.footnote).foregroundColor(SFTheme.gold)
            }
        } footer: {
            Text("开启后，离开应用时会遮住画面。启动或从后台返回时，使用面容 ID、触控 ID 或设备密码解锁。立即锁定会锁住所有窗口。")
        }
    }
}

private struct PrivacySceneAnchor: UIViewRepresentable {
    let lock: PrivacyLock

    final class Anchor: UIView {
        weak var lock: PrivacyLock?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { lock?.attach(to: window) }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.lock = lock
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {}
}

// The shield receives touches, but the app window keeps ownership of the
// status bar and the navigation bar's safe area throughout authentication.
private final class PrivacyShieldWindow: UIWindow {
    override var canBecomeKey: Bool { false }
}

@MainActor
final class PrivacyLock: NSObject, ObservableObject {
    private static let preference = "privacyLockEnabled"
    private static let changed = Notification.Name("StashFlowPrivacySettingChanged")
    private static let lockAll = Notification.Name("StashFlowLockAllWindows")
    private static weak var promptOwner: PrivacyLock?

    @Published private(set) var state = PrivacyState(enabled: UserDefaults.standard.bool(forKey: PrivacyLock.preference))
    @Published private(set) var settingsError: String?
    @Published private var unlockError: String?
    private var context: LAContext?
    private weak var scene: UIWindowScene?
    private weak var appWindow: UIWindow?
    private var shield: UIWindow?

    deinit {
        NotificationCenter.default.removeObserver(self)
        context?.invalidate()
    }

    static func errorMessage(for error: Error?, action: PrivacyState.Action) -> String? {
        PrivacyState.errorMessage(for: error, action: action)
    }

    fileprivate var cover: PrivacyCover {
        PrivacyCover(
            locked: state.locked, checking: state.checking || !state.dataAvailable,
            error: unlockError, unlock: { [weak self] in self?.authenticate(.unlock) }
        )
    }

    func attach(to window: UIWindow) {
        guard let scene = window.windowScene else { return }
        appWindow = window
        guard scene !== self.scene else { return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        if self.scene != nil {
            state.background()
            cancelPrompt()
            hideShield()
        }
        self.scene = scene
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: name, object: scene)
        }
        for name in [UIApplication.protectedDataWillBecomeUnavailableNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification, Self.changed, Self.lockAll] {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: name, object: nil)
        }
        DispatchQueue.main.async { [weak self, weak scene] in
            guard let self, let scene, scene === self.scene else { return }
            self.synchronize()
        }
    }

    func lockAllWindows() {
        NotificationCenter.default.post(name: Self.lockAll, object: nil)
    }

    @objc private func sceneChanged(_ note: Notification) {
        switch note.name {
        case UIScene.willDeactivateNotification:
            state.deactivate()
        case UIScene.didEnterBackgroundNotification:
            state.background()
            clearErrors()
        case UIApplication.protectedDataWillBecomeUnavailableNotification:
            state.setDataAvailable(false)
            clearErrors()
        case UIScene.didDisconnectNotification:
            WirelessDebug.shared.setForeground(false)
            state.background()
            cancelPrompt()
            hideShield()
            NotificationCenter.default.removeObserver(self)
            scene = nil
            appWindow = nil
            return
        case Self.lockAll:
            state.lockNow()
            clearErrors()
        case Self.changed:
            guard (note.object as? PrivacyLock) !== self else { return }
            state.preferenceChanged(UserDefaults.standard.bool(forKey: Self.preference))
            clearErrors()
        default:
            synchronize()
            return
        }
        render()
    }

    private func synchronize() {
        guard let scene else { return }
        let available = UIApplication.shared.isProtectedDataAvailable
        if available {
            state.preferenceChanged(UserDefaults.standard.bool(forKey: Self.preference))
        }
        let previous = state.enabled
        if scene.activationState != .foregroundActive { state.deactivate() }
        state.setDataAvailable(available)
        if scene.activationState == .foregroundActive { state.activate() }
        persistChange(from: previous)
        render()
    }

    private func persistChange(from previous: Bool) {
        guard previous != state.enabled else { return }
        UserDefaults.standard.set(state.enabled, forKey: Self.preference)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    private func clearErrors() {
        settingsError = nil
        unlockError = nil
    }

    private func cancelPrompt() {
        context?.invalidate()
        context = nil
        if Self.promptOwner === self { Self.promptOwner = nil }
    }

    private func render() {
        WirelessDebug.shared.setForeground(state.active && state.mediaAllowed)
        if !state.checking { cancelPrompt() }
        if state.covered { showShield() } else { hideShield() }
        if state.shouldPrompt { authenticate(.unlock) }
    }

    func authenticate(_ action: PrivacyState.Action) {
        guard scene?.activationState == .foregroundActive,
              UIApplication.shared.isProtectedDataAvailable,
              let attempt = state.begin(action) else { return }
        WirelessDebug.shared.setForeground(false)
        clearErrors()
        if let owner = Self.promptOwner, owner !== self {
            finish(attempt, success: false, message: "请先在另一个窗口完成验证。")
            return
        }
        let reason: String
        switch action {
        case .unlock: reason = "验证身份后查看媒体库"
        case .setEnabled(let enabled): reason = enabled ? "确认开启隐私锁" : "确认关闭隐私锁"
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            finish(attempt, success: false, error: error)
            return
        }
        Self.promptOwner = self
        self.context = context
        if state.covered { showShield() }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, error in
            DispatchQueue.main.async {
                self?.finish(attempt, success: success, error: error)
            }
        }
    }

    private func finish(_ attempt: PrivacyState.Attempt, success: Bool, error: Error? = nil, message: String? = nil) {
        guard state.pending == attempt, let scene else { return }
        cancelPrompt()
        if scene.activationState == .background || scene.activationState == .unattached {
            state.background()
        } else if !UIApplication.shared.isProtectedDataAvailable {
            state.setDataAvailable(false)
        } else {
            if scene.activationState != .foregroundActive { state.deactivate() }
            let previous = state.enabled
            state.finish(attempt, success: success)
            persistChange(from: previous)
            if !success {
                let resolvedMessage = message ?? Self.errorMessage(for: error, action: attempt.action)
                switch attempt.action {
                case .unlock: unlockError = resolvedMessage
                case .setEnabled: settingsError = resolvedMessage
                }
            }
        }
        render()
    }

    // An opaque window covers modals and full-screen playback before UIKit snapshots the scene.
    private func showShield() {
        guard let scene else { return }
        let window: UIWindow
        if let shield, let host = shield.rootViewController as? UIHostingController<PrivacyCover> {
            window = shield
            host.rootView = cover
        } else {
            window = PrivacyShieldWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.overrideUserInterfaceStyle = .dark
            window.backgroundColor = UIColor(SFTheme.canvas)
            let host = UIHostingController(rootView: cover)
            host.view.backgroundColor = .clear
            host.view.accessibilityViewIsModal = true
            window.rootViewController = host
            shield = window
        }
        if window.isHidden {
            window.isHidden = false
            appWindow?.endEditing(true)
        }
    }

    private func hideShield() {
        guard let shield else { return }
        shield.isHidden = true
        self.shield = nil
        guard state.active, let appWindow, appWindow.windowScene === scene else { return }
        appWindow.rootViewController?.setNeedsStatusBarAppearanceUpdate()
        appWindow.setNeedsLayout()
    }
}

private struct PrivacyCover: View {
    let locked: Bool
    let checking: Bool
    let error: String?
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            SFTheme.canvas.opacity(locked ? 1 : 0.85).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.largeTitle)
                Text("StashFlow").font(.title2.weight(.semibold))
                if locked {
                    if let error {
                        Text(error).font(.footnote).foregroundColor(SFTheme.muted)
                            .multilineTextAlignment(.center).frame(maxWidth: 320)
                    }
                    if checking {
                        ProgressView()
                    } else {
                        Button(action: unlock) {
                            Text("解锁").font(.headline)
                                .padding(.horizontal, 34).padding(.vertical, 12)
                                .foregroundColor(SFTheme.accentInk)
                                .background(SFTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
            .foregroundColor(SFTheme.ink)
        }
    }
}
