import CryptoKit
import SwiftUI

final class WatchlistStore: ObservableObject {
    private let key: String
    @Published private(set) var ids: [String] {
        didSet { UserDefaults.standard.set(ids, forKey: key) }
    }

    init(server: ServerProfile) {
        let source = server.id.uuidString + "|" + server.normalized.stashURL
        key = "watchlist." + Data(SHA256.hash(data: Data(source.utf8))).base64EncodedString()
        ids = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func toggle(_ id: String) {
        if ids.contains(id) { remove(id) } else { ids.append(id) }
    }

    func remove(_ id: String) { ids.removeAll { $0 == id } }
    func remove(at indices: IndexSet) { ids.remove(atOffsets: indices) }
    func move(from indices: IndexSet, to destination: Int) { ids.move(fromOffsets: indices, toOffset: destination) }
}

struct WatchlistScope: View {
    @StateObject private var store: WatchlistStore
    init(server: ServerProfile) {
        _store = StateObject(wrappedValue: WatchlistStore(server: server))
    }

    var body: some View {
        MainTabView().environmentObject(store)
    }
}

struct WatchlistButton: View {
    @EnvironmentObject private var store: WatchlistStore
    let scene: StashScene

    var body: some View {
        let added = store.ids.contains(scene.id)
        Button { store.toggle(scene.id) } label: {
            Label(added ? "从稍后观看移除" : "加入稍后观看", systemImage: added ? "clock.badge.checkmark" : "clock.badge.plus")
        }
    }
}

struct WatchlistView: View {
    @EnvironmentObject private var store: WatchlistStore
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings
    @State private var scenes: [String: StashScene] = [:]
    @State private var loadedIDs: Set<String> = []
    @State private var loadedRevision: Int?
    @State private var errorMessage: String?
    @State private var loadingID: UUID?
    @State private var launch: PlaybackLaunchRequest?

    private struct Request: Equatable {
        let ids: Set<String>
        let revision: Int
    }

    private var queue: [StashScene] { store.ids.compactMap { scenes[$0] } }

    var body: some View {
        List {
            if !store.ids.isEmpty {
                Section {
                    if let errorMessage {
                        Text(errorMessage).foregroundColor(.orange)
                        Button("重新加载") { Task { await reload() } }
                    } else if loadingID != nil {
                        ProgressView("正在获取视频…")
                    } else if let first = queue.first {
                        Button { play(first) } label: {
                            Label("按顺序播放 · \(queue.count) 部", systemImage: "play.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundColor(.black)
                                .background(.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowBackground(Color.clear)
                Section {
                    ForEach(store.ids, id: \.self) { id in
                        if let scene = scenes[id] {
                            row(scene)
                        } else if loadedIDs.contains(id) {
                            Label("视频 #\(id) 已失效，可左滑移除", systemImage: "film")
                                .foregroundColor(SFTheme.muted)
                        } else {
                            Text("视频 #\(id)").foregroundColor(SFTheme.muted)
                        }
                    }
                    .onDelete { store.remove(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                } footer: {
                    Text("轻点封面从这一部开始连播。列表保存在本机，按服务器配置区分。")
                }
                .listRowBackground(SFTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(SFTheme.canvas)
        .overlay {
            if store.ids.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock").font(.largeTitle)
                    Text("稍后观看里还没有视频").font(.headline)
                    Text("长按视频卡片，或在详情页的更多菜单中添加。")
                        .font(.subheadline).foregroundColor(SFTheme.muted)
                }
                .multilineTextAlignment(.center)
                .padding()
            }
        }
        .navigationTitle("稍后观看")
        .toolbar { if !store.ids.isEmpty { EditButton() } }
        .refreshable { await reload() }
        .task(id: destinationActive ? Request(ids: Set(store.ids), revision: settings.mediaRevision) : nil) {
            if destinationActive, loadedRevision != settings.mediaRevision || loadedIDs != Set(store.ids) {
                await reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stashPlaybackChanged)) { note in
            if let scene = note.object as? StashScene, scenes[scene.id] != nil { scenes[scene.id] = scene }
        }
        .playbackDestination(item: $launch) { request in
            PlaybackDetailView(scene: request.scene, initialStartTime: request.startAt, playlist: request.playlist, autoPlayNext: true)
        }
    }

    private func row(_ scene: StashScene) -> some View {
        HStack(spacing: 12) {
            Button { play(scene) } label: {
                BoundedAsyncImage(url: settings.resolveStashMediaURL(scene.paths.screenshot),
                                  apiKey: settings.stashAPIKey, aspectRatio: 16 / 9) {
                    Color.black
                }
                .frame(width: 106)
                .overlay { Image(systemName: "play.fill").foregroundColor(.white).shadow(radius: 4) }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("从《\(scene.displayTitle)》开始连播")
            NavigationLink {
                SceneDetailView(scene: scene)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scene.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(scene.resumeProgress == nil ? scene.formattedDuration
                         : "\(formatTime(scene.resumeTime ?? 0)) / \(scene.formattedDuration)")
                        .font(.caption.monospacedDigit()).foregroundColor(SFTheme.muted)
                }
            }
        }
    }

    private func play(_ scene: StashScene) {
        launch = PlaybackLaunchRequest(scene: scene, startAt: scene.resumeProgress == nil ? 0 : scene.resumeTime ?? 0,
                                       preferredMode: nil, playlist: queue)
    }

    @MainActor private func reload() async {
        let id = UUID()
        loadingID = id
        errorMessage = nil
        defer { if loadingID == id { loadingID = nil } }
        let ids = store.ids
        let revision = settings.mediaRevision
        do {
            let values = try await StashAPI().fetchWatchlist(baseURL: settings.normalizedStashURL,
                                                            apiKey: settings.stashAPIKey, ids: ids)
            guard !Task.isCancelled, loadingID == id, revision == settings.mediaRevision else { return }
            scenes = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
            loadedIDs = Set(ids)
            loadedRevision = revision
        } catch {
            guard !Task.isCancelled, loadingID == id else { return }
            errorMessage = error.localizedDescription
        }
    }
}
