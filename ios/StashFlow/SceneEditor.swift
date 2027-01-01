import SwiftUI

private struct SceneRelations: Decodable {
    struct List: Decodable { let items: [StashNamedEntity] }
    let performers: List
    let studios: List
}

struct SceneEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var original: SceneMetadata
    @State private var draft: SceneMetadata
    @State private var choices: SceneRelations?
    @State private var loadError: String?
    private let scene: StashScene
    private let onSave: (StashScene) -> Void
    private let api = StashAPI()

    init(scene: StashScene, onSave: @escaping (StashScene) -> Void) {
        self.scene = scene
        self.onSave = onSave
        let metadata = SceneMetadata(scene)
        _original = State(initialValue: metadata)
        _draft = State(initialValue: metadata)
    }

    private var validDate: Bool { draft.date == original.date || validStashDate(draft.date) }

    var body: some View {
        EntityForm(title: "编辑视频", canSave: validDate && !draft.changes(from: original).isEmpty, save: save) {
            Section("基本信息") {
                TextField("标题", text: $draft.title, axis: .vertical)
                HStack {
                    Text("日期")
                    TextField("YYYY-MM-DD", text: $draft.date)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
                if !validDate {
                    Text("请填写有效日期，或留空。").font(.footnote).foregroundColor(SFTheme.gold)
                }
            }
            Section("关联") {
                if let choices {
                    NavigationLink {
                        SceneRelationPicker(title: "演员", items: choices.performers.items, ids: $draft.performerIDs)
                    } label: {
                        LabeledContent("演员", value: "\(draft.performerIDs.count) 位")
                    }
                    NavigationLink {
                        SceneRelationPicker(title: "工作室", items: choices.studios.items, ids: Binding(
                            get: { draft.studioID.map { [$0] } ?? [] },
                            set: { draft.studioID = $0.first }
                        ), single: true)
                    } label: {
                        let chosen = choices.studios.items.first { $0.id == draft.studioID }
                        LabeledContent("工作室", value: draft.studioID == nil ? "未指定" : chosen?.name ?? scene.studio?.name ?? "已关联")
                    }
                } else if let loadError {
                    Text(loadError).foregroundColor(SFTheme.gold)
                    Button("重试") { Task { await load() } }
                } else {
                    ProgressView()
                }
            }
            Section("简介") {
                TextField("添加简介", text: $draft.details, axis: .vertical)
                    .lineLimit(5...16)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard choices == nil else { return }
        loadError = nil
        do {
            let result: SceneRelations = try await api.execute(
                baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey,
                query: """
                query SceneRelations {
                  performers: findPerformers(filter: {per_page: -1, sort: "name", direction: ASC}) {
                    items: performers { id name }
                  }
                  studios: findStudios(filter: {per_page: -1, sort: "name", direction: ASC}) {
                    items: studios { id name }
                  }
                }
                """, variables: [:]
            )
            if !Task.isCancelled { choices = result }
        } catch {
            if !Task.isCancelled { loadError = "无法获取演员和工作室，仍可编辑其他信息。" }
        }
    }

    private func save() async throws {
        let input = draft.changes(from: original)
        guard !input.isEmpty else { return }
        let library = settings.libraryID
        let updated = try await api.updateScene(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, id: scene.id, metadata: input
        )
        guard library == settings.libraryID else { return }
        guard updated.id == scene.id else { throw StashAPIError.emptyData }
        onSave(updated)
    }
}

private struct SceneRelationPicker: View {
    let title: String
    let items: [StashNamedEntity]
    @Binding var ids: [String]
    var single = false
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if single {
                Button("未指定") {
                    ids = []
                    dismiss()
                }
            } else if !ids.isEmpty {
                Button("清空已选演员（\(ids.count) 位）") { ids = [] }
            }
            ForEach(items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                Button {
                    if single {
                        ids = [item.id]
                        dismiss()
                    } else if ids.contains(item.id) {
                        ids.removeAll { $0 == item.id }
                    } else {
                        ids.append(item.id)
                    }
                } label: {
                    HStack {
                        Text(item.name).foregroundColor(SFTheme.ink)
                        Spacer()
                        if ids.contains(item.id) {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(SFTheme.success)
                        }
                    }
                }
            }
            .listRowBackground(SFTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(SFTheme.canvas)
        .searchable(text: $query, prompt: "搜索\(title)")
        .navigationTitle(title)
        .toolbar {
            if !single {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
