import Foundation

// object_filter is a Map scalar. Stash Web stores its editor values, including
// display labels and wrapped ranges, instead of a ready-to-send SceneFilterType.
enum SavedValue: Decodable, Hashable {
    case bool(Bool), number(Double), string(String), null
    case array([SavedValue]), object([String: SavedValue])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let b = try? value.decode(Bool.self) { self = .bool(b) }
        else if let n = try? value.decode(Double.self) { self = .number(n) }
        else if let s = try? value.decode(String.self) { self = .string(s) }
        else if let a = try? value.decode([SavedValue].self) { self = .array(a) }
        else { self = .object(try value.decode([String: SavedValue].self)) }
    }

    var json: Any {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .null: return NSNull()
        case .array(let a): return a.map(\.json)
        case .object(let o): return o.mapValues(\.json)
        }
    }
}

extension StashSavedFilter {
    var usesPlaybackHistory: Bool {
        func matches(_ entries: [String: SavedValue]) -> Bool {
            for (key, value) in entries {
                switch key {
                case "resume_time", "play_count", "play_duration", "last_played_at", "o_counter":
                    return true
                case "AND", "OR", "NOT":
                    if case .object(let child) = value, matches(child) { return true }
                default: continue
                }
            }
            return false
        }
        return matches(objectFilter ?? [:])
    }

    func sceneInput() throws -> [String: Any] {
        try Self.sceneInput(objectFilter ?? [:])
    }

    private static func sceneInput(_ entries: [String: SavedValue]) throws -> [String: Any] {
        var output: [String: Any] = [:]
        for (key, entry) in entries {
            if key == "AND" || key == "OR" || key == "NOT" {
                if case .null = entry { continue }
                guard case .object(let child) = entry else {
                    throw StashAPIError.graphQLError("无法读取 \(key) 中的子筛选条件")
                }
                output[key] = try sceneInput(child)
                continue
            }
            guard var condition = entry.json as? [String: Any], let value = condition["value"] else {
                output[key] = entry.json
                continue
            }
            let nested = value as? [String: Any]
            switch key {
            case "organized", "performer_favorite", "interactive":
                guard let flag = Bool(String(describing: value).lowercased()) else {
                    throw StashAPIError.graphQLError("筛选条件 \(key) 格式无效")
                }
                output[key] = flag
            case "is_missing", "has_markers", "duplicated":
                output[key] = value
            case "tags", "performer_tags", "performers", "galleries", "groups", "movies", "studios", "folder":
                let ids: (Any?) throws -> [String] = { items in
                    guard let items else { return [] }
                    guard let list = items as? [Any] else { throw StashAPIError.graphQLError("无法读取 \(key)") }
                    return try list.map { element in
                        let id = (element as? [String: Any])?["id"] ?? element
                        if let s = id as? String, !s.isEmpty { return s }
                        if let n = id as? Double, let number = Int64(exactly: n) { return String(number) }
                        throw StashAPIError.graphQLError("无法读取 \(key) 中的编号")
                    }
                }
                var included = try ids(nested?["items"] ?? (nested == nil ? value : nil))
                var excluded = try ids(nested?["excluded"] ?? condition["excludes"])
                if condition["modifier"] as? String == "EXCLUDES" {
                    excluded += included
                    included = []
                    condition["modifier"] = "INCLUDES"
                }
                condition["value"] = included
                condition["excludes"] = excluded
                if ["tags", "performer_tags", "groups", "studios", "folder"].contains(key) {
                    condition["depth"] = condition["modifier"] as? String == "EQUALS"
                        ? 0 : (nested?["depth"] ?? condition["depth"] ?? 0)
                }
                if key == "folder" {
                    output["files_filter"] = ["parent_folder": condition]
                } else {
                    output[key] = condition
                }
            case "resolution":
                let resolutions = ["144p": "VERY_LOW", "240p": "LOW", "360p": "R360P", "480p": "STANDARD",
                                   "540p": "WEB_HD", "720p": "STANDARD_HD", "1080p": "FULL_HD",
                                   "1440p": "QUAD_HD", "4k": "FOUR_K", "5k": "FIVE_K", "6k": "SIX_K",
                                   "7k": "SEVEN_K", "8k": "EIGHT_K", "huge": "HUGE"]
                if let label = value as? String { condition["value"] = resolutions[label.lowercased()] ?? label }
                output[key] = condition
            case "orientation":
                let values = (value as? [String]) ?? [String(describing: value)]
                output[key] = ["value": values.map { $0.uppercased() }]
            case "captions":
                let codes = ["Deutsche": "de", "English": "en", "Español": "es", "Français": "fr",
                             "Italiano": "it", "日本": "ja", "한국인": "ko", "Holandés": "nl",
                             "Português": "pt", "Русский": "ru", "Unknown": "00"]
                if let language = value as? String { condition["value"] = codes[language] ?? language }
                output[key] = condition
            case "stash_id_endpoint":
                condition["value"] = nil
                condition["endpoint"] = nested?["endpoint"]
                condition["stash_id"] = nested?["stashID"]
                output[key] = condition
            default:
                if let nested {
                    condition["value"] = nil
                    condition.merge(nested) { _, new in new }
                    if condition["value"] == nil {
                        if ["date", "production_date", "created_at", "updated_at", "last_played_at"].contains(key) {
                            condition["value"] = ""
                        } else {
                            condition["value"] = 0
                        }
                    }
                }
                if ["created_at", "updated_at", "last_played_at"].contains(key) {
                    for field in ["value", "value2"] {
                        if let date = condition[field] as? String {
                            condition[field] = date.replacingOccurrences(of: " ", with: "T")
                        }
                    }
                }
                output[key] = condition
            }
        }
        return output
    }
}
