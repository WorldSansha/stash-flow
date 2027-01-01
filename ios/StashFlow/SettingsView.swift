import SwiftUI

struct SettingsView: View {
    var isModal: Bool = true

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State private var isTesting = false
    @State private var stashCheckResult: String?
    @State private var gatewayCheckResult: String?
    @State private var cacheClearedNotice: Bool = false

    private let stashAPI = StashAPI()
    private let gatewayClient = RifeGatewayClient()

    var body: some View {
        Group {
            if isModal {
                NavigationStack {
                    settingsForm
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") {
                                    dismiss()
                                }
                            }
                        }
                }
            } else {
                settingsForm
            }
        }
    }

    private var settingsForm: some View {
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

            Section("外观与布局") {
                Picker("主题强调色", selection: $settings.accentPresetRaw) {
                    ForEach(AccentPreset.allCases) { preset in
                        HStack {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 12, height: 12)
                            Text(preset.label)
                        }
                        .tag(preset.rawValue)
                    }
                }

                Picker("视频网格密度", selection: $settings.cardDensityRaw) {
                    ForEach(CardDensity.allCases) { density in
                        Text(density.label).tag(density.rawValue)
                    }
                }
            }

            Section("浏览与播放偏好") {
                Toggle("点击视频卡片先进入详情页", isOn: $settings.tapCardOpensDetail)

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

                Picker("RTX AI 画质增强", selection: $settings.rifeEnhanceModeRaw) {
                    ForEach(EnhanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Picker("NVENC 推流码率", selection: $settings.rifeBitrateMbps) {
                    Text("10 Mbps").tag(10)
                    Text("16 Mbps (推荐)").tag(16)
                    Text("24 Mbps").tag(24)
                    Text("35 Mbps").tag(35)
                }
            }

            Section("连接测试与缓存") {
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

                Button(role: .destructive) {
                    ImageCacheManager.shared.clearAll()
                    cacheClearedNotice = true
                } label: {
                    HStack {
                        Text("清除本地封面图片缓存")
                        Spacer()
                        if cacheClearedNotice {
                            Text("已清除")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            Section("关于 StashFlow") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.6.1 (iPadOS 16+)")
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("设置")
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
                let vfxTag = (h.nvvfxAvailable == true) ? " | RTX VFX 就绪" : ""
                return "✓ 已连接网关 | \(h.gpu) | RIFE \(ver) \(h.rifeLoaded ? "就绪" : "未加载")\(vfxTag)"
            } catch {
                return "✗ 连接失败: \(error.localizedDescription)"
            }
        }()

        stashCheckResult = await stashTask
        gatewayCheckResult = await gwTask
        isTesting = false
    }
}
