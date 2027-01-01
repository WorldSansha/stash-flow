import Foundation

// A validated local file wins over a lingering system task. The protected
// index is authoritative: a task without its record must never recreate it.
struct OfflineRecoveryPlan {
    let saved: [UUID]
    let attached: [UUID]
    let interrupted: [UUID]
    let orphaned: Set<UUID>

    init(records: [UUID], complete: Set<UUID>, tasks: Set<UUID>) {
        saved = records.filter { complete.contains($0) }
        attached = records.filter { !complete.contains($0) && tasks.contains($0) }
        interrupted = records.filter { !complete.contains($0) && !tasks.contains($0) }
        orphaned = tasks.subtracting(attached)
    }
}

enum OfflineTransferPolicy {
    static func canStartEmpty(hasTasks: Bool, files: [URL]) -> Bool {
        !hasTasks && !files.contains { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    // Ensure destination directory exists and safely replace any lingering incoming file.
    static func stageFile(from location: URL, to target: URL, prepare: ((URL) throws -> Void)? = nil) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try prepare?(location)
        if manager.fileExists(atPath: target.path) {
            _ = try manager.replaceItemAt(target, withItemAt: location, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: location, to: target)
        }
    }

    // Keep the good copy if both names survived an interruption. Never unlink
    // a damaged destination until the replacement has passed validation.
    static func recoverFile(at destination: URL, incoming: URL, validate: (URL) throws -> Bool) throws -> Bool {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: destination.path)
        if exists, try validate(destination) {
            if manager.fileExists(atPath: incoming.path) { try? manager.removeItem(at: incoming) }
            return true
        }
        guard manager.fileExists(atPath: incoming.path) else { return false }
        guard try validate(incoming) else {
            try manager.removeItem(at: incoming)
            return false
        }
        if exists {
            _ = try manager.replaceItemAt(destination, withItemAt: incoming, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: incoming, to: destination)
        }
        return true
    }

    static func accepts(status: Int, mime: String?, contentRange: String? = nil, fileSize: Int64? = nil) -> Bool {
        let type = (mime ?? "").lowercased()
        guard !type.hasPrefix("text/"), !type.contains("json"),
              !type.contains("mpegurl"), !type.contains("xml") else { return false }
        if status == 200 { return true }
        // URLSession can finish a resumed transfer with the last range response.
        // A lone partial body is never a playable download.
        guard status == 206, let contentRange, contentRange.lowercased().hasPrefix("bytes "),
              let fileSize, fileSize > 0 else { return false }
        let range = contentRange.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard range.count == 2, Int64(range[1]) == fileSize else { return false }
        let bounds = range[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), start >= 0, start < fileSize else { return false }
        return Int64(bounds[1]) == fileSize - 1
    }

    static func complete(bytes: Int64, expected: Int64?) -> Bool {
        bytes > 0 && ((expected ?? 0) <= 0 || bytes == expected)
    }

    static func hasCapacity(free: Int64, requested: Int64, remaining: [Int64]) -> Bool {
        var available = free
        for reservation in remaining where reservation > 0 {
            guard available >= reservation else { return false }
            available -= reservation
        }
        return available >= max(0, requested)
    }
}
