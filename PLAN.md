# StashFlow 实施计划：开源 RIFE 实时补帧网关 + 极简原生 iPadOS 16 Stash 客户端

## 目标与设计原则
* **100% 开源、零商业依赖**：彻底弃用 SVP，不依赖任何付费或闭源组件。
* **算力统一在 Windows 电脑端**：利用支持 CUDA 和 NVENC 的 NVIDIA 显卡 跑开源 **RIFE (CUDA FP16)** 实时补帧 + **FFmpeg (`h264_nvenc`)** 硬编推流；手机继续直连 Stash 原画（走手机自带 MEMC），iPad 只负责低功耗硬解播放。
* **极简原生 iPadOS 16+ SwiftUI App**：零第三方重依赖，严格兼容 iOS/iPadOS 16.0+，配合 **GitHub Actions** 在云端免费编译未签名 `.ipa`，直接用 **巨魔商店（TrollStore）** 永久安装。

---

## 系统架构

```mermaid
flowchart LR
    WD["媒体存储"] -->|挂载| PC
    subgraph PC["Windows 补帧主机"]
        ST["Stash Server :9999\n(媒体库 / GraphQL / 原画流)"]
        GW["StashFlow RIFE 网关 :9905\n(FFmpeg 解码 -> RIFE FP16 -> NVENC HLS)"]
        ST -->|本地 HTTP 流| GW
    end
    ST -->|原画直连| PH["手机 (自带硬件 MEMC)"]
    ST -->|GraphQL 逛库 / 可选原画直连| IPAD["iPad\n(StashFlow 极简 SwiftUI App)"]
    GW -->|60fps / 120fps HLS 流| IPAD
```

---

## 项目目录规划

项目目录如下。

```text
stash-flow/
├── server/                         # Windows 端纯开源 RIFE 补帧转流网关
│   ├── venv/                       # 独立 Python 3.10 虚拟环境（不污染系统）
│   ├── main.py                     # FastAPI 服务：会话管理、Seek 重起流、HLS 分发
│   ├── interpolator.py             # RIFE v4 FP16 CUDA 推理 + 场景切换检测 + 双缓冲队列
│   ├── pipeline.py                 # FFmpeg 解码/音画同步/h264_nvenc HLS 推流管线
│   ├── rife/                       # 开源 Practical-RIFE 模型定义与权重 (MIT)
│   ├── requirements.txt
│   └── start_server.ps1            # 一键启动脚本（含端口 9905 防火墙提示）
├── ios/                            # 极简原生 SwiftUI iPadOS 16+ 客户端
│   ├── project.yml                 # XcodeGen 配置（最低 iOS 16.0，零第三方包）
│   └── StashFlow/
│       ├── StashFlowApp.swift      # 应用入口与配置持久化
│       ├── Models.swift            # Stash Scene / Tag / 网关会话数据模型
│       ├── StashAPI.swift          # Stash GraphQL 客户端（分页、搜索、筛选）
│       ├── RifeGatewayClient.swift # 对接电脑 :9905 网关（起流 / Seek / 停止）
│       ├── LibraryView.swift       # iPad 自适应多列瀑布流 + 搜索 + 排序
│       ├── PlayerView.swift        # 原生 AVPlayer + 自定义真实进度条 + 帧率切换
│       ├── SettingsView.swift      # 配置 Stash 地址 / API Key / RIFE 网关地址
│       └── Info.plist              # 允许局域网 HTTP (ATS) 与横竖屏
└── .github/
    └── workflows/
        └── build-ipa.yml           # 免费 GitHub Actions 自动编译未签名 StashFlow.ipa
```

---

## 第一阶段：Windows 端纯开源 RIFE 补帧网关（`server/`）

1. **环境与模型**
   * 在 `server/venv` 中安装 `fastapi`、`uvicorn`、`torch` (CUDA 12.x)、`numpy`。
   * 集成开源 **RIFE v4.16-lite / v4.25-lite** 模型权重。
2. **补帧推流管线**
   * **视频探针**：调用本机 `ffprobe` 读取 Stash 原视频时长、分辨率和原始帧率。
   * **解码输入**：`FFmpeg` 从 `-ss <start_sec>` 拉取 `http://127.0.0.1:9999/scene/{id}/stream` 并解码输出原始帧（支持默认上限 `1080p` 自适应缩放，保证高码率 4K 片源也能实时不卡顿）。
   * **GPU 实时插帧**：PyTorch CUDA FP16 异步管线执行 `2x`（如 24/30→48/60fps）或 `4x`（96/120fps）插帧，内置轻量像素差阈值做**场景切换检测**（镜头突变时直接复制原帧，避免果冻撕裂）。
   * **硬编输出 HLS**：`FFmpeg` 使用 `h264_nvenc`（低延迟预设 `p4/ll`，默认 `16 Mbps`）混合同期音频输出 `1.5s` 分片的 HLS (`.m3u8` + `.ts`)，供 iPad 原生 `AVPlayer` 秒开硬解。
3. **API 与资源回收**
   * `POST /api/sessions`：传入 `{ scene_id, start_sec, multiplier, max_height, bitrate_mbps }`，自动结束旧会话、清理临时分片并启动新推流，返回 `hls_url` 及视频元信息。
   * `DELETE /api/sessions/{session_id}`：退出播放时立即停掉进程释放 显存。
   * `GET /test`：内置一个极简网页播放器，第一阶段完成即可直接用 iPad 浏览器实测补帧效果。

---

## 第二阶段：iPad 极简原生 SwiftUI 客户端（`ios/`，iPadOS 16.0+）

1. **严格 iOS 16.0 兼容性**
   * 只用系统内置框架（`SwiftUI`、`AVKit`、`AVFoundation`、`Combine`），不引入任何需要 iOS 17/18 的 API（使用 `ObservableObject`、`NavigationStack`、经典 `onChange(of:)`）。
2. **核心交互体验**
   * **浏览页（`LibraryView`）**：iPad 自适应网格显示封面、时长、原画分辨率/帧率角标；支持关键词搜索、按最新/评分/时长排序、下拉刷新与滚动分页加载。
   * **播放页（`PlayerView`）**：
     * 顶部/底部极简浮层：返回、标题、模式切换胶囊（**原画直连 / RIFE 2x / RIFE 4x**）。
     * **自定义全局进度条**：显示视频真实总时长 `duration`；在原画模式下直接本地 `seek`，在 RIFE 模式下松手瞬间请求电脑网关从新时间戳重新起流，并自动衔接进度。
     * 退出播放页时自动发送 `DELETE` 请求释放电脑端 GPU。
3. **巨魔商店（TrollStore）无 Mac 自动编译**
   * 通过 `.github/workflows/build-ipa.yml` 在免费 `macos-latest` 环境下运行 `xcodegen` + `xcodebuild`（禁用签名），自动打包生成 `StashFlow.ipa` 作为 Artifact 下载，直接用巨魔商店安装。

---

## 验证计划

1. **电脑端网关实测**：
   * 在本机启动 `server/`，调用 Stash (`:9999`) 里的一条真实视频测试 RIFE 2x / 4x 实时推理帧率、起播耗时、Seek 重起流耗时和显存回收。
   * 先用 iPad 浏览器打开 `http://192.168.1.50:9905/test` 验证真实观感与流畅度。
2. **iPad 客户端编译与真机验证**：
   * 你将项目推送到自己的 GitHub 仓库触发 Actions，下载 `StashFlow.ipa` 装入巨魔商店；
   * 在 iPad 上验证 Stash 列表加载、原画/RIFE 一键切换、拖动进度条续播和退出释放 GPU。
