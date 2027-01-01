# StashFlow

Windows 端 **RIFE CUDA FP16 + NVENC** 实时补帧网关，配合 **iPadOS 16.0+ 原生 SwiftUI 客户端**（可在 GitHub Actions 手动打包未签名 IPA，供巨魔商店 TrollStore 永久安装）。

## 目录结构

- `server/` 的所有补帧都使用 RIFE 4.22 Lite，默认端口为 `9905`。
- `ios/`：极简原生 SwiftUI 客户端（`iOS 16.0+`，零第三方依赖）
- `.github/workflows/build-ipa.yml` 用于手动构建未签名的 `StashFlow.ipa`。

## 第一阶段：启动 Windows 补帧网关

1. 确认本机已安装 Python 3.10+、FFmpeg（含 `h264_nvenc`）以及 Stash（运行在 `:9999`）。首次启用补帧前，先按下方步骤构建 4.22 Lite 引擎。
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

### 安装 RIFE 4.22 Lite 补帧引擎

Windows CUDA 网关的 2× 和 4× 补帧使用同一份 RIFE 4.22 Lite 引擎。联用 RTX 时，先增强每一张保留的输入帧，再按选择的倍率补帧。4× 在相邻原帧间分别估算 1/4、1/2、3/4 三个时刻。镜头切换时不混合两个场景。单开 RTX 不运行 RIFE，也不去重。

开 RIFE 时，网关默认在起播或跳转处抽样识别规律重复帧。对标称 47–61 fps 的固定帧率候选片源，识别每帧重复两次的 2:2 节奏。接近 60 fps 时还识别电影帧交替占两帧和三帧的 3:2 节奏，以及每 12 帧含 5 张原画的 12:5 节奏。标称 60 fps 的片源如果实际是 30、25 或 24 fps，开启 2× 后分别输出 60、50 或 48 fps。真 60 fps 仍输出 120 fps。剩余时长超过 5 秒时还会抽查后半段。静止、证据不足、两次抽样不一致或探测超时均保留原帧率。抽样无法覆盖整片，混合帧率、融合帧和不规则重复可能识别不准。

在网关测试页可以取消「补帧前自动识别重复帧」，或在 `POST /api/sessions` 中传 `"auto_dedup": false`，只对本次请求生效。会话返回的 `src_fps` 保留文件标称值，`effective_src_fps` 表示补帧依据的有效帧率，`duplicate_cadence` 为 `none`、`2:2`、`3:2` 或 `12:5`。会话状态中的 `frames_in` 统计保留的输入帧，`dups_skipped` 统计跳过的重复帧。

模型按画面比例在最长 1280、最短 720 像素的范围内估算运动，小画面不放大，竖屏按长边对齐。1920×1080 和 3840×2160 输出都使用 1280×720 的有效运动网格，最终以 FP32 坐标采样完整输出尺寸的画面。原尺寸 1080p 和 UHD 单开补帧时，8 位有限范围 BT.601 和 BT.709 片源可使用 NV12 快速输入。其他格式保留 FFmpeg 的 RGB 转换，处理速度可能降低。

从 [vs-mlrt 的模型发布页](https://github.com/AmusementClub/vs-mlrt/releases/tag/external-models) 下载 `rife_v4.22_lite.7z`，把其中 `rife_v2/rife_v4.22_lite.onnx` 解压到本地的 `server/rife/train_log/lite422/`。从仓库根目录运行以下命令。使用已安装 CUDA 版 PyTorch 和服务端依赖的 Python 3.10 环境。编译只需在目标机器上做一次。

```powershell
$python = '.\server\venv\Scripts\python.exe'
$model = '.\server\rife\train_log\lite422'
& $python -m pip install --no-deps --target "$model\runtime" tensorrt-cu12-bindings==10.4.0
& $python -m pip install --no-deps --target "$model\runtime" --index-url https://pypi.nvidia.com tensorrt-cu12-libs==10.4.0
& $python -m pip install --no-deps --target "$model\build" onnx==1.17.0 onnxruntime==1.20.1 protobuf==5.29.3
$previousPath = $env:PYTHONPATH
try {
    $env:PYTHONPATH = (Resolve-Path "$model\build").Path
    & $python -B .\server\rife\build_lite422.py "$model\rife_v4.22_lite.onnx"
} finally {
    $env:PYTHONPATH = $previousPath
}
```

构建脚本会核对模型校验值，验证 TensorRT 引擎并写入本地 `third422.plan`。安装后重启网关，检查 `/health` 的 `rife_loaded` 和 `rife_version`。引擎不可用时，补帧请求会明确报错，单开 RTX 仍可使用。播放期间查看 `active_session` 中的片源尺寸、输出尺寸、`multiplier`、`enhance_label`、`rife_version`、`flow_scale`、`nv12_decode` 和 `direct_nvenc`。`out_fps` 是目标播放帧率，`avg_out_fps` 是从第一张输入帧开始的累计生成速度。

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
