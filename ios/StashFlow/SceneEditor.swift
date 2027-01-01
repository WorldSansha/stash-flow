import SwiftUI

private struct SceneRelations: Decodable {
    struct List: Decodable { let items: [StashNamedEntity] }
    let performers: List
    let studios: List
}

struct SceneEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var draft: SceneMetadata
    @State private var choices: SceneRelations?
    @State private var loadError: String?
    private let scene: StashScene
    private let onSave: (StashScene) -> Void
    private let api = StashAPI()

    init(scene: StashScene, onSave: @escaping (StashScene) -> Void) {
        self.scene = scene
        self.onSave = onSave
        _draft = State(initialValue: SceneMetadata(scene))
    }

    private var validDate: Bool { draft.date == scene.date || validStashDate(draft.date) }

    var body: some View {
        EntityForm(title: "编辑视频", canSave: validDate && draft != SceneMetadata(scene), save: save) {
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
                        LabeledContent("工作室", value: choices.studios.items.first { $0.id == draft.studioID }?.name ?? "未指定")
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
            choices = result
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save() async throws {
        let updated = try await api.updateScene(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, id: scene.id, metadata: draft
        )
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
    }
}
