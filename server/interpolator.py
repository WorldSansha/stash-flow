from __future__ import annotations

from collections import deque
import logging
import queue
import threading
import time
from dataclasses import dataclass, field

import torch
import torch.nn.functional as F

from frame_cadence import Cadence, FrameSelector

from nvvfx_deinterlace import NvVfxDeinterlacer
from nvvfx_denoise import NvVfxTemporalDenoiser
from nvvfx_enhancer import NvVfxEnhancer
from nvvfx_framegen import NvVfxFrameGen
from nvvfx_hdr import NvVfxTrueHDR
from nvenc_direct import DirectEncoder, PackedFrame
from rife.lite422 import Lite422, MotionEngine
from rife.nv12_input import Nv12Input

_log = logging.getLogger(__name__)


@dataclass
class InterpStats:
    frames_in: int = 0
    frames_out: int = 0
    cuts_skipped: int = 0
    dups_skipped: int = 0
    started_at: float = field(default_factory=time.perf_counter)
    last_fps_check: float = field(default_factory=time.perf_counter)
    current_out_fps: float = 0.0
    read_wait_ms: float = 0.0
    gpu_ms: float = 0.0
    write_wait_ms: float = 0.0
    encode_ms: float = 0.0


@dataclass
class DownloadedFrame:
    data: memoryview
    ready: torch.cuda.Event


OutputFrame = bytearray | memoryview | DownloadedFrame | PackedFrame


class RifeInterpolator:
    """Double-buffered video processing with scene-cut detection."""

    def __init__(
        self,
        model: MotionEngine | Lite422 | NvVfxFrameGen,
        width: int,
        height: int,
        multiplier: int = 2,
        cut_mad_threshold: float = 0.24,
        cut_hist_threshold: float = 0.52,
        in_width: int | None = None,
        in_height: int | None = None,
        enhancer: NvVfxEnhancer | None = None,
        encoder: DirectEncoder | None = None,
        stream: torch.cuda.Stream | None = None,
        rtx_graph: bool = False,
        nv12_input: Nv12Input | None = None,
        cadence: Cadence = Cadence(),
        truehdr: NvVfxTrueHDR | None = None,
        deinterlacer: NvVfxDeinterlacer | None = None,
        temporal_denoiser: NvVfxTemporalDenoiser | None = None,
    ) -> None:
        if multiplier not in (1, 2, 3, 4, 5):
            raise ValueError(f"Unsupported multiplier={multiplier}; expected 1..5")
        if (
            multiplier == 1
            and enhancer is None
            and truehdr is None
            and deinterlacer is None
            and temporal_denoiser is None
        ):
            raise ValueError("RTX-only playback requires a video effect")

        self.model = model
        self.device = model.device
        self.dtype = torch.float16 if model.fp16 else torch.float32
        self.width = width
        self.height = height
        self.in_width = in_width if in_width is not None else width
        self.in_height = in_height if in_height is not None else height
        self.lite422 = isinstance(model, Lite422)
        self.nvfg = isinstance(model, NvVfxFrameGen)
        self.nv12_input = nv12_input
        self.is_nv12 = nv12_input is not None or (
            rtx_graph and enhancer is not None and bool(getattr(enhancer, "uses_nv12", False))
        )
        self.input_shape = ((self.in_height * 3 // 2, self.in_width) if self.is_nv12
                            else (self.in_height, self.in_width, 3))
        self.in_frame_bytes = self.in_width * self.in_height * 3 // (2 if self.is_nv12 else 1)
        self._rgb_slots = None
        self._motion_slots = None
        self._motion_slot = 0
        self._slot = 0
        self.frame_bytes = width * height * 3
        self.enhancer = enhancer
        self.truehdr = truehdr
        self.deinterlacer = deinterlacer
        self.temporal_denoiser = temporal_denoiser
        self.encoder = encoder
        self.stream = stream
        self.rtx_graph = rtx_graph
        self.multiplier = multiplier
        self.cadence = cadence
        self.cut_mad_threshold = cut_mad_threshold
        self.cut_hist_threshold = cut_hist_threshold

        pad_align = 32
        self.pad_w = ((width - 1) // pad_align + 1) * pad_align
        self.pad_h = ((height - 1) // pad_align + 1) * pad_align
        self.padding = (0, self.pad_w - width, 0, self.pad_h - height)

        self.stats = InterpStats()
        self.preserve_engines = False
        self.download = torch.cuda.Stream(device=self.device) if self.device.type == "cuda" and encoder is None else None
        self._timesteps = [(i + 1) / multiplier for i in range(multiplier - 1)]

    def _bytes_to_gpu(self, raw: bytearray | torch.Tensor) -> tuple[torch.Tensor, OutputFrame, torch.Tensor | None]:
        if self.deinterlacer is not None and isinstance(raw, torch.Tensor):
            raw = self.deinterlacer.process_frame(raw)
        if self.temporal_denoiser is not None and isinstance(raw, torch.Tensor):
            raw = self.temporal_denoiser.process_frame(raw)
        if self.stream is not None:
            motion: torch.Tensor | None = None
            fused_nv12: torch.Tensor | None = None
            if self.nv12_input is not None:
                t = self.nv12_input.process_frame(raw)
            elif self.rtx_graph:
                t = self.enhancer.process_frame(raw)
                motion = getattr(self.enhancer, "last_motion", None)
                fused_nv12 = getattr(self.enhancer, "last_nv12", None)
            else:
                # Keep FFmpeg's RGB conversion for non-NV12 formats and color spaces.
                # Both graph directions require stable, padded input addresses.
                if self._rgb_slots is None:
                    self._rgb_slots = torch.zeros((2, 1, 3, self.pad_h, self.pad_w),
                                                  dtype=self.dtype, device=self.device)
                t = self._rgb_slots[self._slot]
                self._slot ^= 1
                rgb = raw.to(self.device, non_blocking=True).permute(2, 0, 1)
                if self.enhancer is not None:
                    enhanced = self.enhancer.process_rgb_chw(rgb.float() * (1.0 / 255.0), out_dtype=self.dtype)
                    t[:, :, :self.height, :self.width].copy_(enhanced)
                else:
                    t[0, :, :self.height, :self.width].copy_(rgb.to(self.dtype) * (1.0 / 255.0))
            if self.lite422 and motion is None:
                if self._motion_slots is None:
                    mw, mh = self.model.mw, self.model.mh
                    th, tw = (mw, mh) if mh > mw else (mh, mw)
                    self._motion_slots = torch.zeros((2, 1, 3, th, tw), dtype=self.dtype, device=self.device)
                motion = self.model.downsample_motion(t, self._motion_slots[self._motion_slot])
                self._motion_slot ^= 1
            if self.truehdr is not None and self.encoder is not None and self.encoder.hdr10:
                out_frame = self.encoder.wrap_p010(self.truehdr.process_to_p010(t))
            elif fused_nv12 is not None and self.encoder is not None:
                out_frame = self.encoder.wrap_nv12(fused_nv12)
            else:
                out_frame = self._gpu_to_bytes(t)
            return t, out_frame, motion
        frame = torch.frombuffer(raw, dtype=torch.uint8).view(self.in_height, self.in_width, 3)
        t_u8 = frame.to(self.device, non_blocking=True)
        if self.enhancer is not None:
            rgb_chw = t_u8.permute(2, 0, 1).to(dtype=torch.float32) * (1.0 / 255.0)
            t = self.enhancer.process_rgb_chw(rgb_chw, out_dtype=self.dtype)
            out_bytes = self._gpu_to_bytes(t)
        else:
            t = t_u8.permute(2, 0, 1).unsqueeze(0).to(dtype=self.dtype) * (1.0 / 255.0)
            out_bytes = raw
        if self.multiplier != 1 and (self.padding[1] > 0 or self.padding[3] > 0):
            t = F.pad(t, self.padding)
        return t, out_bytes, None

    def _gpu_to_bytes(self, tensor: torch.Tensor) -> OutputFrame:
        if self.encoder is not None:
            return self.encoder.pack(tensor)
        cropped = tensor[0, :, : self.height, : self.width]
        u8 = (cropped.clamp(0.0, 1.0) * 255.0 + 0.5).to(torch.uint8)
        hwc = u8.permute(1, 2, 0).contiguous()
        if self.download is None:
            return memoryview(hwc.numpy()).cast("B")
        # Overlap the full-size RGB transfer with the next inference. Only the
        # writer waits for completion; the view owns its pinned host storage.
        cpu = torch.empty_like(hwc, device="cpu", pin_memory=True)
        self.download.wait_stream(torch.cuda.current_stream(self.device))
        with torch.cuda.stream(self.download):
            cpu.copy_(hwc, non_blocking=True)
            hwc.record_stream(self.download)
            return DownloadedFrame(memoryview(cpu.numpy()).cast("B"), self.download.record_event())

    def _thumb_from_cpu(self, raw: bytearray | torch.Tensor) -> torch.Tensor:
        """Build a tiny (~32x32) normalized CPU thumbnail for zero-GPU-sync cut detection."""
        sy = max(1, self.in_height // 32)
        sx = max(1, self.in_width // 32)
        if isinstance(raw, torch.Tensor):
            view = raw
        else:
            view = torch.frombuffer(raw, dtype=torch.uint8).view(*self.input_shape)
        if self.is_nv12:
            y = view[: self.in_height : sy, : self.in_width : sx].float()
            return ((y - 16.0) * (1.0 / 219.0)).clamp_(0.0, 1.0).unsqueeze(0)
        return view[::sy, ::sx, :].permute(2, 0, 1).float().mul_(1.0 / 255.0)

    def _classify_pair_cpu(self, s0: torch.Tensor, s1: torch.Tensor) -> str:
        mad = float((s0 - s1).abs().mean().item())
        if mad < 0.0008 and not self.lite422:
            return "duplicate"
        if mad < self.cut_mad_threshold:
            return "interpolate"
        hist_dists = []
        for c in range(s0.shape[0]):
            h0 = torch.histc(s0[c], bins=16, min=0.0, max=1.0)
            h1 = torch.histc(s1[c], bins=16, min=0.0, max=1.0)
            h0 = h0 / h0.sum().clamp(min=1.0)
            h1 = h1 / h1.sum().clamp(min=1.0)
            hist_dists.append(float((h0 - h1).abs().sum().item() * 0.5))
        if sum(hist_dists) / len(hist_dists) >= self.cut_hist_threshold:
            return "cut"
        return "interpolate"

    def _classify_pair(self, i0: torch.Tensor, i1: torch.Tensor) -> str:
        # Downsample cropped region to 32x32 on GPU for sub-0.1ms duplicate & cut detection
        s0 = F.adaptive_avg_pool2d(i0[:, :, : self.height, : self.width], (32, 32)).float()
        s1 = F.adaptive_avg_pool2d(i1[:, :, : self.height, : self.width], (32, 32)).float()
        mad = float((s0 - s1).abs().mean().item())
        # A small moving subject can disappear in a 32x32 average. The Lite
        # path has enough time to interpolate even these low-difference pairs.
        if mad < 0.0008 and not self.lite422:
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

    def close(self) -> None:
        if not self.preserve_engines:
            if self.lite422 or self.nvfg:
                self.model.close()
                self._rgb_slots = None
                self._motion_slots = None
            if self.nv12_input is not None:
                self.nv12_input.close()
                self.nv12_input = None
            if self.enhancer is not None:
                self.enhancer.close()
                self.enhancer = None
            if self.truehdr is not None:
                self.truehdr.close()
                self.truehdr = None
            if self.deinterlacer is not None:
                self.deinterlacer.close()
                self.deinterlacer = None
            if self.temporal_denoiser is not None:
                self.temporal_denoiser.close()
                self.temporal_denoiser = None
        else:
            if self.stream is not None:
                try:
                    self.stream.synchronize()
                except Exception:
                    pass
            self._rgb_slots = None
            self._motion_slots = None
        if self.encoder is not None:
            self.encoder.close()
            self.encoder = None

    @torch.inference_mode()
    def run(self, raw_stdout, raw_stdin, stop_event: threading.Event, on_error=None) -> None:
        try:
            with torch.cuda.stream(self.stream):
                self._run(raw_stdout, raw_stdin, stop_event, on_error)
        finally:
            # _run owns both CUDA graphs and their 4K workspaces. Release the
            # allocator cache only after those references go out of scope.
            if self.device.type == "cuda":
                torch.cuda.empty_cache()

    def _run(
        self,
        raw_stdout,
        raw_stdin,
        stop_event: threading.Event,
        on_error=None,
    ) -> None:
        pool_size = 24 if self.in_frame_bytes <= 4 * 1024 * 1024 else 12
        read_q: queue.Queue[tuple[bytearray | torch.Tensor, torch.Tensor | None] | None] = queue.Queue(maxsize=pool_size)
        write_q: queue.Queue[OutputFrame | None] = queue.Queue(maxsize=max(6, self.multiplier * 4))
        # Reuse a fixed pool of pinned host buffers to avoid per-frame cudaHostAlloc/Free driver locks.
        use_pool = self.stream is not None
        free_q: queue.Queue[torch.Tensor] | None = None
        if use_pool:
            free_q = queue.Queue(maxsize=pool_size)
            for _ in range(pool_size):
                free_q.put(torch.empty(self.input_shape, dtype=torch.uint8, pin_memory=True))
        inflight: deque[tuple[torch.Tensor, torch.cuda.Event]] = deque()

        def release_input(buf: bytearray | torch.Tensor, *, synced: bool = False) -> None:
            if not use_pool or free_q is None or not isinstance(buf, torch.Tensor):
                return
            if synced:
                free_q.put(buf)
                return
            ev = torch.cuda.Event()
            ev.record(self.stream)
            inflight.append((buf, ev))
            while len(inflight) > 2:
                old_buf, old_ev = inflight.popleft()
                if not old_ev.query():
                    old_ev.synchronize()
                free_q.put(old_buf)

        def put_read(item: tuple[bytearray | torch.Tensor, torch.Tensor | None] | None) -> None:
            while not stop_event.is_set():
                try:
                    read_q.put(item, timeout=0.1)
                    return
                except queue.Full:
                    continue

        def reader_loop() -> None:
            try:
                while not stop_event.is_set():
                    if use_pool and free_q is not None:
                        buf = None
                        while not stop_event.is_set():
                            try:
                                buf = free_q.get(timeout=0.1)
                                break
                            except queue.Empty:
                                continue
                        if buf is None:
                            break
                        n = raw_stdout.readinto(buf.numpy())
                    else:
                        buf = bytearray(self.in_frame_bytes)
                        n = raw_stdout.readinto(buf)
                    if n != self.in_frame_bytes:
                        break
                    thumb = self._thumb_from_cpu(buf) if self.multiplier > 1 else None
                    put_read((buf, thumb))
            except Exception as exc:
                if on_error and not stop_event.is_set():
                    on_error(f"decoder reader error: {exc}")
            finally:
                put_read(None)

        def writer_loop() -> None:
            recent_times: deque[float] = deque()
            try:
                while not stop_event.is_set():
                    try:
                        chunk = write_q.get(timeout=0.1)
                    except queue.Empty:
                        continue
                    if chunk is None:
                        if self.encoder is not None:
                            self.encoder.finish(raw_stdin)
                        break
                    if isinstance(chunk, DownloadedFrame):
                        chunk.ready.synchronize()
                        chunk = chunk.data
                    t_enc = time.perf_counter()
                    if isinstance(chunk, PackedFrame):
                        self.encoder.write(chunk, raw_stdin)
                    else:
                        raw_stdin.write(chunk)
                    enc_ms = (time.perf_counter() - t_enc) * 1000.0
                    self.stats.encode_ms = (
                        enc_ms if self.stats.frames_out == 0 else self.stats.encode_ms * 0.9 + enc_ms * 0.1
                    )
                    self.stats.frames_out += 1
                    now = time.perf_counter()
                    recent_times.append(now)
                    cutoff = now - 2.0
                    while len(recent_times) > 2 and recent_times[0] < cutoff:
                        recent_times.popleft()
                    window = now - recent_times[0]
                    if len(recent_times) >= 4 and window > 0.2:
                        self.stats.current_out_fps = (len(recent_times) - 1) / window
                    else:
                        elapsed = now - self.stats.started_at
                        if elapsed > 0.2:
                            self.stats.current_out_fps = self.stats.frames_out / elapsed
            except Exception as exc:
                if on_error and not stop_event.is_set():
                    on_error(f"encoder writer error: {exc}")
                    stop_event.set()
            finally:
                try:
                    raw_stdin.close()
                except Exception:
                    pass

        def put_write(data: OutputFrame | None) -> bool:
            t_w = time.perf_counter()
            while not stop_event.is_set() and writer_t.is_alive():
                try:
                    write_q.put(data, timeout=0.1)
                    if data is not None:
                        w_ms = (time.perf_counter() - t_w) * 1000.0
                        self.stats.write_wait_ms = self.stats.write_wait_ms * 0.9 + w_ms * 0.1
                    return True
                except queue.Full:
                    continue
            return False

        reader_t = threading.Thread(target=reader_loop, daemon=True, name="rife-reader")
        writer_t = threading.Thread(target=writer_loop, daemon=True, name="rife-writer")
        reader_t.start()
        writer_t.start()

        try:
            if self.multiplier == 1:
                # RTX-only playback has no frame pairs. Submit each enhanced
                # frame immediately, including duplicates and the final frame.
                while not stop_event.is_set():
                    try:
                        item = read_q.get(timeout=0.1)
                    except queue.Empty:
                        continue
                    if item is None:
                        break
                    raw, _ = item
                    if not self.stats.frames_in:
                        self.stats.started_at = time.perf_counter()
                    self.stats.frames_in += 1
                    _, out_frame, _ = self._bytes_to_gpu(raw)
                    release_input(raw)
                    if not put_write(out_frame):
                        break
                return

            # Each replay consumes both fixed slots and packs the output before
            # the next frame can reuse the same temporary storage.
            directions = {}
            graph_pool = None
            capture_slots = self.stream is not None and self.multiplier == 2 and not self.nvfg
            selector = None
            if self.cadence.pattern != "none":
                selector = FrameSelector(self.cadence, self.multiplier, self.in_width, self.in_height)
            def output_ticks(frame):
                if selector is None:
                    return self.multiplier
                pixels = (frame.numpy() if isinstance(frame, torch.Tensor)
                          else torch.frombuffer(frame, dtype=torch.uint8).view(self.input_shape).numpy())
                return selector.accept(pixels)

            warmups = 0
            first_item = None
            while not stop_event.is_set():
                try:
                    first_item = read_q.get(timeout=0.1)
                    break
                except queue.Empty:
                    continue

            if first_item is not None and not stop_event.is_set():
                prev_bytes, prev_thumb = first_item
                self.stats.started_at = time.perf_counter()
                self.stats.frames_in = 1
                output_ticks(prev_bytes)
                i1, prev_out_bytes, m1 = self._bytes_to_gpu(prev_bytes)
                release_input(prev_bytes)

                while not stop_event.is_set():
                    t_r = time.perf_counter()
                    cur_item = None
                    got_item = False
                    while not stop_event.is_set():
                        try:
                            cur_item = read_q.get(timeout=0.1)
                            got_item = True
                            break
                        except queue.Empty:
                            continue
                    if not got_item:
                        break
                    r_ms = (time.perf_counter() - t_r) * 1000.0
                    self.stats.read_wait_ms = self.stats.read_wait_ms * 0.85 + r_ms * 0.15
                    if cur_item is None:
                        break
                    cur_bytes, cur_thumb = cur_item

                    ticks = output_ticks(cur_bytes)
                    if not ticks:
                        self.stats.dups_skipped += 1
                        release_input(cur_bytes, synced=True)
                        continue
                    self.stats.frames_in += 1
                    i0, m0 = i1, m1
                    if not put_write(prev_out_bytes):
                        break

                    t_g = time.perf_counter()
                    i1, cur_out_bytes, m1 = self._bytes_to_gpu(cur_bytes)
                    release_input(cur_bytes)
                    if ticks == 1:
                        prev_thumb = cur_thumb
                        prev_out_bytes = cur_out_bytes
                        continue
                    timesteps = self._timesteps if ticks == self.multiplier else (0.5,)
                    if prev_thumb is not None and cur_thumb is not None:
                        action = self._classify_pair_cpu(prev_thumb, cur_thumb)
                    else:
                        action = self._classify_pair(i0, i1)
                    prev_thumb = cur_thumb

                    if action != "interpolate":
                        if action == "duplicate":
                            self.stats.dups_skipped += 1
                        else:
                            self.stats.cuts_skipped += 1
                        for _ in timesteps:
                            if not put_write(prev_out_bytes):
                                break
                    else:
                        motion_kwargs = (
                            {"motion0": m0, "motion1": m1}
                            if self.lite422 and m0 is not None and m1 is not None
                            else {}
                        )
                        fused_nv12 = (
                            self.lite422
                            and self.encoder is not None
                            and self.width % 2 == 0
                            and self.height % 2 == 0
                        )
                        if capture_slots and warmups >= 4:
                            ptr = i0.data_ptr()
                            if ptr not in directions:
                                captured = torch.cuda.CUDAGraph()
                                try:
                                    with torch.cuda.graph(captured, pool=graph_pool, stream=self.stream,
                                                          capture_error_mode="thread_local"):
                                        if fused_nv12:
                                            self.model.estimate_motion(i0, i1, timestep=0.5, **motion_kwargs)
                                            result = None
                                        else:
                                            result = self.model.inference(i0, i1, timestep=0.5, **motion_kwargs)
                                    graph_pool = captured.pool()
                                    directions[ptr] = captured, result
                                except RuntimeError as exc:
                                    _log.warning("RIFE CUDA capture unavailable, using eager inference: %s", exc)
                                    capture_slots = False
                            if capture_slots:
                                captured, result = directions[ptr]
                                captured.replay()
                                out_frame = (
                                    self.encoder.wrap_nv12(self.model.render_nv12(i0, i1))
                                    if fused_nv12
                                    else self._gpu_to_bytes(result)
                                )
                                if not put_write(out_frame):
                                    break
                                prev_out_bytes = cur_out_bytes
                                continue
                        # 4x predicts three distinct instants from the same original pair.
                        n_steps = len(timesteps)
                        fg_mult = n_steps + 1 if n_steps in (1, 3) else 0
                        for step_idx, t_val in enumerate(timesteps, start=1):
                            if self.nvfg:
                                if self.truehdr is not None and self.encoder is not None and self.encoder.hdr10:
                                    mid = self.model.inference(
                                        i0, i1, timestep=t_val,
                                        multiplier=fg_mult, frame_index=step_idx,
                                    )
                                    out_frame = self.encoder.wrap_p010(self.truehdr.process_to_p010(mid))
                                elif self.encoder is not None and self.width % 2 == 0 and self.height % 2 == 0:
                                    out_frame = self.encoder.wrap_nv12(
                                        self.model.inference_nv12(
                                            i0, i1, timestep=t_val,
                                            multiplier=fg_mult, frame_index=step_idx,
                                        )
                                    )
                                else:
                                    out_frame = self._gpu_to_bytes(
                                        self.model.inference(
                                            i0, i1, timestep=t_val,
                                            multiplier=fg_mult, frame_index=step_idx,
                                        )
                                    )
                            elif fused_nv12:
                                self.model.estimate_motion(i0, i1, timestep=t_val, **motion_kwargs)
                                out_frame = self.encoder.wrap_nv12(self.model.render_nv12(i0, i1))
                            else:
                                mid = self.model.inference(i0, i1, timestep=t_val, **motion_kwargs)
                                out_frame = self._gpu_to_bytes(mid)
                            if not put_write(out_frame):
                                break
                        g_ms = (time.perf_counter() - t_g) * 1000.0
                        self.stats.gpu_ms = self.stats.gpu_ms * 0.85 + g_ms * 0.15
                        warmups += 1

                    prev_out_bytes = cur_out_bytes

                if not stop_event.is_set() and first_item is not None:
                    for _ in range(selector.tail() if selector else 1):
                        if not put_write(prev_out_bytes):
                            break
        except Exception as exc:
            if on_error and not stop_event.is_set():
                stage = "RTX" if self.multiplier == 1 else ("NV 均衡" if self.nvfg else "RIFE")
                on_error(f"{stage} worker error: {exc}")
        finally:
            put_write(None)
            reader_t.join(timeout=2.0)
            writer_t.join()
            self.close()
