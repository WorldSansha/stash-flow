from __future__ import annotations

import json
import shutil
import subprocess
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse, urlunparse

from interpolator import RifeInterpolator
from nvvfx_enhancer import EnhanceMode, NvVfxEnhancer, plan_vfx_geometry
from rife.model import RIFEModel


@dataclass
class VideoInfo:
    duration: float
    width: int
    height: int
    fps: float
    has_audio: bool
    video_codec: str
    audio_codec: str | None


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


def probe_video(stream_url: str) -> VideoInfo:
    cmd = [
        "ffprobe",
        "-v",
        "quiet",
        "-print_format",
        "json",
        "-show_format",
        "-show_streams",
        stream_url,
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
    if res.returncode != 0:
        raise RuntimeError(f"ffprobe failed ({res.returncode}): {res.stderr.strip()}")

    data = json.loads(res.stdout)
    streams = data.get("streams", [])
    fmt = data.get("format", {})

    v_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
    if not v_stream:
        raise RuntimeError("No video stream found in source")
    a_stream = next((s for s in streams if s.get("codec_type") == "audio"), None)

    duration = float(fmt.get("duration") or v_stream.get("duration") or 0.0)
    width = int(v_stream.get("width") or 1920)
    height = int(v_stream.get("height") or 1080)
    fps = _parse_rate(v_stream.get("avg_frame_rate")) or _parse_rate(v_stream.get("r_frame_rate"))
    if fps <= 0.0 or fps > 240.0:
        fps = 30.0

    return VideoInfo(
        duration=duration,
        width=width,
        height=height,
        fps=round(fps, 3),
        has_audio=a_stream is not None,
        video_codec=v_stream.get("codec_name", "unknown"),
        audio_codec=a_stream.get("codec_name") if a_stream else None,
    )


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


class TranscodeSession:
    def __init__(
        self,
        model: RIFEModel,
        stream_url: str,
        hls_root: Path,
        video_info: VideoInfo,
        start_sec: float,
        multiplier: int,
        max_height: int,
        bitrate_mbps: int,
        scale: float = 1.0,
        enhance: EnhanceMode = "off",
    ) -> None:
        self.session_id = uuid.uuid4().hex[:12]
        self.stream_url = stream_url
        self.hls_dir = hls_root / self.session_id
        self.hls_dir.mkdir(parents=True, exist_ok=True)

        self.video_info = video_info
        self.start_sec = max(0.0, start_sec)
        self.multiplier = multiplier
        self.max_height = max_height
        self.bitrate_mbps = bitrate_mbps
        self.scale = scale
        self.enhance = enhance

        self.vfx_plan = plan_vfx_geometry(video_info.width, video_info.height, max_height, enhance)
        self.dec_w, self.dec_h = self.vfx_plan.dec_w, self.vfx_plan.dec_h
        self.out_w, self.out_h = self.vfx_plan.out_w, self.vfx_plan.out_h
        self.out_fps = round(video_info.fps * multiplier, 3)

        enhancer: NvVfxEnhancer | None = None
        if self.vfx_plan.effect_name is not None:
            enhancer = NvVfxEnhancer(self.vfx_plan, device=model.device)

        self.stop_event = threading.Event()
        self.status = "starting"
        self.error: str | None = None

        self.interpolator = RifeInterpolator(
            model=model,
            width=self.out_w,
            height=self.out_h,
            in_width=self.dec_w,
            in_height=self.dec_h,
            enhancer=enhancer,
            multiplier=multiplier,
            scale=scale,
        )
        self._decoder_proc: subprocess.Popen | None = None
        self._encoder_proc: subprocess.Popen | None = None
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

    def start(self) -> None:
        decoder_cmd = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-ss",
            f"{self.start_sec:.3f}",
            "-i",
            self.stream_url,
            "-an",
            "-sn",
            "-dn",
            "-vf",
            f"scale={self.dec_w}:{self.dec_h}:flags=lanczos",
            "-pix_fmt",
            "rgb24",
            "-f",
            "rawvideo",
            "pipe:1",
        ]

        gop = max(12, int(round(self.out_fps * 1.5)))
        playlist_path = self.hls_dir / "index.m3u8"
        seg_pattern = self.hls_dir / "seg_%05d.ts"

        encoder_cmd = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            f"{self.out_w}x{self.out_h}",
            "-r",
            f"{self.out_fps:.6f}",
            "-i",
            "pipe:0",
        ]
        if self.video_info.has_audio:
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

        encoder_cmd += [
            "-c:v",
            "h264_nvenc",
            "-preset",
            "p4",
            "-tune",
            "ll",
            "-profile:v",
            "high",
            "-rc",
            "vbr",
            "-cq",
            "19",
            "-b:v",
            f"{self.bitrate_mbps}M",
            "-maxrate",
            f"{int(round(self.bitrate_mbps * 1.5))}M",
            "-bufsize",
            f"{self.bitrate_mbps * 2}M",
            "-pix_fmt",
            "yuv420p",
            "-g",
            str(gop),
            "-keyint_min",
            str(gop),
            "-forced-idr",
            "1",
        ]
        if self.video_info.has_audio:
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
            "-hls_segment_filename",
            str(seg_pattern),
            str(playlist_path),
        ]

        self._decoder_proc = subprocess.Popen(
            decoder_cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=64 * 1024,
        )
        self._encoder_proc = subprocess.Popen(
            encoder_cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            bufsize=64 * 1024,
        )

        for proc, label in ((self._decoder_proc, "decoder"), (self._encoder_proc, "encoder")):
            t = threading.Thread(target=self._drain_stderr, args=(proc, label), daemon=True)
            t.start()
            self._stderr_threads.append(t)

        def run_pipeline() -> None:
            self.status = "running"
            self.interpolator.run(
                raw_stdout=self._decoder_proc.stdout,
                raw_stdin=self._encoder_proc.stdin,
                stop_event=self.stop_event,
                on_error=self._set_error,
            )
            if self._encoder_proc and self._encoder_proc.poll() is None:
                try:
                    self._encoder_proc.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    pass
            if not self.stop_event.is_set() and self.status == "running":
                self.status = "finished"

        self._worker_thread = threading.Thread(target=run_pipeline, daemon=True, name=f"session-{self.session_id}")
        self._worker_thread.start()

    def wait_until_ready(self, timeout_sec: float = 25.0, *, min_segments: int = 2) -> str:
        playlist = self.hls_dir / "index.m3u8"
        deadline = time.perf_counter() + timeout_sec
        while time.perf_counter() < deadline:
            if self.stop_event.is_set():
                raise RuntimeError("Session was cancelled")
            if self.error:
                raise RuntimeError(self.error)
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
            "out_width": self.out_w,
            "out_height": self.out_h,
            "out_fps": self.out_fps,
            "flow_scale": self.scale,
            "enhance": self.enhance,
            "enhance_label": self.vfx_plan.label,
        }

    def stop(self, cleanup_dir: bool = True) -> None:
        self.stop_event.set()
        for proc in (self._decoder_proc, self._encoder_proc):
            if proc and proc.poll() is None:
                try:
                    proc.terminate()
                except Exception:
                    pass
        for proc in (self._decoder_proc, self._encoder_proc):
            if proc:
                try:
                    proc.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    try:
                        proc.kill()
                    except Exception:
                        pass
        if self._worker_thread and self._worker_thread.is_alive():
            self._worker_thread.join(timeout=3.0)
        self.status = "stopped"
        if cleanup_dir and self.hls_dir.exists():
            shutil.rmtree(self.hls_dir, ignore_errors=True)
