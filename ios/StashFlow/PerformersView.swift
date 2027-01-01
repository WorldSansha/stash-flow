import SwiftUI

struct PerformersView: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings

    @State private var performers: [StashPerformer] = []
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
        let sort: PerformerSortField
        let descending: Bool
        let favorites: Bool
    }

    private var request: Request {
        Request(library: settings.libraryID, revision: settings.mediaRevision, search: searchText,
                sort: sortField, descending: sortDescending, favorites: favoritesOnly)
    }
    @State private var sortField: PerformerSortField = .scenesCount
    @State private var sortDescending: Bool = true
    @State private var favoritesOnly: Bool = false

    private let api = StashAPI()
    private let perPage = 40

    private let columns = [
        GridItem(.adaptive(minimum: 155, maximum: 210), spacing: 16)
    ]

    var body: some View {
        Group {
            if isLoading && performers.isEmpty {
                ProgressView("正在加载演员...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, performers.isEmpty {
                SFErrorStateView(title: "无法加载演员", message: errorMessage) {
                    Task { await reload() }
                }
                .background(SFTheme.canvas)
            } else if performers.isEmpty {
                SFEmptyStateView(
                    icon: favoritesOnly ? "heart.slash" : "person.2.slash",
                    title: favoritesOnly ? "暂无收藏的演员" : "没有找到匹配的演员"
                )
                .background(SFTheme.canvas)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(GridEntries(items: performers, lookahead: 8)) { entry in
                            let performer = entry.item
                            NavigationLink {
                                PerformerDetailView(performer: performer) { updated in
                                    if let index = performers.firstIndex(where: { $0.id == updated.id }) {
                                        performers[index] = updated
                                    }
                                }
                            } label: {
                                PerformerCardView(
                                    performer: performer,
                                    imageURL: settings.resolveStashMediaURL(performer.imagePath),
                                    prefetchURL: settings.resolveStashMediaURL(entry.ahead?.imagePath),
                                    apiKey: settings.stashAPIKey
                                )
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if entry.ahead == nil, destinationActive, failedPage == nil,
                                   !isLoading, !isLoadingMore, performers.count < totalCount {
                                    let page = currentPage + 1
                                    Task { await reload(page: page) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)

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
        .navigationTitle("演员 (\(totalCount))")
        .searchable(text: $searchText, prompt: "搜索演员姓名")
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
                    ForEach(PerformerSortField.allCases) { field in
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
                .accessibilityLabel("刷新演员")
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
                  page == currentPage + 1, performers.count < totalCount else { return }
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
            let res = try await api.fetchPerformers(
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
                performers = res.performers
            } else {
                let existingIDs = Set(performers.map(\.id))
                let next = res.performers.filter { !existingIDs.contains($0.id) }
                performers.append(contentsOf: next)
                if next.isEmpty && performers.count < res.count { failedPage = page + 1 }
            }
            loaded = snapshot
            totalCount = res.count
            currentPage = page
        } catch {
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            if page == 1, loaded?.library != snapshot.library || loaded?.search != snapshot.search ||
                loaded?.sort != snapshot.sort || loaded?.descending != snapshot.descending || loaded?.favorites != snapshot.favorites {
                performers = []
                totalCount = 0
                loaded = nil
            }
            failedPage = page
            errorMessage = error.localizedDescription
        }
    }
}

private struct PerformerCardView: View {
    let performer: StashPerformer
    let imageURL: URL?
    let prefetchURL: URL?
    let apiKey: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoundedAsyncImage(
                url: imageURL,
                apiKey: apiKey,
                aspectRatio: 2 / 3,
                contentMode: .fill,
                alignment: .top,
                prefetchURL: prefetchURL
            ) {
                Image(systemName: "person.fill")
                    .font(.system(size: 36))
                    .foregroundColor(.secondary.opacity(0.55))
            }
            .overlay(alignment: .topTrailing) {
                if performer.favorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundColor(.pink)
                        .padding(6)
                        .background(.black.opacity(0.68))
                        .clipShape(Circle())
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text("\(performer.sceneCount) 部")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.76))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .padding(8)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(performer.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundColor(.primary)

                HStack(spacing: 6) {
                    if let country = performer.country, !country.isEmpty {
                        Text(country)
                    } else {
                        Text("演员")
                    }
                    if let r = performer.rating100, r > 0 {
                        Spacer(minLength: 2)
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundColor(.yellow)
                            Text(String(format: "%.1f", Double(r) / 20.0))
                        }
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }
        .sfCardChrome()
        .contentShape(Rectangle())
    }
}

struct PerformerDetailView: View {
    @EnvironmentObject private var settings: AppSettings

    @State var performer: StashPerformer
    private let needsHydration: Bool
    @State private var detailRevision: Int?
    var onUpdate: ((StashPerformer) -> Void)? = nil
    @State private var isUpdatingFavorite: Bool = false
    @State private var editing = false
    @State private var updateError: String?
    private let api = StashAPI()

    init(performer: StashPerformer, onUpdate: ((StashPerformer) -> Void)? = nil) {
        _performer = State(initialValue: performer)
        self.needsHydration = false
        self.onUpdate = onUpdate
    }

    init(summary: StashPerformerSummary, onUpdate: ((StashPerformer) -> Void)? = nil) {
        _performer = State(initialValue: StashPerformer(
            id: summary.id,
            name: summary.name,
            imagePath: summary.imagePath,
            favorite: summary.favorite ?? false,
            rating100: nil,
            sceneCount: 0,
            country: nil,
            birthdate: nil,
            details: nil
        ))
        self.needsHydration = true
        self.onUpdate = onUpdate
    }

    var body: some View {
        LibraryView(
            title: performer.name,
            initialFilter: SceneQueryFilter(
                performerId: performer.id,
                performerName: performer.name
            ),
            isRootTab: false,
            header: AnyView(performerHeader)
        )
        .task(id: settings.mediaRevision) {
            let revision = settings.mediaRevision
            if !needsHydration && detailRevision == nil {
                detailRevision = revision
                return
            }
            guard detailRevision != revision,
                  let full = try? await api.fetchPerformer(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    id: performer.id
                  ), !Task.isCancelled, revision == settings.mediaRevision else { return }
            performer = full
            detailRevision = revision
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Image(systemName: performer.favorite ? "heart.fill" : "heart")
                        .foregroundColor(performer.favorite ? .pink : .primary)
                }
                .disabled(isUpdatingFavorite)
            }
        }
        .sheet(isPresented: $editing) {
            PerformerEditor(performer: performer) { updated in
                performer = updated
                onUpdate?(updated)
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

    private var performerHeader: some View {
        HStack(alignment: .top, spacing: 18) {
            BoundedAsyncImage(
                url: settings.resolveStashMediaURL(performer.imagePath),
                apiKey: settings.stashAPIKey,
                aspectRatio: 108 / 152,
                alignment: .top
            ) {
                Image(systemName: "person.fill")
                    .font(.largeTitle)
                    .foregroundColor(.secondary)
            }
            .frame(width: 108, height: 152)
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(SFTheme.border, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(performer.name)
                        .font(.title2.bold())
                    if performer.favorite {
                        Image(systemName: "heart.fill")
                            .foregroundColor(.pink)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { performerFacts }
                    VStack(alignment: .leading, spacing: 4) { performerFacts }
                }
                .font(.caption)
                .foregroundColor(SFTheme.muted)

                HStack(spacing: 12) {
                    Button { editing = true } label: {
                        Label("编辑", systemImage: "pencil")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Color.black.opacity(0.68), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdatingFavorite)
                    if let rating = performer.rating100, rating > 0 {
                        Label(String(format: "%.1f", Double(rating) / 20), systemImage: "star.fill")
                            .font(.caption.weight(.medium)).foregroundColor(SFTheme.gold)
                    }
                }

                if let details = performer.details?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !details.isEmpty {
                    Text(details)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(4)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(SFTheme.surface)
        .cornerRadius(14)
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var performerFacts: some View {
        Label("\(performer.sceneCount) 部视频", systemImage: "film")
        if let country = performer.country, !country.isEmpty {
            Label(country, systemImage: "globe")
        }
        if let birth = performer.birthdate, !birth.isEmpty {
            Label(birth, systemImage: "calendar")
        }
    }

    private func toggleFavorite() async {
        guard !isUpdatingFavorite else { return }
        let library = settings.libraryID
        isUpdatingFavorite = true
        defer { isUpdatingFavorite = false }
        let target = !performer.favorite
        do {
            let updated = try await api.updatePerformerFavorite(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                id: performer.id,
                favorite: target
            )
            guard library == settings.libraryID else { return }
            performer.favorite = updated
            onUpdate?(performer)
            settings.mediaRevision += 1
        } catch {
            if library == settings.libraryID { updateError = error.localizedDescription }
        }
    }
}
