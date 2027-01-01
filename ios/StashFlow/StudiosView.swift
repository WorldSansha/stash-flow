import SwiftUI

struct StudiosView: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings

    @State private var studios: [StashStudio] = []
    @State private var totalCount: Int = 0
    @State private var currentPage: Int = 1
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var searchText: String = ""
    @State private var requestID = UUID()
    @State private var loaded: Request?
    @State private var failedPage: Int?

    private struct Request: Equatable {
        let library: UUID
        let revision: Int
        let search: String
        let sort: StudioSortField
        let descending: Bool
        let favorites: Bool
    }

    private var request: Request {
        Request(library: settings.libraryID, revision: settings.mediaRevision, search: searchText,
                sort: sortField, descending: sortDescending, favorites: favoritesOnly)
    }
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
                        ForEach(GridEntries(items: studios, lookahead: 8)) { entry in
                            let studio = entry.item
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
                                    prefetchURL: settings.resolveStashMediaURL(entry.ahead?.imagePath),
                                    apiKey: settings.stashAPIKey
                                )
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if entry.ahead == nil, destinationActive, failedPage == nil,
                                   !isLoading, !isLoadingMore, studios.count < totalCount {
                                    let page = currentPage + 1
                                    Task { await reload(page: page) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)

                    if isLoadingMore {
                        ProgressView()
                            .padding(.vertical, 20)
                    } else if let failedPage {
                        Button(errorMessage == nil ? "继续加载" : "加载失败，点此重试") {
                            Task { await reload(page: failedPage) }
                        }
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
        .onSubmit(of: .search) { Task { await reload() } }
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
                .accessibilityLabel("刷新工作室")
            }
        }
        .task(id: destinationActive ? request : nil) {
            guard destinationActive, loaded != request else { return }
            await reload(debounce: !searchText.isEmpty && loaded?.search != searchText)
        }
    }

    private func reload(page: Int = 1, debounce: Bool = false) async {
        let snapshot = request
        if page > 1 {
            guard loaded == snapshot, !isLoading, !isLoadingMore,
                  page == currentPage + 1, studios.count < totalCount else { return }
        }
        let id = UUID()
        requestID = id
        isLoading = page == 1
        isLoadingMore = page > 1
        failedPage = nil
        errorMessage = nil
        defer {
            if requestID == id {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            if debounce { try await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            let res = try await api.fetchStudios(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: page,
                perPage: perPage,
                query: snapshot.search,
                sort: snapshot.sort,
                descending: snapshot.descending,
                favoritesOnly: snapshot.favorites
            )
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            if page == 1 {
                studios = res.studios
            } else {
                let existingIDs = Set(studios.map(\.id))
                let next = res.studios.filter { !existingIDs.contains($0.id) }
                studios.append(contentsOf: next)
                if next.isEmpty && studios.count < res.count { failedPage = page + 1 }
            }
            loaded = snapshot
            totalCount = res.count
            currentPage = page
        } catch {
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            if page == 1, loaded?.library != snapshot.library || loaded?.search != snapshot.search ||
                loaded?.sort != snapshot.sort || loaded?.descending != snapshot.descending || loaded?.favorites != snapshot.favorites {
                studios = []
                totalCount = 0
                loaded = nil
            }
            failedPage = page
            errorMessage = error.localizedDescription
        }
    }
}

private struct StudioCardView: View {
    let studio: StashStudio
    let imageURL: URL?
    let prefetchURL: URL?
    let apiKey: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SFTheme.surfaceElevated
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    CachedAsyncImage(url: imageURL, apiKey: apiKey, contentMode: .fit, animateGIF: true, prefetchURL: prefetchURL) {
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
    @State private var detailRevision: Int?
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
        .task(id: settings.mediaRevision) {
            let revision = settings.mediaRevision
            if !needsHydration && detailRevision == nil {
                detailRevision = revision
                return
            }
            guard detailRevision != revision,
                  let full = try? await api.fetchStudio(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    id: studio.id
                  ), !Task.isCancelled, revision == settings.mediaRevision else { return }
            studio = full
            detailRevision = revision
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
                        contentMode: .fit,
                        animateGIF: true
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
        guard !isUpdatingFavorite else { return }
        let library = settings.libraryID
        isUpdatingFavorite = true
        defer { isUpdatingFavorite = false }
        let target = !studio.favorite
        do {
            let updated = try await api.updateStudioFavorite(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: studio.id,
                favorite: target
            )
            guard library == settings.libraryID else { return }
            studio.favorite = updated
            onUpdate?(studio)
            settings.mediaRevision += 1
        } catch {
            if library == settings.libraryID { updateError = error.localizedDescription }
        }
    }
}
