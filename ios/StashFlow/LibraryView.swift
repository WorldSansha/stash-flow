import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var scenes: [StashScene] = []
    @State private var totalCount: Int = 0
    @State private var currentPage: Int = 1
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var searchText: String = ""
    @State private var sortField: SceneSortField = .createdAt
    @State private var sortDescending: Bool = true

    @State private var selectedScene: StashScene?
    @State private var showSettings: Bool = false

    private let api = StashAPI()
    private let perPage = 36

    private let columns = [
        GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && scenes.isEmpty {
                    ProgressView("正在连接 Stash 媒体库...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, scenes.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 44))
                            .foregroundColor(.orange)
                        Text("无法加载 Stash 媒体库")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        HStack(spacing: 12) {
                            Button("重试") {
                                Task { await reload() }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("打开设置") {
                                showSettings = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if scenes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary)
                        Text("没有找到匹配的视频")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(scenes) { scene in
                                SceneCardView(
                                    scene: scene,
                                    thumbnailURL: settings.resolveStashMediaURL(scene.paths.screenshot)
                                )
                                .onTapGesture {
                                    selectedScene = scene
                                }
                                .onAppear {
                                    if scene.id == scenes.last?.id {
                                        Task { await loadMoreIfNeeded() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)

                        if isLoadingMore {
                            ProgressView()
                                .padding(.vertical, 20)
                        }
                    }
                    .refreshable {
                        await reload()
                    }
                }
            }
            .navigationTitle("StashFlow (\(totalCount))")
            .searchable(text: $searchText, prompt: "搜索标题 / 文件名 / 标签")
            .onSubmit(of: .search) {
                Task { await reload() }
            }
            .onChange(of: searchText) { newValue in
                if newValue.isEmpty {
                    Task { await reload() }
                }
            }
            .onChange(of: sortField) { _ in
                Task { await reload() }
            }
            .onChange(of: sortDescending) { _ in
                Task { await reload() }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        ForEach(SceneSortField.allCases) { field in
                            Button {
                                sortField = field
                            } label: {
                                if sortField == field {
                                    Label(field.label, systemImage: "checkmark")
                                } else {
                                    Text(field.label)
                                }
                            }
                        }
                        Divider()
                        Button {
                            sortDescending.toggle()
                        } label: {
                            Label(
                                sortDescending ? "当前：降序" : "当前：升序",
                                systemImage: sortDescending ? "arrow.down" : "arrow.up"
                            )
                        }
                    } label: {
                        Label("排序", systemImage: "arrow.up.arrow.down")
                    }

                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
        }
        .task {
            if scenes.isEmpty {
                await reload()
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            Task { await reload() }
        }) {
            SettingsView()
                .environmentObject(settings)
        }
        .fullScreenCover(item: $selectedScene) { scene in
            PlayerView(scene: scene)
                .environmentObject(settings)
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        currentPage = 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending
            )
            scenes = result.scenes
            totalCount = result.count
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore, scenes.count < totalCount else { return }
        isLoadingMore = true
        let nextPage = currentPage + 1
        do {
            let result = try await api.fetchScenes(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending
            )
            let existingIDs = Set(scenes.map(\.id))
            let newItems = result.scenes.filter { !existingIDs.contains($0.id) }
            scenes.append(contentsOf: newItems)
            totalCount = result.count
            currentPage = nextPage
        } catch {
            // Ignore transient pagination errors; user can pull-to-refresh
        }
        isLoadingMore = false
    }
}

private struct SceneCardView: View {
    let scene: StashScene
    let thumbnailURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Rectangle()
                    .fill(Color(white: 0.14))

                if let thumbnailURL {
                    AsyncImage(url: thumbnailURL) { phase in
                        switch phase {
                        case let .success(image):
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        case .failure:
                            Image(systemName: "film")
                                .font(.title2)
                                .foregroundColor(.secondary)
                        case .empty:
                            ProgressView()
                        @unknown default:
                            EmptyView()
                        }
                    }
                } else {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundColor(.secondary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()
            .overlay(alignment: .topTrailing) {
                if let badge = scene.specBadge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.72))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if scene.durationSeconds > 0 {
                    Text(scene.formattedDuration)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.78))
                        .foregroundColor(.white)
                        .cornerRadius(5)
                        .padding(8)
                }
            }
            .cornerRadius(10)

            Text(scene.displayTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .foregroundColor(.primary)

            if let studio = scene.studio?.name, !studio.isEmpty {
                Text(studio)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}
