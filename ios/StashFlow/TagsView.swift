import SwiftUI

struct TagsView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var tags: [StashTag] = []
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
        let sort: TagSortField
        let descending: Bool
    }

    private var request: Request {
        Request(library: settings.libraryID, revision: settings.mediaRevision, search: searchText,
                sort: sortField, descending: sortDescending)
    }
    @State private var sortField: TagSortField = .scenesCount
    @State private var sortDescending: Bool = true

    private let api = StashAPI()
    private let perPage = 80

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)
    ]

    var body: some View {
        Group {
            if isLoading && tags.isEmpty {
                ProgressView("正在加载标签...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, tags.isEmpty {
                SFErrorStateView(title: "无法加载标签", message: errorMessage) {
                    Task { await reload() }
                }
                .background(SFTheme.canvas)
            } else if tags.isEmpty {
                SFEmptyStateView(icon: "tag", title: "没有找到匹配的标签")
                    .background(SFTheme.canvas)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(tags) { tag in
                            NavigationLink {
                                TagDetailView(tag: tag) { updated in
                                    if let index = tags.firstIndex(where: { $0.id == updated.id }) {
                                        tags[index] = updated
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: tag.favorite ? "heart.fill" : "tag.fill")
                                        .font(.caption)
                                        .foregroundColor(tag.favorite ? .pink : SFTheme.skyBlue)
                                    Text(tag.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(tag.sceneCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.white.opacity(0.08))
                                        .clipShape(Capsule())
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(SFTheme.surface)
                                .cornerRadius(11)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if tag.id == tags.last?.id {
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
        .navigationTitle("标签 (\(totalCount))")
        .searchable(text: $searchText, prompt: "搜索标签")
        .onSubmit(of: .search) { Task { await reload() } }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    ForEach(TagSortField.allCases) { field in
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
        .task(id: request) {
            guard loaded != request else { return }
            await reload(debounce: !searchText.isEmpty && loaded?.search != searchText)
        }
    }

    private func reload(page: Int = 1, debounce: Bool = false) async {
        let snapshot = request
        if page > 1 {
            guard loaded == snapshot, !isLoading, !isLoadingMore,
                  page == currentPage + 1, tags.count < totalCount else { return }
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
            let res = try await api.fetchTags(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: page,
                perPage: perPage,
                query: snapshot.search,
                sort: snapshot.sort,
                descending: snapshot.descending
            )
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            if page == 1 {
                tags = res.tags
            } else {
                let existingIDs = Set(tags.map(\.id))
                let next = res.tags.filter { !existingIDs.contains($0.id) }
                tags.append(contentsOf: next)
                if next.isEmpty && tags.count < res.count { failedPage = page + 1 }
            }
            loaded = snapshot
            totalCount = res.count
            currentPage = page
        } catch {
            guard !Task.isCancelled, requestID == id, request == snapshot else { return }
            if page == 1, loaded != snapshot {
                tags = []
                totalCount = 0
                loaded = nil
            }
            failedPage = page
            errorMessage = error.localizedDescription
        }
    }
}

struct TagDetailView: View {
    @EnvironmentObject private var settings: AppSettings
    @State var tag: StashTag
    private let needsHydration: Bool
    @State private var detailRevision: Int?
    var onUpdate: ((StashTag) -> Void)? = nil
    @State private var editing = false
    private let api = StashAPI()

    init(tag: StashTag, onUpdate: ((StashTag) -> Void)? = nil) {
        _tag = State(initialValue: tag)
        self.needsHydration = false
        self.onUpdate = onUpdate
    }

    init(entity: StashNamedEntity, onUpdate: ((StashTag) -> Void)? = nil) {
        _tag = State(initialValue: StashTag(
            id: entity.id,
            name: entity.name,
            description: nil,
            aliases: nil,
            imagePath: nil,
            favorite: false,
            sceneCount: 0
        ))
        self.needsHydration = true
        self.onUpdate = onUpdate
    }

    var body: some View {
        LibraryView(
            title: "#\(tag.name)",
            initialFilter: SceneQueryFilter(tagId: tag.id, tagName: tag.name),
            isRootTab: false,
            header: AnyView(header)
        )
        .task(id: settings.mediaRevision) {
            let revision = settings.mediaRevision
            if !needsHydration && detailRevision == nil {
                detailRevision = revision
                return
            }
            guard detailRevision != revision,
                  let full = try? await api.fetchTag(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    id: tag.id
                  ), !Task.isCancelled, revision == settings.mediaRevision else { return }
            tag = full
            detailRevision = revision
        }
        .sheet(isPresented: $editing) {
            TagEditor(tag: tag) { updated in
                tag = updated
                onUpdate?(updated)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: tag.favorite ? "heart.fill" : "tag.fill")
                    .foregroundColor(tag.favorite ? .pink : SFTheme.skyBlue)
                Text(tag.name).font(.headline)
                Spacer()
                Button { editing = true } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .fixedSize()
                .buttonStyle(.plain)
            }
            if let aliases = tag.aliases, !aliases.isEmpty {
                Text(aliases.joined(separator: " · "))
                    .font(.caption).foregroundColor(SFTheme.lavender)
            }
            if let details = tag.description, !details.isEmpty {
                Text(details).font(.footnote).foregroundColor(SFTheme.inkSoft)
            }
        }
        .padding(16)
        .background(SFTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }
}
