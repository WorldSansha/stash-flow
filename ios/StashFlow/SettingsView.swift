import SwiftUI

struct SettingsView: View {
    var isModal: Bool = true

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State private var cacheClearedNotice: Bool = false
    @State private var showingWeb = false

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
            ServersSection()
            PrivacyLockSection()

            if settings.activeServer.normalized.validAddresses, let home = URL(string: settings.normalizedStashURL + "/") {
                Section {
                    Button { showingWeb = true } label: {
                        Label("打开 Stash 网页", systemImage: "globe")
                    }
                    .fullScreenCover(isPresented: $showingWeb, onDismiss: {
                        settings.mediaRevision += 1
                    }) {
                        StashWebView(home: home)
                    }
                } footer: {
                    Text("可使用当前服务器的插件和管理页。如需登录，请在网页内登录，关闭窗口后不保留登录状态。")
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
                DisclosureGroup("全屏手势与后台播放") {
                    Text("轻点显示控制栏。双击中间播放或暂停，双击左右两侧后退或快进，横向拖动定位。")
                    Text("左侧上下滑调亮度，右侧调音量。原画播放时长按可临时加速至 2 倍。双指缩放后可拖动画面。")
                    Text("离开应用或拔出耳机后，点播放继续。关闭隐私锁后，可在全屏原画的设置中手动开启画中画。")
                }
                Toggle("首页推荐自动静音预览", isOn: $settings.spotlightPreviewEnabled)
                Toggle("点击视频卡片先进入详情页", isOn: $settings.tapCardOpensDetail)
            }

            Section {
                Picker("NV 补帧", selection: $settings.defaultPlaybackModeRaw) {
                    ForEach(PlaybackMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Picker("补帧画质", selection: $settings.frameGenQualityRaw) {
                    Text("流畅 (性能优先)").tag(FrameGenQuality.low.rawValue)
                    Text("均衡 (推荐)").tag(FrameGenQuality.medium.rawValue)
                    Text("极致 (画质优先)").tag(FrameGenQuality.high.rawValue)
                }

                Picker("RTX 画质增强", selection: $settings.rifeEnhanceModeRaw) {
                    ForEach(EnhanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Picker("RTX 超分档位", selection: $settings.rtxVsrQuality) {
                    Text("自动分档 (4K60→Q4 / 4K120→Q3)").tag(0)
                    Text("Q4 极致 (Ultra)").tag(4)
                    Text("Q3 高清 (High)").tag(3)
                    Text("Q2 流畅 (Medium)").tag(2)
                }

                Picker("时序 AI 去噪", selection: $settings.rtxTemporalDenoiseModeRaw) {
                    ForEach(TemporalDenoiseMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Toggle("RTX TrueHDR (SDR → HDR10)", isOn: $settings.rtxTrueHDR)

                if settings.rtxTrueHDR {
                    Picker("TrueHDR 峰值亮度", selection: $settings.rtxTrueHDRLuminance) {
                        Text("650 nits (标准 OLED)").tag(650)
                        Text("1000 nits (XDR 推荐)").tag(1000)
                        Text("1600 nits (XDR 峰值)").tag(1600)
                    }

                    Picker("TrueHDR 对比度", selection: $settings.rtxTrueHDRContrast) {
                        Text("柔和 (85)").tag(85)
                        Text("标准 (100)").tag(100)
                        Text("增强 (120)").tag(120)
                    }

                    Picker("TrueHDR 饱和度", selection: $settings.rtxTrueHDRSaturation) {
                        Text("自然 (85)").tag(85)
                        Text("标准 (100)").tag(100)
                        Text("鲜艳 (120)").tag(120)
                    }

                    Toggle("TrueHDR AI 去色带", isOn: $settings.rtxTrueHDRDebanding)
                }

                Picker("AI 反交错", selection: $settings.rtxDeinterlaceModeRaw) {
                    ForEach(DeinterlaceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Picker("输出分辨率上限", selection: $settings.rifeMaxHeight) {
                    Text("屏幕点对点 (\(DisplayNativeMetrics.resolutionLabel))").tag(-1)
                    Text("720p").tag(720)
                    Text("1080p (推荐)").tag(1080)
                    Text("1440p").tag(1440)
                    Text("4K / 原画上限").tag(0)
                }

                Picker("NVENC 推流码率", selection: $settings.rifeBitrateMbps) {
                    Text("10 Mbps").tag(10)
                    Text("16 Mbps (推荐)").tag(16)
                    Text("24 Mbps").tag(24)
                    Text("35 Mbps").tag(35)
                }
            } header: {
                Text("播放画质")
            } footer: {
                Text("与播放器同步。两项都关闭时直连原画。单独开启 RTX 会保留原帧率，达到分辨率上限后只去噪。")
            }

            Section("连接测试与缓存") {
                if !settings.profilesUnavailable {
                    ServerConnectionTest(profile: settings.activeServer.normalized)
                }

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

            WirelessDebugSection(gateway: settings.normalizedGatewayURL)

            Section("关于 StashFlow") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                        .foregroundColor(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(SFTheme.canvas)
        .navigationTitle("设置")
    }
}

private struct WirelessDebugSection: View {
    let gateway: String
    @ObservedObject private var debug = WirelessDebug.shared
    @State private var markedAt: Date?

    var body: some View {
        let target = WirelessDebug.destination(gateway)
        Section {
            Toggle(isOn: Binding(
                get: { debug.endpoint != nil },
                set: { enabled in
                    markedAt = nil
                    if enabled { debug.enable(gateway: gateway) } else { debug.disable() }
                }
            )) {
                Label("无线调试", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(target == nil && debug.endpoint == nil)
            .accessibilityIdentifier("debug.wireless")
            if debug.endpoint != nil {
                Text(debug.status).font(.footnote).monospacedDigit()
                Button {
                    WirelessDebug.record(.action, values: ["action": 1])
                    markedAt = Date()
                } label: {
                    HStack {
                        Label("标记问题发生时间", systemImage: "flag")
                        Spacer()
                        if let markedAt {
                            Text(markedAt, style: .time).foregroundColor(SFTheme.muted)
                        }
                    }
                }
            }
        } footer: {
            if let host = target?.host {
                Text("仅本次运行有效。开启后向 \(host) 发送页面切换、播放、网络和性能数据，不含标题、网址或密钥。进入后台或锁定时暂停。")
            } else {
                Text("请先在当前服务器中填写补帧网关的局域网 IPv4 地址和端口。")
            }
        }
    }
}

struct ServerConnectionTest: View {
    let profile: ServerProfile
    @State private var request: ServerProfile?
    @State private var stashResult: String?
    @State private var gatewayResult: String?

    var body: some View {
        Button {
            stashResult = nil
            gatewayResult = nil
            request = request == nil ? profile : nil
        } label: {
            HStack {
                Text(request != nil ? "取消检测" : (profile.gatewayURL.isEmpty ? "测试 Stash 连接" : "测试 Stash 与补帧网关连接"))
                Spacer()
                if request != nil { ProgressView() }
            }
        }
        .disabled(!profile.validAddresses)
        .onChange(of: profile) { _ in
            request = nil
            stashResult = nil
            gatewayResult = nil
        }
        .task(id: request) {
            guard let snapshot = request else { return }
            async let gateway: Void = checkGateway(snapshot)
            do {
                let stats = try await StashAPI().fetchStats(baseURL: snapshot.stashURL, apiKey: snapshot.apiKey)
                if !Task.isCancelled { stashResult = "✓ 已连接 Stash，共 \(stats.sceneCount) 个视频" }
            } catch StashAPIError.httpError(let status, _) {
                if !Task.isCancelled { stashResult = "Stash 连接失败（HTTP \(status)），请检查地址和 API Key。" }
            } catch {
                if !Task.isCancelled { stashResult = "无法连接 Stash，请检查网络和服务器配置。" }
            }
            await gateway
            if !Task.isCancelled { request = nil }
        }
        if let stashResult {
            Text(stashResult).font(.caption).foregroundColor(stashResult.hasPrefix("✓") ? SFTheme.success : SFTheme.gold)
        }
        if let gatewayResult {
            Text(gatewayResult).font(.caption).foregroundColor(gatewayResult.hasPrefix("✓") ? SFTheme.success : SFTheme.gold)
        }
    }

    private func checkGateway(_ snapshot: ServerProfile) async {
        guard !snapshot.gatewayURL.isEmpty else { return }
        do {
            let health = try await RifeGatewayClient().fetchHealth(baseURL: snapshot.gatewayURL)
            guard !Task.isCancelled else { return }
            guard health.ok && health.cudaAvailable else {
                let detail = !health.ok ? "健康检查失败" : "CUDA 不可用"
                gatewayResult = "已连接网关，\(detail)。"
                return
            }
            let nvfg = health.nvfgAvailable == true ? "✓ 已连接网关 · NV 均衡就绪" : "已连接网关 · NV 均衡不可用"
            let vfx = health.nvvfxAvailable == true ? " · RTX VFX 就绪" : ""
            gatewayResult = nvfg + vfx
        } catch {
            if !Task.isCancelled { gatewayResult = "无法连接补帧网关，请检查网关地址和运行状态。" }
        }
    }
}
