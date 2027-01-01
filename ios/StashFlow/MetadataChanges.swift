import Foundation

func validStashDate(_ value: String) -> Bool {
    if value.isEmpty { return true }
    guard value.count == 10 else { return false }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "yyyy-MM-dd"
    format.isLenient = false
    guard let date = format.date(from: value) else { return false }
    return format.string(from: date) == value
}

// Omitted fields are unchanged. Null clears a scalar and [] removes associations.
extension SceneMetadata {
    func changes(from original: SceneMetadata) -> [String: Any] {
        var input: [String: Any] = [:]
        if title != original.title { input["title"] = title }
        if details != original.details { input["details"] = details }
        if date != original.date { input["date"] = date.isEmpty ? NSNull() : date as Any }
        if studioID != original.studioID { input["studio_id"] = studioID as Any? ?? NSNull() }
        if Set(performerIDs) != Set(original.performerIDs) { input["performer_ids"] = performerIDs }
        return input
    }
}

extension StashPerformer {
    func changes(name: String, country: String, birthdate: String, details: String, rating100: Int) -> [String: Any] {
        var input: [String: Any] = [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != self.name, trimmed != self.name { input["name"] = trimmed }
        let value = country.trimmingCharacters(in: .whitespacesAndNewlines)
        if country != (self.country ?? ""), value != (self.country ?? "") {
            input["country"] = value.isEmpty ? NSNull() : value as Any
        }
        if birthdate != (self.birthdate ?? "") {
            input["birthdate"] = birthdate.isEmpty ? NSNull() : birthdate as Any
        }
        if details != (self.details ?? "") {
            input["details"] = details.isEmpty ? NSNull() : details as Any
        }
        if rating100 != (self.rating100 ?? 0) {
            input["rating100"] = rating100 == 0 ? NSNull() : rating100 as Any
        }
        return input
    }
}

extension StashTag {
    func changes(name: String, aliases: String, details: String, favorite: Bool) -> [String: Any] {
        var input: [String: Any] = [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != self.name, trimmed != self.name { input["name"] = trimmed }
        if favorite != self.favorite { input["favorite"] = favorite }
        if details != (description ?? "") {
            input["description"] = details.isEmpty ? NSNull() : details as Any
        }
        let original = self.aliases ?? []
        if aliases != original.joined(separator: "\n") {
            var seen: Set<String> = [trimmed.lowercased()]
            let values = aliases.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            if values != original { input["aliases"] = values }
        }
        return input
    }
}
