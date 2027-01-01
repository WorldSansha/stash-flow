import SwiftUI

struct GroupsView: View {
    @State private var searchText = ""

    init(initialQuery: String = "") {
        _searchText = State(initialValue: initialQuery)
    }

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        GroupCatalog(query: query)
            .id(query)
            .searchable(text: $searchText, prompt: "搜索合集或影片")
    }
}

private struct GroupCatalog: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings
    let query: String
    @State private var groups: [StashGroup] = []
    @State private var totalCount = 0
    @State private var page = 0
    @State private var loading = false
    @State private var error: (message: String, page: Int)?
    private let api = StashAPI()

    var body: some View {
        let width = settings.cardDensity.sceneMinWidth * 0.62
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 14)], spacing: 18) {
                ForEach(GridEntries(items: groups, lookahead: 8)) { entry in
                    let group = entry.item
                    GroupCard(group: group, ahead: entry.ahead)
                        .onAppear {
                            if entry.ahead == nil, destinationActive, !loading, groups.count < totalCount, error == nil {
                                let next = page + 1
                                Task { await load(next) }
                            }
                        }
                }
            }
            .padding(16)

            if let error {
                Text(error.message).foregroundColor(SFTheme.muted)
                Button("重试") { Task { await load(error.page) } }
                    .buttonStyle(.bordered)
            } else if loading || page == 0 {
                ProgressView().padding()
            } else if groups.isEmpty {
                Label(query.isEmpty ? "暂无合集" : "没有匹配的合集", systemImage: "film.stack")
                    .foregroundColor(SFTheme.muted)
                    .padding()
            } else if groups.count < totalCount {
                Button("加载更多") { Task { await load(page + 1) } }
                    .buttonStyle(.bordered)
                    .padding()
            }
        }
        .background(SFTheme.canvas)
        .navigationTitle(page == 0 ? "合集" : "合集 (\(totalCount))")
        .refreshable { await load(1) }
        .task {
            guard page == 0 else { return }
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            if !Task.isCancelled { await load(1) }
        }
    }

    @MainActor
    private func load(_ number: Int) async {
        guard !loading, number == 1 || number == page + 1 else { return }
        loading = true
        defer { loading = false }
        error = nil
        do {
            let result = try await api.fetchGroups(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, query: query, page: number
            )
            guard !Task.isCancelled else { return }
            if number == 1 { groups = [] }
            let existing = Set(groups.map(\.id))
            groups += result.groups.filter { !existing.contains($0.id) }
            totalCount = result.groups.isEmpty ? groups.count : result.count
            page = number
        } catch {
            if !Task.isCancelled { self.error = (error.localizedDescription, number) }
        }
    }
}

private struct GroupCover: View {
    @EnvironmentObject private var settings: AppSettings
    let group: StashGroup
    var ahead: StashGroup? = nil

    var body: some View {
        BoundedAsyncImage(
            url: settings.resolveStashMediaURL(group.frontImagePath ?? group.backImagePath),
            apiKey: settings.stashAPIKey, aspectRatio: 2 / 3, alignment: .top,
            prefetchURL: settings.resolveStashMediaURL(ahead?.frontImagePath ?? ahead?.backImagePath)
        ) {
            Image(systemName: "film.stack")
                .font(.largeTitle)
                .foregroundColor(SFTheme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topLeading) {
            if let score = group.rating100, score > 0 {
                let stars = Double(score) / 20
                let colors = SFTheme.ratingTierColors(for: stars)
                Label(String(format: "%.1f", stars), systemImage: "star.fill")
                    .font(.caption.bold())
                    .foregroundColor(colors.fg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(colors.bg, in: Capsule())
                    .padding(8)
            }
        }
    }
}

private struct GroupCard: View {
    let group: StashGroup
    var ahead: StashGroup? = nil

    var body: some View {
        NavigationLink {
            GroupDetailView(group: group)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                GroupCover(group: group, ahead: ahead)
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 6) {
                            if group.subGroupCount > 0 {
                                Label("\(group.subGroupCount)", systemImage: "folder")
                            }
                            Text("\(group.sceneCount) 部")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .padding(8)
                    }
                Text(group.name)
                    .font(.subheadline.bold())
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .padding(11)
            }
            .foregroundColor(SFTheme.ink)
            .background(SFTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(SFTheme.border))
        }
        .buttonStyle(.plain)
    }
}

struct GroupDetailView: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @State private var loadedRevision: Int?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var sizeClass
    let group: StashGroup
    @State private var contents: GroupContents?
    @State private var error: String?
    @State private var playback: PlaybackLaunchRequest?
    private let api = StashAPI()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                if let error {
                    Text(error).foregroundColor(SFTheme.muted)
                    Button("重试") { Task { await reload() } }
                        .buttonStyle(.bordered)
                } else if let contents {
                    if let synopsis = contents.synopsis, !synopsis.isEmpty {
                        Text(synopsis)
                            .font(.subheadline)
                            .foregroundColor(SFTheme.inkSoft)
                    }
                    if !contents.subGroups.isEmpty {
                        Text("子合集").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(contents.subGroups) { child in
                                    GroupCard(group: child).frame(width: 148)
                                }
                            }
                        }
                    }
                    if !contents.scenes.isEmpty {
                        Text("视频 (\(contents.scenes.count))").font(.headline)
                        ForEach(GridEntries(items: contents.scenes, lookahead: 4)) { entry in
                            sceneRow(index: entry.index, scene: entry.item, ahead: entry.ahead)
                        }
                    } else if contents.subGroups.isEmpty {
                        Text("此合集暂无视频").foregroundColor(SFTheme.muted)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .background(SFTheme.canvas)
        .navigationTitle("合集详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: destinationActive ? settings.mediaRevision : nil) {
            if destinationActive, loadedRevision != settings.mediaRevision { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let scene = note.object as? StashScene, let index = contents?.scenes.firstIndex(where: { $0.id == scene.id }) {
                contents?.scenes[index] = scene
            }
        }
        .refreshable { await reload() }
        .playbackDestination(item: $playback) { request in
            PlaybackDetailView(
                scene: request.scene, initialStartTime: request.startAt,
                playlist: request.playlist, autoPlayNext: true
            )
            .environmentObject(settings)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            GroupCover(group: group)
                .frame(width: sizeClass == .regular ? 160 : 104)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 9) {
                Text(group.name).font(.title2.bold())
                if let studio = group.studio, !studio.name.isEmpty {
                    NavigationLink {
                        LibraryView(
                            title: studio.name,
                            initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
                            isRootTab: false
                        )
                    } label: {
                        Text(studio.name)
                            .font(.subheadline.bold()).foregroundColor(SFTheme.gold)
                            .lineLimit(1)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(SFTheme.gold.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if let date = group.date, !date.isEmpty {
                    Text(date).font(.caption).foregroundColor(SFTheme.muted)
                }
                if let director = contents?.director, !director.isEmpty {
                    Text("导演  \(director)").font(.subheadline).foregroundColor(SFTheme.inkSoft)
                }
                if let first = contents?.scenes.first, error == nil {
                    Button {
                        play(first, fromBeginning: true)
                    } label: {
                        Label("连续播放", systemImage: "play.fill")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .foregroundColor(SFTheme.accentInk)
                            .background(SFTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func sceneRow(index: Int, scene: StashScene, ahead: StashScene?) -> some View {
        let label = HStack(spacing: 12) {
            BoundedAsyncImage(
                url: settings.resolveStashMediaURL(scene.paths.screenshot),
                apiKey: settings.stashAPIKey, aspectRatio: 16 / 9,
                prefetchURL: settings.resolveStashMediaURL(ahead?.paths.screenshot)
            ) {
                Image(systemName: "film").foregroundColor(SFTheme.muted)
            }
            .frame(width: sizeClass == .regular ? 156 : 96)
            .overlay(alignment: .bottom) {
                if let progress = scene.resumeProgress {
                    ProgressView(value: progress).tint(SFTheme.ink).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 6) {
                Text(scene.displayTitle)
                    .font(.subheadline.bold())
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text("\(index + 1)  ·  \(scene.formattedDuration)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(SFTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        return HStack(spacing: 4) {
            if settings.tapCardOpensDetail {
                NavigationLink { SceneDetailView(scene: scene) } label: { label }
            } else {
                Button { play(scene) } label: { label }
            }
            Button { play(scene) } label: {
                Image(systemName: "play.fill")
                    .font(.subheadline)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.68), in: Circle())
            }
            .accessibilityLabel("从此处连播")
        }
        .contextMenu { WatchlistButton(scene: scene) }
        .buttonStyle(.plain)
        .padding(10)
        .background(SFTheme.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private func play(_ scene: StashScene, fromBeginning: Bool = false) {
        guard let contents else { return }
        let resume = !fromBeginning && scene.resumeProgress != nil
        playback = PlaybackLaunchRequest(
            scene: scene, startAt: resume ? (scene.resumeTime ?? 0) : 0,
            preferredMode: nil, playlist: contents.scenes
        )
    }

    private func reload() async {
        error = nil
        do {
            let result = try await api.fetchGroup(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, id: group.id
            )
            if !Task.isCancelled {
                contents = result
                loadedRevision = settings.mediaRevision
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
