import SwiftUI
import AVFoundation

// This app is built only in the separate simulator project. The release target
// has neither these defaults nor any test routes.
@main
struct LifecycleProbe: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var downloads = OfflineDownloads.shared

    init() {
        let defaults = UserDefaults.standard
        defaults.set("http://127.0.0.1:18951", forKey: "stashURL")
        defaults.set(CommandLine.arguments.contains("--privacy"), forKey: "privacyLockEnabled")
    }

    var body: some Scene {
        WindowGroup {
            PrivacyGate { ProbeRoot() }
                .environmentObject(settings)
                .environmentObject(downloads)
        }
    }
}

private struct ProbeRoot: View {
    @Environment(\.scenePhase) var phase
    @Environment(\.stashMediaAllowed) var allowed
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var downloads: OfflineDownloads
    @StateObject var vm = PlayerViewModel()
    @State var playing = false
    @State var events = ""
    @State var hit = ""
    let url = Bundle.main.url(forResource: "clip", withExtension: "mp4")!
    let scene = try! JSONDecoder().decode(StashScene.self, from: Data(
        #"{"id":"1","title":"Fixture","files":[{"path":"clip.mp4"}],"paths":{"stream":"/clip.mp4"}}"#.utf8
    ))

    var body: some View {
        if playing {
            PlayerView(scene: scene, continuing: vm, localFileURL: url)
                .overlay(alignment: .top) {
                    VStack {
                        Text(vm.isPlaying ? "Running" : "Stopped")
                        if phase == .active && allowed { Text("Foreground") }
                        if vm.currentTime >= 9 { Text("Seeked") }
                        if vm.waitingForPlay && vm.player.rate == 0 { Text("Waiting for tap") }
                        Text("state \(String(describing: phase)) allowed=\(allowed) input=\(vm.canInteract) requested=\(vm.wantsPlayback) item=\(vm.player.currentItem?.status.rawValue ?? -1) rate=\(vm.player.rate) events=\(events) hit=\(hit)")
                            .font(.caption2).accessibilityIdentifier("probe-state")
                    }
                    .allowsHitTesting(false)
                }
                .onChange(of: phase) { events += $0 == .active ? "A" : ($0 == .background ? "B" : "I") }
                .onChange(of: vm.waitingForPlay) { events += $0 ? "W" : "T" }
                .onChange(of: vm.isPlaying) { events += $0 ? "P" : "S" }
                .task(id: phase) {
                    guard phase == .active else { return }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled,
                          let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow else { return }
                    let point = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.32)
                    if let target = window.hitTest(point, with: nil) {
                        hit = "\(type(of: target)) \(target.gestureRecognizers?.count ?? 0)"
                        if let surface = target as? PlayerGestureSurface.Surface { hit += " bound=\(surface.action != nil)" }
                    } else {
                        hit = "none"
                    }
                }
        } else {
            VStack(spacing: 24) {
                Button("Local player") { playing = true }
                if let saved = downloads.saved.first {
                    if let data = try? Data(contentsOf: saved.fileURL), let original = try? Data(contentsOf: url),
                       data == original {
                        Text("Verified download")
                    } else {
                        Text("Content mismatch")
                    }
                } else if !downloads.transfers.isEmpty {
                    Text("Downloading")
                } else if !downloads.interrupted.isEmpty {
                    Text("Interrupted")
                } else if !downloads.restoring {
                    Button("Download") {
                        precondition(settings.normalizedStashURL == "http://127.0.0.1:18951")
                        downloads.download(scene, settings: settings)
                    }
                }
                if let error = downloads.errorMessage ?? downloads.unavailableReason { Text(error) }
            }
        }
    }
}
