import SwiftUI

private enum ActiveDestinationKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var stashDestinationActive: Bool {
        get { self[ActiveDestinationKey.self] }
        set { self[ActiveDestinationKey.self] = newValue }
    }
}

enum SidebarDestination: String, Hashable, Identifiable {
    case home
    case search
    case scenes
    case galleries
    case images
    case groups
    case markers
    case watchlist
    case activity
    case downloads
    case reels
    case performers
    case studios
    case tags
    case smartUnwatched
    case smart4K
    case smartTopRated
    case smartFavPerformers
    case smartOrganized
    case settings

    var id: String { rawValue }
}

struct MainTabView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: SidebarDestination? = .home
    @State private var visitedDestinations: [SidebarDestination] = [.home]
    @State private var showSmartViews: Bool = true
    @State private var compactTab: Int = 0
    @State private var libraryPath: [SidebarDestination] = []

    private let mediaLinks: [(destination: SidebarDestination, label: String, icon: String)] = [
        (.scenes, "全部视频", "film.stack"),
        (.watchlist, "稍后观看", "clock"),
        (.activity, "媒体库统计", "chart.bar"),
        (.groups, "合集", "rectangle.stack"),
        (.galleries, "图库", "photo.on.rectangle.angled"),
        (.images, "图片", "photo"),
        (.markers, "高光标记", "bookmark"),
        (.performers, "演员", "person.2"),
        (.studios, "工作室", "building.2"),
        (.tags, "标签", "tag")
    ]

    var body: some View {
        if sizeClass == .regular {
            iPadSidebarLayout
        } else {
            compactTabLayout
        }
    }

    // MARK: - iPad Native Sidebar (NavigationSplitView)

    private var iPadSidebarLayout: some View {
        let active = selection ?? .home
        return NavigationSplitView {
            List(selection: $selection) {
                Section("发现") {
                    NavigationLink(value: SidebarDestination.home) {
                        Label("首页", systemImage: "house.fill")
                    }
                    NavigationLink(value: SidebarDestination.search) {
                        Label("全局搜索", systemImage: "magnifyingglass")
                    }
                    NavigationLink(value: SidebarDestination.reels) {
                        Label("探索流", systemImage: "sparkles.tv")
                    }
                }

                Section("媒体库") {
                    ForEach(mediaLinks, id: \.destination) { link in
                        NavigationLink(value: link.destination) {
                            Label(link.label, systemImage: link.icon)
                        }
                    }
                }

                Section {
                    DisclosureGroup("快捷视图", isExpanded: $showSmartViews) {
                        NavigationLink(value: SidebarDestination.smartUnwatched) {
                            Label("未观看", systemImage: "eye.slash")
                        }
                        NavigationLink(value: SidebarDestination.smart4K) {
                            Label("4K 超清", systemImage: "4k.tv")
                        }
                        NavigationLink(value: SidebarDestination.smartTopRated) {
                            Label("高分精选 (4★+)", systemImage: "star.fill")
                        }
                        NavigationLink(value: SidebarDestination.smartFavPerformers) {
                            Label("收藏演员作品", systemImage: "heart.fill")
                        }
                        NavigationLink(value: SidebarDestination.smartOrganized) {
                            Label("已整理", systemImage: "checkmark.seal.fill")
                        }
                    }
                }

                Section("本机与系统") {
                    NavigationLink(value: SidebarDestination.downloads) {
                        HStack {
                            Label("离线下载", systemImage: "arrow.down.circle")
                            Spacer()
                            if downloads.activeTransferCount > 0 {
                                Text("\(downloads.activeTransferCount) 进行中")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundColor(settings.accentInkColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(settings.accentColor, in: Capsule())
                            } else if downloads.savedCount > 0 {
                                Text("\(downloads.savedCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(SFTheme.muted)
                            }
                        }
                    }
                    NavigationLink(value: SidebarDestination.settings) {
                        Label("设置", systemImage: "gearshape")
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("StashFlow")
        } detail: {
            ZStack {
                ForEach(visitedDestinations, id: \.self) { dest in
                    if dest != .reels {
                        NavigationStack {
                            detailContent(for: dest)
                        }
                        .opacity(active == dest ? 1 : 0)
                        .environment(\.stashDestinationActive, active == dest)
                        .allowsHitTesting(active == dest)
                        .accessibilityHidden(active != dest)
                    }
                }
                if active == .reels {
                    NavigationStack {
                        detailContent(for: .reels)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(settings.accentColor)
        .onChange(of: selection) { newDest in
            let target = newDest ?? .home
            if target != .reels && !visitedDestinations.contains(target) {
                visitedDestinations.append(target)
            }
        }
    }

    private func navigate(to dest: SidebarDestination) {
        if sizeClass == .regular {
            if dest != .reels && !visitedDestinations.contains(dest) {
                visitedDestinations.append(dest)
            }
            selection = dest
        } else {
            switch dest {
            case .home: compactTab = 0
            case .scenes:
                compactTab = 1
                libraryPath = []
            case .reels: compactTab = 2
            case .search: compactTab = 3
            case .settings: compactTab = 4
            default:
                compactTab = 1
                libraryPath = [dest]
            }
        }
    }

    @ViewBuilder
    private func detailContent(for dest: SidebarDestination) -> some View {
        switch dest {
        case .home:
            HomeView(onNavigate: navigate(to:))
        case .search:
            GlobalSearchView()
        case .scenes:
            LibraryView(title: "全部视频", isRootTab: true)
        case .galleries:
            GalleriesView()
        case .images:
            ImagesView()
        case .groups:
            GroupsView()
        case .markers:
            MarkersView()
        case .watchlist:
            WatchlistView()
        case .activity:
            ActivityView()
        case .downloads:
            DownloadsView()
        case .reels:
            ReelsView()
                .navigationBarTitleDisplayMode(.inline)
        case .performers:
            PerformersView()
        case .studios:
            StudiosView()
        case .tags:
            TagsView()
        case .smartUnwatched:
            LibraryView(
                title: "未观看",
                initialFilter: SceneQueryFilter(unwatchedOnly: true),
                isRootTab: false
            )
        case .smart4K:
            LibraryView(
                title: "4K 超清",
                initialFilter: SceneQueryFilter(resolution: .uhd4k),
                isRootTab: false
            )
        case .smartTopRated:
            LibraryView(
                title: "高分精选",
                initialFilter: SceneQueryFilter(minRating100: 79),
                isRootTab: false
            )
        case .smartFavPerformers:
            LibraryView(
                title: "收藏演员作品",
                initialFilter: SceneQueryFilter(favoritePerformersOnly: true),
                isRootTab: false
            )
        case .smartOrganized:
            LibraryView(
                title: "已整理",
                initialFilter: SceneQueryFilter(organizedOnly: true),
                isRootTab: false
            )
        case .settings:
            SettingsView(isModal: false)
        }
    }

    // MARK: - Compact (iPhone / iPad Slide Over) TabView Fallback

    private var compactTabLayout: some View {
        TabView(selection: $compactTab) {
            NavigationStack {
                HomeView(onNavigate: navigate(to:))
            }
            .tabItem {
                Label("首页", systemImage: "house.fill")
            }
            .tag(0)

            NavigationStack(path: $libraryPath) {
                LibraryView(title: "视频", isRootTab: true)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Menu {
                                ForEach(mediaLinks.dropFirst(), id: \.destination) { link in
                                    Button { libraryPath.append(link.destination) } label: {
                                        Label(link.label, systemImage: link.icon)
                                    }
                                }
                                Divider()
                                Button { libraryPath.append(.downloads) } label: {
                                    Label("离线下载", systemImage: "arrow.down.circle")
                                }
                            } label: {
                                Label("媒体库", systemImage: "square.grid.2x2")
                            }
                        }
                    }
                    .navigationDestination(for: SidebarDestination.self) { destination in
                        detailContent(for: destination)
                    }
            }
            .tabItem {
                Label("媒体库", systemImage: "film.stack")
            }
            .tag(1)

            ReelsView()
                .tabItem {
                    Label("探索", systemImage: "sparkles.tv")
                }
                .tag(2)

            NavigationStack {
                GlobalSearchView()
            }
            .tabItem {
                Label("搜索", systemImage: "magnifyingglass")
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
        .tint(settings.accentColor)
    }
}
