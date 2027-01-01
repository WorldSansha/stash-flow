import SwiftUI

@main
struct StashFlowApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var downloads = OfflineDownloads()

    var body: some Scene {
        WindowGroup {
            PrivacyGate {
                MainTabView().id(settings.libraryID)
                    .alert("离线下载", isPresented: Binding(
                        get: { downloads.errorMessage != nil },
                        set: { if !$0 { downloads.errorMessage = nil } }
                    )) {
                        Button("好", role: .cancel) {}
                    } message: {
                        Text(downloads.errorMessage ?? "")
                    }
            }
            .environmentObject(settings)
            .environmentObject(downloads)
            .preferredColorScheme(.dark)
        }
    }
}
