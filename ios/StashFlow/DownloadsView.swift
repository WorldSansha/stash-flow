import AVKit
import Combine
import CryptoKit
import SwiftUI

private struct OfflineVideo: Codable, Identifiable {
    static let directory = URL.documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
    let id: UUID
    let server: Data
    let profileID: UUID?
    let sceneID: String
    let title: String
    let fileExtension: String
    let size: Int64?

    var fileURL: URL {
        Self.directory.appendingPathComponent(id.uuidString).appendingPathExtension(fileExtension)
    }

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

    func validate(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let actual = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard actual > 0, (size ?? 0) <= 0 || size == actual else {
            throw URLError(.cannotDecodeContentData)
        }
    }
}

private struct DownloadTransfer: Identifiable {
    let video: OfflineVideo
    let task: URLSessionDownloadTask
    var id: UUID { video.id }
}

@MainActor
final class OfflineDownloads: ObservableObject {
    @Published var errorMessage: String?
    @Published fileprivate private(set) var transfers: [DownloadTransfer] = []
    @Published fileprivate private(set) var saved: [OfflineVideo] = []
    @Published fileprivate private(set) var interrupted: [OfflineVideo] = []
    @Published fileprivate private(set) var unavailable = false
    var activeTransferCount: Int { transfers.count }
    var savedCount: Int { saved.count }
    private let index = OfflineVideo.directory.appendingPathComponent("Downloads.json")
    private let session = URLSession(configuration: .ephemeral)
    private var observers = Set<AnyCancellable>()

    init() {
        restore()
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                self?.transfers.forEach { if $0.task.state == .running { $0.task.suspend() } }
            }.store(in: &observers)
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.unavailable { self.restore() }
                self.transfers.forEach { if $0.task.state == .suspended { $0.task.resume() } }
            }.store(in: &observers)
    }

    // Write the entry before starting a transfer. Only a complete file at its
    // final URL counts as saved, even if the app exits during the callback.
    private func store(_ records: [OfflineVideo]) throws {
        var folder = OfflineVideo.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(records).write(to: index, options: [.atomic, .completeFileProtection])
    }

    fileprivate func restore() {
        guard UIApplication.shared.isProtectedDataAvailable else {
            unavailable = true
            return
        }
        do {
            let defaults = UserDefaults.standard
            let records: [OfflineVideo]
            if FileManager.default.fileExists(atPath: index.path) {
                records = try JSONDecoder().decode([OfflineVideo].self, from: Data(contentsOf: index))
            } else if let data = defaults.data(forKey: "offlineVideos") {
                records = try JSONDecoder().decode([OfflineVideo].self, from: data)
                for video in records where FileManager.default.fileExists(atPath: video.fileURL.path) {
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: video.fileURL.path)
                }
                try store(records)
                defaults.removeObject(forKey: "offlineVideos")
            } else {
                records = []
            }
            saved = []
            interrupted = []
            for video in records {
                do {
                    try video.validate(video.fileURL)
                    saved.append(video)
                } catch {
                    interrupted.append(video)
                }
            }
            unavailable = false
        } catch {
            unavailable = true
        }
    }

    private var records: [OfflineVideo] { transfers.map(\.video) + interrupted + saved }

    fileprivate func cancel(_ transfer: DownloadTransfer) {
        guard transfers.contains(where: { $0.id == transfer.id }) else { return }
        transfer.task.cancel()
        transfers.removeAll { $0.id == transfer.id }
        do {
            try store(records)
        } catch {
            errorMessage = "下载已取消，无法更新本机下载记录。"
        }
    }

    fileprivate func retry(_ video: OfflineVideo, settings: AppSettings) async {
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

    fileprivate func download(_ scene: StashScene, settings: AppSettings) {
        guard !unavailable else {
            errorMessage = "无法读取下载记录，请解锁设备后再试。"
            return
        }
        let server = OfflineVideo.serverID(settings.normalizedStashURL)
        let profileID = settings.activeServer.id
        func matches(_ video: OfflineVideo) -> Bool {
            video.sceneID == scene.id && video.owner(in: settings.profiles)?.id == profileID
        }
        guard !saved.contains(where: matches), !transfers.contains(where: { matches($0.video) }) else { return }
        if let previous = interrupted.first(where: matches), FileManager.default.fileExists(atPath: previous.fileURL.path) {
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
            id: UUID(), server: server, profileID: profileID, sceneID: scene.id, title: scene.displayTitle,
            fileExtension: !ext.isEmpty && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext : "mp4",
            size: scene.primaryFile?.size
        )
        do {
            let disk = try URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let free = disk.volumeAvailableCapacityForImportantUsage, let size = video.size, free < size {
                errorMessage = "本机剩余空间不足，无法下载原片。"
                return
            }
            try store([video] + records.filter { !matches($0) })
            interrupted.removeAll(where: matches)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        var request = URLRequest(url: url)
        let key = settings.stashAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "ApiKey") }
        let task = session.downloadTask(with: request) { [weak self] tempURL, response, error in
            // URLSession removes its temporary file as soon as this callback returns.
            let result = Result<Void, Error> {
                if let error { throw error }
                guard let tempURL, let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                guard http.statusCode == 200 else {
                    throw StashAPIError.httpError(http.statusCode, "无法下载原片")
                }
                let mime = http.mimeType?.lowercased() ?? ""
                guard !mime.hasPrefix("text/"), !mime.contains("json"), !mime.contains("mpegurl") else {
                    throw URLError(.cannotDecodeContentData)
                }
                try video.validate(tempURL)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: tempURL.path)
                try FileManager.default.moveItem(at: tempURL, to: video.fileURL)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.transfers.contains(where: { $0.id == video.id }) else {
                    // A cancellation can arrive after URLSession has already moved the file.
                    if case .success = result { try? FileManager.default.removeItem(at: video.fileURL) }
                    return
                }
                self.transfers.removeAll { $0.id == video.id }
                switch result {
                case .success:
                    self.saved.insert(video, at: 0)
                case .failure(let error):
                    self.interrupted.insert(video, at: 0)
                    self.errorMessage = "下载失败，可在离线下载中重试。\(error.localizedDescription)"
                }
            }
        }
        transfers.insert(DownloadTransfer(video: video, task: task), at: 0)
        task.resume()
    }

    fileprivate func remove(_ video: OfflineVideo) {
        do {
            if FileManager.default.fileExists(atPath: video.fileURL.path) {
                try FileManager.default.removeItem(at: video.fileURL)
            }
            try store(records.filter { $0.id != video.id })
            saved.removeAll { $0.id == video.id }
            interrupted.removeAll { $0.id == video.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct DownloadButton: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    let scene: StashScene

    private func matches(_ video: OfflineVideo) -> Bool {
        video.sceneID == scene.id && video.owner(in: settings.profiles)?.id == settings.activeServer.id
    }

    var body: some View {
        if let transfer = downloads.transfers.first(where: { matches($0.video) }) {
            Button(role: .cancel) { downloads.cancel(transfer) } label: {
                Label("取消下载", systemImage: "xmark.circle")
            }
        } else if downloads.saved.contains(where: matches) {
            Label("已下载到本机", systemImage: "checkmark.circle.fill")
        } else if downloads.interrupted.contains(where: matches) {
            Button { downloads.download(scene, settings: settings) } label: {
                Label("重新下载原片", systemImage: "arrow.clockwise.circle")
            }
        } else {
            Button { downloads.download(scene, settings: settings) } label: {
                let size = scene.primaryFile?.formattedSize.map { " · \($0)" } ?? ""
                Label("下载原片\(size)", systemImage: "arrow.down.circle")
            }
        }
    }
}

struct DownloadCircleButton: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    let scene: StashScene

    private func matches(_ video: OfflineVideo) -> Bool {
        video.sceneID == scene.id && video.owner(in: settings.profiles)?.id == settings.activeServer.id
    }

    var body: some View {
        if let transfer = downloads.transfers.first(where: { matches($0.video) }) {
            Button { downloads.cancel(transfer) } label: {
                DownloadProgressRing(transfer: transfer)
                    .frame(width: 40, height: 40)
                    .background(SFTheme.surfaceElevated.opacity(0.82), in: Circle())
                    .overlay(Circle().stroke(SFTheme.topLitBorder, lineWidth: 1))
            }
            .buttonStyle(SFPressScaleStyle(scale: 0.94))
            .accessibilityLabel("取消下载")
        } else if downloads.saved.contains(where: matches) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(SFTheme.success)
                .frame(width: 40, height: 40)
                .background(SFTheme.surfaceElevated.opacity(0.82), in: Circle())
                .overlay(Circle().stroke(SFTheme.success.opacity(0.35), lineWidth: 1))
                .accessibilityLabel("已下载到本机")
        } else {
            Button { downloads.download(scene, settings: settings) } label: {
                Image(systemName: downloads.interrupted.contains(where: matches) ? "arrow.clockwise" : "arrow.down.to.line")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(SFTheme.ink)
                    .frame(width: 40, height: 40)
                    .background(SFTheme.surfaceElevated.opacity(0.82), in: Circle())
                    .overlay(Circle().stroke(SFTheme.topLitBorder, lineWidth: 1))
            }
            .buttonStyle(SFPressScaleStyle(scale: 0.94))
            .accessibilityLabel("下载原片")
        }
    }
}

private struct DownloadProgressRing: View {
    let transfer: DownloadTransfer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let received = max(0, transfer.task.countOfBytesReceived)
            let expected = max(transfer.task.countOfBytesExpectedToReceive, transfer.video.size ?? 0)
            let fraction = expected > 0 ? min(1.0, max(0.05, Double(received) / Double(expected))) : 0.12
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.16), lineWidth: 2.5)
                    .frame(width: 24, height: 24)
                Circle()
                    .trim(from: 0, to: CGFloat(fraction))
                    .stroke(SFTheme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 24)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(SFTheme.ink)
            }
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    @State private var playing: OfflineVideo?
    @State private var pendingRemoval: OfflineVideo?
    @State private var showAll = false
    @State private var retrying: UUID?

    private func current(_ video: OfflineVideo) -> Bool {
        video.owner(in: settings.profiles)?.id == settings.activeServer.id
    }

    var body: some View {
        let saved = downloads.saved.filter { showAll || current($0) }
        let transfers = downloads.transfers.filter { showAll || current($0.video) }
        let interrupted = downloads.interrupted.filter { showAll || current($0) }
        Group {
            if downloads.unavailable {
                VStack(spacing: 12) {
                    Text("无法读取本机下载记录，请解锁设备后重试。")
                    Button("重试") { downloads.restore() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if saved.isEmpty && transfers.isEmpty && interrupted.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle").font(.largeTitle)
                    Text("暂无离线视频").font(.headline)
                    if !showAll && !(downloads.saved.isEmpty && downloads.interrupted.isEmpty && downloads.transfers.isEmpty) {
                        Button("查看其他配置的下载") { showAll = true }
                    }
                    Text("在视频详情页选择「下载原片」，即可在这里离线观看。")
                        .font(.subheadline)
                        .foregroundColor(SFTheme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !transfers.isEmpty {
                        Section {
                            ForEach(transfers) { transfer in transferRow(transfer) }
                                .listRowBackground(SFTheme.surface)
                        } header: {
                            Text("正在下载")
                        } footer: {
                            Text("进入后台会暂停下载，返回应用后继续。若应用退出，可在这里重新下载。")
                        }
                    }
                    if !interrupted.isEmpty {
                        Section("未完成") {
                            ForEach(interrupted) { video in interruptedRow(video) }
                                .listRowBackground(SFTheme.surface)
                        }
                    }
                    if !saved.isEmpty {
                        Section("已下载 (\(saved.count))") {
                            ForEach(saved) { video in
                                HStack(spacing: 12) {
                                    Button { playing = video } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "play.fill")
                                                .foregroundColor(SFTheme.accentInk)
                                                .frame(width: 40, height: 40)
                                                .background(SFTheme.accent, in: Circle())
                                            videoInfo(video)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    Button { pendingRemoval = video } label: {
                                        Image(systemName: "trash")
                                            .foregroundColor(SFTheme.muted)
                                            .frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel("删除本地副本")
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(SFTheme.surface)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(SFTheme.canvas)
        .navigationTitle("离线下载")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("服务器范围", selection: $showAll) {
                        Text("当前配置").tag(false)
                        Text("全部配置").tag(true)
                    }
                } label: {
                    Label(showAll ? "全部配置" : "当前配置", systemImage: showAll ? "server.rack" : "line.3.horizontal.decrease.circle")
                }
            }
        }
        .fullScreenCover(item: $playing) { video in
            OfflinePlayerView(video: video)
        }
        .alert("删除本地副本？", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { video in
            Button("删除", role: .destructive) { downloads.remove(video) }
            Button("取消", role: .cancel) {}
        } message: { video in
            Text("将从本机移除《\(video.title)》，服务器上的原片会保留。")
        }
    }

    private func transferRow(_ transfer: DownloadTransfer) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                videoInfo(transfer.video)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let received = max(0, transfer.task.countOfBytesReceived)
                    let expected = max(transfer.task.countOfBytesExpectedToReceive, transfer.video.size ?? 0)
                    let fraction = expected > 0 ? min(1, Double(received) / Double(expected)) : nil
                    HStack(spacing: 10) {
                        ProgressView(value: fraction).progressViewStyle(.linear).tint(SFTheme.accent)
                        Text(ByteCountFormatter.string(fromByteCount: received, countStyle: .file))
                        if let fraction {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(SFTheme.inkSoft)
                }
            }
            Button { downloads.cancel(transfer) } label: {
                Image(systemName: "xmark.circle").font(.title2).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消下载")
        }
    }

    private func interruptedRow(_ video: OfflineVideo) -> some View {
        HStack(spacing: 12) {
            videoInfo(video)
            Spacer()
            if current(video) {
                if retrying == video.id {
                    ProgressView()
                } else {
                    Button("重试") {
                        retrying = video.id
                        Task {
                            await downloads.retry(video, settings: settings)
                            retrying = nil
                        }
                    }
                    .disabled(retrying != nil)
                }
            }
            Button { pendingRemoval = video } label: {
                Image(systemName: "trash").foregroundColor(SFTheme.muted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("移除未完成的下载")
        }
        .buttonStyle(.plain)
    }

    private func videoInfo(_ video: OfflineVideo) -> some View {
        let profile = video.owner(in: settings.profiles)
        return VStack(alignment: .leading, spacing: 6) {
            Text(video.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                Text(profile?.name ?? "其他服务器").lineLimit(1)
                Text(video.fileExtension.uppercased())
                if let size = video.size, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
            }
            .font(.caption)
            .foregroundColor(SFTheme.muted)
        }
        .padding(.vertical, 6)
    }
}

private struct OfflinePlayerView: View {
    @EnvironmentObject private var settings: AppSettings
    let video: OfflineVideo

    private var offlineScene: StashScene {
        StashScene(
            id: video.sceneID,
            title: video.title,
            date: nil,
            details: nil,
            rating100: nil,
            oCounter: nil,
            organized: nil,
            playCount: nil,
            resumeTime: nil,
            createdAt: nil,
            files: [],
            paths: StashPaths(screenshot: nil, stream: nil, preview: nil, vtt: nil, sprite: nil, caption: nil),
            studio: nil,
            performers: nil,
            tags: nil,
            sceneMarkers: nil,
            captions: nil
        )
    }

    var body: some View {
        PlayerView(
            scene: offlineScene,
            initialStartTime: 0,
            initialMode: .original,
            localFileURL: video.fileURL
        )
        .environmentObject(settings)
    }
}
