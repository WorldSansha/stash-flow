import SwiftUI

struct SceneHighlight: Decodable, Identifiable {
    let marker: StashSceneMarker
    let scene: StashScene
    let endSeconds: Double?
    let tags: [StashNamedEntity]

    var id: String { marker.id }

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
        tags = (marker.primaryTag.map { [$0] } ?? []) + additional.filter { $0.id != marker.primaryTag?.id }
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
        tagID: String? = nil, random: Bool = false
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
                "page": page, "per_page": perPage,
                "sort": random ? "random" : "created_at", "direction": "DESC"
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

struct MarkersView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var tags: [StashNamedEntity] = []
    @State private var tagID: String?
    @State private var tagLoadFailed = false
    @State private var markers: [SceneHighlight] = []
    @State private var page = 0
    @State private var total = 0
    @State private var isLoading = false
    @State private var failure: (message: String, page: Int)?
    @State private var launchRequest: PlaybackLaunchRequest?
    @State private var loadedRevision: Int?
    private let api = StashAPI()

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: settings.cardDensity.sceneMinWidth,
                            maximum: settings.cardDensity.sceneMaxWidth), spacing: 16)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if !tags.isEmpty || tagID != nil || tagLoadFailed {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterButton("全部", id: nil)
                        ForEach(tags) { tag in
                            filterButton(tag.name, id: tag.id)
                        }
                        if tagLoadFailed {
                            Button("重新加载标签") { Task { await loadTags() } }
                                .font(.subheadline)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(markers) { highlight in
                        card(highlight)
                            .onAppear {
                                if highlight.id == markers.last?.id, markers.count < total, failure == nil {
                                    Task { await load(page: page + 1) }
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
                            Button("查看全部") {
                                page = 0
                                tagID = nil
                            }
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
        .navigationTitle("场景标记 (\(total))")
        .task { await loadTags() }
        .task(id: tagID) {
            if page == 0 || loadedRevision != settings.mediaRevision {
                await load(page: 1)
            }
        }
        .fullScreenCover(item: $launchRequest) { request in
            PlayerView(scene: request.scene, initialStartTime: request.startAt)
                .environmentObject(settings)
        }
    }

    private func filterButton(_ title: String, id: String?) -> some View {
        Button {
            guard tagID != id else { return }
            markers.removeAll()
            total = 0
            page = 0
            isLoading = false
            failure = nil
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

    private func card(_ highlight: SceneHighlight) -> some View {
        let marker = highlight.marker
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                launchRequest = PlaybackLaunchRequest(scene: highlight.scene, startAt: marker.seconds, preferredMode: nil)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    BoundedAsyncImage(
                        url: settings.resolveStashMediaURL(marker.screenshot)
                            ?? settings.resolveStashMediaURL(highlight.scene.paths.screenshot),
                        apiKey: settings.stashAPIKey, aspectRatio: 16 / 9
                    ) {
                        Image(systemName: "bookmark.fill").foregroundColor(SFTheme.muted)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Label(formatTime(marker.seconds), systemImage: "play.fill")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(10)
                    }
                    HStack {
                        Text(marker.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let tag = marker.primaryTag, tag.name != marker.displayTitle {
                            Text(tag.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .foregroundColor(SFTheme.skyBlue)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(SFTheme.skyBlue.opacity(0.14), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                }
                .foregroundColor(SFTheme.ink)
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
            tagLoadFailed = false
        } catch {
            if !Task.isCancelled { tagLoadFailed = true }
        }
    }

    private func load(page requestedPage: Int) async {
        guard !isLoading else { return }
        let selectedID = tagID
        let revision = settings.mediaRevision
        isLoading = true
        failure = nil
        defer { if selectedID == tagID { isLoading = false } }
        do {
            let result = try await api.fetchMarkers(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                page: requestedPage, tagID: selectedID
            )
            guard !Task.isCancelled, selectedID == tagID else { return }
            loadedRevision = revision
            if requestedPage == 1 {
                markers = result.markers
            } else {
                let existing = Set(markers.map(\.id))
                markers.append(contentsOf: result.markers.filter { !existing.contains($0.id) })
            }
            total = result.count
            page = requestedPage
        } catch {
            if !Task.isCancelled, selectedID == tagID { failure = (error.localizedDescription, requestedPage) }
        }
    }
}
