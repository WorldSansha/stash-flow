import SwiftUI

@main
struct StashFlowApp: App {
    @StateObject private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(settings)
                .preferredColorScheme(.dark)
        }
    }
}
