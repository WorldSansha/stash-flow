"""NVIDIA VFX SDK 1.3+ Temporal AI Denoising (Denoising with inter-frame State)."""

from __future__ import annotations

import ctypes as ct
from functools import lru_cache
from typing import Literal

import torch

from nvvfx_enhancer import (
    NVCV_BGR,
    NVCV_F32,
    NVCV_GPU,
    NVCV_PLANAR,
    NvCVImage,
    _load_vfx_dlls,
    get_sdk_dir,
    is_vsr_sdk,
)

TemporalDenoiseMode = Literal["off", "light", "strong"]


@lru_cache(maxsize=1)
def is_temporal_denoise_available() -> bool:
    if not is_vsr_sdk() or not torch.cuda.is_available():
        return False
    sdk_dir = get_sdk_dir()
    if sdk_dir is None:
        return False
    dll_path = sdk_dir / "features" / "nvvfxdenoising" / "bin" / "nvVFXDenoising.dll"
    if not dll_path.is_file():
        return False
    models_dir = sdk_dir / "bin" / "models"
    return any(models_dir.glob("Denoise-*.engine.trtpkg"))


def supports_temporal_denoise_size(width: int, height: int) -> bool:
    return (
        160 <= width <= 1920
        and 90 <= height <= 1080
        and width % 2 == 0
        and height % 2 == 0
    )


class NvVfxTemporalDenoiser:
    """Stateful temporal AI denoiser operating on GPU RGB24 frames (1:1 resolution)."""

    def __init__(
        self,
        device: torch.device,
        width: int,
        height: int,
        *,
        strong: bool = False,
    ) -> None:
        if not is_temporal_denoise_available():
            raise RuntimeError("NVIDIA VFX Temporal Denoising is unavailable")
        if not supports_temporal_denoise_size(width, height):
            raise ValueError(f"Unsupported Temporal Denoising size: {width}x{height}")

        self.width = width
        self.height = height
        self.strong = strong
        with torch.cuda.device(device):
            self.device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.current_stream(self.device)
            self._stream.query()

            self._cv, self._vfx, models_dir = _load_vfx_dlls()
            self._vfx.NvVFX_AllocateState.argtypes = [ct.c_void_p, ct.POINTER(ct.c_void_p)]
            self._vfx.NvVFX_AllocateState.restype = ct.c_int
            self._vfx.NvVFX_SetStateObjectHandleArray.argtypes = [
                ct.c_void_p, ct.c_char_p, ct.POINTER(ct.c_void_p),
            ]
            self._vfx.NvVFX_SetStateObjectHandleArray.restype = ct.c_int
            self._vfx.NvVFX_DeallocateState.argtypes = [ct.c_void_p, ct.c_void_p]
            self._vfx.NvVFX_DeallocateState.restype = ct.c_int
            self._vfx.NvVFX_ResetState.argtypes = [ct.c_void_p, ct.c_void_p]
            self._vfx.NvVFX_ResetState.restype = ct.c_int

            self._handle = ct.c_void_p()
            self._state = ct.c_void_p()
            st = self._vfx.NvVFX_CreateEffect(b"Denoising", ct.byref(self._handle))
            if st != 0:
                raise RuntimeError(f"NvVFX_CreateEffect(Denoising) failed: {st}")

            try:
                self._gpu_u8 = torch.empty((height, width, 3), dtype=torch.uint8, device=self.device).contiguous()
                self._src_f32 = torch.empty((3, height, width), dtype=torch.float32, device=self.device).contiguous()
                self._dst_f32 = torch.empty((3, height, width), dtype=torch.float32, device=self.device).contiguous()
                self._out_u8 = torch.empty((height, width, 3), dtype=torch.uint8, device=self.device).contiguous()
                self._out_cpu = torch.empty((height, width, 3), dtype=torch.uint8, device="cpu", pin_memory=True)

                self._src_im = NvCVImage()
                self._dst_im = NvCVImage()
                pitch = width * 4
                for im, buf, name in (
                    (self._src_im, self._src_f32, "src"),
                    (self._dst_im, self._dst_f32, "dst"),
                ):
                    st = self._cv.NvCVImage_Init(
                        ct.byref(im), width, height, pitch, ct.c_void_p(buf.data_ptr()),
                        NVCV_BGR, NVCV_F32, NVCV_PLANAR, NVCV_GPU,
                    )
                    if st != 0:
                        raise RuntimeError(f"NvCVImage_Init(denoise {name}) failed: {st}")

                st = self._vfx.NvVFX_SetString(self._handle, b"ModelDir", str(models_dir).encode("utf-8"))
                st |= self._vfx.NvVFX_SetCudaStream(
                    self._handle, b"CudaStream", ct.c_void_p(self._stream.cuda_stream),
                )
                st |= self._vfx.NvVFX_SetF32(self._handle, b"Strength", ct.c_float(1.0 if strong else 0.0))
                st |= self._vfx.NvVFX_SetImage(self._handle, b"SrcImage0", ct.byref(self._src_im))
                st |= self._vfx.NvVFX_SetImage(self._handle, b"DstImage0", ct.byref(self._dst_im))
                if st != 0:
                    raise RuntimeError(f"NvVFX setup(Denoising) failed: {st}")

                st = self._vfx.NvVFX_Load(self._handle)
                if st != 0:
                    raise RuntimeError(f"NvVFX_Load(Denoising) failed: {st}")

                st = self._vfx.NvVFX_AllocateState(self._handle, ct.byref(self._state))
                if st != 0:
                    raise RuntimeError(f"NvVFX_AllocateState(Denoising) failed: {st}")

                self._state_arr = (ct.c_void_p * 1)(self._state)
                st = self._vfx.NvVFX_SetStateObjectHandleArray(self._handle, b"State", self._state_arr)
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetStateObjectHandleArray(Denoising) failed: {st}")
            except Exception:
                self.close()
                raise

    def reset(self) -> None:
        if self._handle.value and self._state.value:
            self._vfx.NvVFX_ResetState(self._handle, self._state)

    @torch.inference_mode()
    def process_frame(self, cpu_rgb: torch.Tensor) -> torch.Tensor:
        """Accept a CPU uint8 (H, W, 3) RGB24 frame and return a denoised CPU RGB24 frame."""
        self._gpu_u8.copy_(cpu_rgb, non_blocking=True)
        # RGB HWC u8 [0..255] -> BGR CHW f32 [0..1]
        self._src_f32[0].copy_(self._gpu_u8[:, :, 2]).mul_(1.0 / 255.0)
        self._src_f32[1].copy_(self._gpu_u8[:, :, 1]).mul_(1.0 / 255.0)
        self._src_f32[2].copy_(self._gpu_u8[:, :, 0]).mul_(1.0 / 255.0)
        st = self._vfx.NvVFX_Run(self._handle, 1)
        if st != 0:
            raise RuntimeError(f"NvVFX_Run(Denoising) failed: {st}")
        # BGR CHW f32 [0..1] -> RGB HWC u8 [0..255]
        self._out_u8[:, :, 0].copy_(self._dst_f32[2].clamp_(0.0, 1.0).mul_(255.0).round_())
        self._out_u8[:, :, 1].copy_(self._dst_f32[1].clamp_(0.0, 1.0).mul_(255.0).round_())
        self._out_u8[:, :, 2].copy_(self._dst_f32[0].clamp_(0.0, 1.0).mul_(255.0).round_())
        self._out_cpu.copy_(self._out_u8, non_blocking=False)
        return self._out_cpu

    def close(self) -> None:
        if getattr(self, "_stream", None) is not None:
            try:
                self._stream.synchronize()
            except Exception:
                pass
        if getattr(self, "_handle", None) and self._handle.value:
            if getattr(self, "_state", None) and self._state.value:
                try:
                    self._vfx.NvVFX_DeallocateState(self._handle, self._state)
                except Exception:
                    pass
                self._state = ct.c_void_p()
            try:
                self._vfx.NvVFX_DestroyEffect(self._handle)
            except Exception:
                pass
            self._handle = ct.c_void_p()
        self._gpu_u8 = None
        self._src_f32 = None
        self._dst_f32 = None
        self._out_u8 = None
        self._out_cpu = None
