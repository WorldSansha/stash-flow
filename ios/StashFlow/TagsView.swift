import SwiftUI

struct TagsView: View {
    @Environment(\.stashDestinationActive) private var destinationActive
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
                        ForEach(GridEntries(items: tags, lookahead: 14)) { entry in
                            let tag = entry.item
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
                                if entry.ahead == nil, destinationActive, failedPage == nil,
                                   !isLoading, !isLoadingMore, tags.count < totalCount {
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
                NavigationLink {
                    TagHierarchyView(search: searchText)
                } label: {
                    Label("标签层级", systemImage: "list.bullet.indent")
                }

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
                .accessibilityLabel("刷新标签")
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
            if page == 1, loaded?.library != snapshot.library || loaded?.search != snapshot.search ||
                loaded?.sort != snapshot.sort || loaded?.descending != snapshot.descending {
                tags = []
                totalCount = 0
                loaded = nil
            }
            failedPage = page
            errorMessage = error.localizedDescription
        }
    }
}

private struct TagHierarchyView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var search: String
    @State private var tree: TagHierarchy?
    @State private var expanded: Set<[String]> = []
    @State private var loadedRevision: Int?
    @State private var requestID = UUID()
    @State private var errorMessage: String?

    private struct Payload: Decodable { let findTags: TagHierarchy }
    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(search: String) {
        _search = State(initialValue: search)
    }

    var body: some View {
        Group {
            if let errorMessage {
                SFErrorStateView(title: "无法加载标签层级", message: errorMessage) {
                    Task { await reload() }
                }
            } else if let tree {
                let rows = tree.rows(search: search, expanded: expanded)
                if rows.isEmpty {
                    SFEmptyStateView(
                        icon: "tag",
                        title: searching ? "没有匹配的标签" : "暂无标签",
                        actionTitle: searching ? "清除搜索" : "重新加载"
                    ) {
                        if searching { search = "" } else { Task { await reload() } }
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            HStack {
                                Text(searching ? "已展开匹配标签的上级" : "\(tree.roots.count) 个根标签 · 共 \(tree.count) 个标签")
                                    .foregroundColor(SFTheme.muted)
                                Spacer()
                                if !searching && !expanded.isEmpty {
                                    Button("全部折叠") { expanded.removeAll() }
                                        .foregroundColor(SFTheme.skyBlue)
                                }
                            }
                            .font(.subheadline)
                            .frame(minHeight: 44)
                            ForEach(rows) { row in
                                hierarchyRow(row)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 16)
                    }
                    .refreshable { await reload() }
                }
            } else {
                ProgressView("正在加载标签层级…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SFTheme.canvas)
        .navigationTitle("标签层级")
        .searchable(text: $search, prompt: "搜索标签")
        .task(id: settings.mediaRevision) {
            if loadedRevision != settings.mediaRevision { await reload() }
        }
    }

    private func hierarchyRow(_ row: TagHierarchy.Row) -> some View {
        HStack(spacing: 0) {
            if row.hasChildren && !searching {
                Button {
                    if row.expanded { expanded.remove(row.id) } else { expanded.insert(row.id) }
                } label: {
                    Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(SFTheme.skyBlue)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(row.expanded ? "折叠" : "展开") \(row.node.name)")
            }
            NavigationLink {
                TagDetailView(entity: StashNamedEntity(id: row.node.id, name: row.node.name))
            } label: {
                HStack(spacing: 9) {
                    if !row.hasChildren || searching || row.node.favorite {
                        Image(systemName: row.node.favorite ? "heart.fill" : "tag.fill")
                            .font(.caption)
                            .foregroundColor(row.node.favorite ? .pink : SFTheme.skyBlue)
                    }
                    Text(row.node.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(row.matches ? SFTheme.ink : SFTheme.muted)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Text("\(row.node.sceneCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(SFTheme.inkSoft)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .accessibilityLabel("\(row.node.sceneCount) 部视频")
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(SFTheme.muted)
                }
                .padding(.leading, row.hasChildren && !searching ? 0 : 14)
                .padding(.trailing, 12)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .sfCardChrome(radius: 11, fill: SFTheme.surface)
        .padding(.leading, CGFloat(min(8, row.id.count - 1)) * 14)
    }

    private func reload() async {
        let id = UUID()
        let revision = settings.mediaRevision
        let library = settings.libraryID
        requestID = id
        errorMessage = nil
        do {
            let result: Payload = try await StashAPI().execute(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                query: """
                query Hierarchy {
                  findTags(filter: {per_page: -1, sort: "name", direction: ASC}) {
                    tags { id name scene_count favorite parents { id name } }
                  }
                }
                """, variables: [:]
            )
            guard !Task.isCancelled, id == requestID, revision == settings.mediaRevision,
                  library == settings.libraryID else { return }
            tree = result.findTags
            loadedRevision = revision
        } catch {
            guard !Task.isCancelled, id == requestID, revision == settings.mediaRevision,
                  library == settings.libraryID else { return }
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
                        .background(Color.black.opacity(0.68), in: Capsule())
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
