from __future__ import annotations

import json
import logging
import os
import re
import shutil
import socket
import subprocess
import threading
import time
import uuid
from collections import OrderedDict, deque
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse, urlunparse

import torch

from frame_cadence import Cadence, detect_cadence
from interpolator import RifeInterpolator
from nvenc_direct import DirectEncoder
from nvvfx_deinterlace import (
    DeinterlaceMode,
    NvVfxDeinterlacer,
    is_deinterlace_available,
    supports_deinterlace_size,
)
from nvvfx_denoise import (
    NvVfxTemporalDenoiser,
    TemporalDenoiseMode,
    is_temporal_denoise_available,
    supports_temporal_denoise_size,
)
from nvvfx_enhancer import EnhanceMode, NvVfxEnhancer, plan_vfx_geometry
from nvvfx_framegen import NV_BALANCED, InterpEngineMode, NvVfxFrameGen, is_framegen_available
from nvvfx_hdr import NvVfxTrueHDR, is_truehdr_available
from rife.lite422 import Lite422, MotionEngine, motion_size
from rife.nv12_input import Nv12Input

_log = logging.getLogger(__name__)

_CACHE_LOCK = threading.Lock()
_PROBE_CACHE: OrderedDict[str, VideoInfo] = OrderedDict()
_CADENCE_CACHE: OrderedDict[tuple[str, float], Cadence] = OrderedDict()
_CACHE_MAX = 16


@dataclass
class WarmEngineBundle:
    """Reusable GPU engines preserved across seeks on the same video/geometry."""
    key: tuple
    stream: torch.cuda.Stream | None
    enhancer: NvVfxEnhancer | None
    nvfg: NvVfxFrameGen | None
    lite: Lite422 | None
    nv12_input: Nv12Input | None
    rtx_graph: bool
    truehdr: NvVfxTrueHDR | None = None
    deinterlacer: NvVfxDeinterlacer | None = None
    temporal_denoiser: NvVfxTemporalDenoiser | None = None

    def close(self) -> None:
        if self.lite is not None:
            self.lite.close()
        if self.nvfg is not None:
            self.nvfg.close()
        if self.nv12_input is not None:
            self.nv12_input.close()
        if self.enhancer is not None:
            self.enhancer.close()
        if self.truehdr is not None:
            self.truehdr.close()
        if self.deinterlacer is not None:
            self.deinterlacer.close()
        if self.temporal_denoiser is not None:
            self.temporal_denoiser.close()


@dataclass
class VideoInfo:
    duration: float
    width: int
    height: int
    fps: float
    has_audio: bool
    video_codec: str
    audio_codec: str | None
    nv12_matrix: str | None = None
    constant_rate: bool = True
    field_order: str | None = None

    @property
    def is_interlaced(self) -> bool:
        return self.field_order in ("tt", "bb", "tb", "bt")

    @property
    def is_bff(self) -> bool:
        return self.field_order in ("bb", "bt")


def _parse_rate(rate_str: str | None) -> float:
    if not rate_str or rate_str == "0/0":
        return 0.0
    if "/" in rate_str:
        num_s, den_s = rate_str.split("/", 1)
        try:
            num, den = float(num_s), float(den_s)
            return num / den if den > 0 else 0.0
        except ValueError:
            return 0.0
    try:
        return float(rate_str)
    except ValueError:
        return 0.0


class ProbeError(RuntimeError):
    """A public diagnostic. FFprobe stderr and URLs must stay local."""


def _probe_failure(stderr: str, code: int) -> str:
    status = re.search(r"(?:HTTP error|Server returned)\s+([45]\d\d)\b", stderr, re.I)
    if status:
        http = int(status.group(1))
        reason = {
            401: "媒体服务要求登录", 403: "媒体服务拒绝访问该片源",
            404: "媒体服务找不到这条视频流，请检查原文件是否仍然可用",
            416: "媒体服务不支持请求的文件范围",
            429: "媒体服务请求过多，请稍后再试",
        }.get(http, "媒体服务无法提供视频流")
        return f"FFprobe 读取片源失败（HTTP {http}），{reason}"
    message = stderr.lower()
    for key, reason in (
        ("moov atom not found", "缺少 MP4 索引，文件可能不完整"),
        ("invalid data found", "返回的数据无法解析为媒体文件"),
        ("no such file", "找不到原文件"),
        ("permission denied", "原文件不可读"),
        ("connection refused", "媒体服务拒绝连接"),
        ("timed out", "连接媒体服务超时"),
        ("connection reset", "媒体服务中断了连接"),
        ("end of file", "视频流提前结束"),
        ("input/output error", "读取媒体数据时发生输入输出错误"),
    ):
        if key in message:
            return f"FFprobe 读取片源失败，{reason}"
    return f"FFprobe 无法打开片源（退出码 {code}）"


def probe_video(stream_url: str) -> VideoInfo:
    use_cache = stream_url.startswith(("http://", "https://"))
    if use_cache:
        with _CACHE_LOCK:
            cached = _PROBE_CACHE.get(stream_url)
            if cached is not None:
                _PROBE_CACHE.move_to_end(stream_url)
                return cached
    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-print_format",
        "json",
        "-show_format",
        "-show_streams",
        stream_url,
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, encoding="utf-8", errors="replace", timeout=15)
    except subprocess.TimeoutExpired:
        raise ProbeError("FFprobe 读取片源超时（15 秒）") from None
    except OSError:
        raise ProbeError("无法启动 FFprobe，请检查网关的 FFmpeg 安装") from None
    if res.returncode != 0:
        raise ProbeError(_probe_failure(res.stderr, res.returncode))

    try:
        data = json.loads(res.stdout)
    except json.JSONDecodeError:
        raise ProbeError("FFprobe 返回了无法读取的媒体信息") from None
    streams = data.get("streams", [])
    fmt = data.get("format", {})

    v_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
    if not v_stream:
        raise ProbeError("FFprobe 未在片源中找到视频轨道")
    a_stream = next((s for s in streams if s.get("codec_type") == "audio"), None)

    duration = float(fmt.get("duration") or v_stream.get("duration") or 0.0)
    width = int(v_stream.get("width") or 1920)
    height = int(v_stream.get("height") or 1080)
    nominal = _parse_rate(v_stream.get("r_frame_rate"))
    fps = _parse_rate(v_stream.get("avg_frame_rate")) or nominal
    if fps <= 0.0 or fps > 240.0:
        fps = 30.0

    # The CUDA converter accepts only limited-range SDR 4:2:0. Preserve
    # FFmpeg's existing RGB conversion for other source formats.
    matrix = v_stream.get("color_space") or "unknown"
    nv12_matrix = None
    if (v_stream.get("pix_fmt") in ("yuv420p", "nv12")
            and v_stream.get("color_range") in (None, "unknown", "tv")
            and matrix in ("unknown", "bt470bg", "smpte170m", "bt709")
            and v_stream.get("color_transfer") not in ("smpte2084", "arib-std-b67")
            and not any(s.get("rotation") for s in v_stream.get("side_data_list", []))):
        nv12_matrix = "bt709" if matrix == "bt709" else "bt601"

    info = VideoInfo(
        duration=duration,
        width=width,
        height=height,
        fps=round(fps, 3),
        has_audio=a_stream is not None,
        video_codec=v_stream.get("codec_name", "unknown"),
        audio_codec=a_stream.get("codec_name") if a_stream else None,
        nv12_matrix=nv12_matrix,
        constant_rate=not nominal or abs(fps - nominal) <= 0.005 * fps,
        field_order=v_stream.get("field_order"),
    )
    if use_cache:
        with _CACHE_LOCK:
            _PROBE_CACHE[stream_url] = info
            _PROBE_CACHE.move_to_end(stream_url)
            while len(_PROBE_CACHE) > _CACHE_MAX:
                _PROBE_CACHE.popitem(last=False)
    return info


def read_playlist(path: Path) -> str:
    # Windows can report sharing violations while FFmpeg replaces index.m3u8.
    for _ in range(4):
        try:
            return path.read_text(encoding="utf-8")
        except (FileNotFoundError, PermissionError):
            time.sleep(0.01)
    return path.read_text(encoding="utf-8")


def compute_output_size(src_w: int, src_h: int, max_height: int) -> tuple[int, int]:
    if max_height > 0 and src_h > max_height:
        out_h = max(2, (max_height // 2) * 2)
        out_w = max(2, (int(round(src_w * (out_h / src_h))) // 2) * 2)
        return out_w, out_h
    return max(2, (src_w // 2) * 2), max(2, (src_h // 2) * 2)


def rewrite_to_local_stash(stream_url: str, local_stash_base: str) -> str:
    """If client sent LAN IP for Stash on same PC, rewrite host:port to 127.0.0.1 for zero Wi-Fi hairpin."""
    parsed = urlparse(stream_url)
    local = urlparse(local_stash_base)
    if parsed.port == local.port and parsed.hostname not in ("127.0.0.1", "localhost"):
        return urlunparse(parsed._replace(scheme=local.scheme, netloc=local.netloc))
    return stream_url


def choose_multiplier_for_target_fps(effective_src_fps: float, target_fps: float) -> int:
    """Pick the largest supported integer multiplier (1..5) that fits the display refresh rate."""
    if effective_src_fps <= 0.0 or target_fps <= 0.0:
        return 1
    limit = target_fps * 1.05
    best = 1
    for mult in (2, 3, 4, 5):
        if effective_src_fps * mult <= limit:
            best = mult
    return best


class _AudioRelay:
    """In-memory loopback TCP relay so a single FFmpeg reader can feed both video and audio."""

    _MAX_BUFFER_BYTES = 32 * 1024 * 1024  # ~22 minutes of 192 kbps AAC

    def __init__(self, stop_event: threading.Event) -> None:
        self._stop = stop_event
        self._in_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._in_srv.bind(("127.0.0.1", 0))
        self._in_srv.listen(1)
        self._in_srv.settimeout(15.0)
        self.in_port = self._in_srv.getsockname()[1]

        self._out_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._out_srv.bind(("127.0.0.1", 0))
        self._out_srv.listen(1)
        self._out_srv.settimeout(15.0)
        self.out_port = self._out_srv.getsockname()[1]

        self._cond = threading.Condition()
        self._chunks: deque[bytes] = deque()
        self._buffered = 0
        self._eof = False
        self._closed = False
        self._in_conn: socket.socket | None = None
        self._out_conn: socket.socket | None = None

        self._reader_t = threading.Thread(target=self._read_loop, daemon=True, name="audio-relay-in")
        self._writer_t = threading.Thread(target=self._write_loop, daemon=True, name="audio-relay-out")
        self._reader_t.start()
        self._writer_t.start()

    @property
    def in_url(self) -> str:
        return f"tcp://127.0.0.1:{self.in_port}"

    @property
    def out_url(self) -> str:
        return f"tcp://127.0.0.1:{self.out_port}"

    def _read_loop(self) -> None:
        try:
            conn, _ = self._in_srv.accept()
            self._in_conn = conn
            conn.settimeout(1.0)
            while not self._stop.is_set() and not self._closed:
                try:
                    data = conn.recv(65536)
                except socket.timeout:
                    continue
                if not data:
                    break
                with self._cond:
                    while (
                        self._buffered >= self._MAX_BUFFER_BYTES
                        and not self._stop.is_set()
                        and not self._closed
                    ):
                        self._cond.wait(timeout=0.2)
                    if self._stop.is_set() or self._closed:
                        break
                    self._chunks.append(data)
                    self._buffered += len(data)
                    self._cond.notify_all()
        except OSError:
            pass
        finally:
            with self._cond:
                self._eof = True
                self._cond.notify_all()
            if self._in_conn is not None:
                try:
                    self._in_conn.close()
                except OSError:
                    pass
            try:
                self._in_srv.close()
            except OSError:
                pass

    def _write_loop(self) -> None:
        try:
            conn, _ = self._out_srv.accept()
            self._out_conn = conn
            while not self._stop.is_set() and not self._closed:
                with self._cond:
                    while not self._chunks and not self._eof and not self._stop.is_set() and not self._closed:
                        self._cond.wait(timeout=0.2)
                    if self._stop.is_set() or self._closed:
                        break
                    if not self._chunks:
                        if self._eof:
                            break
                        continue
                    chunk = self._chunks.popleft()
                    self._buffered -= len(chunk)
                    self._cond.notify_all()
                conn.sendall(chunk)
        except OSError:
            pass
        finally:
            if self._out_conn is not None:
                try:
                    self._out_conn.close()
                except OSError:
                    pass
            try:
                self._out_srv.close()
            except OSError:
                pass

    def close(self) -> None:
        with self._cond:
            self._closed = True
            self._eof = True
            self._chunks.clear()
            self._buffered = 0
            self._cond.notify_all()
        for sock in (self._in_conn, self._out_conn, self._in_srv, self._out_srv):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


class TranscodeSession:
    def __init__(
        self,
        model: MotionEngine,
        stream_url: str,
        hls_root: Path,
        video_info: VideoInfo,
        start_sec: float,
        multiplier: int,
        max_height: int,
        bitrate_mbps: int,
        scale: float = 1.0,
        enhance: EnhanceMode = "off",
        auto_dedup: bool = True,
        interp_engine: InterpEngineMode = NV_BALANCED,
        warm_bundle: WarmEngineBundle | None = None,
        vsr_quality: int | None = None,
        hdr: bool = False,
        hdr_luminance: int = 1000,
        hdr_contrast: int = 100,
        hdr_saturation: int = 100,
        hdr_debanding: bool = True,
        deinterlace: DeinterlaceMode = "off",
        temporal_denoise: TemporalDenoiseMode = "off",
        output_ts_offset: float = 0.0,
        target_fps: float | None = None,
        target_width: int = 0,
        target_height: int = 0,
    ) -> None:
        self.session_id = uuid.uuid4().hex[:12]
        self.stream_url = stream_url
        self.hls_dir = hls_root / self.session_id

        self.video_info = video_info
        self.start_sec = max(0.0, start_sec)
        self.output_ts_offset = max(0.0, output_ts_offset)
        self.target_fps_requested = float(target_fps) if (target_fps is not None and target_fps > 0.0) else None
        self.target_width = max(0, int(target_width))
        self.target_height = max(0, int(target_height))
        self.max_height = max_height
        self.bitrate_mbps = bitrate_mbps
        self.enhance = enhance
        self.hdr_requested = hdr
        self.hdr_luminance = max(400, min(2000, int(hdr_luminance)))
        self.hdr_contrast = max(0, min(200, int(hdr_contrast)))
        self.hdr_saturation = max(0, min(200, int(hdr_saturation)))
        self.hdr_debanding = bool(hdr_debanding)
        self.deinterlace_mode: DeinterlaceMode = deinterlace
        self.temporal_denoise_mode: TemporalDenoiseMode = temporal_denoise

        wants_interp = multiplier > 1 or self.target_fps_requested is not None
        self.cadence = Cadence()
        if wants_interp and auto_dedup and video_info.constant_rate:
            cache_key = (stream_url, video_info.fps)
            use_cadence_cache = stream_url.startswith(("http://", "https://"))
            cached_cadence = None
            if use_cadence_cache:
                with _CACHE_LOCK:
                    cached_cadence = _CADENCE_CACHE.get(cache_key)
                    if cached_cadence is not None:
                        _CADENCE_CACHE.move_to_end(cache_key)
            if cached_cadence is not None:
                self.cadence = cached_cadence
            else:
                self.cadence = detect_cadence(stream_url, self.start_sec, video_info.duration, video_info.fps)
                # Only cache positive cadence detections so a transient timeout
                # or static intro never permanently disables dedup for a video.
                if use_cadence_cache and self.cadence.pattern != "none":
                    with _CACHE_LOCK:
                        _CADENCE_CACHE[cache_key] = self.cadence
                        _CADENCE_CACHE.move_to_end(cache_key)
                        while len(_CADENCE_CACHE) > _CACHE_MAX:
                            _CADENCE_CACHE.popitem(last=False)
        self.effective_src_fps = video_info.fps * self.cadence.ratio
        if self.target_fps_requested is not None:
            multiplier = choose_multiplier_for_target_fps(self.effective_src_fps, self.target_fps_requested)
        self.multiplier = multiplier
        self.scale = 1.0 if multiplier == 1 else scale
        self.interp_engine = interp_engine if multiplier > 1 else None
        self.out_fps = round(self.effective_src_fps * multiplier, 3)
        self.gop = max(12, int(round(self.out_fps * 1.5)))
        # Scale encoder bitrate proportionally above 60 fps (e.g. 4x -> 120 fps)
        # so 4x frame generation is not starved by a 60 fps bitrate budget.
        self.effective_bitrate_mbps = min(
            80, max(bitrate_mbps, int(round(bitrate_mbps * max(1.0, self.out_fps / 60.0))))
        )
        self.vfx_plan = plan_vfx_geometry(
            video_info.width, video_info.height, max_height, enhance,
            target_fps=self.out_fps, vsr_quality=vsr_quality,
            target_width=self.target_width, target_height=self.target_height,
        )
        self.dec_w, self.dec_h = self.vfx_plan.dec_w, self.vfx_plan.dec_h
        self.out_w, self.out_h = self.vfx_plan.out_w, self.vfx_plan.out_h

        size = (self.out_w, self.out_h)
        standard = size in ((1920, 1080), (3840, 2160))
        direct_pack = (self.out_w % 64 == 0 and self.out_h % 24 == 0)
        effect = self.vfx_plan.effect_name
        use_nvfg = multiplier > 1 and self.interp_engine != "rife"
        use_lite = multiplier > 1 and not use_nvfg
        use_hdr = bool(hdr and direct_pack and is_truehdr_available())
        use_deinterlace = bool(
            (deinterlace == "on" or (deinterlace == "auto" and video_info.is_interlaced))
            and is_deinterlace_available()
            and supports_deinterlace_size(self.dec_w, self.dec_h)
        )
        use_temporal_denoise = bool(
            temporal_denoise in ("light", "strong")
            and is_temporal_denoise_available()
            and supports_temporal_denoise_size(self.dec_w, self.dec_h)
        )
        needs_rgb_preprocess = use_deinterlace or use_temporal_denoise
        if use_nvfg and not is_framegen_available():
            raise RuntimeError("NVIDIA VideoFrameGeneration is not available")
        if use_lite and model.engine is None:
            raise RuntimeError("RIFE 4.22 Lite is not loaded")
        if model.device.type == "cuda":
            # FastAPI workers can change across requests. Bind this thread's
            # primary CUDA context before entering either native SDK.
            torch.cuda.current_stream(model.device).query()

        # Use async CUDA-graph RTX for all ArtifactReduction, SuperRes, and VideoSuperRes
        # resolutions whose output width is 32-aligned (compatible with RIFE padding).
        capture_rtx = (
            os.name == "nt" and model.fp16
            and effect in ("ArtifactReduction", "SuperRes", "VideoSuperRes")
            and self.out_w % 32 == 0
        )
        stream = (
            torch.cuda.Stream(device=model.device)
            if model.device.type == "cuda" and (
                use_lite or use_nvfg or capture_rtx or direct_pack or use_hdr or needs_rgb_preprocess
            )
            else None
        )
        self.rtx_graph = False
        enhancer = encoder = lite = nvfg = nv12_input = truehdr = deinterlacer = temporal_denoiser = None
        self.stop_event = threading.Event()
        self.status = "starting"
        self.error: str | None = None

        rtx_nv12_matrix = (
            video_info.nv12_matrix
            if (
                not needs_rgb_preprocess
                and capture_rtx
                and effect in ("SuperRes", "VideoSuperRes")
                and video_info.nv12_matrix
                and (self.dec_w, self.dec_h) == (video_info.width, video_info.height)
                and self.dec_w % 2 == 0
                and self.dec_h % 2 == 0
            )
            else None
        )
        hdr_cfg = (
            (self.hdr_luminance, self.hdr_contrast, self.hdr_saturation, self.hdr_debanding)
            if use_hdr
            else None
        )
        self.warm_key = (
            self.dec_w, self.dec_h, self.out_w, self.out_h,
            effect, self.vfx_plan.effect_mode, rtx_nv12_matrix,
            video_info.nv12_matrix if (effect is None and not needs_rgb_preprocess) else None,
            self.interp_engine, self.multiplier, direct_pack, hdr_cfg, use_deinterlace,
            video_info.is_bff if use_deinterlace else False,
            temporal_denoise if use_temporal_denoise else "off",
        )
        reused_warm = warm_bundle is not None and warm_bundle.key == self.warm_key
        self.reused_warm = reused_warm
        if warm_bundle is not None and not reused_warm:
            warm_bundle.close()
            warm_bundle = None

        try:
            if reused_warm and warm_bundle is not None:
                stream = warm_bundle.stream
                enhancer = warm_bundle.enhancer
                nvfg = warm_bundle.nvfg
                lite = warm_bundle.lite
                nv12_input = warm_bundle.nv12_input
                truehdr = warm_bundle.truehdr
                deinterlacer = warm_bundle.deinterlacer
                temporal_denoiser = warm_bundle.temporal_denoiser
                self.rtx_graph = warm_bundle.rtx_graph
                if nvfg is not None:
                    nvfg.reset_pair_cache()
                if enhancer is not None:
                    enhancer._slot = 0
                if deinterlacer is not None:
                    deinterlacer.reset()
                if temporal_denoiser is not None:
                    temporal_denoiser.reset()
                if stream is not None and direct_pack:
                    with torch.cuda.stream(stream):
                        try:
                            encoder = DirectEncoder(
                                model.device, self.out_fps, self.effective_bitrate_mbps, self.gop,
                                width=self.out_w, height=self.out_h, hdr10=use_hdr,
                            )
                        except Exception as exc:
                            _log.warning("Using FFmpeg NVENC with RGB input: %s", exc)
            else:
                if capture_rtx:
                    rtx_motion = (
                        motion_size(self.out_w, self.out_h, self.scale)
                        if use_lite and effect in ("SuperRes", "VideoSuperRes")
                        else None
                    )
                    try:
                        with torch.cuda.stream(stream):
                            enhancer = NvVfxEnhancer(
                                self.vfx_plan,
                                device=model.device,
                                stream=stream,
                                nv12_matrix=rtx_nv12_matrix,
                            )
                            self.rtx_graph = enhancer.prepare_double_buffer(
                                stream,
                                motion_size=rtx_motion,
                                emit_nv12=direct_pack and effect == "VideoSuperRes" and not use_hdr,
                                need_rgb=use_lite,
                                rgba_only=(use_nvfg or use_hdr) and effect == "VideoSuperRes",
                            )
                    except Exception as exc:
                        _log.warning("Using standard RTX processing: %s", exc)
                    if not self.rtx_graph:
                        if enhancer is not None:
                            enhancer.close()
                            enhancer = None
                        if not use_lite and not use_nvfg and not direct_pack and not use_hdr and not needs_rgb_preprocess:
                            stream = None
                if effect is not None and enhancer is None:
                    enhancer = NvVfxEnhancer(self.vfx_plan, device=model.device)
                if stream is not None:
                    with torch.cuda.stream(stream):
                        if use_deinterlace:
                            deinterlacer = NvVfxDeinterlacer(
                                model.device, self.dec_w, self.dec_h, bff=video_info.is_bff
                            )
                        if use_temporal_denoise:
                            temporal_denoiser = NvVfxTemporalDenoiser(
                                model.device, self.dec_w, self.dec_h,
                                strong=(temporal_denoise == "strong"),
                            )
                        if use_lite:
                            lite = Lite422(model, self.out_w, self.out_h, self.scale)
                        elif use_nvfg:
                            nvfg = NvVfxFrameGen(
                                model.device, self.out_w, self.out_h,
                                engine_mode=self.interp_engine, multiplier=multiplier,
                            )
                        if (use_lite or use_nvfg or use_hdr) and (
                            not needs_rgb_preprocess and effect is None and standard and video_info.nv12_matrix
                            and size == (video_info.width, video_info.height)
                        ):
                            try:
                                nv12_input = Nv12Input(model.device, bt709=video_info.nv12_matrix == "bt709",
                                                       width=self.out_w, height=self.out_h)
                            except (OSError, RuntimeError) as exc:
                                _log.warning("Using FFmpeg RGB conversion: %s", exc)
                        if use_hdr:
                            truehdr = NvVfxTrueHDR(
                                model.device, self.out_w, self.out_h,
                                luminance=self.hdr_luminance,
                                contrast=self.hdr_contrast,
                                saturation=self.hdr_saturation,
                                debanding=self.hdr_debanding,
                            )
                        if direct_pack:
                            try:
                                encoder = DirectEncoder(
                                    model.device, self.out_fps, self.effective_bitrate_mbps, self.gop,
                                    width=self.out_w, height=self.out_h, hdr10=use_hdr,
                                )
                            except Exception as exc:
                                _log.warning("Using FFmpeg NVENC with RGB input: %s", exc)
            self._warm_refs = (stream, enhancer, nvfg, lite, nv12_input, truehdr, deinterlacer, temporal_denoiser)
            self.direct = encoder is not None
            self.hdr10 = bool(self.direct and encoder.hdr10 and truehdr is not None)
            self.deinterlaced = deinterlacer is not None
            self.temporal_denoised = temporal_denoiser is not None
            self.nv12_decode = nv12_input is not None or (
                self.rtx_graph
                and enhancer is not None
                and rtx_nv12_matrix is not None
                and bool(getattr(enhancer, "uses_nv12", False))
            )
            self.rife_version = lite.version if use_lite else None
            self.flow_scale = lite.mw / self.out_w if use_lite else 1.0
            label_parts = []
            if self.deinterlaced:
                label_parts.append("AI 反交错")
            if self.temporal_denoised:
                label_parts.append("时序去噪(强)" if temporal_denoise == "strong" else "时序去噪")
            if self.vfx_plan.label:
                label_parts.append(self.vfx_plan.label)
            if self.hdr10:
                label_parts.append("TrueHDR")
            self.enhance_label = " · ".join(label_parts)
            self.interpolator = RifeInterpolator(
                model=lite if use_lite else (nvfg if use_nvfg else model),
                width=self.out_w,
                height=self.out_h,
                in_width=self.dec_w,
                in_height=self.dec_h,
                enhancer=enhancer,
                encoder=encoder,
                stream=stream,
                rtx_graph=self.rtx_graph,
                nv12_input=nv12_input,
                multiplier=multiplier,
                cadence=self.cadence,
                truehdr=truehdr,
                deinterlacer=deinterlacer,
                temporal_denoiser=temporal_denoiser,
            )
            self.hls_dir.mkdir(parents=True, exist_ok=True)
        except Exception:
            if lite is not None:
                lite.close()
            if nvfg is not None:
                nvfg.close()
            if nv12_input is not None:
                nv12_input.close()
            if encoder is not None:
                encoder.close()
            if enhancer is not None:
                enhancer.close()
            if truehdr is not None:
                truehdr.close()
            if deinterlacer is not None:
                deinterlacer.close()
            if temporal_denoiser is not None:
                temporal_denoiser.close()
            raise
        self._decoder_proc: subprocess.Popen | None = None
        self._timestamp_proc: subprocess.Popen | None = None
        self._encoder_proc: subprocess.Popen | None = None
        self._audio_relay: _AudioRelay | None = None
        self._worker_thread: threading.Thread | None = None
        self._stderr_threads: list[threading.Thread] = []

    def _set_error(self, msg: str) -> None:
        if not self.error:
            self.error = msg
        self.status = "error"

    def _drain_stderr(self, proc: subprocess.Popen, label: str) -> None:
        if not proc.stderr:
            return
        lines: list[str] = []
        try:
            for raw_line in iter(proc.stderr.readline, b""):
                text = raw_line.decode("utf-8", errors="replace").strip()
                if text:
                    lines.append(text)
                    if len(lines) > 10:
                        lines.pop(0)
        except Exception:
            pass
        rc = proc.poll()
        if rc not in (None, 0) and not self.stop_event.is_set() and lines:
            self._set_error(f"{label} exited ({rc}): {' | '.join(lines[-3:])}")

    def _decoder_command(self, audio_in_url: str | None = None) -> list[str]:
        need_scale = not (self.nv12_decode and (self.dec_w, self.dec_h) == (self.video_info.width, self.video_info.height))
        cmd = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            *(["-hwaccel", "auto"] if self.nv12_decode else []),
            "-ss",
            f"{self.start_sec:.3f}",
            "-i",
            self.stream_url,
            "-map",
            "0:v:0",
            "-an",
            "-sn",
            "-dn",
            *(["-vf", f"scale={self.dec_w}:{self.dec_h}:flags=lanczos"] if need_scale else []),
            "-pix_fmt",
            "nv12" if self.nv12_decode else "rgb24",
            # The encoder uses the measured average rate. A second FPS
            # conversion here could duplicate frames before interpolation.
            "-fps_mode", "passthrough",
            "-f",
            "rawvideo",
            "pipe:1",
        ]
        if audio_in_url and self.video_info.has_audio:
            remaining = self.video_info.duration - self.start_sec
            cmd += [
                "-map", "0:a:0?",
                "-vn", "-sn", "-dn",
                "-af", f"apad=whole_dur={remaining:.6f}" if remaining > 0 else "apad",
                "-c:a", "aac", "-b:a", "192k", "-ac", "2",
                "-f", "adts",
                audio_in_url,
            ]
        return cmd

    def _encoder_commands(self, audio_out_url: str | None = None) -> tuple[list[str] | None, list[str]]:
        gop = self.gop
        hdr10 = bool(getattr(self, "hdr10", False))
        playlist_path = self.hls_dir / "index.m3u8"
        seg_pattern = self.hls_dir / ("seg_%05d.m4s" if hdr10 else "seg_%05d.ts")

        ffmpeg = ["ffmpeg", "-hide_banner", "-loglevel", "error"]
        timestamp_cmd = None
        encoder_cmd = ffmpeg.copy()
        if self.direct:
            # Annex B has no timestamps. NVENC produces display order (no B frames).
            filters = [f"setts=ts=round(N/{self.out_fps:.6f}/TB)"]
            if hdr10:
                filters.append(
                    "hevc_metadata=colour_primaries=9:transfer_characteristics=16:"
                    "matrix_coefficients=9:video_full_range_flag=0"
                )
            elif self.out_fps != round(self.out_fps):
                filters.append(f"h264_metadata=tick_rate={round(2000*self.out_fps)}/1000")
            annex_b = [
                "-probesize", "32768", "-analyzeduration", "0", "-fflags", "+genpts",
                "-f", "hevc" if hdr10 else "h264", "-r", f"{self.out_fps:.6f}", "-i", "pipe:0",
            ]
            if self.video_info.has_audio:
                # An output filter runs too late for FFmpeg's input scheduler:
                # raw H.264/HEVC plus AAC can stall the first segment until EOF.
                # Timestamp the compressed packets before opening the audio mux.
                timestamp_cmd = ffmpeg + annex_b + [
                    "-c:v", "copy", "-bsf:v", ",".join(filters), "-muxdelay", "0",
                    "-flush_packets", "1", "-f", "mpegts", "pipe:1",
                ]
                encoder_cmd += ["-probesize", "32768", "-analyzeduration", "1", "-f", "mpegts", "-i", "pipe:0"]
            else:
                encoder_cmd += annex_b
        else:
            encoder_cmd += [
                "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{self.out_w}x{self.out_h}",
                "-r", f"{self.out_fps:.6f}", "-i", "pipe:0",
            ]
        if self.video_info.has_audio:
            if audio_out_url:
                encoder_cmd += [
                    "-probesize", "32768", "-analyzeduration", "0",
                    "-f", "aac", "-i", audio_out_url,
                    "-map", "0:v:0", "-map", "1:a:0?",
                ]
            else:
                encoder_cmd += [
                    "-ss",
                    f"{self.start_sec:.3f}",
                    "-i",
                    self.stream_url,
                    "-map",
                    "0:v:0",
                    "-map",
                    "1:a:0?",
                ]
        else:
            encoder_cmd += ["-map", "0:v:0"]

        if self.direct:
            encoder_cmd += ["-c:v", "copy"]
            if hdr10:
                encoder_cmd += ["-tag:v", "hvc1"]
            if not self.video_info.has_audio:
                encoder_cmd += ["-bsf:v", ",".join(filters)]
        else:
            encoder_cmd += [
                "-c:v", "h264_nvenc", "-preset", "p4", "-tune", "ll", "-profile:v", "high",
                "-rc", "vbr", "-cq", "19", "-b:v", f"{self.bitrate_mbps}M",
                "-maxrate", f"{int(round(self.bitrate_mbps * 1.5))}M",
                "-bufsize", f"{self.bitrate_mbps * 2}M", "-pix_fmt", "yuv420p",
                "-g", str(gop), "-keyint_min", str(gop), "-forced-idr", "1",
            ]
        if self.video_info.has_audio:
            if audio_out_url:
                encoder_cmd += ["-c:a", "copy", *(["-bsf:a", "aac_adtstoasc"] if hdr10 else []), "-shortest"]
            else:
                # Let video EOF end the mux. A slightly shorter source audio
                # track must not close the timestamp pipe under the encoder.
                remaining = self.video_info.duration - self.start_sec
                encoder_cmd += ["-af", f"apad=whole_dur={remaining:.6f}" if remaining > 0 else "apad"]
                encoder_cmd += ["-c:a", "aac", "-b:a", "192k", "-ac", "2", "-shortest"]

        encoder_cmd += [
            "-f",
            "hls",
            "-hls_time",
            "1.5",
            "-hls_playlist_type",
            "event",
            "-hls_flags",
            "independent_segments+temp_file",
            *(["-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", "init.mp4"] if hdr10 else []),
            "-hls_segment_filename",
            str(seg_pattern),
            str(playlist_path),
        ]

        return timestamp_cmd, encoder_cmd

    def start(self) -> None:
        try:
            audio_in_url = audio_out_url = None
            if self.video_info.has_audio:
                self._audio_relay = _AudioRelay(self.stop_event)
                audio_in_url = self._audio_relay.in_url
                audio_out_url = self._audio_relay.out_url
            self._decoder_proc = subprocess.Popen(
                self._decoder_command(audio_in_url=audio_in_url),
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=64 * 1024,
            )
            timestamp_cmd, encoder_cmd = self._encoder_commands(audio_out_url=audio_out_url)
            if timestamp_cmd:
                self._timestamp_proc = subprocess.Popen(
                    timestamp_cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                    bufsize=64 * 1024,
                )
            self._encoder_proc = subprocess.Popen(
                encoder_cmd, stdin=self._timestamp_proc.stdout if self._timestamp_proc else subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE, bufsize=64 * 1024,
                cwd=str(self.hls_dir),
            )
            if self._timestamp_proc:
                self._timestamp_proc.stdout.close()
        except OSError:
            self.stop()
            raise

        for proc, label in ((self._decoder_proc, "decoder"), (self._timestamp_proc, "timestamps"),
                            (self._encoder_proc, "encoder")):
            if proc is None:
                continue
            t = threading.Thread(target=self._drain_stderr, args=(proc, label), daemon=True)
            t.start()
            self._stderr_threads.append(t)

        def run_pipeline() -> None:
            self.status = "running"
            self.interpolator.run(
                raw_stdout=self._decoder_proc.stdout,
                raw_stdin=(self._timestamp_proc or self._encoder_proc).stdin,
                stop_event=self.stop_event,
                on_error=self._set_error,
            )
            for proc in (self._timestamp_proc, self._encoder_proc):
                if proc is None:
                    continue
                try:
                    rc = proc.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    if not self.stop_event.is_set():
                        self._set_error("Timed out finalizing the HLS stream")
                    return
                if rc and not self.stop_event.is_set():
                    self._set_error(f"FFmpeg output failed ({rc})")
            if not self.stop_event.is_set() and self.status == "running":
                self.status = "finished"

        self._worker_thread = threading.Thread(target=run_pipeline, daemon=True, name=f"session-{self.session_id}")
        self._worker_thread.start()

    def wait_until_ready(self, timeout_sec: float = 25.0, *, min_segments: int = 2) -> str:
        playlist = self.hls_dir / "index.m3u8"
        deadline = time.perf_counter() + timeout_sec
        while time.perf_counter() < deadline:
            if self.error:
                raise RuntimeError(self.error)
            if self.stop_event.is_set():
                raise RuntimeError("Session was cancelled")
            if playlist.exists():
                content = read_playlist(playlist)
                segments = content.count("#EXTINF:")
                if segments >= min_segments or (segments and "#EXT-X-ENDLIST" in content):
                    return content
            time.sleep(0.1)
        raise TimeoutError(f"HLS playlist not ready within {timeout_sec:.1f}s")

    def telemetry(self) -> dict:
        s = self.interpolator.stats
        elapsed = max(0.0, time.perf_counter() - s.started_at) if s.frames_in > 0 else 0.0
        return {
            "session_id": self.session_id,
            "status": self.status,
            "error": self.error,
            "frames_in": s.frames_in,
            "frames_out": s.frames_out,
            "dups_skipped": s.dups_skipped,
            "cuts_skipped": s.cuts_skipped,
            "avg_out_fps": round(s.current_out_fps, 2),
            "elapsed_sec": round(elapsed, 2),
            "src_width": self.video_info.width,
            "src_height": self.video_info.height,
            "src_fps": self.video_info.fps,
            "effective_src_fps": round(self.effective_src_fps, 4),
            "duplicate_cadence": self.cadence.pattern,
            "max_height": self.max_height,
            "multiplier": self.multiplier,
            "out_width": self.out_w,
            "out_height": self.out_h,
            "out_fps": self.out_fps,
            "flow_scale": self.flow_scale,
            "rife_version": self.rife_version,
            "interp_engine": self.interp_engine,
            "nv12_decode": self.nv12_decode,
            "enhance": self.enhance,
            "enhance_label": self.enhance_label,
            "hdr10": self.hdr10,
            "deinterlaced": self.deinterlaced,
            "temporal_denoised": self.temporal_denoised,
            "direct_nvenc": self.direct,
            "rtx_cuda_graph": self.rtx_graph,
            "reused_warm": self.reused_warm,
            "read_wait_ms": round(s.read_wait_ms, 2),
            "gpu_ms": round(s.gpu_ms, 2),
            "write_wait_ms": round(s.write_wait_ms, 2),
            "encode_ms": round(s.encode_ms, 2),
        }

    def stop_and_extract_warm(self, cleanup_dir: bool = True) -> WarmEngineBundle | None:
        """Stop FFmpeg/worker threads while preserving loaded GPU engines for warm seek."""
        self.interpolator.preserve_engines = True
        self.stop(cleanup_dir=cleanup_dir)
        if self._worker_thread is not None and self._worker_thread.is_alive():
            return None
        stream, enhancer, nvfg, lite, nv12_input, truehdr, deinterlacer, temporal_denoiser = self._warm_refs
        self._warm_refs = (None, None, None, None, None, None, None, None)
        if (enhancer is None and nvfg is None and lite is None
                and nv12_input is None and truehdr is None and deinterlacer is None and temporal_denoiser is None):
            return None
        return WarmEngineBundle(
            key=self.warm_key,
            stream=stream,
            enhancer=enhancer,
            nvfg=nvfg,
            lite=lite,
            nv12_input=nv12_input,
            rtx_graph=self.rtx_graph,
            truehdr=truehdr,
            deinterlacer=deinterlacer,
            temporal_denoiser=temporal_denoiser,
        )

    def stop(self, cleanup_dir: bool = True) -> None:
        self.stop_event.set()
        if self._audio_relay is not None:
            self._audio_relay.close()
            self._audio_relay = None
        for proc in (self._decoder_proc, self._timestamp_proc, self._encoder_proc):
            if proc is None:
                continue
            for pipe in (proc.stdin, proc.stdout):
                if pipe is not None:
                    try:
                        pipe.close()
                    except Exception:
                        pass
            if proc.poll() is None:
                try:
                    proc.terminate()
                except Exception:
                    pass
        for proc in (self._decoder_proc, self._timestamp_proc, self._encoder_proc):
            if proc:
                try:
                    proc.wait(timeout=1.5)
                except subprocess.TimeoutExpired:
                    try:
                        proc.kill()
                        proc.wait(timeout=1.0)
                    except Exception:
                        pass
        if self._worker_thread and self._worker_thread.is_alive():
            self._worker_thread.join(timeout=8.0)
        if self._worker_thread is None or not self._worker_thread.is_alive():
            self.interpolator.close()
        self.status = "stopped"
        if cleanup_dir and self.hls_dir.exists():
            shutil.rmtree(self.hls_dir, ignore_errors=True)
