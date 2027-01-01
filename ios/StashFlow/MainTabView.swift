import SwiftUI

private enum SidebarToggleKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private enum ActiveDestinationKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var stashToggleSidebar: (() -> Void)? {
        get { self[SidebarToggleKey.self] }
        set { self[SidebarToggleKey.self] = newValue }
    }

    var stashDestinationActive: Bool {
        get { self[ActiveDestinationKey.self] }
        set { self[ActiveDestinationKey.self] = newValue }
    }
}

// The split view hides its outer navigation bar. Keep these controls inside
// the hosted page, independent of the player's auto-hiding controls.
struct PageBar<Actions: View>: View {
    @Environment(\.stashToggleSidebar) private var toggleSidebar
    let title: String
    var backTitle: String = "返回"
    var backID: String = "detail.back"
    var back: (() -> Void)?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            if let toggleSidebar {
                Button(action: toggleSidebar) {
                    Label("切换侧边栏", systemImage: "sidebar.left")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
            }
            if let back {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward").accessibilityHidden(true)
                        Text(backTitle)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(backTitle))
                .accessibilityIdentifier(backID)
            }
            Text(title)
                .font(.headline)
                .foregroundColor(SFTheme.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, back == nil ? 0 : 12)
            Spacer(minLength: 0)
            actions()
        }
        .labelStyle(.iconOnly)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
    }
}

private extension View {
    @ViewBuilder func nativePageBars(isHome: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(isHome ? .soft : .hard, for: .vertical)
        } else if isHome {
            // Older systems adjust the bar background as the home page scrolls.
            self
        } else {
            toolbarBackground(.regularMaterial, for: .navigationBar, .tabBar)
                .toolbarBackground(.visible, for: .navigationBar, .tabBar)
        }
    }
}

enum SidebarDestination: String, Hashable, Identifiable, CaseIterable {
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

    func recordVisit() {
        if WirelessDebug.recording, let index = Self.allCases.firstIndex(of: self) {
            WirelessDebug.record(.screen, values: ["screen": index])
        }
    }
}

// Each visited page keeps its navigation path and scroll position. End search
// editing when leaving a page so an invisible text field cannot hold focus.
private struct SidebarPage<Content: View>: UIViewControllerRepresentable {
    let active: Bool
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        UIHostingController(rootView: content())
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        if !active && controller.view.isUserInteractionEnabled {
            controller.view.endEditing(true)
        }
        controller.view.isUserInteractionEnabled = active
        controller.view.accessibilityElementsHidden = !active
        controller.rootView = content()
    }
}

struct MainTabView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    @EnvironmentObject private var watchlist: WatchlistStore
    @EnvironmentObject private var lock: PrivacyLock
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var mediaAllowed
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var columns: NavigationSplitViewVisibility = .detailOnly
    @State private var selection: SidebarDestination = .home
    @State private var visitedDestinations: [SidebarDestination] = [.home]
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

    // MARK: - iPad Sidebar

    private func sidebarLink(_ destination: SidebarDestination, _ title: String, _ icon: String) -> some View {
        let selected = selection == destination
        let accent = settings.accentColor
        // Every sidebar accent is light enough for the dark Abyss foreground.
        // Style the two parts separately so the sidebar's symbol tint cannot win.
        let ink = SFTheme.accentInk
        return NavigationLink(value: destination) {
            Label {
                HStack {
                    Text(title)
                        .foregroundStyle(selected ? ink : SFTheme.ink)
                    if destination == .downloads {
                        Spacer()
                        if downloads.activeTransferCount > 0 {
                            Text("\(downloads.activeTransferCount) 进行中")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(selected ? accent : ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(selected ? ink : accent, in: Capsule())
                        } else if downloads.savedCount > 0 {
                            Text("\(downloads.savedCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(selected ? ink : SFTheme.muted)
                        }
                    }
                }
            } icon: {
                Image(systemName: icon)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(selected ? ink : accent)
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("sidebar.\(destination.id)")
    }

    private var needsDetailToggle: Bool {
        // On iPadOS 26 the system places Hide Sidebar in the sidebar itself.
        if #available(iOS 26, *) { return columns == .detailOnly }
        return true
    }

    private func toggleSidebar() {
        withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
    }

    private func sidebarDetail(_ dest: SidebarDestination) -> some View {
        let active = selection == dest
        return SidebarPage(active: active) {
            NavigationStack {
                detailContent(for: dest)
                    .nativePageBars(isHome: dest == .home)
                    .toolbar(dest == .home ? .hidden : .visible, for: .navigationBar)
                    .toolbar {
                        if dest != .home && needsDetailToggle {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button(action: toggleSidebar) {
                                    Label("切换侧边栏", systemImage: "sidebar.left")
                                }
                            }
                        }
                    }
            }
            // Only app state crosses the hosting boundary.
            .environmentObject(settings)
            .environmentObject(downloads)
            .environmentObject(watchlist)
            .environmentObject(lock)
            .environment(\.scenePhase, phase)
            .environment(\.stashMediaAllowed, mediaAllowed)
            .environment(\.stashDestinationActive, active)
            .environment(\.stashToggleSidebar, toggleSidebar)
            .tint(settings.accentColor)
        }
        // A restored page can predate the other cached hosts in the stack.
        .zIndex(active ? 1 : 0)
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
    }

    private var iPadSidebarLayout: some View {
        let current = Binding<SidebarDestination?>(
            get: { selection },
            set: { target in
                guard let target else { return }
                navigate(to: target)
                withAnimation { columns = .detailOnly }
            }
        )
        return NavigationSplitView(columnVisibility: $columns) {
            List(selection: current) {
                Section("发现") {
                    sidebarLink(.home, "首页", "house.fill")
                    sidebarLink(.search, "全局搜索", "magnifyingglass")
                    sidebarLink(.reels, "探索流", "sparkles.tv")
                }

                Section("媒体库") {
                    ForEach(mediaLinks, id: \.destination) { link in
                        sidebarLink(link.destination, link.label, link.icon)
                    }
                }

                Section("快捷视图") {
                    sidebarLink(.smartUnwatched, "未观看", "eye.slash")
                    sidebarLink(.smart4K, "4K 超清", "4k.tv")
                    sidebarLink(.smartTopRated, "高分精选 (4★+)", "star.fill")
                    sidebarLink(.smartFavPerformers, "收藏演员作品", "heart.fill")
                    sidebarLink(.smartOrganized, "已整理", "checkmark.seal.fill")
                }

                Section("本机与系统") {
                    sidebarLink(.downloads, "离线下载", "arrow.down.circle")
                    sidebarLink(.settings, "设置", "gearshape")
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("StashFlow")
        } detail: {
            // Only the background extends behind the status bar.
            ZStack {
                ForEach(visitedDestinations) { dest in sidebarDetail(dest) }
            }
            .background(SFTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .navigationSplitViewStyle(.prominentDetail)
        .onChange(of: selection) { $0.recordVisit() }
        .tint(settings.accentColor)
    }

    private func navigate(to dest: SidebarDestination) {
        if sizeClass == .regular {
            if !visitedDestinations.contains(dest) {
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
                .navigationTitle("探索流")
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
                    .nativePageBars(isHome: true)
            }
            .tabItem {
                Label("首页", systemImage: "house.fill")
            }
            .tag(0)

            NavigationStack(path: $libraryPath) {
                LibraryView(title: "视频", isRootTab: true)
                    .nativePageBars()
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
                            .nativePageBars()
                    }
            }
            .tabItem {
                Label("媒体库", systemImage: "film.stack")
            }
            .tag(1)

            ReelsView()
                .nativePageBars()
                .tabItem {
                    Label("探索", systemImage: "sparkles.tv")
                }
                .tag(2)

            NavigationStack {
                GlobalSearchView()
                    .nativePageBars()
            }
            .tabItem {
                Label("搜索", systemImage: "magnifyingglass")
            }
            .tag(3)

            NavigationStack {
                SettingsView(isModal: false)
                    .nativePageBars()
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
            .tag(4)
        }
        .onChange(of: compactTab) { index in
            let tabs: [SidebarDestination] = [.home, libraryPath.last ?? .scenes, .reels, .search, .settings]
            if tabs.indices.contains(index) { tabs[index].recordVisit() }
        }
        .onChange(of: libraryPath) { path in
            if compactTab == 1 { (path.last ?? .scenes).recordVisit() }
        }
        .tint(settings.accentColor)
    }
}
