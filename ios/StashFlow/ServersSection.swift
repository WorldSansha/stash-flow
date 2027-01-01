import SwiftUI

struct ServersSection: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var editing: ServerProfile?
    @State private var message: String?

    var body: some View {
        Section("Stash 服务器") {
            ForEach(settings.profiles) { profile in
                HStack {
                    Button {
                        guard profile.id != settings.activeServer.id else { return }
                        do {
                            try settings.setServers([profile] + settings.profiles.filter { $0.id != profile.id })
                        } catch {
                            message = error.localizedDescription
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: profile.id == settings.activeServer.id ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(profile.id == settings.activeServer.id ? SFTheme.success : SFTheme.muted)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).foregroundColor(SFTheme.ink)
                                Text(profile.stashURL.isEmpty ? "请点右侧编辑按钮填写 Stash 地址" : profile.stashURL)
                                .font(.caption).foregroundColor(SFTheme.muted)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    Button { editing = profile } label: {
                        Image(systemName: "pencil.circle").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("编辑 \(profile.name)")
                }
                .buttonStyle(.plain)
            }
            Button { editing = ServerProfile() } label: {
                Label("添加服务器", systemImage: "plus.circle")
            }
            if let message { Text(message).font(.caption).foregroundColor(.orange) }
        }
        .listRowBackground(SFTheme.surface)
        .sheet(item: $editing) { profile in
            ServerEditor(profile: profile)
        }
    }
}

private struct ServerEditor: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State var profile: ServerProfile
    @State private var confirmRemoval = false
    @State private var message: String?

    private var isNew: Bool { !settings.profiles.contains { $0.id == profile.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称，如局域网或 Tailscale", text: $profile.name)
                    TextField("Stash 地址，如 http://192.168.1.50:9999", text: $profile.stashURL)
                        .keyboardType(.URL)
                    SecureField("API Key（可留空）", text: $profile.apiKey)
                }
                Section("补帧网关（可选）") {
                    TextField("如 http://192.168.1.50:9905", text: $profile.gatewayURL)
                        .keyboardType(.URL)
                }
                if let message { Text(message).foregroundColor(.orange).font(.subheadline) }
                if !isNew && settings.activeServer.id != profile.id {
                    Button("移除配置", role: .destructive) { confirmRemoval = true }
                        .confirmationDialog("移除这份服务器配置？", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("移除配置", role: .destructive) {
                                save(settings.profiles.filter { $0.id != profile.id })
                            }
                        } message: {
                            Text("服务器媒体和本地下载都会保留。")
                        }
                }
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .scrollContentBackground(.hidden)
            .background(SFTheme.canvas)
            .navigationTitle(isNew ? "添加服务器" : "编辑服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "保存并切换" : "保存") {
                        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        profile.stashURL = AppSettings.normalizeBaseURL(profile.stashURL)
                        profile.gatewayURL = AppSettings.normalizeBaseURL(profile.gatewayURL)
                        profile.apiKey = profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !profile.name.isEmpty, valid(profile.stashURL),
                              profile.gatewayURL.isEmpty || valid(profile.gatewayURL) else {
                            message = "请填写名称，并检查服务器和网关的 HTTP 或 HTTPS 地址。"
                            return
                        }
                        var profiles = settings.profiles
                        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
                            profiles[i] = profile
                        } else {
                            profiles.insert(profile, at: 0)
                        }
                        save(profiles)
                    }
                }
            }
        }
    }

    private func valid(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return false }
        return url.query == nil && url.fragment == nil && url.user == nil && url.password == nil
    }

    private func save(_ profiles: [ServerProfile]) {
        do {
            try settings.setServers(profiles)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
