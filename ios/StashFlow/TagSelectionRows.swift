import SwiftUI

struct TagSelectionRows: View {
    @EnvironmentObject private var settings: AppSettings
    let query: String
    let selectedIDs: Set<String>
    let toggle: (StashTag) -> Void
    @State private var tags: [StashTag]?
    @State private var failure: String?

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if let failure {
                Text(failure).foregroundColor(.orange)
                Button("重试") { Task { await load() } }
            } else if let tags {
                let filtered = search.isEmpty ? tags : tags.filter { tag in
                    tag.name.localizedCaseInsensitiveContains(search)
                    || tag.aliases?.contains(where: { $0.localizedCaseInsensitiveContains(search) }) == true
                }
                if filtered.isEmpty {
                    Text(tags.isEmpty ? "媒体库里还没有标签" : "没有匹配的标签").foregroundColor(SFTheme.muted)
                }
                ForEach(filtered) { tag in
                    let selected = selectedIDs.contains(tag.id)
                    Button { toggle(tag) } label: {
                        HStack {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(selected ? SFTheme.skyBlue : .secondary)
                            Text(tag.name).foregroundColor(.primary)
                            Spacer()
                            Text("\(tag.sceneCount)").font(.caption).foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } else {
                ProgressView("加载标签…")
            }
        }
        .task { if tags == nil && failure == nil { await load() } }
    }

    @MainActor private func load() async {
        failure = nil
        do {
            let result = try await StashAPI().fetchTags(baseURL: settings.normalizedStashURL,
                                                       apiKey: settings.stashAPIKey, page: 1, perPage: -1)
            tags = result.tags
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}
