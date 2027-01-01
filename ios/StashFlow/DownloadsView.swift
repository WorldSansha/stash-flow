import SwiftUI

struct DownloadButton: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: OfflineDownloads
    let scene: StashScene

    private func matches(_ video: OfflineVideo) -> Bool {
        video.sceneID == scene.id && video.owner(in: settings.profiles)?.id == settings.activeServer.id
    }

    var body: some View {
        if let transfer = downloads.transfers.first(where: { matches($0.video) }) {
            Button { downloads.togglePause(transfer) } label: {
                Label(transfer.paused ? "继续下载" : "暂停下载", systemImage: transfer.paused ? "play.circle" : "pause.circle")
            }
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
            Button { downloads.togglePause(transfer) } label: {
                DownloadProgressRing(transfer: transfer)
                    .frame(width: 40, height: 40)
                    .background(SFTheme.surfaceElevated.opacity(0.82), in: Circle())
                    .overlay(Circle().stroke(SFTheme.topLitBorder, lineWidth: 1))
            }
            .buttonStyle(SFPressScaleStyle(scale: 0.94))
            .accessibilityLabel(transfer.paused ? "继续下载" : "暂停下载")
            .contextMenu {
                Button("取消下载", role: .destructive) { downloads.cancel(transfer) }
            }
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
                Image(systemName: transfer.paused ? "play.fill" : "pause.fill")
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
            if downloads.restoring {
                ProgressView("正在恢复下载…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let reason = downloads.unavailableReason {
                VStack(spacing: 12) {
                    Text(reason).multilineTextAlignment(.center)
                    Button("重试") { downloads.restore() }
                }
                .padding()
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
                            Text("下载任务 (\(transfers.count))")
                        } footer: {
                            Text("切到后台后，系统会继续调度下载。手动关闭应用会中断任务，重新打开后可在「未完成」中重试。")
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
                                    Button {
                                        if (try? video.validFile(at: video.fileURL)) == true {
                                            playing = video
                                        } else {
                                            downloads.restore()
                                            downloads.errorMessage = "本地副本不存在或不完整，请重新下载。"
                                        }
                                    } label: {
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
        .onAppear { downloads.restore() }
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
        .playbackDestination(item: $playing) { video in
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
                        Text(transfer.paused ? "已暂停" : ByteCountFormatter.string(fromByteCount: received, countStyle: .file))
                        if let fraction {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(SFTheme.inkSoft)
                }
            }
            Button { downloads.togglePause(transfer) } label: {
                Image(systemName: transfer.paused ? "play.circle" : "pause.circle")
                    .font(.title2).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(transfer.paused ? "继续下载" : "暂停下载")
            Button { downloads.cancel(transfer) } label: {
                Image(systemName: "xmark.circle").font(.title2).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消下载")
        }
    }

    private func interruptedRow(_ video: OfflineVideo) -> some View {
        let needsCheck = downloads.recoveryFailures.contains(video.id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                videoInfo(video)
                if needsCheck {
                    Text("本地文件暂时不可用").font(.caption).foregroundColor(SFTheme.gold)
                }
            }
            Spacer()
            if needsCheck {
                Button("重新检查") { downloads.restore() }
            } else if current(video) {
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
        let position = UserDefaults.standard.double(forKey: video.positionKey)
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
            if position > 0 && position.isFinite {
                Label("上次播放至 \(formatTime(position))", systemImage: "play.circle")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(SFTheme.inkSoft)
            }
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
            files: [StashFile(path: video.fileURL.lastPathComponent, size: video.size, duration: nil,
                              width: nil, height: nil, frameRate: nil, videoCodec: nil, bitRate: nil)],
            paths: StashPaths(screenshot: nil, stream: nil, preview: nil, vtt: nil, sprite: nil, caption: nil),
            studio: nil,
            performers: nil,
            tags: nil,
            sceneMarkers: nil,
            captions: nil
        )
    }

    var body: some View {
        PlaybackDetailView(
            scene: offlineScene,
            initialStartTime: 0,
            initialMode: .original,
            localFileURL: video.fileURL
        )
        .environmentObject(settings)
    }
}
