from __future__ import annotations

import queue
import threading
import time
from dataclasses import dataclass, field

import numpy as np
import torch
import torch.nn.functional as F

from nvvfx_enhancer import NvVfxEnhancer
from rife.model import RIFEModel


@dataclass
class InterpStats:
    frames_in: int = 0
    frames_out: int = 0
    cuts_skipped: int = 0
    dups_skipped: int = 0
    started_at: float = field(default_factory=time.perf_counter)
    last_fps_check: float = field(default_factory=time.perf_counter)
    current_out_fps: float = 0.0


class RifeInterpolator:
    """Double-buffered CUDA FP16 RIFE interpolation engine with GPU scene-cut detection."""

    def __init__(
        self,
        model: RIFEModel,
        width: int,
        height: int,
        multiplier: int = 2,
        scale: float = 1.0,
        cut_mad_threshold: float = 0.24,
        cut_hist_threshold: float = 0.52,
        in_width: int | None = None,
        in_height: int | None = None,
        enhancer: NvVfxEnhancer | None = None,
    ) -> None:
        if multiplier not in (2, 4):
            raise ValueError(f"Unsupported multiplier={multiplier}; expected 2 or 4")

        self.model = model
        self.device = model.device
        self.dtype = torch.float16 if model.fp16 else torch.float32
        self.width = width
        self.height = height
        self.in_width = in_width if in_width is not None else width
        self.in_height = in_height if in_height is not None else height
        self.in_frame_bytes = self.in_width * self.in_height * 3
        self.frame_bytes = width * height * 3
        self.enhancer = enhancer
        self.multiplier = multiplier
        self.scale = scale
        self.cut_mad_threshold = cut_mad_threshold
        self.cut_hist_threshold = cut_hist_threshold

        pad_align = max(32, int(round(32 / scale)))
        self.pad_w = ((width - 1) // pad_align + 1) * pad_align
        self.pad_h = ((height - 1) // pad_align + 1) * pad_align
        self.padding = (0, self.pad_w - width, 0, self.pad_h - height)

        self.stats = InterpStats()
        self._timesteps = [(i + 1) / multiplier for i in range(multiplier - 1)]

    def _bytes_to_gpu(self, raw: bytes) -> tuple[torch.Tensor, bytes]:
        arr = np.frombuffer(raw, dtype=np.uint8).reshape(self.in_height, self.in_width, 3)
        # Transfer uint8 first (4x less PCIe traffic than float32), normalize on GPU
        t_u8 = torch.from_numpy(arr.copy()).to(self.device, non_blocking=True)
        if self.enhancer is not None:
            rgb_chw = t_u8.permute(2, 0, 1).to(dtype=torch.float32) * (1.0 / 255.0)
            t = self.enhancer.process_rgb_chw(rgb_chw, out_dtype=self.dtype)
            out_bytes = self._gpu_to_bytes(t)
        else:
            t = t_u8.permute(2, 0, 1).unsqueeze(0).to(dtype=self.dtype) * (1.0 / 255.0)
            out_bytes = raw
        if self.padding[1] > 0 or self.padding[3] > 0:
            t = F.pad(t, self.padding)
        return t, out_bytes

    def _gpu_to_bytes(self, tensor: torch.Tensor) -> bytes:
        cropped = tensor[0, :, : self.height, : self.width]
        u8 = (cropped.clamp(0.0, 1.0) * 255.0 + 0.5).to(torch.uint8)
        hwc = u8.permute(1, 2, 0).contiguous()
        return hwc.cpu().numpy().tobytes()

    def _classify_pair(self, i0: torch.Tensor, i1: torch.Tensor) -> str:
        # Downsample cropped region to 32x32 on GPU for sub-0.1ms duplicate & cut detection
        s0 = F.adaptive_avg_pool2d(i0[:, :, : self.height, : self.width], (32, 32)).float()
        s1 = F.adaptive_avg_pool2d(i1[:, :, : self.height, : self.width], (32, 32)).float()
        mad = float((s0 - s1).abs().mean().item())
        if mad < 0.0008:
            return "duplicate"
        if mad < self.cut_mad_threshold:
            return "interpolate"

        hist_dists = []
        for c in range(3):
            h0 = torch.histc(s0[0, c], bins=16, min=0.0, max=1.0)
            h1 = torch.histc(s1[0, c], bins=16, min=0.0, max=1.0)
            h0 = h0 / h0.sum().clamp(min=1.0)
            h1 = h1 / h1.sum().clamp(min=1.0)
            hist_dists.append(float((h0 - h1).abs().sum().item() * 0.5))
        if sum(hist_dists) / 3.0 >= self.cut_hist_threshold:
            return "cut"
        return "interpolate"

    def run(
        self,
        raw_stdout,
        raw_stdin,
        stop_event: threading.Event,
        on_error=None,
    ) -> None:
        read_q: queue.Queue[bytes | None] = queue.Queue(maxsize=16)
        write_q: queue.Queue[bytes | None] = queue.Queue(maxsize=32)

        def reader_loop() -> None:
            try:
                while not stop_event.is_set():
                    buf = raw_stdout.read(self.in_frame_bytes)
                    if not buf or len(buf) < self.in_frame_bytes:
                        break
                    while not stop_event.is_set():
                        try:
                            read_q.put(buf, timeout=0.1)
                            break
                        except queue.Full:
                            continue
            except Exception as exc:
                if on_error and not stop_event.is_set():
                    on_error(f"decoder reader error: {exc}")
            finally:
                try:
                    read_q.put(None, timeout=0.2)
                except queue.Full:
                    pass

        def writer_loop() -> None:
            try:
                while not stop_event.is_set():
                    try:
                        chunk = write_q.get(timeout=0.1)
                    except queue.Empty:
                        continue
                    if chunk is None:
                        break
                    raw_stdin.write(chunk)
                    self.stats.frames_out += 1
                    now = time.perf_counter()
                    elapsed = now - self.stats.started_at
                    if elapsed > 0.2:
                        self.stats.current_out_fps = self.stats.frames_out / elapsed
            except (BrokenPipeError, OSError):
                pass
            except Exception as exc:
                if on_error and not stop_event.is_set():
                    on_error(f"encoder writer error: {exc}")
            finally:
                try:
                    raw_stdin.close()
                except Exception:
                    pass

        def put_write(data: bytes | None) -> bool:
            while not stop_event.is_set():
                try:
                    write_q.put(data, timeout=0.1)
                    return True
                except queue.Full:
                    continue
            return False

        reader_t = threading.Thread(target=reader_loop, daemon=True, name="rife-reader")
        writer_t = threading.Thread(target=writer_loop, daemon=True, name="rife-writer")
        reader_t.start()
        writer_t.start()

        try:
            prev_bytes: bytes | None = None
            while not stop_event.is_set():
                try:
                    prev_bytes = read_q.get(timeout=0.1)
                    break
                except queue.Empty:
                    continue

            if prev_bytes is not None and not stop_event.is_set():
                self.stats.started_at = time.perf_counter()
                self.stats.frames_in = 1
                i1, prev_out_bytes = self._bytes_to_gpu(prev_bytes)

                while not stop_event.is_set():
                    try:
                        cur_bytes = read_q.get(timeout=0.1)
                    except queue.Empty:
                        continue
                    if cur_bytes is None:
                        break

                    self.stats.frames_in += 1
                    i0 = i1
                    if not put_write(prev_out_bytes):
                        break

                    i1, cur_out_bytes = self._bytes_to_gpu(cur_bytes)
                    action = self._classify_pair(i0, i1)

                    if action == "duplicate":
                        self.stats.dups_skipped += 1
                        for _ in self._timesteps:
                            if not put_write(prev_out_bytes):
                                break
                    elif action == "cut":
                        self.stats.cuts_skipped += 1
                        for _ in self._timesteps:
                            if not put_write(prev_out_bytes):
                                break
                    else:
                        for t_val in self._timesteps:
                            mid = self.model.inference(i0, i1, timestep=t_val, scale=self.scale)
                            mid_bytes = self._gpu_to_bytes(mid)
                            if not put_write(mid_bytes):
                                break

                    prev_out_bytes = cur_out_bytes

                if not stop_event.is_set() and prev_bytes is not None:
                    put_write(prev_out_bytes)
        except Exception as exc:
            if on_error and not stop_event.is_set():
                on_error(f"RIFE worker error: {exc}")
        finally:
            try:
                write_q.put(None, timeout=0.2)
            except queue.Full:
                pass
            reader_t.join(timeout=2.0)
            writer_t.join(timeout=3.0)
            if self.enhancer is not None:
                self.enhancer.close()
                self.enhancer = None
            if self.device.type == "cuda":
                torch.cuda.empty_cache()
