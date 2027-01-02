"""Feed GPU NV12 frames to NVENC and send only compressed H.264 to FFmpeg."""

from __future__ import annotations

import ctypes as ct
from collections import deque
from contextlib import contextmanager
from typing import BinaryIO

import torch

if __package__:
    from .nvenc_pack import Pack420, check
else:
    from nvenc_pack import Pack420, check


class _Plane:
    def __init__(
        self,
        address: int,
        shape: tuple[int, int, int],
        *,
        typestr: str = "|u1",
        strides: tuple[int, int, int] | None = None,
    ) -> None:
        self.__cuda_array_interface__ = {
            "shape": shape,
            "strides": strides if strides is not None else (shape[1] * shape[2], shape[2], 1),
            "typestr": typestr,
            "data": (address, False),
            "version": 3,
        }


class PackedFrame:
    """Own both the NV12/P010 storage and its producer event across the writer queue."""

    def __init__(self, surface: torch.Tensor, ready: torch.cuda.Event, *, p010: bool = False) -> None:
        self.surface = surface
        self.ready = ready
        address = surface.data_ptr()
        rows, width = surface.shape
        height = rows * 2 // 3
        if p010:
            # PyNvVideoCodec's P010 CUDA-array validator expects typestr="|u2"
            # and strides=(width*2, 2, 1) on both Y and interleaved UV planes.
            p010_strides = (width * 2, 2, 1)
            self._planes = [
                _Plane(address, (height, width, 1), typestr="|u2", strides=p010_strides),
                _Plane(address + height * width * 2, (height // 2, width // 2, 2), typestr="|u2", strides=p010_strides),
            ]
        else:
            self._planes = [
                _Plane(address, (height, width, 1)),
                _Plane(address + height * width, (height // 2, width // 2, 2)),
            ]

    def cuda(self) -> list[_Plane]:
        return self._planes


class DirectEncoder:
    """Pack on the inference thread, write and drain on one writer, then close."""

    def __init__(self, device: torch.device, fps: float, bitrate_mbps: int, gop: int,
                 *, width: int = 3840, height: int = 2160, hdr10: bool = False) -> None:
        import PyNvVideoCodec as nvc

        if device.type != "cuda":
            raise ValueError("Direct encoding requires CUDA")
        self.hdr10 = hdr10
        self._driver = ct.WinDLL("nvcuda.dll")
        self._context = ct.c_void_p()
        self._pending: deque[PackedFrame] = deque()
        self._finished = False
        self._encoder = None
        with torch.cuda.device(device):
            self._device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.Stream(device=self._device)
            # A pooled stream may already exist on another thread. Enter the
            # CUDA runtime once here to bind this thread's primary context.
            self._stream.query()
            check(self._driver.cuCtxGetCurrent(ct.byref(self._context)), "cuCtxGetCurrent")
            if not self._context.value:
                raise RuntimeError("Missing PyTorch CUDA context")
            self._packer = None if hdr10 else Pack420(self._driver, self._device, width=width, height=height)
            try:
                # Supplying CQ can silently clear both bitrate fields in the binding.
                average = bitrate_mbps * 1_000_000
                peak = round(bitrate_mbps * 1.5) * 1_000_000
                # On single-NVENC GPUs, 4K H.264 P3/P4 caps around ~104 fps while P2 reaches ~277 fps.
                preset = "P2" if ((width >= 3840 or height >= 2160) and fps > 80.0) else "P3"
                with torch.cuda.stream(self._stream):
                    self._encoder = nvc.CreateEncoder(
                        width, height, "P010" if hdr10 else "NV12", False, gpu_id=self._device.index,
                        cudacontext=self._context.value, cudastream=self._stream.cuda_stream,
                        codec="hevc" if hdr10 else "h264",
                        profile="main10" if hdr10 else "high",
                        preset=preset, tuning_info="low_latency",
                        # Integer nominal rate for NVENC. FFmpeg assigns exact timestamps.
                        fps=round(fps), gop=gop, bf=0, rc="vbr", bitrate=average,
                        maxbitrate=peak, vbvbufsize=2 * average,
                    )
                    params = self._encoder.GetEncodeReconfigureParams()
                    if (params.averageBitrate != average or params.maxBitRate != peak
                            or params.vbvBufferSize != 2 * average or params.targetQuality != 0):
                        raise RuntimeError("NVENC did not accept the requested VBR settings")
            except Exception:
                self.close()
                raise

    @contextmanager
    def _bound(self):
        # CUDA's current context is thread-local. Restore the caller's on exit.
        check(self._driver.cuCtxPushCurrent_v2(self._context), "cuCtxPushCurrent")
        try:
            yield
        finally:
            check(self._driver.cuCtxPopCurrent_v2(ct.byref(ct.c_void_p())), "cuCtxPopCurrent")

    def pack(self, tensor: torch.Tensor) -> PackedFrame:
        if self._finished:
            raise RuntimeError("Encoder has been drained")
        with self._bound():
            stream = torch.cuda.current_stream(self._device)
            surface = self._packer(tensor, stream)
            return PackedFrame(surface, stream.record_event())

    def wrap_nv12(self, surface: torch.Tensor) -> PackedFrame:
        if self._finished:
            raise RuntimeError("Encoder has been drained")
        with self._bound():
            stream = torch.cuda.current_stream(self._device)
            surface.record_stream(stream)
            return PackedFrame(surface, stream.record_event())

    def wrap_p010(self, surface: torch.Tensor) -> PackedFrame:
        if self._finished:
            raise RuntimeError("Encoder has been drained")
        with self._bound():
            stream = torch.cuda.current_stream(self._device)
            surface.record_stream(stream)
            return PackedFrame(surface, stream.record_event(), p010=True)

    def _emit(self, packets, raw_stdin: BinaryIO) -> None:
        for packet in packets:
            # No B frames. Each completed access unit releases one input in FIFO order.
            self._pending.popleft()
            raw_stdin.write(bytes(packet["data"]))

    def write(self, frame: PackedFrame, raw_stdin: BinaryIO) -> None:
        if self._finished:
            raise RuntimeError("Encoder has been drained")
        with self._bound(), torch.cuda.stream(self._stream):
            frame.ready.synchronize()
            frame.surface.record_stream(self._stream)
            self._pending.append(frame)
            self._emit(self._encoder.Encode(frame), raw_stdin)

    def finish(self, raw_stdin: BinaryIO) -> None:
        if self._finished:
            return
        self._finished = True
        with self._bound(), torch.cuda.stream(self._stream):
            self._emit(self._encoder.EndEncode(), raw_stdin)
            if self._pending:
                raise RuntimeError(f"NVENC did not return {len(self._pending)} frame(s)")

    def close(self) -> None:
        """Release native resources after the producer and writer have exited."""
        if self._encoder is None and self._packer is None:
            return
        self._finished = True
        with self._bound():
            self._encoder = None
            self._pending.clear()
            if self._packer is not None:
                self._packer.close()
                self._packer = None
            self._stream = None
