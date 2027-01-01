import Foundation
import Combine

struct ImageLibraryItem: Decodable, Identifiable {
    struct Paths: Decodable {
        let cover, thumbnail, preview, image: String?
    }

    struct File: Decodable {
        let basename, kind: String?
        let width, height: Int?
    }

    // Stash 0.32 has no favorite flag on images or galleries.
    struct Fields: Decodable {
        let stashflow_favorite: String?
    }

    let id: String
    let title: String?
    let paths: Paths
    let files: [File]
    let folder: File?
    let image_count: Int?
    var rating100: Int?
    var custom_fields: Fields

    var favorite: Bool { custom_fields.stashflow_favorite == "1" }

    var name: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return files.first?.basename ?? folder?.basename ?? (image_count == nil ? "图片 #\(id)" : "图库 #\(id)")
    }

    var isVideo: Bool { files.first?.kind == "VideoFile" }

    var fullSize: String? {
        if isVideo { return paths.thumbnail }
        return paths.image ?? paths.preview ?? paths.thumbnail
    }
}

struct ImageLibraryQuery: Equatable {
    static let pageSize = 48
    let galleries: Bool
    let galleryID: String?
    var search = ""
    var favoritesOnly = false
    var fileOrder = false
    var randomSort: String?
}

enum ImageLibraryEdit {
    case favorite(Bool)
    case rating(Int?)
}

private struct ImageLibraryResponse: Decodable {
    struct Page: Decodable {
        let count: Int
        let items: [ImageLibraryItem]
    }
    let page: Page
}

private struct ImageEditResponse: Decodable {
    struct Result: Decodable {
        let id: String
        let rating100: Int?
        let custom_fields: ImageLibraryItem.Fields
    }
    let result: Result?
}

private extension StashAPI {
    func imageLibraryPage(baseURL: String, apiKey: String, query: ImageLibraryQuery, page: Int) async throws -> ImageLibraryResponse.Page {
        let gql = query.galleries ? """
        query GalleryPage($filter: FindFilterType, $constraints: GalleryFilterType) {
          page: findGalleries(filter: $filter, gallery_filter: $constraints) {
            count items: galleries {
              id title rating100 custom_fields image_count
              paths { cover } files { basename } folder { basename }
            }
          }
        }
        """ : """
        query ImagePage($filter: FindFilterType, $constraints: ImageFilterType) {
          page: findImages(filter: $filter, image_filter: $constraints) {
            count items: images {
              id title rating100 custom_fields
              paths { thumbnail preview image }
              files: visual_files {
                kind: __typename
                ... on ImageFile { basename width height }
                ... on VideoFile { basename width height }
              }
            }
          }
        }
        """
        var constraints: [String: Any] = [:]
        if let galleryID = query.galleryID {
            constraints["galleries"] = ["value": [galleryID], "modifier": "INCLUDES"]
        }
        if query.favoritesOnly {
            constraints["custom_fields"] = [[
                "field": "stashflow_favorite", "value": ["1"], "modifier": "EQUALS"
            ]]
        }
        let filter: [String: Any] = [
            "q": query.search, "page": page, "per_page": ImageLibraryQuery.pageSize,
            "sort": query.randomSort ?? (query.fileOrder ? "path" : "created_at"),
            "direction": query.fileOrder ? "ASC" : "DESC"
        ]
        let response: ImageLibraryResponse = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql,
            variables: ["filter": filter, "constraints": constraints]
        )
        return response.page
    }

    func saveImageEdit(baseURL: String, apiKey: String, item: ImageLibraryItem, edit: ImageLibraryEdit) async throws -> ImageEditResponse.Result {
        let gql = item.image_count == nil ? """
        mutation EditImage($input: ImageUpdateInput!) {
          result: imageUpdate(input: $input) { id rating100 custom_fields }
        }
        """ : """
        mutation EditGallery($input: GalleryUpdateInput!) {
          result: galleryUpdate(input: $input) { id rating100 custom_fields }
        }
        """
        var input: [String: Any] = ["id": item.id]
        switch edit {
        case .favorite(true):
            input["custom_fields"] = ["partial": ["stashflow_favorite": "1"]]
        case .favorite(false):
            input["custom_fields"] = ["remove": ["stashflow_favorite"]]
        case .rating(let rating):
            input["rating100"] = rating as Any? ?? NSNull()
        }
        let response: ImageEditResponse = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["input": input]
        )
        guard let result = response.result, result.id == item.id else { throw StashAPIError.emptyData }
        return result
    }
}

@MainActor
final class ImageLibrary: ObservableObject {
    @Published private(set) var items: [ImageLibraryItem] = []
    @Published private(set) var count = 0
    @Published private var request: UUID?
    var loading: Bool { request != nil }
    @Published private(set) var saving = false
    @Published private(set) var loadError: String?
    @Published var editError: String?

    private let api = StashAPI()
    private var query: ImageLibraryQuery?
    private var retryRefresh = false

    func load(_ next: ImageLibraryQuery, settings: AppSettings, refresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        if query != next {
            query = next
            items = []
            count = 0
            request = nil
            loadError = nil
        } else if !refresh && !items.isEmpty {
            return
        }
        await loadNext(settings, refresh: refresh)
    }

    func loadNext(_ settings: AppSettings, refresh: Bool = false) async {
        let replace = refresh || (loadError != nil && retryRefresh)
        guard let query, !Task.isCancelled, replace || (!loading && (items.isEmpty || items.count < count)) else { return }
        let id = UUID()
        request = id
        defer { if request == id { request = nil } }
        retryRefresh = replace
        loadError = nil
        do {
            // Keep the active spread stable until dismissal even after removing a favorite.
            let removed = query.favoritesOnly ? items.filter { !$0.favorite }.count : 0
            let nextPage = replace ? 1 : (items.count - removed) / ImageLibraryQuery.pageSize + 1
            let result = try await api.imageLibraryPage(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                query: query, page: nextPage
            )
            guard request == id, !Task.isCancelled else { return }
            if replace {
                items = result.items
                count = result.count
                return
            }
            let previous = Set(items.map(\.id))
            let more = result.items.filter { !previous.contains($0.id) }
            items.append(contentsOf: more)
            count = more.isEmpty ? items.count : result.count + removed
        } catch {
            if request == id && !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    func save(_ edit: ImageLibraryEdit, for item: ImageLibraryItem, settings: AppSettings) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await api.saveImageEdit(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, item: item, edit: edit
            )
            guard let index = items.firstIndex(where: { $0.id == saved.id }) else { return }
            items[index].rating100 = saved.rating100
            items[index].custom_fields = saved.custom_fields
        } catch {
            editError = error.localizedDescription
        }
    }
}
