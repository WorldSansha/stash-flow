from __future__ import annotations

import gc
import os
import re
import shutil
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Literal

import torch
from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, Response
from pydantic import BaseModel, Field

from nvvfx_deinterlace import DeinterlaceMode, is_deinterlace_available
from nvvfx_denoise import TemporalDenoiseMode, is_temporal_denoise_available
from nvvfx_enhancer import EnhanceMode, is_nvvfx_available
from nvvfx_framegen import NV_BALANCED, InterpEngineMode, is_framegen_available
from nvvfx_hdr import is_truehdr_available
from pipeline import ProbeError, TranscodeSession, WarmEngineBundle, probe_video, rewrite_to_local_stash
from rife.lite422 import MotionEngine
from stash_proxy import StashProxyRuntime
from wireless_debug import router as debug_router

SERVER_DIR = Path(__file__).resolve().parent
HLS_ROOT = SERVER_DIR / "hls_cache"
STASH_LOCAL_URL = os.environ.get("STASH_LOCAL_URL", "http://127.0.0.1:9999").rstrip("/")

session_lock = threading.Lock()
active_session: TranscodeSession | None = None
last_probe_error: dict | None = None


def _stop_active_session_locked(*, keep_warm: bool = False) -> WarmEngineBundle | None:
    global active_session
    if active_session is not None:
        old = active_session
        active_session = None
        if keep_warm:
            bundle = old.stop_and_extract_warm(cleanup_dir=True)
            del old
            return bundle
        old.stop(cleanup_dir=True)
        del old
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.synchronize()
            torch.cuda.empty_cache()
    return None


@asynccontextmanager
async def lifespan(_app: FastAPI):
    HLS_ROOT.mkdir(parents=True, exist_ok=True)
    # Clean leftover HLS directories from previous runs
    for child in HLS_ROOT.iterdir():
        if child.is_dir():
            shutil.rmtree(child, ignore_errors=True)
    stash_proxy.start_reaper()

    yield
    stash_proxy.stop_reaper()
    with session_lock:
        _stop_active_session_locked()


app = FastAPI(title="StashFlow Video Gateway", version="1.0.0", lifespan=lifespan)
app.include_router(debug_router)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


class StartSessionRequest(BaseModel):
    scene_id: str
    stream_url: str | None = None
    start_sec: float = Field(default=0.0, ge=0.0)
    multiplier: Literal[1, 2, 4] = 2
    max_height: int = Field(default=1080, ge=0)
    bitrate_mbps: int = Field(default=16, ge=2, le=80)
    scale: float | None = Field(default=None)
    enhance: EnhanceMode = "off"
    vsr_quality: int | None = Field(default=None)
    hdr: bool = False
    hdr_luminance: int = Field(default=1000, ge=400, le=2000)
    hdr_contrast: int = Field(default=100, ge=0, le=200)
    hdr_saturation: int = Field(default=100, ge=0, le=200)
    hdr_debanding: bool = True
    deinterlace: DeinterlaceMode = "off"
    temporal_denoise: TemporalDenoiseMode = "off"
    # Old clients send a saved engine on every start and seek. Playback has a
    # single engine, so accept those values without forwarding the preference.
    interp_engine: InterpEngineMode = Field(
        default=NV_BALANCED, description="兼容旧版客户端的引擎选项。2× 和 4× 固定使用 NV 均衡。"
    )
    auto_dedup: bool = True


@app.get("/health")
def health():
    cuda_available = torch.cuda.is_available()
    session = active_session
    return {
        "ok": True,
        "cuda_available": cuda_available,
        # Older clients require both keys. Report only the backend, with memory undisclosed.
        "gpu": "CUDA" if cuda_available else "CPU",
        "vram_mb": 0,
        "rife_loaded": False,
        "rife_version": None,
        "interp_engine": NV_BALANCED,
        "nvvfx_available": is_nvvfx_available(),
        "nvfg_available": is_framegen_available(),
        "truehdr_available": is_truehdr_available(),
        "deinterlace_available": is_deinterlace_available(),
        "temporal_denoise_available": is_temporal_denoise_available(),
        "last_probe_error": last_probe_error,
        "active_session": session.telemetry() if session else None,
    }


@app.post("/api/sessions")
def start_session(req: StartSessionRequest, request: Request):
    global active_session, last_probe_error
    # The iOS start request times out after 30s, including probe and setup.
    deadline = time.perf_counter() + 25.0
    if (
        req.multiplier == 1
        and req.enhance == "off"
        and not req.hdr
        and req.deinterlace == "off"
        and req.temporal_denoise == "off"
    ):
        raise HTTPException(status_code=422, detail="关闭补帧时请选择 RTX 画质增强、TrueHDR、时序去噪或反交错，或直接播放原片")
    if req.enhance != "off" and not is_nvvfx_available():
        raise HTTPException(status_code=503, detail="RTX 画质增强不可用，请检查网关的 NVIDIA Video Effects SDK")
    if req.hdr and not is_truehdr_available():
        raise HTTPException(status_code=503, detail="RTX TrueHDR 不可用，请检查网关的 VFX SDK 1.3+")
    if req.deinterlace == "on" and not is_deinterlace_available():
        raise HTTPException(status_code=503, detail="AI 反交错不可用，请检查网关的 VFX SDK 1.3+")
    if req.temporal_denoise != "off" and not is_temporal_denoise_available():
        raise HTTPException(status_code=503, detail="时序 AI 去噪不可用，请检查网关的 VFX SDK 1.3+")
    if req.multiplier > 1 and not is_framegen_available():
        raise HTTPException(status_code=503, detail="NV 均衡补帧不可用，请检查网关的 CUDA 和 VFX SDK 1.3+")

    raw_url = req.stream_url or f"{STASH_LOCAL_URL}/scene/{req.scene_id}/stream"
    local_url = rewrite_to_local_stash(raw_url, STASH_LOCAL_URL)

    try:
        info = probe_video(local_url)
    except ProbeError as exc:
        last_probe_error = {"time": int(time.time()), "detail": str(exc)}
        raise HTTPException(status_code=502, detail=str(exc)) from None
    except (KeyError, ValueError, TypeError, AttributeError):
        detail = "FFprobe 返回的媒体信息格式异常"
        last_probe_error = {"time": int(time.time()), "detail": detail}
        raise HTTPException(status_code=502, detail=detail) from None

    clamped_start = min(req.start_sec, max(0.0, info.duration - 1.0)) if info.duration > 1.0 else 0.0

    with session_lock:
        warm_bundle = _stop_active_session_locked(keep_warm=True)
        try:
            session = TranscodeSession(
                # Only supplies the CUDA device and dtype. No TensorRT engine is loaded.
                model=MotionEngine(),
                stream_url=local_url,
                hls_root=HLS_ROOT,
                video_info=info,
                start_sec=clamped_start,
                multiplier=req.multiplier,
                max_height=req.max_height,
                bitrate_mbps=req.bitrate_mbps,
                enhance=req.enhance,
                auto_dedup=req.auto_dedup,
                warm_bundle=warm_bundle,
                vsr_quality=req.vsr_quality if req.vsr_quality in (1, 2, 3, 4, 21, 23) else None,
                hdr=req.hdr,
                hdr_luminance=req.hdr_luminance,
                hdr_contrast=req.hdr_contrast,
                hdr_saturation=req.hdr_saturation,
                hdr_debanding=req.hdr_debanding,
                deinterlace=req.deinterlace,
                temporal_denoise=req.temporal_denoise,
            )
            session.start()
        except (RuntimeError, ValueError, OSError) as exc:
            # Only surface SDK identifiers and status codes, never the media URL.
            detail = "NV 均衡补帧初始化失败" if req.multiplier > 1 else "RTX 视频处理初始化失败"
            if isinstance(exc, torch.cuda.OutOfMemoryError):
                detail = "可用显存不足，无法启动视频处理"
            elif re.fullmatch(r"Nv(?:VFX|CVImage)_\w+(?:\([\w=]+\))? failed: -?\d+", str(exc)):
                detail = f"{detail}（{info.width}×{info.height}） {exc}"
            elif isinstance(exc, OSError):
                detail = "无法启动视频处理，请检查网关的 FFmpeg 和缓存目录"
            raise HTTPException(status_code=503, detail=detail) from exc
        active_session = session

    try:
        # Return the session ID once the encoder works. The manifest request
        # below waits for the rest of the buffer outside the iOS POST timeout.
        session.wait_until_ready(timeout_sec=max(0.0, deadline - time.perf_counter()), min_segments=1)
    except Exception as exc:
        with session_lock:
            if active_session is session:
                _stop_active_session_locked()
        raise HTTPException(status_code=500, detail=f"Transcode failed to start: {exc}")

    base_url = str(request.base_url).rstrip("/")
    return {
        "session_id": session.session_id,
        "hls_url": f"{base_url}/hls/{session.session_id}/index.m3u8",
        "duration": info.duration,
        "src_width": info.width,
        "src_height": info.height,
        "out_width": session.out_w,
        "out_height": session.out_h,
        "src_fps": info.fps,
        "effective_src_fps": round(session.effective_src_fps, 4),
        "duplicate_cadence": session.cadence.pattern,
        "out_fps": session.out_fps,
        "flow_scale": session.flow_scale,
        "rife_version": session.rife_version,
        "interp_engine": session.interp_engine,
        "start_sec": clamped_start,
        "multiplier": req.multiplier,
        "enhance": session.enhance,
        "enhance_label": session.enhance_label,
        "hdr10": session.hdr10,
        "deinterlaced": session.deinterlaced,
        "temporal_denoised": session.temporal_denoised,
    }


@app.get("/api/sessions/{session_id}")
def get_session(session_id: str):
    if active_session is None or active_session.session_id != session_id:
        raise HTTPException(status_code=404, detail="Session not found")
    return active_session.telemetry()


@app.delete("/api/sessions/{session_id}")
def delete_session(session_id: str):
    global active_session
    with session_lock:
        if active_session is not None and active_session.session_id == session_id:
            _stop_active_session_locked()
            return {"stopped": True, "session_id": session_id}
    return {"stopped": False, "session_id": session_id}


@app.get("/hls/{session_id}/{filename}")
def serve_hls(session_id: str, filename: str):
    if "/" in filename or "\\" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="Invalid filename")
    target = HLS_ROOT / session_id / filename
    if filename == "index.m3u8":
        session = active_session
        if session is None or session.session_id != session_id:
            raise HTTPException(status_code=404, detail="Session not found")
        # Publish two 1.5s segments together (or a completed short tail),
        # starting at the requested seek position rather than the live edge.
        try:
            manifest = session.wait_until_ready(timeout_sec=20.0, min_segments=2)
        except FileNotFoundError:
            raise HTTPException(status_code=404, detail="Playlist not found")
        except (TimeoutError, RuntimeError) as exc:
            raise HTTPException(status_code=503, detail=str(exc))
        return Response(
            manifest.replace("#EXTM3U\n", "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0\n", 1),
            media_type="application/vnd.apple.mpegurl",
            headers={"Cache-Control": "no-store, no-cache, must-revalidate"},
        )
    if not target.exists():
        raise HTTPException(status_code=404, detail="Segment not found")
    if filename.endswith(".ts"):
        return FileResponse(target, media_type="video/MP2T")
    if filename.endswith((".m4s", ".mp4")):
        return FileResponse(target, media_type="video/mp4")
    return FileResponse(target)


@app.get("/test", response_class=HTMLResponse)
def test_player():
    return """<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>StashFlow NV 均衡实时补帧测试台</title>
  <script src="https://cdn.jsdelivr.net/npm/hls.js@1"></script>
  <style>
    body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0f1115; color: #f1f5f9; }
    .wrap { max-width: 980px; margin: 20px auto; padding: 0 16px; }
    .bar { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-bottom: 14px; }
    input, select, button { padding: 8px 12px; border-radius: 8px; border: 1px solid #334155; background: #1e293b; color: #f8fafc; font-size: 14px; }
    button { background: #2563eb; border-color: #2563eb; cursor: pointer; font-weight: 600; }
    button.stop { background: #dc2626; border-color: #dc2626; }
    video { width: 100%; border-radius: 12px; background: #000; max-height: 70vh; }
    .meta { margin-top: 10px; font-size: 13px; color: #94a3b8; line-height: 1.6; }
  </style>
</head>
<body>
<div class="wrap">
  <h2>StashFlow NV 均衡实时补帧测试台</h2>
  <div class="bar">
    <label>Scene ID <input id="sceneId" required style="width:90px" /></label>
    <label>起播秒数 <input id="startSec" type="number" value="0" min="0" style="width:80px" /></label>
    <label>NV 均衡补帧
      <select id="mult">
        <option value="1">关闭（仅 RTX）</option>
        <option value="2" selected>2x</option>
        <option value="4">4x</option>
      </select>
    </label>
    <label>上限
      <select id="maxH">
        <option value="720">720p</option>
        <option value="1080" selected>1080p</option>
        <option value="0">原画分辨率</option>
      </select>
    </label>
    <label><input id="autoDedup" type="checkbox" checked /> 补帧前自动识别重复帧</label>
    <label>RTX 增强
      <select id="enhance">
        <option value="off" selected>关闭</option>
        <option value="denoise">RTX AI 去噪</option>
        <option value="denoise_strong">RTX AI 强力去噪</option>
        <option value="superres">RTX AI 超分+去噪</option>
      </select>
    </label>
    <button onclick="startStream()">启动播放</button>
    <button class="stop" onclick="stopStream()">停止并释放 GPU</button>
  </div>
  <video id="video" controls playsinline autoplay></video>
  <div class="meta" id="status">等待启动...</div>
</div>
<script>
let currentSessionId = null;
let hls = null;
let pollTimer = null;

async function startStream() {
  const sceneId = document.getElementById('sceneId').value.trim();
  const startSec = Number(document.getElementById('startSec').value) || 0;
  const multiplier = Number(document.getElementById('mult').value);
  const maxHeight = Number(document.getElementById('maxH').value);
  const enhance = document.getElementById('enhance').value;
  const auto_dedup = document.getElementById('autoDedup').checked;
  const statusEl = document.getElementById('status');
  if (!sceneId) {
    statusEl.textContent = '请先填写 Scene ID';
    return;
  }
  statusEl.textContent = '正在启动播放...';

  const res = await fetch('/api/sessions', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ scene_id: sceneId, start_sec: startSec, multiplier, max_height: maxHeight, enhance, auto_dedup })
  });
  const data = await res.json();
  if (!res.ok) {
    statusEl.textContent = '启动失败: ' + (data.detail || JSON.stringify(data));
    return;
  }
  currentSessionId = data.session_id;
  const video = document.getElementById('video');
  if (hls) { hls.destroy(); hls = null; }
  if (video.canPlayType('application/vnd.apple.mpegurl')) {
    video.src = data.hls_url;
    video.play().catch(() => {});
  } else if (window.Hls && Hls.isSupported()) {
    hls = new Hls({ lowLatencyMode: true });
    hls.loadSource(data.hls_url);
    hls.attachMedia(video);
    hls.on(Hls.Events.MANIFEST_PARSED, () => video.play().catch(() => {}));
  }
  if (pollTimer) clearInterval(pollTimer);
  pollTimer = setInterval(async () => {
    if (!currentSessionId) return;
    const r = await fetch('/api/sessions/' + currentSessionId);
    if (!r.ok) return;
    const t = await r.json();
    const engine = t.interp_engine === 'nvfg_med' ? ` | NV 均衡 ${t.multiplier}×` : '';
    const fxTag = engine + (t.enhance_label ? ` | ${t.enhance_label}` : '');
    const source = t.duplicate_cadence !== 'none'
      ? `标称 ${t.src_fps} → 有效 ${t.effective_src_fps} fps（${t.duplicate_cadence}）`
      : `片源 ${t.src_fps} fps`;
    statusEl.textContent = `Session ${t.session_id} | 状态: ${t.status}${fxTag} | ${source} | 输出: ${t.out_width}x${t.out_height} @ ${t.out_fps}fps | 实时推流速度: ${t.avg_out_fps} fps | 已处理输入帧: ${t.frames_in} (切镜跳过: ${t.cuts_skipped}, 重复帧跳过: ${t.dups_skipped})`;
  }, 1000);
}

async function stopStream() {
  if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
  if (hls) { hls.destroy(); hls = null; }
  const video = document.getElementById('video');
  video.removeAttribute('src');
  video.load();
  if (currentSessionId) {
    await fetch('/api/sessions/' + currentSessionId, { method: 'DELETE' });
    document.getElementById('status').textContent = '已停止并释放 GPU 显存';
    currentSessionId = null;
  }
}
</script>
</body>
</html>"""


def _get_active_session() -> TranscodeSession | None:
    return active_session


def _set_active_session(session: TranscodeSession | None) -> None:
    global active_session
    active_session = session


stash_proxy = StashProxyRuntime(
    stash_local_url=STASH_LOCAL_URL,
    hls_root=HLS_ROOT,
    session_lock=session_lock,
    get_active_session=_get_active_session,
    set_active_session=_set_active_session,
    stop_active_session_locked=_stop_active_session_locked,
)
# Mount after all gateway endpoints so /health, /api/*, /hls/*, and /test take precedence.
app.include_router(stash_proxy.build_router())
