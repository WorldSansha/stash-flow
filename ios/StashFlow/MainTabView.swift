import SwiftUI

struct MainTabView: View {
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                LibraryView(title: "视频", isRootTab: true)
            }
            .tabItem {
                Label("视频", systemImage: "film.stack")
            }
            .tag(0)

            NavigationStack {
                PerformersView()
            }
            .tabItem {
                Label("演员", systemImage: "person.2")
            }
            .tag(1)

            NavigationStack {
                StudiosView()
            }
            .tabItem {
                Label("工作室", systemImage: "building.2")
            }
            .tag(2)

            NavigationStack {
                TagsView()
            }
            .tabItem {
                Label("标签", systemImage: "tag")
            }
            .tag(3)

            NavigationStack {
                SettingsView(isModal: false)
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
            .tag(4)
        }
        .tint(.cyan)
    }
}
