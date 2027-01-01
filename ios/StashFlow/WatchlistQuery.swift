import Foundation

struct WatchlistQuery {
    let ids: [String]

    var variables: [String: Any] {
        Dictionary(uniqueKeysWithValues: ids.indices.map { ("id\($0)", ids[$0] as Any) })
    }

    // Stash rejects the entire findScenes(ids:) request if just one record was deleted.
    // Aliased lookups return null for that record and keep the remaining items playable.
    var document: String {
        let args = ids.indices.map { "$id\($0): ID!" }.joined(separator: ", ")
        let fields = ids.indices.map { "item\($0): findScene(id: $id\($0)) { ...WatchFields }" }
        return """
        query Watchlist(\(args)) { \(fields.joined(separator: "\n")) }
        fragment WatchFields on Scene { \(StashAPI.sceneFields) }
        """
    }

    func scenes(in response: [String: StashScene?]) throws -> [StashScene] {
        try ids.indices.compactMap { index -> StashScene? in
            guard let value = response["item\(index)"], value == nil || value?.id == ids[index] else {
                throw StashAPIError.emptyData
            }
            return value
        }
    }
}

extension StashAPI {
    func fetchWatchlist(baseURL: String, apiKey: String, ids: [String]) async throws -> [StashScene] {
        var result: [StashScene] = []
        for start in stride(from: 0, to: ids.count, by: 40) {
            try Task.checkCancellation()
            let batch = WatchlistQuery(ids: Array(ids.dropFirst(start).prefix(40)))
            let response: [String: StashScene?] = try await execute(
                baseURL: baseURL, apiKey: apiKey, query: batch.document, variables: batch.variables
            )
            result += try batch.scenes(in: response)
        }
        return result
    }
}
