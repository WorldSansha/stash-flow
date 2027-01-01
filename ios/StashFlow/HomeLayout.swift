import SwiftUI

enum HomeSection: String, CaseIterable, Identifiable, Codable {
    case spotlight, stats, resume, recent, random, performers, mostPlayed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotlight: return "随机推荐"
        case .stats: return "媒体库统计"
        case .resume: return "继续观看"
        case .recent: return "最新入库"
        case .random: return "随机发现"
        case .performers: return "热门演员"
        case .mostPlayed: return "最常播放"
        }
    }

    var icon: String {
        switch self {
        case .spotlight: return "sparkles.tv"
        case .stats: return "chart.bar.fill"
        case .resume: return "play.circle.fill"
        case .recent: return "clock.fill"
        case .random: return "shuffle"
        case .performers: return "person.2.fill"
        case .mostPlayed: return "flame.fill"
        }
    }

    var sort: SceneSortField {
        switch self {
        case .spotlight, .random: return .random
        case .resume: return .lastPlayedAt
        case .mostPlayed: return .playCount
        default: return .createdAt
        }
    }
}

struct HomeLayout: Codable {
    var order = HomeSection.allCases
    var hidden: Set<HomeSection> = []
    var visible: [HomeSection] { order.filter { !hidden.contains($0) } }

    init(data: Data = Data()) {
        guard !data.isEmpty,
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              Set(saved.order).count == saved.order.count else { return }
        order = saved.order + HomeSection.allCases.filter { !saved.order.contains($0) }
        hidden = saved.hidden
    }
}

struct HomeLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var data: Data
    @State private var draft: HomeLayout

    init(data: Binding<Data>) {
        _data = data
        _draft = State(initialValue: HomeLayout(data: data.wrappedValue))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draft.order) { section in
                        Toggle(isOn: Binding(
                            get: { !draft.hidden.contains(section) },
                            set: { show in
                                if show { draft.hidden.remove(section) }
                                else { draft.hidden.insert(section) }
                            }
                        )) {
                            Label(section.title, systemImage: section.icon)
                                .foregroundColor(draft.hidden.contains(section) ? SFTheme.muted : SFTheme.ink)
                        }
                        .tint(SFTheme.success)
                        .listRowBackground(SFTheme.surface)
                    }
                    .onMove { source, destination in
                        draft.order.move(fromOffsets: source, toOffset: destination)
                    }
                } footer: {
                    Text("拖动右侧手柄调整顺序。没有内容的栏目会自动隐藏。")
                }
                Button("恢复默认布局") { draft = HomeLayout() }
                    .foregroundColor(SFTheme.ink)
                    .listRowBackground(SFTheme.surface)
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(SFTheme.canvas)
            .navigationTitle("自定义首页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        data = (try? JSONEncoder().encode(draft)) ?? Data()
                        dismiss()
                    }
                }
            }
        }
    }
}
