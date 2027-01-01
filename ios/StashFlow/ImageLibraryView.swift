import SwiftUI

struct GalleriesView: View {
    var body: some View { ImageLibraryGrid(galleries: true) }
}

struct ImagesView: View {
    var body: some View { ImageLibraryGrid(galleries: false) }
}

struct ImageLibraryGrid: View {
    @Environment(\.stashDestinationActive) private var destinationActive
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var library = ImageLibrary()
    @State private var search = ""
    @State private var query: ImageLibraryQuery
    @State private var selection: ImageLibraryItem?
    private let title: String

    init(galleries: Bool, album: ImageLibraryItem? = nil, initialQuery: String = "") {
        title = album?.name ?? (galleries ? "图库" : "图片")
        _search = State(initialValue: initialQuery)
        _query = State(initialValue: ImageLibraryQuery(
            galleries: galleries, galleryID: album?.id, search: initialQuery, fileOrder: album != nil
        ))
    }

    private var columns: [GridItem] {
        let width = settings.cardDensity.sceneMinWidth * (query.galleries ? 0.68 : 0.52)
        return [GridItem(.adaptive(minimum: width), spacing: query.galleries ? 14 : 6)]
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: query.galleries ? 16 : 6) {
                ForEach(GridEntries(items: library.items, lookahead: 12)) { entry in
                    let item = entry.item
                    cell(item, ahead: entry.ahead)
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                save(.favorite(!item.favorite), item: item)
                            } label: {
                                Label(item.favorite ? "取消收藏" : "收藏", systemImage: item.favorite ? "heart.slash" : "heart")
                            }
                            .disabled(library.saving)
                            Menu("评分") {
                                ImageRatingButtons(item: item) { save($0, item: item) }
                            }
                            .disabled(library.saving)
                        }
                        .onAppear {
                            if entry.ahead == nil, destinationActive, !library.loading,
                               library.items.count < library.count, library.loadError == nil {
                                Task { await library.loadNext(settings) }
                            }
                        }
                }
            }
            .padding(.horizontal, query.galleries ? 18 : 10)
            .padding(.top, 12)

            if library.loading {
                ProgressView().padding()
            } else if let error = library.loadError {
                VStack(spacing: 12) {
                    Text(error).font(.subheadline).foregroundColor(SFTheme.muted)
                    Button("重试") { Task { await library.loadNext(settings) } }
                        .buttonStyle(.bordered)
                }
                .padding()
            } else if library.items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: query.favoritesOnly ? "heart" : "photo.on.rectangle.angled")
                        .font(.largeTitle)
                    Text(query.favoritesOnly ? "没有符合条件的收藏" : (query.galleries ? "暂无图库" : "暂无图片"))
                }
                .foregroundColor(SFTheme.muted)
                .padding(.top, 100)
            } else if library.items.count < library.count {
                Button("加载更多") { Task { await library.loadNext(settings) } }
                    .buttonStyle(.bordered)
                    .padding()
            }
        }
        .background(SFTheme.canvas)
        .navigationTitle("\(title) (\(library.count))")
        .searchable(text: $search, prompt: query.galleries ? "搜索图库" : "搜索图片")
        .onSubmit(of: .search) { query.search = search.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: search) { if $0.isEmpty { query.search = "" } }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    query.favoritesOnly.toggle()
                } label: {
                    Image(systemName: query.favoritesOnly ? "heart.fill" : "heart")
                        .foregroundColor(query.favoritesOnly ? .pink : SFTheme.ink)
                }
                .accessibilityLabel(query.favoritesOnly ? "显示全部" : "只看收藏")
                Menu {
                    Picker("排序", selection: $query.fileOrder) {
                        Text("最新入库").tag(false)
                        Text("文件路径").tag(true)
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .task(id: query) { await library.load(query, settings: settings) }
        .refreshable { await library.load(query, settings: settings, refresh: true) }
        .fullScreenCover(item: $selection, onDismiss: refreshFavorites) { item in
            ImageLibraryReader(library: library, initialItem: item)
        }
        .onChange(of: library.saving) { saving in
            if !saving && selection == nil { refreshFavorites() }
        }
        .alert("保存失败", isPresented: Binding(
            get: { selection == nil && library.editError != nil },
            set: { if !$0 { library.editError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(library.editError ?? "") }
    }

    @ViewBuilder
    private func cell(_ item: ImageLibraryItem, ahead: ImageLibraryItem?) -> some View {
        if let count = item.image_count {
            NavigationLink {
                ImageLibraryGrid(galleries: false, album: item)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    thumbnail(item, ahead: ahead)
                        .overlay(alignment: .bottomTrailing) {
                            Label("\(count)", systemImage: "photo.on.rectangle")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.black.opacity(0.68), in: Capsule()).padding(8)
                        }
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(SFTheme.ink)
                        .lineLimit(1)
                        .padding(10)
                }
                .background(SFTheme.surface)
                .cornerRadius(13)
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(SFTheme.border))
            }
        } else {
            Button { selection = item } label: {
                thumbnail(item, ahead: ahead).cornerRadius(7)
            }
            .accessibilityLabel(item.name)
        }
    }

    private func thumbnail(_ item: ImageLibraryItem, ahead: ImageLibraryItem?) -> some View {
        BoundedAsyncImage(
            url: settings.resolveStashMediaURL(item.paths.cover ?? item.paths.thumbnail ?? item.fullSize),
            apiKey: settings.stashAPIKey, aspectRatio: query.galleries ? 0.75 : 1, alignment: .top,
            prefetchURL: settings.resolveStashMediaURL(ahead?.paths.cover ?? ahead?.paths.thumbnail)
        ) {
            Image(systemName: "photo").foregroundColor(SFTheme.muted).frame(maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) {
            if item.isVideo {
                Image(systemName: "play.fill")
                    .font(.caption2.bold())
                    .padding(8).background(Color.black.opacity(0.68), in: Circle()).padding(6)
            }
        }
        .overlay(alignment: .topLeading) {
            if let rating = item.rating100, rating > 0 {
                let stars = Double(rating) / 20
                let colors = SFTheme.ratingTierColors(for: stars)
                Label(String(format: "%.1f", stars), systemImage: "star.fill")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .foregroundColor(colors.fg).background(colors.bg, in: Capsule()).padding(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            if item.favorite {
                Image(systemName: "heart.fill")
                    .font(.caption).foregroundColor(.pink)
                    .padding(6).background(Color.black.opacity(0.68), in: Circle()).padding(6)
            }
        }
    }

    private func save(_ edit: ImageLibraryEdit, item: ImageLibraryItem) {
        Task { await library.save(edit, for: item, settings: settings) }
    }

    private func refreshFavorites() {
        if query.favoritesOnly && library.items.contains(where: { !$0.favorite }) {
            Task { await library.load(query, settings: settings, refresh: true) }
        }
    }
}

struct ImageRatingButtons: View {
    let item: ImageLibraryItem
    let save: (ImageLibraryEdit) -> Void

    var body: some View {
        ForEach(1...5, id: \.self) { stars in
            Button {
                save(.rating(stars * 20))
            } label: {
                if item.rating100 == stars * 20 {
                    Label("\(stars) 星", systemImage: "checkmark")
                } else {
                    Text("\(stars) 星")
                }
            }
        }
        if item.rating100 != nil {
            Button("清除评分", role: .destructive) { save(.rating(nil)) }
        }
    }
}
