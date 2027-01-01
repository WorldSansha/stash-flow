# StashFlow

Windows 端纯开源 **RIFE CUDA FP16 + FFmpeg NVENC** 实时补帧网关，配合 **iPadOS 16.0+ 原生 SwiftUI 客户端**（可在 GitHub Actions 手动打包未签名 IPA，供巨魔商店 TrollStore 永久安装）。

## 目录结构

- `server/`：Windows RIFE v4.6 CUDA FP16 + `h264_nvenc` HLS 实时补帧网关（默认端口 `9905`）
- `ios/`：极简原生 SwiftUI 客户端（`iOS 16.0+`，零第三方依赖）
- `.github/workflows/build-ipa.yml` 用于手动构建未签名的 `StashFlow.ipa`。

## 第一阶段：启动 Windows 补帧网关

1. 确认本机已安装 Python 3.10+、FFmpeg（含 `h264_nvenc`）以及 Stash（运行在 `:9999`）。
2. 从仓库根目录启动网关。
   ```powershell
   Set-Location .\server
   .\start_server.ps1
   ```
3. 复制启动脚本显示的局域网测试地址，在浏览器中打开，填写媒体库中的 Scene ID 后测试补帧。默认端口为 `9905`，可通过脚本参数 `-Port` 指定其他端口。
4. 若局域网设备无法访问，请在管理员 PowerShell 中运行启动脚本提示的防火墙命令。使用默认端口时可运行以下命令。
   ```powershell
   New-NetFirewallRule -DisplayName "StashFlow RIFE 9905" -Direction Inbound -Protocol TCP -LocalPort 9905 -Action Allow
   ```

## 第二阶段：编译安装 iPad 客户端（巨魔商店 TrollStore）

1. 确认目标分支已包含要打包的代码。推送不会自动打包。
2. 在 GitHub 仓库的 **Actions** 页面选择 **Build Unsigned StashFlow IPA**，点击 **Run workflow**，选好分支后确认运行。
3. 运行完成后下载产物 `StashFlow-ipa` 中的 `StashFlow.ipa`，用 iPad 巨魔商店安装即可。
4. 首次打开 App，在「设置 → Stash 服务器」编辑默认服务器。填写自己的 Stash 地址和所需的 API Key。如果使用补帧，复制网关启动时显示的局域网地址，去掉末尾的 `/test` 后填入「RIFE 网关地址」。

## 无线调试

电脑启动新版网关后，在同一局域网的 iPad 上打开「设置 → 无线调试」。当前服务器的 RIFE 网关需使用私有 IPv4 地址和端口，不带路径。无需开启补帧。显示「已连接」表示网关已确认写入。出现问题后可点「标记问题发生时间」，再等发送计数增加。

开关默认关闭。进入后台或锁定时暂停，切换服务器或重启 App 后需重新开启。停发时丢弃未发送的数据。网关离线时仅在内存中保留有限数量的事件并重试。已写入电脑的日志会保留，单文件约 2 MiB，另保留两份旧文件。

在仓库根目录用 PowerShell 查看实时日志。

```powershell
Get-Content -LiteralPath .\server\debug_logs\events.jsonl -Tail 30 -Wait
```

每条记录包含随机会话号、构建号、设备时间 `time_ms` 和接收时间 `received_ms`（Unix 毫秒）。只收集预设事件和数值，不上传媒体内容、搜索词、地址、请求头或错误原文。HTTP 明文传输仅适合可信局域网。网关没有日志读取接口。

| 事件 | 数值含义 |
| --- | --- |
| `screen` | `SidebarDestination` 声明顺序，从 0 开始 |
| `action` | 1 手动标记，2 暂停，3 播放，4 关闭播放器 |
| `playback`、`seek` | 模式 0 本地，1 原画，2 或 4 补帧倍数。位置用毫秒表示 |
| `player_state`、`player_stats`、`player_error` | 状态 0 暂停，1 等待，2 播放。缓冲毫秒，最新 AVPlayer 日志的掉帧与停顿数，以及错误代码 |
| `request` | 操作 1 查询，2 写入，3 网关健康检查，4 启动，5 状态，6 停止。包含 HTTP 状态、网络错误代码、耗时 |
| `performance` | 每约 5 秒记录进程 CPU 占用（一个核心满载为 100%）、内存 MiB、主线程最大调度延迟 |
| `previous_exit` | 上次前台调试未正常结束，也可能是强制退出。分析闪退需配合系统报告和对应构建的 `StashFlow-dSYM` |
