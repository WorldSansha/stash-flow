"""NVIDIA VFX SDK 1.3+ VideoFrameGeneration interpolation engine."""

from __future__ import annotations

import ctypes as ct
import logging
import os
from pathlib import Path
from typing import Literal

import torch

from nvvfx_cuda import SuperResConverter
from nvvfx_enhancer import (
    NVCV_CHUNKY,
    NVCV_GPU,
    NVCV_RGBA,
    NVCV_U8,
    NvCVImage,
    _load_vfx_dlls,
    get_sdk_dir,
    is_vsr_sdk,
)

_log = logging.getLogger(__name__)

InterpEngineMode = Literal["rife", "nvfg_low", "nvfg_med", "nvfg_high"]
NV_BALANCED: InterpEngineMode = "nvfg_med"

_MODE_MAP: dict[str, int] = {
    "nvfg_low": 0,
    "nvfg_med": 1,
    "nvfg_high": 2,
}


def is_framegen_available(sdk: Path | None = None) -> bool:
    if os.name != "nt" or not torch.cuda.is_available():
        return False
    root = sdk if sdk is not None else get_sdk_dir()
    if root is None or not is_vsr_sdk(root):
        return False
    return (
        root / "features" / "nvvfxvideoframegeneration" / "bin" / "nvVFXVideoFrameGeneration.dll"
    ).exists()


class NvVfxFrameGen:
    """Drop-in CUDA frame interpolation engine backed by NVIDIA VideoFrameGeneration."""

    fp16 = True
    version = 1.3

    def __init__(
        self,
        device: torch.device,
        width: int,
        height: int,
        engine_mode: InterpEngineMode = NV_BALANCED,
        multiplier: int = 2,
    ) -> None:
        if not is_framegen_available():
            raise RuntimeError("NVIDIA VideoFrameGeneration is unavailable")
        if engine_mode not in _MODE_MAP:
            raise ValueError(f"Unsupported VideoFrameGeneration mode: {engine_mode}")

        self.width = width
        self.height = height
        self.mw = width
        self.mh = height
        self.engine_mode = engine_mode
        self._multiplier = multiplier
        self._mode_val = _MODE_MAP[engine_mode]

        with torch.cuda.device(device):
            self.device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.current_stream(self.device)
            self._stream.query()

            self._cv, self._vfx, _ = _load_vfx_dlls()
            self._vfx.NvVFX_SetF32.argtypes = [ct.c_void_p, ct.c_char_p, ct.c_float]
            self._vfx.NvVFX_SetF32.restype = ct.c_int

            self._handle = ct.c_void_p()
            st = self._vfx.NvVFX_CreateEffect(b"VideoFrameGeneration", ct.byref(self._handle))
            if st != 0:
                raise RuntimeError(f"NvVFX_CreateEffect(VideoFrameGeneration) failed: {st}")

            try:
                self._rgba0 = torch.empty((height, width, 4), dtype=torch.uint8, device=self.device).contiguous()
                self._rgba1 = torch.empty((height, width, 4), dtype=torch.uint8, device=self.device).contiguous()
                self._rgba_out = torch.empty((height, width, 4), dtype=torch.uint8, device=self.device).contiguous()

                self._img0 = NvCVImage()
                self._img1 = NvCVImage()
                self._img_out = NvCVImage()
                pitch = width * 4
                for img, buf, name in (
                    (self._img0, self._rgba0, b"SrcImage0"),
                    (self._img1, self._rgba1, b"SrcImage1"),
                    (self._img_out, self._rgba_out, b"DstImage0"),
                ):
                    st = self._cv.NvCVImage_Init(
                        ct.byref(img), width, height, pitch, ct.c_void_p(buf.data_ptr()),
                        NVCV_RGBA, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
                    )
                    if st != 0:
                        raise RuntimeError(f"NvCVImage_Init({name.decode()}) failed: {st}")
                    st = self._vfx.NvVFX_SetImage(self._handle, name, ct.byref(img))
                    if st != 0:
                        raise RuntimeError(f"NvVFX_SetImage({name.decode()}) failed: {st}")

                st = self._vfx.NvVFX_SetU32(self._handle, b"Mode", self._mode_val)
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetU32(Mode={self._mode_val}) failed: {st}")
                st = self._vfx.NvVFX_SetU32(self._handle, b"FrameMultiplier", 0)
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetU32(FrameMultiplier=0) failed: {st}")
                # Best-effort enable built-in AI shot-change detection.
                self._vfx.NvVFX_SetU32(self._handle, b"AutomaticShotChangeDetectionEnabled", 1)
                st = self._vfx.NvVFX_SetCudaStream(
                    self._handle, b"CudaStream", ct.c_void_p(self._stream.cuda_stream)
                )
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetCudaStream failed: {st}")
                st = self._vfx.NvVFX_Load(self._handle)
                if st != 0:
                    raise RuntimeError(f"NvVFX_Load(VideoFrameGeneration) failed: {st}")

                self._last_pair_ptrs: tuple[int, int] = (0, 0)
                self._converter = SuperResConverter(self.device, width, height, width, height)
            except Exception:
                self.close()
                raise

    def reset_pair_cache(self) -> None:
        self._last_pair_ptrs = (0, 0)

    def _prepare_pair(self, img0: torch.Tensor, img1: torch.Tensor) -> None:
        pair_ptrs = (img0.data_ptr(), img1.data_ptr())
        if pair_ptrs == self._last_pair_ptrs:
            return
        if img0.dtype == torch.uint8 and img0.ndim == 3 and img0.shape == (self.height, self.width, 4):
            # Native RGBA8 zero-copy bind: point SrcImage0/SrcImage1 directly at the
            # caller's double-buffered RGBA8 slots instead of copying 66 MB per pair.
            pitch = self.width * 4
            for img_desc, src, name in ((self._img0, img0, b"SrcImage0"), (self._img1, img1, b"SrcImage1")):
                st = self._cv.NvCVImage_Init(
                    ct.byref(img_desc), self.width, self.height, pitch, ct.c_void_p(src.data_ptr()),
                    NVCV_RGBA, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
                )
                if st != 0:
                    raise RuntimeError(f"NvCVImage_Init({name.decode()}) failed: {st}")
                st = self._vfx.NvVFX_SetImage(self._handle, name, ct.byref(img_desc))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetImage({name.decode()}) failed: {st}")
        else:
            self._converter.convert_rgb_f16_to_rgba(img0, self._rgba0, self._stream)
            self._converter.convert_rgb_f16_to_rgba(img1, self._rgba1, self._stream)
            pitch = self.width * 4
            for img_desc, buf, name in ((self._img0, self._rgba0, b"SrcImage0"), (self._img1, self._rgba1, b"SrcImage1")):
                st = self._cv.NvCVImage_Init(
                    ct.byref(img_desc), self.width, self.height, pitch, ct.c_void_p(buf.data_ptr()),
                    NVCV_RGBA, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
                )
                if st != 0:
                    raise RuntimeError(f"NvCVImage_Init({name.decode()}) failed: {st}")
                st = self._vfx.NvVFX_SetImage(self._handle, name, ct.byref(img_desc))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetImage({name.decode()}) failed: {st}")
        self._last_pair_ptrs = pair_ptrs

    def _run_pair(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float,
        *,
        multiplier: int = 0,
        frame_index: int = 0,
    ) -> None:
        if not self._handle or not self._handle.value:
            raise RuntimeError("VideoFrameGeneration is closed")
        self._prepare_pair(img0, img1)
        if multiplier >= 2 and frame_index >= 1:
            st = self._vfx.NvVFX_SetU32(self._handle, b"FrameMultiplier", int(multiplier))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetU32(FrameMultiplier={multiplier}) failed: {st}")
            st = self._vfx.NvVFX_SetU32(self._handle, b"FrameIndex", int(frame_index))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetU32(FrameIndex={frame_index}) failed: {st}")
        else:
            st = self._vfx.NvVFX_SetU32(self._handle, b"FrameMultiplier", 0)
            if st != 0:
                raise RuntimeError(f"NvVFX_SetU32(FrameMultiplier=0) failed: {st}")
            st = self._vfx.NvVFX_SetF32(self._handle, b"Timestep", float(timestep))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetF32(Timestep={timestep}) failed: {st}")
        st = self._vfx.NvVFX_Run(self._handle, 1)
        if st != 0:
            raise RuntimeError(f"NvVFX_Run(VideoFrameGeneration) failed: {st}")

    @torch.inference_mode()
    def inference_nv12(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float = 0.5,
        *,
        multiplier: int = 0,
        frame_index: int = 0,
    ) -> torch.Tensor:
        self._run_pair(img0, img1, timestep, multiplier=multiplier, frame_index=frame_index)
        nv12 = torch.empty((self.height * 3 // 2, self.width), dtype=torch.uint8, device=self.device)
        self._converter.convert_from_rgba_and_nv12(self._rgba_out, None, nv12, self._stream)
        return nv12

    @torch.inference_mode()
    def inference(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float = 0.5,
        *,
        multiplier: int = 0,
        frame_index: int = 0,
    ) -> torch.Tensor:
        self._run_pair(img0, img1, timestep, multiplier=multiplier, frame_index=frame_index)
        if img0.dtype == torch.uint8 and img0.ndim == 3 and img0.shape == (self.height, self.width, 4):
            return self._rgba_out.clone()
        out = torch.zeros_like(img0)
        self._converter.convert_from_rgba(self._rgba_out, out, self._stream)
        return out

    def close(self) -> None:
        if getattr(self, "_stream", None) is not None:
            try:
                self._stream.synchronize()
            except Exception:
                pass
        if getattr(self, "_converter", None) is not None:
            self._converter.close()
            self._converter = None
        if getattr(self, "_handle", None) and self._handle.value:
            try:
                self._vfx.NvVFX_DestroyEffect(self._handle)
            except Exception:
                pass
            self._handle = ct.c_void_p()
        self._rgba0 = self._rgba1 = self._rgba_out = None
