import Combine
import CryptoKit
import Foundation
import UIKit

struct OfflineVideo: Codable, Identifiable {
    static let directory = URL.documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
    let id: UUID
    let server: Data
    let profileID: UUID?
    let sceneID: String
    let title: String
    let fileExtension: String
    let size: Int64?
    var paused: Bool?

    var fileURL: URL {
        Self.directory.appendingPathComponent(id.uuidString).appendingPathExtension(fileExtension)
    }

    var positionKey: String { "offline.position." + fileURL.lastPathComponent }

    static func serverID(_ baseURL: String) -> Data {
        Data(SHA256.hash(data: Data(baseURL.utf8)))
    }

    func owner(in profiles: [ServerProfile]) -> ServerProfile? {
        let candidates = profiles.filter {
            (profileID == nil || profileID == $0.id) && server == Self.serverID(AppSettings.normalizeBaseURL($0.stashURL))
        }
        // Older records only have the endpoint. Never guess between two accounts.
        return candidates.count == 1 ? candidates[0] : nil
    }

    func validFile(at url: URL) throws -> Bool {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let bytes = (attributes[.size] as? NSNumber)?.int64Value else { throw CocoaError(.fileReadUnknown) }
        return OfflineTransferPolicy.complete(bytes: bytes, expected: size)
    }
}

struct DownloadTransfer: Identifiable {
    var video: OfflineVideo
    let task: URLSessionDownloadTask
    var id: UUID { video.id }
    var paused: Bool { video.paused == true }
    var remaining: Int64 {
        let expected = max(video.size ?? 0, task.countOfBytesExpectedToReceive)
        return max(0, expected - max(0, task.countOfBytesReceived))
    }
}

private enum OfflineFiles {
    static let index = OfflineVideo.directory.appendingPathComponent("Downloads.json")
    static let pendingExtension = "stashflow-incoming"

    static func pending(_ id: UUID) -> URL {
        OfflineVideo.directory.appendingPathComponent(id.uuidString).appendingPathExtension(pendingExtension)
    }

    static func store(_ records: [OfflineVideo]) throws {
        var folder = OfflineVideo.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(records).write(to: index, options: [.atomic, .completeFileProtection])
    }

    static func load() throws -> [OfflineVideo] {
        let defaults = UserDefaults.standard
        let manager = FileManager.default
        let legacy = !manager.fileExists(atPath: index.path)
        let data: Data
        if legacy {
            guard let existing = defaults.data(forKey: "offlineVideos") else { return [] }
            data = existing
        } else {
            data = try Data(contentsOf: index)
        }
        let records = try JSONDecoder().decode([OfflineVideo].self, from: data)
        guard Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ !$0.fileExtension.isEmpty && $0.fileExtension.allSatisfy { $0.isLetter || $0.isNumber } })
        else { throw CocoaError(.fileReadCorruptFile) }
        if legacy {
            for video in records where manager.fileExists(atPath: video.fileURL.path) {
                try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: video.fileURL.path)
            }
            try store(records)
            defaults.removeObject(forKey: "offlineVideos")
        }
        return records
    }

    // The delegate must retain this file before returning, even on a locked
    // launch when the index and the final filenames are unavailable.
    static func stage(_ location: URL, id: UUID, response: URLResponse?) throws {
        let manager = FileManager.default
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let attributes = try manager.attributesOfItem(atPath: location.path)
        let bytes = (attributes[.size] as? NSNumber)?.int64Value
        guard OfflineTransferPolicy.accepts(
            status: http.statusCode, mime: http.mimeType,
            contentRange: http.value(forHTTPHeaderField: "Content-Range"), fileSize: bytes
        ) else { throw URLError(.badServerResponse) }
        let target = pending(id)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: location.path)
        try manager.moveItem(at: location, to: target)
    }

    // Only consume incoming files after a successful, unlocked index read.
    static func finishPending(_ indexed: [UUID: OfflineVideo]) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: index.path) else { return }
        let files = try manager.contentsOfDirectory(at: OfflineVideo.directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == pendingExtension {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            guard let video = indexed[id], !manager.fileExists(atPath: video.fileURL.path) else {
                // An explicit cancellation may race a completed system delivery.
                try manager.removeItem(at: file)
                continue
            }
            guard try video.validFile(at: file) else {
                try manager.removeItem(at: file)
                continue
            }
            try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            try manager.moveItem(at: file, to: video.fileURL)
        }
    }
}

@MainActor
final class OfflineDownloads: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = OfflineDownloads()
    private static let identifier = "com.stashflow.app.offline"
    @Published var errorMessage: String?
    @Published private(set) var transfers: [DownloadTransfer] = []
    @Published private(set) var saved: [OfflineVideo] = []
    @Published private(set) var interrupted: [OfflineVideo] = []
    @Published private(set) var unavailable = false
    @Published private(set) var restoring = true
    var activeTransferCount: Int { transfers.filter { !$0.paused }.count }
    var savedCount: Int { saved.count }

    private var observers = Set<AnyCancellable>()
    private var backgroundCompletions: [() -> Void] = []
    private var protectedDataLocked = false
    private var restoreID = UUID()
    private var records: [OfflineVideo] { transfers.map(\.video) + interrupted + saved }
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            .sink { [weak self] _ in
                self?.protectedDataLocked = true
                self?.lockIndex()
            }.store(in: &observers)
        for notification in [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification] {
            center.publisher(for: notification)
                .sink { [weak self] _ in
                    self?.protectedDataLocked = !UIApplication.shared.isProtectedDataAvailable
                    self?.restore()
                }.store(in: &observers)
        }
        _ = session
        restore()
    }

    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.identifier else { completionHandler(); return }
        backgroundCompletions.append(completionHandler)
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            let completions = self.backgroundCompletions
            self.backgroundCompletions.removeAll()
            completions.forEach { $0() }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let id = UUID(uuidString: downloadTask.taskDescription ?? "") else { return }
        do {
            try OfflineFiles.stage(location, id: id, response: downloadTask.response)
        } catch {
            DispatchQueue.main.async { self.reportFailure(id) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = UUID(uuidString: task.taskDescription ?? "")
        let failed = error != nil && (error as? URLError)?.code != .cancelled
        DispatchQueue.main.async {
            if failed, let id { self.reportFailure(id) }
            self.restore()
        }
    }

    private func reportFailure(_ id: UUID) {
        if UIApplication.shared.applicationState == .active && transfers.contains(where: { $0.id == id }) {
            errorMessage = "下载失败，请在离线下载中检查并重试。"
        }
    }

    private func lockIndex() {
        restoreID = UUID()
        unavailable = true
        restoring = false
        saved = []
        interrupted = []
        transfers = []
    }

    func restore() {
        guard !protectedDataLocked, UIApplication.shared.isProtectedDataAvailable else { lockIndex(); return }
        let ticket = UUID()
        restoreID = ticket
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                // A new task, cancellation, lock or newer snapshot invalidates this read.
                guard ticket == self.restoreID else { return }
                guard UIApplication.shared.isProtectedDataAvailable else { self.lockIndex(); return }
                do {
                    try self.reconcile(tasks)
                    self.unavailable = false
                } catch {
                    self.unavailable = true
                }
                self.restoring = false
            }
        }
    }

    private func reconcile(_ tasks: [URLSessionTask]) throws {
        let records = try OfflineFiles.load()
        let indexed = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        try OfflineFiles.finishPending(indexed)
        var live: [UUID: URLSessionDownloadTask] = [:]
        for case let task as URLSessionDownloadTask in tasks where task.state == .running || task.state == .suspended {
            guard let id = UUID(uuidString: task.taskDescription ?? ""), live[id] == nil else {
                task.cancel()
                continue
            }
            live[id] = task
        }
        var valid = Set<UUID>()
        for video in records where FileManager.default.fileExists(atPath: video.fileURL.path) {
            if try video.validFile(at: video.fileURL) { valid.insert(video.id) }
        }
        let plan = OfflineRecoveryPlan(records: records.map(\.id), complete: valid, tasks: Set(live.keys))
        for id in plan.orphaned { live[id]?.cancel() }
        transfers = plan.attached.compactMap { id in
            guard let task = live[id], let video = indexed[id] else { return nil }
            if video.paused == true {
                if task.state == .running { task.suspend() }
            } else if task.state == .suspended {
                task.resume()
            }
            return DownloadTransfer(video: video, task: task)
        }
        saved = plan.saved.compactMap { indexed[$0] }
        interrupted = plan.interrupted.compactMap { indexed[$0] }
    }

    func togglePause(_ transfer: DownloadTransfer) {
        guard !unavailable, let index = transfers.firstIndex(where: { $0.id == transfer.id }) else { return }
        var updated = transfers[index]
        updated.video.paused = !updated.paused
        do {
            try OfflineFiles.store(records.map { $0.id == updated.id ? updated.video : $0 })
            transfers[index] = updated
            if updated.paused { updated.task.suspend() } else { updated.task.resume() }
            restore()
        } catch {
            errorMessage = "无法保存下载状态，请解锁设备并检查可用空间。"
        }
    }

    func cancel(_ transfer: DownloadTransfer) {
        guard !unavailable, transfers.contains(where: { $0.id == transfer.id }) else { return }
        do {
            try OfflineFiles.store(records.filter { $0.id != transfer.id })
            transfers.removeAll { $0.id == transfer.id }
            transfer.task.cancel()
            restore()
        } catch {
            errorMessage = "无法更新下载记录，下载仍保留。"
        }
    }

    func retry(_ video: OfflineVideo, settings: AppSettings) async {
        let library = settings.libraryID
        guard video.owner(in: settings.profiles)?.id == settings.activeServer.id else { return }
        do {
            let scene = try await StashAPI().fetchScene(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, id: video.sceneID
            )
            guard settings.libraryID == library, interrupted.contains(where: { $0.id == video.id }) else { return }
            download(scene, settings: settings)
        } catch {
            if settings.libraryID == library { errorMessage = "无法重新获取视频信息，请检查服务器连接。" }
        }
    }

    func download(_ scene: StashScene, settings: AppSettings) {
        guard !restoring, !unavailable, UIApplication.shared.isProtectedDataAvailable else {
            errorMessage = "正在等待下载记录恢复，请解锁设备后再试。"
            return
        }
        let profileID = settings.activeServer.id
        func matches(_ video: OfflineVideo) -> Bool {
            video.sceneID == scene.id && video.owner(in: settings.profiles)?.id == profileID
        }
        guard !saved.contains(where: matches), !transfers.contains(where: { matches($0.video) }) else { return }
        let previous = interrupted.first(where: matches)
        if let previous, FileManager.default.fileExists(atPath: previous.fileURL.path) {
            errorMessage = "本地副本不完整，请在离线下载中移除该副本后重新下载。"
            return
        }
        guard let base = URL(string: settings.normalizedStashURL),
              let url = settings.resolveStashMediaURL(scene.paths.stream),
              url.host == base.host, url.scheme == base.scheme, url.port == base.port else {
            errorMessage = "原片地址无效或与当前服务器不符。"
            return
        }
        let ext = ((scene.primaryFile?.path ?? "") as NSString).pathExtension.lowercased()
        let video = OfflineVideo(
            id: UUID(), server: OfflineVideo.serverID(settings.normalizedStashURL), profileID: profileID,
            sceneID: scene.id, title: scene.displayTitle,
            fileExtension: !ext.isEmpty && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext : "mp4",
            size: scene.primaryFile?.size
        )
        do {
            let disk = try URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let free = disk.volumeAvailableCapacityForImportantUsage,
               !OfflineTransferPolicy.hasCapacity(free: free, requested: video.size ?? 0, remaining: transfers.map(\.remaining)) {
                errorMessage = "可用空间不足以容纳原片和正在下载的视频。"
                return
            }
            try OfflineFiles.store([video] + records.filter { !matches($0) })
            if let previous { UserDefaults.standard.removeObject(forKey: previous.positionKey) }
            interrupted.removeAll(where: matches)
        } catch {
            errorMessage = "无法创建下载记录，请检查可用空间。"
            return
        }

        var request = URLRequest(url: url)
        let key = settings.stashAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "ApiKey") }
        let task = session.downloadTask(with: request)
        task.taskDescription = video.id.uuidString
        if let size = video.size, size > 0 { task.countOfBytesClientExpectsToReceive = size }
        transfers.insert(DownloadTransfer(video: video, task: task), at: 0)
        task.resume()
        restore()
    }

    func remove(_ video: OfflineVideo) {
        guard !unavailable, !transfers.contains(where: { $0.id == video.id }) else { return }
        do {
            if FileManager.default.fileExists(atPath: video.fileURL.path) {
                try FileManager.default.removeItem(at: video.fileURL)
            }
            try OfflineFiles.store(records.filter { $0.id != video.id })
            UserDefaults.standard.removeObject(forKey: video.positionKey)
            saved.removeAll { $0.id == video.id }
            interrupted.removeAll { $0.id == video.id }
        } catch {
            errorMessage = "未能完整移除本地副本，请检查下载列表。"
        }
        restore()
    }
}
