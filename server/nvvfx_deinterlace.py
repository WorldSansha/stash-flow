"""NVIDIA VFX SDK 1.3+ AI VideoDeinterlacing (3-frame sliding window)."""

from __future__ import annotations

import ctypes as ct
from pathlib import Path
from typing import Literal

import torch

from nvvfx_enhancer import (
    NVCV_CHUNKY,
    NVCV_GPU,
    NVCV_U8,
    NvCVImage,
    _load_vfx_dlls,
    get_sdk_dir,
    is_vsr_sdk,
)

DeinterlaceMode = Literal["off", "auto", "on"]

NVCV_RGB = 4


def is_deinterlace_available(sdk: Path | None = None) -> bool:
    root = sdk if sdk is not None else get_sdk_dir()
    if root is None or not is_vsr_sdk(root):
        return False
    return (
        root / "features" / "nvvfxvideodeinterlacing" / "bin" / "nvVFXVideoDeinterlacing.dll"
    ).exists()


def supports_deinterlace_size(width: int, height: int) -> bool:
    return (
        128 <= width <= 1920
        and 256 <= height <= 1080
        and width % 4 == 0
        and height % 8 == 0
    )


class NvVfxDeinterlacer:
    """AI temporal deinterlacer operating on GPU RGB24 frames (MODE_FRAME, 1:1 FPS)."""

    def __init__(
        self,
        device: torch.device,
        width: int,
        height: int,
        *,
        bff: bool = False,
    ) -> None:
        if not is_deinterlace_available():
            raise RuntimeError("NVIDIA VideoDeinterlacing is unavailable")
        if not supports_deinterlace_size(width, height):
            raise ValueError(f"Unsupported VideoDeinterlacing size: {width}x{height}")

        self.width = width
        self.height = height
        with torch.cuda.device(device):
            self.device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.current_stream(self.device)
            self._stream.query()

            self._cv, self._vfx, models_dir = _load_vfx_dlls()
            self._handle = ct.c_void_p()
            st = self._vfx.NvVFX_CreateEffect(b"VideoDeinterlacing", ct.byref(self._handle))
            if st != 0:
                raise RuntimeError(f"NvVFX_CreateEffect(VideoDeinterlacing) failed: {st}")

            try:
                self._ring = [
                    torch.empty((height, width, 3), dtype=torch.uint8, device=self.device).contiguous()
                    for _ in range(3)
                ]
                self._dst = torch.empty((height, width, 3), dtype=torch.uint8, device=self.device).contiguous()
                self._out_cpu = torch.empty((height, width, 3), dtype=torch.uint8, device="cpu", pin_memory=True)
                self._imgs = [NvCVImage() for _ in range(4)]
                pitch = width * 3
                for idx, buf in enumerate((*self._ring, self._dst)):
                    st = self._cv.NvCVImage_Init(
                        ct.byref(self._imgs[idx]), width, height, pitch, ct.c_void_p(buf.data_ptr()),
                        NVCV_RGB, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
                    )
                    if st != 0:
                        raise RuntimeError(f"NvCVImage_Init(deinterlace {idx}) failed: {st}")

                st = self._vfx.NvVFX_SetString(self._handle, b"ModelDir", str(models_dir).encode("utf-8"))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetString(ModelDir) failed: {st}")
                st = self._vfx.NvVFX_SetU32(self._handle, b"InputWidth", width)
                st |= self._vfx.NvVFX_SetU32(self._handle, b"InputHeight", height)
                st |= self._vfx.NvVFX_SetU32(self._handle, b"Mode", 0)
                st |= self._vfx.NvVFX_SetU32(self._handle, b"FieldOrder", 1 if bff else 0)
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetU32(VideoDeinterlacing) failed: {st}")
                for key, idx in ((b"SrcImage0", 0), (b"SrcImage1", 1), (b"SrcImage2", 2), (b"DstImage0", 3)):
                    st = self._vfx.NvVFX_SetImage(self._handle, key, ct.byref(self._imgs[idx]))
                    if st != 0:
                        raise RuntimeError(f"NvVFX_SetImage({key.decode()}) failed: {st}")
                st = self._vfx.NvVFX_SetCudaStream(
                    self._handle, b"CudaStream", ct.c_void_p(self._stream.cuda_stream)
                )
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetCudaStream(VideoDeinterlacing) failed: {st}")
                st = self._vfx.NvVFX_Load(self._handle)
                if st != 0:
                    raise RuntimeError(f"NvVFX_Load(VideoDeinterlacing) failed: {st}")
                self._primed = False
            except Exception:
                self.close()
                raise

    def reset(self) -> None:
        self._primed = False

    def _run_window(self) -> torch.Tensor:
        st = self._vfx.NvVFX_Run(self._handle, 1)
        if st != 0:
            raise RuntimeError(f"NvVFX_Run(VideoDeinterlacing) failed: {st}")
        self._out_cpu.copy_(self._dst, non_blocking=False)
        return self._out_cpu

    @torch.inference_mode()
    def process_frame(self, cpu_rgb: torch.Tensor) -> torch.Tensor:
        """Accept a CPU uint8 (H, W, 3) RGB24 frame and return a deinterlaced CPU RGB24 frame.

        Uses a 1-frame lookahead window; on the first call primes both prev and cur slots.
        """
        if not self._primed:
            self._ring[0].copy_(cpu_rgb, non_blocking=True)
            self._ring[1].copy_(cpu_rgb, non_blocking=True)
            self._ring[2].copy_(cpu_rgb, non_blocking=True)
            self._primed = True
            return self._run_window()
        # Shift window: prev <- cur, cur <- next, next <- incoming
        self._ring[0].copy_(self._ring[1])
        self._ring[1].copy_(self._ring[2])
        self._ring[2].copy_(cpu_rgb, non_blocking=True)
        return self._run_window()

    def close(self) -> None:
        if getattr(self, "_stream", None) is not None:
            try:
                self._stream.synchronize()
            except Exception:
                pass
        if getattr(self, "_handle", None) and self._handle.value:
            try:
                self._vfx.NvVFX_DestroyEffect(self._handle)
            except Exception:
                pass
            self._handle = ct.c_void_p()
        self._ring = []
        self._dst = None
        self._out_cpu = None
