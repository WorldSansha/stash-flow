import SwiftUI

private extension StashAPI {
    func editPerformer(baseURL: String, apiKey: String, input: [String: Any]) async throws -> StashPerformer {
        struct Result: Decodable { let performerUpdate: StashPerformer? }
        let gql = """
        mutation EditPerformer($input: PerformerUpdateInput!) {
          performerUpdate(input: $input) {
            id name image_path favorite rating100 scene_count country birthdate details
          }
        }
        """
        let response: Result = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["input": input]
        )
        guard let performer = response.performerUpdate, performer.id == (input["id"] as? String) else {
            throw StashAPIError.emptyData
        }
        return performer
    }

    func editTag(baseURL: String, apiKey: String, input: [String: Any]) async throws -> StashTag {
        struct Result: Decodable { let tagUpdate: StashTag? }
        let gql = """
        mutation EditTag($input: TagUpdateInput!) {
          tagUpdate(input: $input) {
            id name image_path favorite scene_count aliases description
          }
        }
        """
        let response: Result = try await execute(
            baseURL: baseURL, apiKey: apiKey, query: gql, variables: ["input": input]
        )
        guard let tag = response.tagUpdate, tag.id == (input["id"] as? String) else {
            throw StashAPIError.emptyData
        }
        return tag
    }
}

struct EntityForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var errorMessage: String?
    let title: String
    let canSave: Bool
    let save: () async throws -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        NavigationStack {
            Form { fields() }
                .disabled(saving)
                .scrollContentBackground(.hidden)
                .background(SFTheme.canvas)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }.disabled(saving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if saving {
                            ProgressView().accessibilityLabel("正在保存")
                        } else {
                            Button("保存") {
                                guard canSave, !saving else { return }
                                saving = true
                                Task {
                                    do {
                                        try await save()
                                        dismiss()
                                    } catch StashAPIError.httpError(let status, _) {
                                        errorMessage = "服务器返回 HTTP \(status)，请检查连接与权限后重试。"
                                        saving = false
                                    } catch {
                                        errorMessage = error.localizedDescription
                                        saving = false
                                    }
                                }
                            }
                            .disabled(!canSave)
                        }
                    }
                }
                .alert("保存失败", isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(errorMessage ?? "")
                }
        }
        .interactiveDismissDisabled(saving)
    }
}

struct PerformerEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var name: String
    @State private var country: String
    @State private var birthdate: String
    @State private var details: String
    @State private var rating: Double
    @State private var performer: StashPerformer
    private let onSave: (StashPerformer) -> Void

    init(performer: StashPerformer, onSave: @escaping (StashPerformer) -> Void) {
        _performer = State(initialValue: performer)
        self.onSave = onSave
        _name = State(initialValue: performer.name)
        _country = State(initialValue: performer.country ?? "")
        _birthdate = State(initialValue: performer.birthdate ?? "")
        _details = State(initialValue: performer.details ?? "")
        _rating = State(initialValue: Double(performer.rating100 ?? 0))
    }

    private var validDate: Bool {
        birthdate == performer.birthdate || validStashDate(birthdate)
    }

    private var changes: [String: Any] {
        performer.changes(name: name, country: country, birthdate: birthdate, details: details, rating100: Int(rating))
    }

    var body: some View {
        EntityForm(
            title: "编辑演员",
            canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validDate && !changes.isEmpty,
            save: save
        ) {
            Section("基本信息") {
                TextField("姓名", text: $name)
                TextField("国家或地区", text: $country)
                HStack {
                    Text("生日")
                    TextField("YYYY-MM-DD", text: $birthdate)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
                if !validDate {
                    Text("请填写有效日期，例如 1990-01-31，或留空。")
                        .font(.footnote).foregroundColor(SFTheme.gold)
                }
            }
            Section("评分") {
                HStack {
                    Slider(value: $rating, in: 0...100, step: 1)
                    Text(rating == 0 ? "未评分" : "\(Int(rating)) / 100")
                        .font(.subheadline.monospacedDigit()).frame(minWidth: 76)
                        .foregroundColor(rating > 0 ? SFTheme.gold : SFTheme.muted)
                }
                Button("清除评分") { rating = 0 }.disabled(rating == 0)
            }
            Section("简介") {
                TextEditor(text: $details).frame(minHeight: 130)
            }
        }
    }

    private func save() async throws {
        var input = changes
        guard !input.isEmpty else { return }
        input["id"] = performer.id
        let library = settings.libraryID
        let updated = try await StashAPI().editPerformer(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, input: input
        )
        guard library == settings.libraryID else { return }
        onSave(updated)
        settings.mediaRevision += 1
    }
}

struct TagEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var name: String
    @State private var aliases: String
    @State private var details: String
    @State private var favorite: Bool
    @State private var tag: StashTag
    private let onSave: (StashTag) -> Void

    init(tag: StashTag, onSave: @escaping (StashTag) -> Void) {
        _tag = State(initialValue: tag)
        self.onSave = onSave
        _name = State(initialValue: tag.name)
        _aliases = State(initialValue: tag.aliases?.joined(separator: "\n") ?? "")
        _details = State(initialValue: tag.description ?? "")
        _favorite = State(initialValue: tag.favorite)
    }

    private var changes: [String: Any] {
        tag.changes(name: name, aliases: aliases, details: details, favorite: favorite)
    }

    var body: some View {
        EntityForm(
            title: "编辑标签",
            canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !changes.isEmpty,
            save: save
        ) {
            Section("基本信息") {
                TextField("标签名称", text: $name).autocorrectionDisabled()
                Toggle("收藏标签", isOn: $favorite)
            }
            Section("别名（每行一个）") {
                TextEditor(text: $aliases).autocorrectionDisabled().frame(minHeight: 90)
            }
            Section("说明") {
                TextEditor(text: $details).frame(minHeight: 130)
            }
        }
    }

    private func save() async throws {
        var input = changes
        guard !input.isEmpty else { return }
        input["id"] = tag.id
        let library = settings.libraryID
        let updated = try await StashAPI().editTag(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, input: input
        )
        guard library == settings.libraryID else { return }
        onSave(updated)
        settings.mediaRevision += 1
    }
}
