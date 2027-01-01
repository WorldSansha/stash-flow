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

private struct GraphQLRequestBody: Encodable {
    let query: String
    let variables: Variables

    struct Variables: Encodable {
        let filter: FindFilter
    }

    struct FindFilter: Encodable {
        let q: String
        let page: Int
        let perPage: Int
        let sort: String
        let direction: String

        enum CodingKeys: String, CodingKey {
            case q
            case page
            case perPage = "per_page"
            case sort
            case direction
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

final class StashAPI {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    func fetchScenes(
        baseURL: String,
        apiKey: String,
        page: Int,
        perPage: Int = 36,
        query: String = "",
        sort: SceneSortField = .createdAt,
        descending: Bool = true
    ) async throws -> FindScenesResult {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/graphql") else {
            throw StashAPIError.invalidURL
        }

        let gql = """
        query FindScenes($filter: FindFilterType) {
          findScenes(filter: $filter) {
            count
            scenes {
              id
              title
              rating100
              created_at
              files {
                path
                duration
                width
                height
                frame_rate
                video_codec
              }
              paths {
                screenshot
                stream
              }
              studio {
                id
                name
              }
              tags {
                id
                name
              }
            }
          }
        }
        """

        let body = GraphQLRequestBody(
            query: gql,
            variables: .init(
                filter: .init(
                    q: query,
                    page: page,
                    perPage: perPage,
                    sort: sort.rawValue,
                    direction: descending ? "DESC" : "ASC"
                )
            )
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "ApiKey")
        }
        req.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StashAPIError.emptyData
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw StashAPIError.httpError(http.statusCode, text)
        }

        let decoded = try JSONDecoder().decode(GraphQLResponse<FindScenesPayload>.self, from: data)
        if let err = decoded.errors?.first {
            throw StashAPIError.graphQLError(err.message)
        }
        guard let payload = decoded.data else {
            throw StashAPIError.emptyData
        }
        return payload.findScenes
    }
}
