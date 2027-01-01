import SwiftUI
import LocalAuthentication
import UIKit

struct PrivacyGate<Content: View>: View {
    @AppStorage("privacyLockEnabled") private var enabled = false
    @StateObject private var lock = PrivacyLock()
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            SFTheme.canvas.ignoresSafeArea()
            // Delay the first load only. Relocking must preserve drafts and navigation.
            if !enabled || lock.opened {
                content().environmentObject(lock)
            }
        }
        .background(PrivacySceneAnchor(lock: lock))
        .onChange(of: enabled) { lock.settingChanged($0) }
    }
}

struct PrivacyLockSection: View {
    @AppStorage("privacyLockEnabled") private var enabled = false
    @EnvironmentObject private var lock: PrivacyLock

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { enabled }, set: { value in
                lock.authenticate(changeTo: value) { enabled = value }
            })) {
                Label("隐私锁", systemImage: "lock.shield")
            }
            .disabled(lock.checking)
            if let message = lock.settingsError {
                Text(message).font(.footnote).foregroundColor(SFTheme.gold)
            }
        } footer: {
            Text("开启后，离开应用时会遮住画面。启动或从后台返回时，使用面容 ID、触控 ID 或设备密码解锁。")
        }
    }
}

// Bind each shield to its own scene, including during iPad multitasking.
private struct PrivacySceneAnchor: UIViewRepresentable {
    let lock: PrivacyLock

    final class Anchor: UIView {
        weak var lock: PrivacyLock?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            lock?.attach(to: scene)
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

@MainActor
private final class PrivacyLock: NSObject, ObservableObject {
    @Published private(set) var opened = false
    @Published private(set) var checking = false
    @Published private(set) var settingsError: String?
    private var enabled = UserDefaults.standard.bool(forKey: "privacyLockEnabled")
    private var locked = true
    private var promptOnActivation = true
    private var unlockError: String?
    private var pending: LAContext?
    private weak var scene: UIWindowScene?
    private weak var previousKeyWindow: UIWindow?
    private var shield: UIWindow?

    func attach(to scene: UIWindowScene) {
        guard scene !== self.scene else { return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        self.scene = scene
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: name, object: scene)
        }
        center.addObserver(self, selector: #selector(sceneChanged(_:)),
                           name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        DispatchQueue.main.async { [weak self] in self?.updateVisibility() }
    }

    @objc private func sceneChanged(_ note: Notification) {
        switch note.name {
        case UIScene.willDeactivateNotification:
            // System authentication also causes a temporary loss of focus.
            if enabled { showShield() }
        case UIScene.didEnterBackgroundNotification, UIApplication.protectedDataWillBecomeUnavailableNotification:
            resetAuthentication()
            if enabled { showShield() }
        case UIScene.didDisconnectNotification:
            resetAuthentication()
            hideShield()
            scene = nil
        default:
            updateVisibility()
        }
    }

    private func resetAuthentication() {
        pending?.invalidate()
        pending = nil
        checking = false
        locked = true
        promptOnActivation = true
        unlockError = nil
        settingsError = nil
    }

    func settingChanged(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        // A setting changed in a different window has not authenticated this one.
        resetAuthentication()
        self.enabled = enabled
        updateVisibility()
    }

    private func updateVisibility() {
        guard let scene else { return }
        if !enabled || (!locked && scene.activationState == .foregroundActive) {
            hideShield()
            return
        }
        showShield()
        if locked && promptOnActivation && scene.activationState == .foregroundActive {
            promptOnActivation = false
            authenticate()
        }
    }

    func authenticate(changeTo target: Bool? = nil, onSuccess: (() -> Void)? = nil) {
        guard pending == nil, scene?.activationState == .foregroundActive else { return }
        let reason: String
        if let target {
            reason = target ? "确认开启 StashFlow 隐私锁" : "确认关闭 StashFlow 隐私锁"
            settingsError = nil
        } else {
            reason = "解锁 StashFlow"
            unlockError = nil
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let message = error?.localizedDescription ?? "请先在系统设置中启用设备密码。"
            if target == nil {
                unlockError = message
                showShield()
            } else {
                settingsError = message
            }
            return
        }
        pending = context
        let attempt = ObjectIdentifier(context)
        checking = true
        if target == nil { showShield() }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, failure in
            DispatchQueue.main.async {
                guard let self, let pending = self.pending, ObjectIdentifier(pending) == attempt else { return }
                self.pending = nil
                self.checking = false
                if success {
                    self.opened = true
                    self.locked = false
                    if let target { self.enabled = target }
                    onSuccess?()
                } else if target == nil {
                    self.unlockError = failure?.localizedDescription ?? "验证未通过，请重试。"
                } else {
                    self.settingsError = failure?.localizedDescription ?? "验证未通过，设置保持不变。"
                }
                self.updateVisibility()
            }
        }
    }

    // A separate scene window covers presented sheets, the reader and the player too.
    private func showShield() {
        guard let scene else { return }
        let cover = PrivacyCover(locked: locked, checking: checking, error: unlockError) { [weak self] in
            self?.authenticate()
        }
        if let host = shield?.rootViewController as? UIHostingController<PrivacyCover> {
            host.rootView = cover
            return
        }
        previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: cover)
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        window.rootViewController = host
        shield = window
        window.makeKeyAndVisible()
    }

    private func hideShield() {
        guard let shield else { return }
        shield.isHidden = true
        self.shield = nil
        previousKeyWindow?.makeKey()
        previousKeyWindow = nil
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
