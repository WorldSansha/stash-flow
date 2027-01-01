import SwiftUI
import UIKit

@MainActor
final class StashFlowDelegate: NSObject, UIApplicationDelegate {
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        WirelessDebug.record(.memoryWarning)
        ImageCacheManager.shared.clearMemory()
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        OfflineDownloads.shared.handleBackgroundEvents(identifier: identifier, completionHandler: completionHandler)
    }
}

@main
struct StashFlowApp: App {
    @UIApplicationDelegateAdaptor(StashFlowDelegate.self) private var delegate
    @StateObject private var settings = AppSettings()
    @StateObject private var downloads = OfflineDownloads.shared

    var body: some Scene {
        WindowGroup {
            PrivacyGate {
                if settings.profilesUnavailable {
                    VStack(spacing: 16) {
                        Label("暂时无法读取服务器配置", systemImage: "lock")
                        Text("请解锁设备后重试，原配置会保留。")
                            .foregroundColor(SFTheme.muted)
                        Button("重试") { settings.loadServers() }
                            .buttonStyle(.bordered)
                    }
                } else {
                    WatchlistScope(server: settings.activeServer).id(settings.libraryID)
                    .alert("离线下载", isPresented: Binding(
                        get: { downloads.errorMessage != nil },
                        set: { if !$0 { downloads.errorMessage = nil } }
                    )) {
                        Button("好", role: .cancel) {}
                    } message: {
                        Text(downloads.errorMessage ?? "")
                    }
                }
            }
            .environmentObject(settings)
            .environmentObject(downloads)
            .preferredColorScheme(.dark)
        }
    }
}
