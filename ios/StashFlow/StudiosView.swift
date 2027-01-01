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
                VStack(spacing: 12) {
                    Image(systemName: "building.2.crop.circle")
                        .font(.system(size: 40))
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button("重试") {
                        Task { await reload() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if studios.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "building.2")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text(favoritesOnly ? "暂无收藏的工作室" : "没有找到匹配的工作室")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(studios) { studio in
                            NavigationLink {
                                LibraryView(
                                    title: studio.name,
                                    initialFilter: SceneQueryFilter(
                                        studioId: studio.id,
                                        studioName: studio.name
                                    ),
                                    isRootTab: false
                                )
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
        .background(SFTheme.surface)
        .cornerRadius(13)
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(SFTheme.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}
