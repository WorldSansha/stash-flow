import Foundation

enum StashAPIError: LocalizedError {
    case invalidURL
    case httpError(Int, String)
    case graphQLError(String)
    case emptyData

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Stash 地址无效，请在设置中检查"
        case let .httpError(code, body):
            return "Stash HTTP \(code): \(body)"
        case let .graphQLError(msg):
            return "GraphQL 错误: \(msg)"
        case .emptyData:
            return "Stash 返回空数据"
        }
    }
}

private struct GraphQLResponse<T: Decodable>: Decodable {
    let data: T?
    let errors: [GraphQLErrorItem]?

    struct GraphQLErrorItem: Decodable {
        let message: String
    }
}

private struct FindScenesPayload: Decodable {
    let findScenes: FindScenesResult
}

struct FindScenesResult: Decodable {
    let count: Int
    let scenes: [StashScene]
}

private struct FindScenePayload: Decodable {
    let findScene: StashScene?
}

private struct FindPerformersPayload: Decodable {
    let findPerformers: FindPerformersResult
}

struct FindPerformersResult: Decodable {
    let count: Int
    let performers: [StashPerformer]
}

private struct FindStudiosPayload: Decodable {
    let findStudios: FindStudiosResult
}

struct FindStudiosResult: Decodable {
    let count: Int
    let studios: [StashStudio]
}

private struct FindTagsPayload: Decodable {
    let findTags: FindTagsResult
}

struct FindTagsResult: Decodable {
    let count: Int
    let tags: [StashTag]
}

private struct SceneUpdatePayload: Decodable {
    let sceneUpdate: StashScene?
}

private struct HistoryMutationResult: Decodable {
    let count: Int
}

private struct SceneAddOPayload: Decodable {
    let sceneAddO: HistoryMutationResult
}

private struct SceneAddPlayPayload: Decodable {
    let sceneAddPlay: HistoryMutationResult
}

private struct SceneSaveActivityPayload: Decodable {
    let sceneSaveActivity: Bool
}

private struct PerformerFavoriteResult: Decodable {
    let id: String
    let favorite: Bool
}

private struct PerformerUpdatePayload: Decodable {
    let performerUpdate: PerformerFavoriteResult?
}

private struct StudioUpdatePayload: Decodable {
    let studioUpdate: PerformerFavoriteResult?
}

private struct FindSavedFiltersPayload: Decodable {
    let findSavedFilters: [StashSavedFilter]
}

private struct SceneMarkerCreatePayload: Decodable {
    let sceneMarkerCreate: StashSceneMarker?
}

private struct StatsPayload: Decodable {
    let stats: StashStats
}

final class StashAPI {
    // Views are recreated while scrolling. Share the connection pool, never request headers.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    static let sceneFields = """
      id
      title
      date
      details
      rating100
      o_counter
      organized
      play_count
      resume_time
      created_at
      files {
        path
        size
        duration
        width
        height
        frame_rate
        video_codec
        bit_rate
      }
      paths {
        screenshot
        stream
        preview
        vtt
        sprite
        caption
      }
      captions {
        language_code
        caption_type
      }
      studio {
        id
        name
        image_path
      }
      performers {
        id
        name
        image_path
        favorite
      }
      tags {
        id
        name
      }
      scene_markers {
        id
        title
        seconds
        primary_tag {
          id
          name
        }
        screenshot
        stream
      }
    """

    static func endpointURL(baseURL: String, path: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let raw = trimmed + normalizedPath
        let parsed: URL?
        if #available(iOS 17.0, macOS 14.0, *) {
            parsed = URL(string: raw, encodingInvalidCharacters: false)
        } else {
            parsed = URL(string: raw)
        }
        guard let url = parsed,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    static func truncatedErrorBody(from data: Data, statusCode: Int, limit: Int = 200) -> String {
        guard let raw = String(data: data, encoding: .utf8) else {
            return "HTTP \(statusCode)"
        }
        let compact = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !compact.isEmpty else {
            return "HTTP \(statusCode)"
        }
        let safeLimit = max(0, limit)
        if compact.count > safeLimit {
            return String(compact.prefix(safeLimit)) + "..."
        }
        return compact
    }

    func execute<T: Decodable>(
        baseURL: String,
        apiKey: String,
        query: String,
        variables: [String: Any]
    ) async throws -> T {
        guard let url = Self.endpointURL(baseURL: baseURL, path: "/graphql") else {
            throw StashAPIError.invalidURL
        }

        let bodyObj: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj, options: [])

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue(trimmedKey, forHTTPHeaderField: "ApiKey")
        }
        req.httpBody = bodyData

        let mutation = WirelessDebug.recording && query.drop(while: { $0.isWhitespace }).hasPrefix("mutation")
        let (data, response) = try await WirelessDebug.data(
            for: req, using: Self.session, operation: mutation ? .mutation : .query
        )
        guard let http = response as? HTTPURLResponse else {
            throw StashAPIError.emptyData
        }
        guard (200...299).contains(http.statusCode) else {
            let text = Self.truncatedErrorBody(from: data, statusCode: http.statusCode)
            throw StashAPIError.httpError(http.statusCode, text)
        }

        let decoded = try JSONDecoder().decode(GraphQLResponse<T>.self, from: data)
        if let err = decoded.errors?.first {
            throw StashAPIError.graphQLError(err.message)
        }
        guard let payload = decoded.data else {
            throw StashAPIError.emptyData
        }
        return payload
    }

    // MARK: - Scenes

    func fetchScenes(
        baseURL: String,
        apiKey: String,
        page: Int,
        perPage: Int = 36,
        query: String = "",
        sort: SceneSortField = .createdAt,
        sortOverride: String? = nil,
        descending: Bool = true,
        sceneFilter: SceneQueryFilter = SceneQueryFilter()
    ) async throws -> FindScenesResult {
        let gql = """
        query FindScenes($filter: FindFilterType, $scene_filter: SceneFilterType) {
          findScenes(filter: $filter, scene_filter: $scene_filter) {
            count
            scenes {
              \(Self.sceneFields)
            }
          }
        }
        """

        var sf: [String: Any] = [:]
        if let performerId = sceneFilter.performerId {
            sf["performers"] = [
                "value": [performerId],
                "modifier": "INCLUDES"
            ]
        }
        if let studioId = sceneFilter.studioId {
            sf["studios"] = [
                "value": [studioId],
                "modifier": "INCLUDES",
                "depth": -1
            ]
        }
        if let tagId = sceneFilter.tagId {
            sf["tags"] = [
                "value": [tagId],
                "modifier": "INCLUDES",
                "depth": -1
            ]
        }
        if sceneFilter.organizedOnly {
            sf["organized"] = true
        }
        if sceneFilter.favoritePerformersOnly {
            sf["performer_favorite"] = true
        }
        if sceneFilter.verticalOnly {
            sf["orientation"] = ["value": ["PORTRAIT"]]
        }
        if sceneFilter.unratedOnly {
            sf["rating100"] = ["value": 0, "modifier": "IS_NULL"]
        } else if let minRating = sceneFilter.minRating100, minRating > 0 {
            sf["rating100"] = [
                "value": minRating,
                "modifier": "GREATER_THAN"
            ]
        }
        if sceneFilter.unwatchedOnly {
            sf["play_count"] = [
                "value": 0,
                "modifier": "EQUALS"
            ]
        }
        if sceneFilter.hasResumeOnly {
            sf["resume_time"] = [
                "value": 5,
                "modifier": "GREATER_THAN"
            ]
        }
        if sceneFilter.resolution != .any {
            sf["resolution"] = [
                "value": sceneFilter.resolution.precedingTier,
                "modifier": "GREATER_THAN"
            ]
        }
        if let minMin = sceneFilter.minDurationMinutes, minMin > 0 {
            sf["duration"] = [
                "value": minMin * 60 - 1,
                "modifier": "GREATER_THAN"
            ]
        }

        var variables: [String: Any] = [
            "filter": [
                "q": query,
                "page": page,
                "per_page": perPage,
                "sort": sortOverride ?? sort.rawValue,
                "direction": descending ? "DESC" : "ASC"
            ]
        ]
        if let saved = sceneFilter.saved, let criteria = saved.objectFilter, !criteria.isEmpty {
            let savedInput = try saved.sceneInput()
            if sf.isEmpty {
                sf = savedInput
            } else {
                sf["AND"] = savedInput
            }
        }
        if !sf.isEmpty {
            variables["scene_filter"] = sf
        }

        let payload: FindScenesPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: variables
        )
        return payload.findScenes
    }

    func fetchScene(baseURL: String, apiKey: String, id: String) async throws -> StashScene {
        let gql = """
        query FindScene($id: ID!) {
          findScene(id: $id) {
            \(Self.sceneFields)
          }
        }
        """
        let payload: FindScenePayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["id": id]
        )
        guard let scene = payload.findScene else {
            throw StashAPIError.emptyData
        }
        return scene
    }

    func updateScene(
        baseURL: String,
        apiKey: String,
        id: String,
        rating100: Int? = nil,
        clearRating: Bool = false,
        organized: Bool? = nil,
        tagIds: [String]? = nil,
        metadata: [String: Any]? = nil
    ) async throws -> StashScene {
        let gql = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
          sceneUpdate(input: $input) {
            \(Self.sceneFields)
          }
        }
        """
        var input: [String: Any] = ["id": id]
        if clearRating {
            input["rating100"] = NSNull()
        } else if let rating100 {
            input["rating100"] = rating100
        }
        if let organized {
            input["organized"] = organized
        }
        if let tagIds {
            input["tag_ids"] = tagIds
        }
        if let metadata {
            input.merge(metadata) { current, _ in current }
        }

        let payload: SceneUpdatePayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["input": input]
        )
        guard let updated = payload.sceneUpdate else {
            throw StashAPIError.emptyData
        }
        return updated
    }

    func incrementSceneO(baseURL: String, apiKey: String, id: String) async throws -> Int {
        let gql = """
        mutation SceneAddO($id: ID!) {
          sceneAddO(id: $id) {
            count
          }
        }
        """
        let payload: SceneAddOPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["id": id]
        )
        return payload.sceneAddO.count
    }

    func incrementScenePlay(baseURL: String, apiKey: String, id: String) async throws -> Int {
        let gql = """
        mutation SceneAddPlay($id: ID!) {
          sceneAddPlay(id: $id) {
            count
          }
        }
        """
        let payload: SceneAddPlayPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["id": id]
        )
        return payload.sceneAddPlay.count
    }

    func saveSceneActivity(
        baseURL: String,
        apiKey: String,
        id: String,
        resumeTime: Double?,
        playDuration: Double?
    ) async throws -> Bool {
        let gql = """
        mutation SceneSaveActivity($id: ID!, $resume_time: Float, $playDuration: Float) {
          sceneSaveActivity(id: $id, resume_time: $resume_time, playDuration: $playDuration)
        }
        """
        var vars: [String: Any] = ["id": id]
        if let resumeTime {
            vars["resume_time"] = resumeTime
        }
        if let playDuration, playDuration > 0 {
            vars["playDuration"] = playDuration
        }
        let payload: SceneSaveActivityPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: vars
        )
        return payload.sceneSaveActivity
    }

    func removeSceneRecord(baseURL: String, apiKey: String, id: String, marker: Bool) async throws {
        struct Result: Decodable { let ok: Bool }
        let gql = marker
            ? "mutation DeleteMarker($id: ID!) { ok: sceneMarkerDestroy(id: $id) }"
            : "mutation DeleteScene($input: SceneDestroyInput!) { ok: sceneDestroy(input: $input) }"
        let input: [String: Any] = [
            "id": id, "delete_file": false, "delete_generated": false, "destroy_file_entry": false
        ]
        let variables: [String: Any] = marker ? ["id": id] : ["input": input]
        let result: Result = try await execute(baseURL: baseURL, apiKey: apiKey, query: gql, variables: variables)
        guard result.ok else { throw StashAPIError.graphQLError("服务器未确认删除") }
    }

    func generateCover(baseURL: String, apiKey: String, sceneID: String, at seconds: Double) async throws {
        struct Created: Decodable { let sceneGenerateScreenshot: String }
        struct Status: Decodable {
            struct Job: Decodable {
                let status: String
                let error: String?
            }
            let findJob: Job?
        }
        let response: Created = try await execute(
            baseURL: baseURL, apiKey: apiKey,
            query: "mutation Cover($id: ID!, $at: Float) { sceneGenerateScreenshot(id: $id, at: $at) }",
            variables: ["id": sceneID, "at": seconds]
        )
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 500_000_000)
            let result: Status = try await execute(
                baseURL: baseURL, apiKey: apiKey,
                query: "query CheckScreenshot($id: ID!) { findJob(input: {id: $id}) { status error } }",
                variables: ["id": response.sceneGenerateScreenshot]
            )
            switch result.findJob?.status {
            case "FINISHED": return
            case "FAILED", "CANCELLED":
                throw StashAPIError.graphQLError(result.findJob?.error ?? "封面生成失败")
            default: continue
            }
        }
        throw StashAPIError.graphQLError("已提交封面任务，暂未收到完成状态。请稍后刷新。")
    }

    // MARK: - Performers

    func fetchPerformers(
        baseURL: String,
        apiKey: String,
        page: Int,
        perPage: Int = 40,
        query: String = "",
        sort: PerformerSortField = .scenesCount,
        descending: Bool = true,
        favoritesOnly: Bool = false
    ) async throws -> FindPerformersResult {
        let gql = """
        query FindPerformers($filter: FindFilterType, $performer_filter: PerformerFilterType) {
          findPerformers(filter: $filter, performer_filter: $performer_filter) {
            count
            performers {
              id
              name
              image_path
              favorite
              rating100
              scene_count
              country
              birthdate
              details
            }
          }
        }
        """
        var vars: [String: Any] = [
            "filter": [
                "q": query,
                "page": page,
                "per_page": perPage,
                "sort": sort.rawValue,
                "direction": descending ? "DESC" : "ASC"
            ]
        ]
        if favoritesOnly {
            vars["performer_filter"] = ["filter_favorites": true]
        }

        let payload: FindPerformersPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: vars
        )
        return payload.findPerformers
    }

    func fetchPerformer(baseURL: String, apiKey: String, id: String) async throws -> StashPerformer {
        struct Payload: Decodable { let findPerformer: StashPerformer? }
        let gql = """
        query FindPerformer($id: ID!) {
          findPerformer(id: $id) {
            id name image_path favorite rating100 scene_count country birthdate details
          }
        }
        """
        let payload: Payload = try await execute(baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["id": id])
        guard let performer = payload.findPerformer else { throw StashAPIError.emptyData }
        return performer
    }

    func updatePerformerFavorite(baseURL: String, apiKey: String, id: String, favorite: Bool) async throws -> Bool {
        let gql = """
        mutation PerformerUpdate($input: PerformerUpdateInput!) {
          performerUpdate(input: $input) {
            id
            favorite
          }
        }
        """
        let payload: PerformerUpdatePayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["input": ["id": id, "favorite": favorite]]
        )
        guard let updated = payload.performerUpdate else { throw StashAPIError.emptyData }
        return updated.favorite
    }

    // MARK: - Studios

    func fetchStudios(
        baseURL: String,
        apiKey: String,
        page: Int,
        perPage: Int = 40,
        query: String = "",
        sort: StudioSortField = .scenesCount,
        descending: Bool = true,
        favoritesOnly: Bool = false
    ) async throws -> FindStudiosResult {
        let gql = """
        query FindStudios($filter: FindFilterType, $studio_filter: StudioFilterType) {
          findStudios(filter: $filter, studio_filter: $studio_filter) {
            count
            studios {
              id
              name
              image_path
              favorite
              rating100
              scene_count
            }
          }
        }
        """
        var vars: [String: Any] = [
            "filter": [
                "q": query,
                "page": page,
                "per_page": perPage,
                "sort": sort.rawValue,
                "direction": descending ? "DESC" : "ASC"
            ]
        ]
        if favoritesOnly {
            vars["studio_filter"] = ["favorite": true]
        }

        let payload: FindStudiosPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: vars
        )
        return payload.findStudios
    }

    func fetchStudio(baseURL: String, apiKey: String, id: String) async throws -> StashStudio {
        struct Payload: Decodable { let findStudio: StashStudio? }
        let gql = """
        query FindStudio($id: ID!) {
          findStudio(id: $id) {
            id name image_path favorite rating100 scene_count
          }
        }
        """
        let payload: Payload = try await execute(baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["id": id])
        guard let studio = payload.findStudio else { throw StashAPIError.emptyData }
        return studio
    }

    func updateStudioFavorite(baseURL: String, apiKey: String, id: String, favorite: Bool) async throws -> Bool {
        let gql = """
        mutation StudioUpdate($input: StudioUpdateInput!) {
          studioUpdate(input: $input) {
            id
            favorite
          }
        }
        """
        let payload: StudioUpdatePayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["input": ["id": id, "favorite": favorite]]
        )
        guard let updated = payload.studioUpdate else { throw StashAPIError.emptyData }
        return updated.favorite
    }

    // MARK: - Tags

    func fetchTags(
        baseURL: String,
        apiKey: String,
        page: Int,
        perPage: Int = 80,
        query: String = "",
        sort: TagSortField = .scenesCount,
        descending: Bool = true
    ) async throws -> FindTagsResult {
        let gql = """
        query FindTags($filter: FindFilterType) {
          findTags(filter: $filter) {
            count
            tags {
              id
              name
              description
              aliases
              image_path
              favorite
              scene_count
            }
          }
        }
        """
        let vars: [String: Any] = [
            "filter": [
                "q": query,
                "page": page,
                "per_page": perPage,
                "sort": sort.rawValue,
                "direction": descending ? "DESC" : "ASC"
            ]
        ]
        let payload: FindTagsPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: vars
        )
        return payload.findTags
    }

    func fetchTag(baseURL: String, apiKey: String, id: String) async throws -> StashTag {
        struct Payload: Decodable { let findTag: StashTag? }
        let gql = """
        query FindTag($id: ID!) {
          findTag(id: $id) {
            id name description aliases image_path favorite scene_count
          }
        }
        """
        let payload: Payload = try await execute(baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["id": id])
        guard let tag = payload.findTag else { throw StashAPIError.emptyData }
        return tag
    }

    // MARK: - Saved Filters & Scene Markers

    func fetchSavedFilters(baseURL: String, apiKey: String) async throws -> [StashSavedFilter] {
        let gql = """
        query FindSavedFilters {
          findSavedFilters(mode: SCENES) {
            id
            name
            object_filter
            find_filter {
              q
              sort
              direction
            }
          }
        }
        """
        let payload: FindSavedFiltersPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: [:]
        )
        return payload.findSavedFilters
    }

    func createSceneMarker(
        baseURL: String,
        apiKey: String,
        sceneId: String,
        seconds: Double,
        title: String,
        primaryTagId: String
    ) async throws -> StashSceneMarker {
        let gql = """
        mutation SceneMarkerCreate($input: SceneMarkerCreateInput!) {
          sceneMarkerCreate(input: $input) {
            id
            title
            seconds
            primary_tag {
              id
              name
            }
            screenshot
            stream
          }
        }
        """
        let input: [String: Any] = [
            "scene_id": sceneId,
            "seconds": seconds,
            "title": title,
            "primary_tag_id": primaryTagId,
            "tag_ids": [primaryTagId]
        ]
        let payload: SceneMarkerCreatePayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: ["input": input]
        )
        guard let marker = payload.sceneMarkerCreate else {
            throw StashAPIError.emptyData
        }
        return marker
    }

    // MARK: - Stats & Similar Scenes

    func fetchStats(baseURL: String, apiKey: String) async throws -> StashStats {
        let gql = """
        query Stats {
          stats {
            scene_count
            scenes_size
            scenes_duration
            performer_count
            studio_count
            tag_count
            total_o_count
            total_play_count
          }
        }
        """
        let payload: StatsPayload = try await execute(
            baseURL: baseURL,
            apiKey: apiKey,
            query: gql,
            variables: [:]
        )
        return payload.stats
    }

    func fetchSimilarScenes(
        baseURL: String,
        apiKey: String,
        scene: StashScene,
        limit: Int = 12
    ) async throws -> [StashScene] {
        var filters: [(SceneQueryFilter, Int)] = []
        for perf in (scene.performers ?? []).prefix(2) {
            filters.append((SceneQueryFilter(performerId: perf.id), 16))
        }
        if let studio = scene.studio {
            filters.append((SceneQueryFilter(studioId: studio.id), 16))
        }
        for tag in (scene.tags ?? []).prefix(3) {
            filters.append((SceneQueryFilter(tagId: tag.id), 14))
        }
        // Always include a small random discovery pool so the rail stays full and "换一批" stays fresh.
        filters.append((SceneQueryFilter(), max(8, limit)))

        var poolById: [String: StashScene] = [:]
        await withTaskGroup(of: [StashScene].self) { group in
            for (filter, perPage) in filters {
                group.addTask {
                    let res = try? await self.fetchScenes(
                        baseURL: baseURL,
                        apiKey: apiKey,
                        page: 1,
                        perPage: perPage,
                        sort: .random,
                        descending: true,
                        sceneFilter: filter
                    )
                    return res?.scenes ?? []
                }
            }
            for await batch in group {
                for candidate in batch where candidate.id != scene.id {
                    if poolById[candidate.id] == nil {
                        poolById[candidate.id] = candidate
                    }
                }
            }
        }

        let targetPerformers = Set((scene.performers ?? []).map(\.id))
        let targetStudio = scene.studio?.id
        let targetTags = Set((scene.tags ?? []).map(\.id))
        let targetDuration = scene.durationSeconds

        let scored: [(StashScene, Double)] = poolById.values.map { candidate in
            var score = 0.0

            if !targetPerformers.isEmpty {
                let candPerfs = Set((candidate.performers ?? []).map(\.id))
                let sharedPerfs = targetPerformers.intersection(candPerfs).count
                score += min(80.0, Double(sharedPerfs) * 40.0)
            }

            if let targetStudio, candidate.studio?.id == targetStudio {
                score += 24.0
            }

            if !targetTags.isEmpty {
                let candTags = Set((candidate.tags ?? []).map(\.id))
                let sharedTags = targetTags.intersection(candTags).count
                if sharedTags > 0 {
                    let unionCount = max(1, targetTags.union(candTags).count)
                    score += min(48.0, Double(sharedTags) * 12.0)
                    score += 15.0 * Double(sharedTags) / Double(unionCount)
                }
            }

            if let star = candidate.starRating, star > 3.0 {
                score += (star - 3.0) * 5.0
            }

            if let o = candidate.oCounter, o > 0 {
                score += min(8.0, Double(o) * 2.0)
            }

            if targetDuration > 60 && candidate.durationSeconds > 60 {
                let ratio = candidate.durationSeconds / targetDuration
                if ratio >= 0.6 && ratio <= 1.4 {
                    score += 4.0
                }
            }

            // Controlled jitter keeps top matches high while letting "换一批" surface fresh picks.
            score += Double.random(in: 0...14)
            return (candidate, score)
        }

        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }
}
