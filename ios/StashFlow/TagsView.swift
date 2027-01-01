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
    @State private var searchTask: Task<Void, Never>?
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
        .navigationTitle("标签 (\(totalCount))")
        .searchable(text: $searchText, prompt: "搜索标签")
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
        .task {
            if tags.isEmpty {
                await reload()
            }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        currentPage = 1
        do {
            let res = try await api.fetchTags(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: 1,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending
            )
            tags = res.tags
            totalCount = res.count
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore, tags.count < totalCount else { return }
        isLoadingMore = true
        let nextPage = currentPage + 1
        do {
            let res = try await api.fetchTags(
                baseURL: settings.normalizedStashURL,
                apiKey: settings.stashAPIKey,
                page: nextPage,
                perPage: perPage,
                query: searchText,
                sort: sortField,
                descending: sortDescending
            )
            let existingIDs = Set(tags.map(\.id))
            tags.append(contentsOf: res.tags.filter { !existingIDs.contains($0.id) })
            totalCount = res.count
            currentPage = nextPage
        } catch {
            // ignore transient pagination error
        }
        isLoadingMore = false
    }
}

struct TagDetailView: View {
    @EnvironmentObject private var settings: AppSettings
    @State var tag: StashTag
    private let needsHydration: Bool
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
        .task {
            if needsHydration {
                if let full = try? await api.fetchTag(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    id: tag.id
                ) {
                    tag = full
                }
            }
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
