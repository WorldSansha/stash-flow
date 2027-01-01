# StashFlow

Windows 端纯开源 **RIFE CUDA FP16 + FFmpeg NVENC** 实时补帧网关，配合 **iPadOS 16.0+ 原生 SwiftUI 客户端**（GitHub Actions 自动打包未签名 IPA，供巨魔商店 TrollStore 永久安装）。

## 目录结构

- `server/`：Windows RIFE v4.6 CUDA FP16 + `h264_nvenc` HLS 实时补帧网关（默认端口 `9905`）
- `ios/`：极简原生 SwiftUI 客户端（`iOS 16.0+`，零第三方依赖）
- `.github/workflows/build-ipa.yml`：免费 GitHub Actions 云端编译未签名 `StashFlow.ipa`

## 第一阶段：启动 Windows 补帧网关

1. 确认本机已安装 Python 3.10+、FFmpeg（含 `h264_nvenc`）以及 Stash（运行在 `:9999`）。
2. 从仓库根目录启动网关。
   ```powershell
   Set-Location .\server
   .\start_server.ps1
   ```
3. 在浏览器或 iPad Safari 打开 `http://<你的电脑局域网IP>:9905/test` 即可直接测试实时补帧。
4. 若局域网设备无法访问 `:9905`，请在管理员 PowerShell 放行防火墙：
   ```powershell
   New-NetFirewallRule -DisplayName "StashFlow RIFE 9905" -Direction Inbound -Protocol TCP -LocalPort 9905 -Action Allow
   ```

## 第二阶段：编译安装 iPad 客户端（巨魔商店 TrollStore）

1. 将本仓库推送到 GitHub（`main` 或 `master` 分支）。
2. 在 GitHub 仓库的 **Actions** 页面查看 `Build Unsigned StashFlow IPA` 工作流。
3. 运行完成后下载产物 `StashFlow-ipa` 中的 `StashFlow.ipa`，用 iPad 巨魔商店安装即可。
4. 首次打开 App，在「设置 → Stash 服务器」编辑默认服务器。填写自己的 Stash 地址和所需的 API Key。如果使用补帧，再填写网关地址。以局域网主机 `192.168.1.50` 为例，两项地址分别为 `http://192.168.1.50:9999` 和 `http://192.168.1.50:9905`。
