import AVKit
import Combine
import CryptoKit
import SwiftUI

private struct OfflineVideo: Codable, Identifiable {
    static let directory = URL.documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
    let id: UUID
    let server: Data
    let sceneID: String
    let title: String
    let fileExtension: String
    let size: Int64?

    var fileURL: URL {
        Self.directory.appendingPathComponent(id.uuidString).appendingPathExtension(fileExtension)
    }

    // The initial profile can receive a new UUID on launch, and editing a
    // profile can point it to a different library with overlapping scene IDs.
    static func serverID(_ baseURL: String) -> Data {
        Data(SHA256.hash(data: Data(baseURL.utf8)))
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
    @Published fileprivate private(set) var saved: [OfflineVideo] {
        didSet {
            if let data = try? JSONEncoder().encode(saved) {
                UserDefaults.standard.set(data, forKey: "offlineVideos")
            }
        }
    }
    private let session = URLSession(configuration: .ephemeral)

    init() {
        let data = UserDefaults.standard.data(forKey: "offlineVideos") ?? Data()
        let records = (try? JSONDecoder().decode([OfflineVideo].self, from: data)) ?? []
        saved = records.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
    }

    fileprivate func download(_ scene: StashScene, settings: AppSettings) {
        let server = OfflineVideo.serverID(settings.normalizedStashURL)
        guard !saved.contains(where: { $0.server == server && $0.sceneID == scene.id }),
              !transfers.contains(where: { $0.video.server == server && $0.video.sceneID == scene.id }) else { return }
        guard let base = URL(string: settings.normalizedStashURL),
              let url = settings.resolveStashMediaURL(scene.paths.stream),
              url.host == base.host, url.scheme == base.scheme, url.port == base.port else {
            errorMessage = "原片地址无效或与当前服务器不符。"
            return
        }

        let ext = ((scene.primaryFile?.path ?? "") as NSString).pathExtension.lowercased()
        let video = OfflineVideo(
            id: UUID(), server: server, sceneID: scene.id, title: scene.displayTitle,
            fileExtension: !ext.isEmpty && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext : "mp4",
            size: scene.primaryFile?.size
        )
        do {
            var folder = OfflineVideo.directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let disk = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let free = disk.volumeAvailableCapacityForImportantUsage, let size = video.size, free < size {
                errorMessage = "本机剩余空间不足，无法下载原片。"
                return
            }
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
                let attributes = try FileManager.default.attributesOfItem(atPath: tempURL.path)
                let actual = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard actual > 0, (video.size ?? 0) <= 0 || video.size == actual else {
                    throw URLError(.cannotDecodeContentData)
                }
                try FileManager.default.moveItem(at: tempURL, to: video.fileURL)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.transfers.removeAll { $0.id == video.id }
                switch result {
                case .success:
                    self.saved.insert(video, at: 0)
                case .failure(let error):
                    if (error as? URLError)?.code != .cancelled {
                        self.errorMessage = "《\(video.title)》下载失败。\(error.localizedDescription)"
                    }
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
            saved.removeAll { $0.id == video.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct DownloadButton: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    let scene: StashScene

    var body: some View {
        let server = OfflineVideo.serverID(settings.normalizedStashURL)
        if let transfer = downloads.transfers.first(where: {
            $0.video.server == server && $0.video.sceneID == scene.id
        }) {
            Button(role: .cancel) { transfer.task.cancel() } label: {
                Label("取消下载", systemImage: "xmark.circle")
            }
        } else if downloads.saved.contains(where: { $0.server == server && $0.sceneID == scene.id }) {
            Label("已下载到本机", systemImage: "checkmark.circle.fill")
        } else {
            Button { downloads.download(scene, settings: settings) } label: {
                let size = scene.primaryFile?.formattedSize.map { " · \($0)" } ?? ""
                Label("下载原片\(size)", systemImage: "arrow.down.circle")
            }
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    @State private var playing: OfflineVideo?
    @State private var pendingRemoval: OfflineVideo?

    var body: some View {
        Group {
            if downloads.saved.isEmpty && downloads.transfers.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle").font(.largeTitle)
                    Text("暂无离线视频").font(.headline)
                    Text("在视频详情页选择「下载原片」，即可在这里离线观看。")
                        .font(.subheadline)
                        .foregroundColor(SFTheme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !downloads.transfers.isEmpty {
                        Section {
                            ForEach(downloads.transfers) { transfer in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        videoInfo(transfer.video)
                                        ProgressView(transfer.task.progress)
                                            .progressViewStyle(.linear)
                                            .tint(SFTheme.accent)
                                    }
                                    Button { transfer.task.cancel() } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.title2)
                                            .frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("取消下载")
                                }
                            }
                            .listRowBackground(SFTheme.surface)
                        } header: {
                            Text("正在下载")
                        } footer: {
                            Text("下载完成前请保持应用在前台。")
                        }
                    }
                    if !downloads.saved.isEmpty {
                        Section("已下载 (\(downloads.saved.count))") {
                            ForEach(downloads.saved) { video in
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

    private func videoInfo(_ video: OfflineVideo) -> some View {
        let profile = settings.profiles.first {
            OfflineVideo.serverID(AppSettings.normalizeBaseURL($0.stashURL)) == video.server
        }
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
    @Environment(\.dismiss) private var dismiss
    let video: OfflineVideo
    @State private var player = AVPlayer()
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭播放器")
                Text(video.title).lineLimit(1).font(.headline)
                Spacer()
            }
            .padding(.horizontal, 12)
            if failed {
                Text("无法播放本地原片，请检查文件是否完整，以及设备是否支持该视频格式。")
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VideoPlayer(player: player)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .task {
            let item = AVPlayerItem(url: video.fileURL)
            player.replaceCurrentItem(with: item)
            player.play()
            for await status in item.publisher(for: \.status, options: [.initial, .new]).values {
                if status == .failed {
                    failed = true
                    return
                }
            }
        }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }
}
