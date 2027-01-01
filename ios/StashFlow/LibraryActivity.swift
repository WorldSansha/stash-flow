import Foundation

struct LibraryActivity: Decodable {
    struct Totals: Decodable {
        let scene_count, image_count, gallery_count, group_count, tag_count, performer_count, studio_count: Int
        let scenes_played, total_play_count, total_o_count: Int
        let scenes_size, images_size, scenes_duration, total_play_duration: Double
    }
    struct MarkerCount: Decodable { let count: Int }
    struct Entry: Decodable {
        let id: String
        let play_history: [String]?
        let o_history: [String]?
    }
    struct History: Decodable { let scenes: [Entry] }
    struct Event {
        let sceneID: String
        let date: Date
        let counter: Bool
    }
    let stats: Totals
    let findSceneMarkers: MarkerCount
    let history: History

    static func events(_ entries: [Entry]) -> [Event] {
        let normal = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result: [Event] = []
        for entry in entries {
            for counter in [false, true] {
                let times = counter ? entry.o_history : entry.play_history
                for timestamp in times ?? [] {
                    if let date = normal.date(from: timestamp) ?? precise.date(from: timestamp) {
                        result.append(Event(sceneID: entry.id, date: date, counter: counter))
                    }
                }
            }
        }
        return result.sorted { $0.date > $1.date }
    }
}

extension StashAPI {
    func activity(baseURL: String, apiKey: String) async throws -> (LibraryActivity, [LibraryActivity.Event]) {
        let gql = """
        query Overview {
         stats {scene_count scenes_duration scenes_size image_count images_size gallery_count group_count tag_count performer_count studio_count scenes_played total_play_count total_o_count total_play_duration}
         findSceneMarkers(filter:{per_page:1}) {count}
         history:findScenes(filter:{per_page:-1,sort:"last_played_at",direction:DESC},scene_filter:{play_count:{value:0,modifier:GREATER_THAN},OR:{o_counter:{value:0,modifier:GREATER_THAN}}}){count scenes{id play_history o_history}}
        }
        """
        let result: LibraryActivity = try await execute(baseURL: baseURL, apiKey: apiKey,
                                                        query: gql, variables: [:])
        return (result, LibraryActivity.events(result.history.scenes))
    }
}
