import SwiftUI

struct StudiosView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var studios: [StashStudio] = []
    @State private var totalCount: Int = 0
    @State private var currentPage: Int = 1
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var searchText: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var sortField: StudioSortField = .scenesCount
    @State private var sortDescending: Bool = true
    @State private var favoritesOnly: Bool = false

    private let api = StashAPI()
    private let perPage = 40

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 16)
    ]

    var body: some View {
        Group {
            if isLoading && studios.isEmpty {
                ProgressView("正在加载工作室...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, studios.isEmpty {
                SFErrorStateView(title: "无法加载工作室", message: errorMessage) {
                    Task { await reload() }
                }
                .background(SFTheme.canvas)
            } else if studios.isEmpty {
                SFEmptyStateView(
                    icon: favoritesOnly ? "heart.slash" : "building.2",
                    title: favoritesOnly ? "暂无收藏的工作室" : "没有找到匹配的工作室"
                )
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(studios) { studio in
                            NavigationLink {
                                StudioDetailView(studio: studio) { updated in
                                    if let idx = studios.firstIndex(where: { $0.id == updated.id }) {
                                        studios[idx] = updated
                                    }
                                }
                            } label: {
                                StudioCardView(
                                    studio: studio,
                                    imageURL: settings.resolveStashMediaURL(studio.imagePath),
                                    apiKey: settings.stashAPIKey
                                )
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if studio.id == studios.last?.id {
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
                .background(SFTheme.canvas)
                .refreshable {
                    await reload()
                }
            }
        }
        .navigationTitle("工作室 (\(totalCount))")
        .searchable(text: $searchText, prompt: "搜索工作室名称")
        .onSubmit(of: .search) {
            searchTask?.cancel()
            Task { await reload() }
        }
        .onChange(of: searchText) { newValue in
            searchTask?.cancel()
            if newValue.isEmpty {
                Task { await reload() }
            } else {
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    await reload()
                }
            }
        }
        .onChange(of: sortField) { _ in
            Task { await reload() }
        }
        .onChange(of: sortDescending) { _ in
            Task { await reload() }
        }
        .onChange(of: favoritesOnly) { _ in
            Task { await reload() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    favoritesOnly.toggle()
                } label: {
                    Image(systemName: favoritesOnly ? "heart.fill" : "heart")
                        .foregroundColor(favoritesOnly ? .pink : .primary)
                }

                Menu {
                    ForEach(StudioSortField.allCases) { field in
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
            }
        }
        .task {
            if studios.isEmpty {
                await reload()
            }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        currentPage = 1
        do {
            let res = try await api.fetchStudios(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending,
                favoritesOnly: favoritesOnly
            )
            studios = res.studios
            totalCount = res.count
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore, studios.count < totalCount else { return }
        isLoadingMore = true
        let nextPage = currentPage + 1
        do {
            let res = try await api.fetchStudios(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending,
                favoritesOnly: favoritesOnly
            )
            let existingIDs = Set(studios.map(\.id))
            studios.append(contentsOf: res.studios.filter { !existingIDs.contains($0.id) })
            totalCount = res.count
            currentPage = nextPage
        } catch {
            // ignore transient pagination error
        }
        isLoadingMore = false
    }
}

private struct StudioCardView: View {
    let studio: StashStudio
    let imageURL: URL?
    let apiKey: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SFTheme.surfaceElevated
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    CachedAsyncImage(url: imageURL, apiKey: apiKey, contentMode: .fit) {
                        Image(systemName: "building.2.fill")
                            .font(.title)
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                    .padding(14)
                }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if studio.favorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundColor(.pink)
                            .padding(6)
                            .background(.black.opacity(0.65))
                            .clipShape(Circle())
                            .padding(8)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text("\(studio.sceneCount) 部")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.76))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .padding(8)
                }

            Text(studio.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundColor(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .sfCardChrome()
        .contentShape(Rectangle())
    }
}

struct StudioDetailView: View {
    @EnvironmentObject private var settings: AppSettings

    @State var studio: StashStudio
    private let needsHydration: Bool
    var onUpdate: ((StashStudio) -> Void)? = nil
    @State private var isUpdatingFavorite = false
    @State private var updateError: String?
    private let api = StashAPI()

    init(studio: StashStudio, onUpdate: ((StashStudio) -> Void)? = nil) {
        _studio = State(initialValue: studio)
        self.needsHydration = false
        self.onUpdate = onUpdate
    }

    init(summary: StashStudioSummary, onUpdate: ((StashStudio) -> Void)? = nil) {
        _studio = State(initialValue: StashStudio(
            id: summary.id,
            name: summary.name,
            imagePath: summary.imagePath,
            favorite: false,
            rating100: nil,
            sceneCount: 0
        ))
        self.needsHydration = true
        self.onUpdate = onUpdate
    }

    var body: some View {
        LibraryView(
            title: studio.name,
            initialFilter: SceneQueryFilter(studioId: studio.id, studioName: studio.name),
            isRootTab: false,
            header: AnyView(studioHeader)
        )
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Image(systemName: studio.favorite ? "heart.fill" : "heart")
                        .foregroundColor(studio.favorite ? .pink : SFTheme.ink)
                }
                .disabled(isUpdatingFavorite)
            }
        }
        .task {
            if needsHydration {
                if let full = try? await api.fetchStudio(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    id: studio.id
                ) {
                    studio = full
                }
            }
        }
        .alert("收藏更新失败", isPresented: Binding(
            get: { updateError != nil }, set: { if !$0 { updateError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(updateError ?? "")
        }
    }

    private var studioHeader: some View {
        HStack(spacing: 16) {
            SFTheme.surfaceElevated
                .frame(width: 92, height: 64)
                .overlay {
                    CachedAsyncImage(
                        url: settings.resolveStashMediaURL(studio.imagePath),
                        apiKey: settings.stashAPIKey,
                        contentMode: .fit
                    ) {
                        Image(systemName: "building.2.fill")
                            .font(.title2)
                            .foregroundColor(SFTheme.gold)
                    }
                    .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SFTheme.border, lineWidth: 1))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(studio.name)
                        .font(.title3.bold())
                        .foregroundColor(SFTheme.ink)
                    if studio.favorite {
                        Image(systemName: "heart.fill")
                            .foregroundColor(.pink)
                            .font(.subheadline)
                    }
                }
                HStack(spacing: 12) {
                    if studio.sceneCount > 0 {
                        Label("\(studio.sceneCount) 部视频", systemImage: "film")
                            .font(.caption)
                            .foregroundColor(SFTheme.muted)
                    }
                    if let r = studio.rating100, r > 0 {
                        Label(String(format: "%.1f", Double(r) / 20.0), systemImage: "star.fill")
                            .font(.caption.weight(.medium))
                            .foregroundColor(SFTheme.gold)
                    }
                }
            }
            Spacer(minLength: 0)

            Button {
                Task { await toggleFavorite() }
            } label: {
                Label(studio.favorite ? "已收藏" : "收藏", systemImage: studio.favorite ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(studio.favorite ? .pink : SFTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(studio.favorite ? Color.pink.opacity(0.15) : SFTheme.surfaceElevated, in: Capsule())
                    .overlay(Capsule().stroke(studio.favorite ? Color.pink.opacity(0.35) : SFTheme.border, lineWidth: 1))
            }
            .buttonStyle(SFPressScaleStyle())
            .disabled(isUpdatingFavorite)
        }
        .padding(16)
        .sfCardChrome()
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private func toggleFavorite() async {
        isUpdatingFavorite = true
        let target = !studio.favorite
        do {
            let updated = try await api.updateStudioFavorite(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: studio.id,
                favorite: target
            )
            studio.favorite = updated
            onUpdate?(studio)
        } catch {
            updateError = error.localizedDescription
        }
        isUpdatingFavorite = false
    }
}
