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
        guard let performer = response.performerUpdate else { throw StashAPIError.emptyData }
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
        guard let tag = response.tagUpdate else { throw StashAPIError.emptyData }
        return tag
    }
}

func validStashDate(_ value: String) -> Bool {
    if value.isEmpty { return true }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd"
    format.isLenient = false
    guard let date = format.date(from: value) else { return false }
    return format.string(from: date) == value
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
                            ProgressView()
                        } else {
                            Button("保存") {
                                saving = true
                                Task {
                                    do {
                                        try await save()
                                        dismiss()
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
    private let performer: StashPerformer
    private let onSave: (StashPerformer) -> Void

    init(performer: StashPerformer, onSave: @escaping (StashPerformer) -> Void) {
        self.performer = performer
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

    var body: some View {
        EntityForm(
            title: "编辑演员",
            canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validDate,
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
        var input: [String: Any] = ["id": performer.id]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != performer.name { input["name"] = trimmed }
        if country != (performer.country ?? "") {
            let value = country.trimmingCharacters(in: .whitespacesAndNewlines)
            input["country"] = value.isEmpty ? NSNull() : value as Any
        }
        if birthdate != (performer.birthdate ?? "") {
            input["birthdate"] = birthdate.isEmpty ? NSNull() : birthdate as Any
        }
        if details != (performer.details ?? "") {
            input["details"] = details.isEmpty ? NSNull() : details as Any
        }
        if Int(rating) != (performer.rating100 ?? 0) {
            input["rating100"] = rating == 0 ? NSNull() : Int(rating) as Any
        }
        guard input.count > 1 else { return }
        let updated = try await StashAPI().editPerformer(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, input: input
        )
        onSave(updated)
    }
}

struct TagEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var name: String
    @State private var aliases: String
    @State private var details: String
    @State private var favorite: Bool
    private let tag: StashTag
    private let onSave: (StashTag) -> Void

    init(tag: StashTag, onSave: @escaping (StashTag) -> Void) {
        self.tag = tag
        self.onSave = onSave
        _name = State(initialValue: tag.name)
        _aliases = State(initialValue: tag.aliases?.joined(separator: "\n") ?? "")
        _details = State(initialValue: tag.description ?? "")
        _favorite = State(initialValue: tag.favorite)
    }

    var body: some View {
        EntityForm(
            title: "编辑标签",
            canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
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
        var input: [String: Any] = ["id": tag.id]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != tag.name { input["name"] = trimmed }
        if favorite != tag.favorite { input["favorite"] = favorite }
        if details != (tag.description ?? "") {
            input["description"] = details.isEmpty ? NSNull() : details as Any
        }
        if aliases != (tag.aliases?.joined(separator: "\n") ?? "") {
            var seen: Set<String> = [trimmed.lowercased()]
            input["aliases"] = aliases.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        guard input.count > 1 else { return }
        let updated = try await StashAPI().editTag(
            baseURL: settings.normalizedStashURL, apiKey: settings.stashAPIKey, input: input
        )
        onSave(updated)
    }
}
