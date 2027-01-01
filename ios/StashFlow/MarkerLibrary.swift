import Foundation

struct SceneHighlight: Decodable, Identifiable {
    let marker: StashSceneMarker
    let scene: StashScene
    let endSeconds: Double?
    let tags: [StashNamedEntity]

    var id: String { marker.id }
    var startSeconds: Double { max(0, marker.seconds) }

    // Range markers use their explicit end. A point marker previews up to 20s.
    var previewEnd: Double {
        let end = endSeconds.flatMap { $0 > startSeconds ? $0 : nil } ?? (startSeconds + 20)
        return scene.durationSeconds > 0 ? min(end, scene.durationSeconds) : end
    }

    private enum CodingKeys: String, CodingKey {
        case scene, tags
        case endSeconds = "end_seconds"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let marker = try StashSceneMarker(from: decoder)
        self.marker = marker
        scene = try fields.decode(StashScene.self, forKey: .scene)
        endSeconds = try fields.decodeIfPresent(Double.self, forKey: .endSeconds)
        let additional = try fields.decode([StashNamedEntity].self, forKey: .tags)
        var seen = Set<String>()
        tags = ((marker.primaryTag.map { [$0] } ?? []) + additional).filter { seen.insert($0.id).inserted }
    }
}

struct MarkerPage: Decodable {
    let count: Int
    let markers: [SceneHighlight]

    enum CodingKeys: String, CodingKey {
        case count
        case markers = "scene_markers"
    }
}

private struct MarkerPagePayload: Decodable {
    let findSceneMarkers: MarkerPage
}

private struct MarkerTagPayload: Decodable {
    struct Result: Decodable {
        let tags: [StashNamedEntity]
    }
    let findTags: Result
}

extension StashAPI {
    func fetchMarkers(
        baseURL: String, apiKey: String, page: Int, perPage: Int = 36,
        tagID: String? = nil, sort: String = "created_at", search: String = ""
    ) async throws -> MarkerPage {
        let query = """
        query MarkerPage($filter: FindFilterType, $markers: SceneMarkerFilterType) {
          findSceneMarkers(filter: $filter, scene_marker_filter: $markers) {
            count
            scene_markers {
              id title seconds end_seconds screenshot stream
              primary_tag { id name }
              tags { id name }
              scene { \(Self.sceneFields) }
            }
          }
        }
        """
        var variables: [String: Any] = [
            "filter": [
                "page": page, "per_page": perPage, "q": search,
                "sort": sort, "direction": "DESC"
            ]
        ]
        if let tagID {
            variables["markers"] = [
                "tags": ["value": [tagID], "modifier": "INCLUDES", "depth": 0]
            ]
        }
        let payload: MarkerPagePayload = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: query, variables: variables
        )
        return payload.findSceneMarkers
    }

    fileprivate func fetchMarkerTags(baseURL: String, apiKey: String) async throws -> [StashNamedEntity] {
        let query = """
        query MarkerTags {
          findTags(
            filter: {per_page: -1, sort: "name", direction: ASC}
            tag_filter: {marker_count: {modifier: GREATER_THAN, value: 0}}
          ) {
            tags { id name }
          }
        }
        """
        let payload: MarkerTagPayload = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: query, variables: [:]
        )
        return payload.findTags.tags
    }
}

#if os(iOS)
import SwiftUI

struct MarkersView: View {
    private struct Request: Equatable {
        let tagID: String?
        let revision: Int
    }

    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings
    @State private var tags: [StashNamedEntity] = []
    @State private var tagID: String?
    @State private var tagLoadFailed = false
    @State private var tagsRevision: Int?
    @State private var markers: [SceneHighlight] = []
    @State private var page = 0
    @State private var total = 0
    @State private var isLoading = false
    @State private var failure: (message: String, page: Int)?
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var loadedRequest: Request?
    @State private var loadID = UUID()
    private let api = StashAPI()
    private let search: String

    init(initialTagID: String? = nil, search: String = "") {
        self.search = search
        _tagID = State(initialValue: initialTagID)
    }

    private var request: Request {
        Request(tagID: tagID, revision: settings.mediaRevision)
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: settings.cardDensity.sceneMinWidth,
                            maximum: settings.cardDensity.sceneMaxWidth), spacing: 16)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if !tags.isEmpty || tagID != nil || tagLoadFailed {
                HStack(spacing: 8) {
                    filterButton("全部", id: nil).fixedSize()
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(tags) { tag in
                                    filterButton(tag.name, id: tag.id)
                                }
                                if tagLoadFailed {
                                    Button("重新加载标签") { Task { await loadTags() } }
                                        .font(.subheadline)
                                }
                            }
                        }
                        .task(id: tags) {
                            if let tagID { proxy.scrollTo(tagID, anchor: .center) }
                        }
                        .onChange(of: tagID) { id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(GridEntries(items: markers, lookahead: 6)) { entry in
                        let highlight = entry.item
                        card(highlight, ahead: entry.ahead)
                            .onAppear {
                                if entry.ahead == nil, destinationActive, !isLoading, markers.count < total, failure == nil {
                                    let next = page + 1
                                    Task { await load(page: next) }
                                }
                            }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                if isLoading {
                    ProgressView().padding(24)
                } else if let failure {
                    VStack(spacing: 12) {
                        Text(failure.message).foregroundColor(SFTheme.inkSoft)
                        Button("重试") { Task { await load(page: failure.page) } }
                            .buttonStyle(.bordered)
                    }
                    .padding(24)
                } else if markers.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bookmark").font(.largeTitle)
                        Text(tagID == nil ? "暂无场景标记" : "这个标签下暂无标记")
                            .font(.headline)
                        if tagID == nil {
                            Text("播放视频时，轻点顶栏的书签图标添加高光。")
                                .font(.subheadline).foregroundColor(SFTheme.muted)
                        } else {
                            Button("查看全部") { tagID = nil }
                        }
                    }
                    .padding(.vertical, 80)
                }
            }
            .id(tagID)
            .refreshable {
                await load(page: 1)
                await loadTags()
            }
        }
        .background(SFTheme.canvas)
        .navigationTitle(search.isEmpty ? "场景标记 (\(total))" : "标记 · \(search) (\(total))")
        .task(id: destinationActive ? settings.mediaRevision : nil) {
            if destinationActive, tagsRevision != settings.mediaRevision { await loadTags() }
        }
        .task(id: destinationActive ? request : nil) {
            guard destinationActive, loadedRequest != request else { return }
            if loadedRequest?.tagID != tagID {
                loadedRequest = nil
                markers.removeAll()
                total = 0
                page = 0
            }
            await load(page: 1)
        }
        .playbackDestination(item: $launchRequest) { request in
            PlaybackDetailView(scene: request.scene, initialStartTime: request.startAt)
                .environmentObject(settings)
        }
    }

    private func filterButton(_ title: String, id: String?) -> some View {
        Button {
            tagID = id
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(tagID == id ? SFTheme.accentInk : SFTheme.inkSoft)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(tagID == id ? SFTheme.accent : SFTheme.surfaceElevated, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func card(_ highlight: SceneHighlight, ahead: SceneHighlight?) -> some View {
        let marker = highlight.marker
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                launchRequest = PlaybackLaunchRequest(scene: highlight.scene, startAt: highlight.startSeconds, preferredMode: nil)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    BoundedAsyncImage(
                        url: settings.resolveStashMediaURL(marker.screenshot)
                            ?? settings.resolveStashMediaURL(highlight.scene.paths.screenshot),
                        apiKey: settings.stashAPIKey, aspectRatio: 16 / 9,
                        prefetchURL: settings.resolveStashMediaURL(ahead?.marker.screenshot ?? ahead?.scene.paths.screenshot)
                    ) {
                        Image(systemName: "bookmark.fill").foregroundColor(SFTheme.muted)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Label(formatTime(marker.seconds), systemImage: "play.fill")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(10)
                    }
                    Text(marker.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                }
                .foregroundColor(SFTheme.ink)
            }
            if !highlight.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(highlight.tags) { tag in
                            Button { tagID = tag.id } label: {
                                Text(tag.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(SFTheme.skyBlue)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(SFTheme.skyBlue.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.top, 8)
            }
            NavigationLink {
                SceneDetailView(scene: highlight.scene)
            } label: {
                HStack {
                    Text(highlight.scene.displayTitle).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .foregroundColor(SFTheme.muted)
                .font(.caption)
                .padding(12)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .background(SFTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(SFTheme.border))
    }

    private func loadTags() async {
        do {
            let result = try await api.fetchMarkerTags(baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey)
            guard !Task.isCancelled else { return }
            tags = result
            tagsRevision = settings.mediaRevision
            tagLoadFailed = false
        } catch {
            if !Task.isCancelled { tagLoadFailed = true }
        }
    }

    private func load(page requestedPage: Int) async {
        guard requestedPage == 1 || (!isLoading && loadedRequest == request && requestedPage == page + 1 && markers.count < total) else { return }
        let requested = request
        let ticket = UUID()
        loadID = ticket
        isLoading = true
        failure = nil
        defer { if ticket == loadID { isLoading = false } }
        do {
            let result = try await api.fetchMarkers(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                page: requestedPage, tagID: requested.tagID, search: search
            )
            guard !Task.isCancelled, ticket == loadID, requested == request else { return }
            loadedRequest = requested
            if requestedPage == 1 {
                markers = result.markers
            } else {
                let existing = Set(markers.map(\.id))
                markers.append(contentsOf: result.markers.filter { !existing.contains($0.id) })
            }
            total = result.count
            page = requestedPage
        } catch {
            if !Task.isCancelled, ticket == loadID, requested == request {
                failure = (error.localizedDescription, requestedPage)
            }
        }
    }
}
#endif
