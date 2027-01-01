import Foundation

struct StashGroup: Decodable, Identifiable {
    let id: String
    let name: String
    let date: String?
    let studio: StashNamedEntity?
    let frontImagePath: String?
    let backImagePath: String?
    let rating100: Int?
    let sceneCount: Int
    let subGroupCount: Int
}

struct GroupPage: Decodable {
    let count: Int
    let groups: [StashGroup]
}

struct GroupContents: Decodable {
    let director: String?
    let synopsis: String?
    let subGroups: [StashGroup]
    let scenes: [StashScene]

    init(from decoder: Decoder) throws {
        struct Child: Decodable {
            let group: StashGroup
        }
        struct Contents: Decodable {
            let id: String
            let director: String?
            let synopsis: String?
            let subGroups: [Child]
            let scenes: [GroupMember]
        }
        let contents = try Contents(from: decoder)
        director = contents.director
        synopsis = contents.synopsis
        subGroups = contents.subGroups.map(\.group)

        // A scene may have a different position in each group. Keep the server's
        // order for equal positions and for unnumbered scenes at the end.
        let ordered = contents.scenes.map { member in
            let position = member.groups.first { $0.group.id == contents.id }?.sceneIndex
            return (position: position ?? Int.max, scene: member.scene)
        }
        scenes = ordered.sorted { $0.position < $1.position }.map { $0.scene }
    }
}

private struct GroupMember: Decodable {
    struct Membership: Decodable {
        let group: StashNamedEntity
        let sceneIndex: Int?
    }

    let scene: StashScene
    let groups: [Membership]

    init(from decoder: Decoder) throws {
        struct Positions: Decodable {
            let groups: [Membership]
        }
        scene = try StashScene(from: decoder)
        groups = try Positions(from: decoder).groups
    }
}

extension StashAPI {
    private static let groupFields = """
      id name date rating100
      studio { id name }
      frontImagePath: front_image_path
      backImagePath: back_image_path
      sceneCount: scene_count
      subGroupCount: sub_group_count
    """

    func fetchGroups(baseURL: String, apiKey: String, query: String, page: Int) async throws -> GroupPage {
        struct Payload: Decodable {
            let findGroups: GroupPage
        }
        let gql = """
        query FindGroups($filter: FindFilterType) {
          findGroups(filter: $filter) {
            count
            groups { \(Self.groupFields) }
          }
        }
        """
        let filter: [String: Any] = [
            "q": query, "page": page, "per_page": 40, "sort": "name", "direction": "ASC"
        ]
        let payload: Payload = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["filter": filter]
        )
        return payload.findGroups
    }

    func fetchGroup(baseURL: String, apiKey: String, id: String) async throws -> GroupContents {
        struct Payload: Decodable {
            let findGroup: GroupContents?
        }
        let gql = """
        query FindGroup($id: ID!) {
          findGroup(id: $id) {
            id director synopsis
            subGroups: sub_groups { group { \(Self.groupFields) } }
            scenes {
              \(Self.sceneFields)
              groups { group { id name } sceneIndex: scene_index }
            }
          }
        }
        """
        let payload: Payload = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["id": id]
        )
        guard let group = payload.findGroup else { throw StashAPIError.emptyData }
        return group
    }
}
