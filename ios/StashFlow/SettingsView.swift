import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State private var isTesting = false
    @State private var stashCheckResult: String?
    @State private var gatewayCheckResult: String?

    private let stashAPI = StashAPI()
    private let gatewayClient = RifeGatewayClient()

    var body: some View {
        NavigationStack {
            Form {
                Section("Stash 服务器 (电脑 :9999)") {
                    TextField("例如 http://192.168.1.50:9999", text: $settings.stashURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    SecureField("API Key（无鉴权可留空）", text: $settings.stashAPIKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if let stashCheckResult {
                        Text(stashCheckResult)
                            .font(.caption)
                            .foregroundColor(stashCheckResult.hasPrefix("✓") ? .green : .orange)
                    }
                }

                Section("RIFE 补帧网关 (电脑 :9905)") {
                    TextField("例如 http://192.168.1.50:9905", text: $settings.gatewayURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if let gatewayCheckResult {
                        Text(gatewayCheckResult)
                            .font(.caption)
                            .foregroundColor(gatewayCheckResult.hasPrefix("✓") ? .green : .orange)
                    }
                }

                Section("补帧画质与默认模式") {
                    Picker("默认播放模式", selection: $settings.defaultPlaybackModeRaw) {
                        ForEach(PlaybackMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }

                    Picker("RIFE 分辨率上限", selection: $settings.rifeMaxHeight) {
                        Text("720p (极速 4x 120fps)").tag(720)
                        Text("1080p (推荐)").tag(1080)
                        Text("原画分辨率 (4K 负载高)").tag(0)
                    }

                    Picker("NVENC 推流码率", selection: $settings.rifeBitrateMbps) {
                        Text("10 Mbps").tag(10)
                        Text("16 Mbps (推荐)").tag(16)
                        Text("24 Mbps").tag(24)
                        Text("35 Mbps").tag(35)
                    }
                }

                Section {
                    Button {
                        Task { await testConnections() }
                    } label: {
                        HStack {
                            Text(isTesting ? "正在检测..." : "测试 Stash 与 RIFE 网关连接")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting)
                }
            }
            .navigationTitle("StashFlow 设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func testConnections() async {
        isTesting = true
        stashCheckResult = nil
        gatewayCheckResult = nil

        async let stashTask: String = {
            do {
                let res = try await stashAPI.fetchScenes(
                    baseURL: settings.normalizedStashURL,
                    apiKey: settings.stashAPIKey,
                    page: 1,
                    perPage: 1
                )
                return "✓ 已连接 Stash，共 \(res.count) 个视频"
            } catch {
                return "✗ 连接失败: \(error.localizedDescription)"
            }
        }()

        async let gwTask: String = {
            do {
                let h = try await gatewayClient.fetchHealth(baseURL: settings.normalizedGatewayURL)
                let ver = h.rifeVersion.map { String(format: "v%.2f", $0) } ?? ""
                return "✓ 已连接网关 | \(h.gpu) | RIFE \(ver) \(h.rifeLoaded ? "就绪" : "未加载")"
            } catch {
                return "✗ 连接失败: \(error.localizedDescription)"
            }
        }()

        stashCheckResult = await stashTask
        gatewayCheckResult = await gwTask
        isTesting = false
    }
}
