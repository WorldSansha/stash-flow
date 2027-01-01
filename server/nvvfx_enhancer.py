from __future__ import annotations

import ctypes
import logging
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

import torch

if __package__:
    from .nvvfx_cuda import SuperResConverter
else:
    from nvvfx_cuda import SuperResConverter

_log = logging.getLogger(__name__)

EnhanceMode = Literal["off", "denoise", "denoise_strong", "superres"]

# NvCVImage enum constants (from nvCVImage.h)
NVCV_BGR = 5
NVCV_F32 = 7
NVCV_PLANAR = 1
NVCV_GPU = 1


class NvCVImage(ctypes.Structure):
    _fields_ = [
        ("width", ctypes.c_uint32),
        ("height", ctypes.c_uint32),
        ("pitch", ctypes.c_int32),
        ("pixelFormat", ctypes.c_int32),
        ("componentType", ctypes.c_int32),
        ("pixelBytes", ctypes.c_uint8),
        ("componentBytes", ctypes.c_uint8),
        ("numComponents", ctypes.c_uint8),
        ("planar", ctypes.c_uint8),
        ("gpuMem", ctypes.c_uint8),
        ("colorspace", ctypes.c_uint8),
        ("reserved", ctypes.c_uint8 * 2),
        ("pixels", ctypes.c_void_p),
        ("deletePtr", ctypes.c_void_p),
        ("deleteProc", ctypes.c_void_p),
        ("bufferBytes", ctypes.c_uint64),
    ]


@dataclass(frozen=True)
class VfxGeometryPlan:
    dec_w: int
    dec_h: int
    out_w: int
    out_h: int
    effect_name: str | None  # "SuperRes" | "ArtifactReduction" | None
    effect_mode: int  # 0 = conservative, 1 = aggressive
    label: str  # Human-readable label for telemetry


def get_sdk_dir() -> Path | None:
    env = os.environ.get("NVVFX_SDK_DIR")
    if env:
        return Path(env)
    program_files = os.environ.get("ProgramFiles")
    if not program_files:
        return None
    return Path(program_files) / "NVIDIA Corporation" / "NVIDIA Video Effects"


def is_nvvfx_available() -> bool:
    if os.name != "nt" or not torch.cuda.is_available():
        return False
    sdk = get_sdk_dir()
    return (
        sdk is not None
        and (sdk / "NVVideoEffects.dll").exists()
        and (sdk / "NVCVImage.dll").exists()
        and (sdk / "models").is_dir()
    )


def _even(n: int) -> int:
    return max(2, (n // 2) * 2)


def _align(n: int, step: int) -> int:
    return max(step, (n // step) * step)


def plan_vfx_geometry(
    src_w: int,
    src_h: int,
    max_height: int,
    enhance: EnhanceMode,
) -> VfxGeometryPlan:
    """Decide decoder resolution, VFX effect, and final output resolution."""
    # Baseline output dimensions (downscale-only cap by max_height)
    if max_height > 0 and src_h > max_height:
        base_h = _even(max_height)
        base_w = _even(int(round(src_w * (base_h / src_h))))
    else:
        base_w = _even(src_w)
        base_h = _even(src_h)

    if enhance == "off" or not is_nvvfx_available():
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name=None,
            effect_mode=0,
            label="",
        )

    if enhance == "denoise":
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name="ArtifactReduction",
            effect_mode=0,
            label="RTX 去噪",
        )

    if enhance == "denoise_strong":
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name="ArtifactReduction",
            effect_mode=1,
            label="RTX 强力去噪",
        )

    # enhance == "superres"
    # NVIDIA SuperRes supports 4/3x, 1.5x, 2x, 3x, 4x upscaling.
    # Cap upscaled height at max_height (or 2160p when max_height == 0).
    cap_h = max_height if max_height > 0 else min(2160, src_h * 2)

    # Pick the largest supported SuperRes factor that fits within cap_h
    if src_h * 2 <= cap_h and src_h <= 1080:
        dec_w, dec_h = _even(src_w), _even(src_h)
        out_w, out_h = dec_w * 2, dec_h * 2
        return VfxGeometryPlan(
            dec_w=dec_w,
            dec_h=dec_h,
            out_w=out_w,
            out_h=out_h,
            effect_name="SuperRes",
            effect_mode=1,
            label="RTX 超分 2x",
        )

    if int(round(src_h * 1.5)) <= cap_h and src_h <= 1440:
        # Align to 4 so * 3 / 2 produces even dimensions
        dec_w, dec_h = _align(src_w, 4), _align(src_h, 4)
        out_w, out_h = (dec_w * 3) // 2, (dec_h * 3) // 2
        return VfxGeometryPlan(
            dec_w=dec_w,
            dec_h=dec_h,
            out_w=out_w,
            out_h=out_h,
            effect_name="SuperRes",
            effect_mode=1,
            label="RTX 超分 1.5x",
        )

    if int(round(src_h * 4 / 3)) <= cap_h and src_h <= 1620:
        # Align to 6 so * 4 / 3 produces even dimensions
        dec_w, dec_h = _align(src_w, 6), _align(src_h, 6)
        out_w, out_h = (dec_w * 4) // 3, (dec_h * 4) // 3
        return VfxGeometryPlan(
            dec_w=dec_w,
            dec_h=dec_h,
            out_w=out_w,
            out_h=out_h,
            effect_name="SuperRes",
            effect_mode=1,
            label="RTX 超分 1.33x",
        )

    # Source is already at/above cap_h (e.g. 1080p video with 1080p cap):
    # seamlessly apply NVIDIA ArtifactReduction (Mode=1) to clean compression noise.
    return VfxGeometryPlan(
        dec_w=base_w,
        dec_h=base_h,
        out_w=base_w,
        out_h=base_h,
        effect_name="ArtifactReduction",
        effect_mode=1,
        label="RTX 去噪 (已达上限)",
    )


_DLL_CACHE: tuple[ctypes.CDLL, ctypes.CDLL, Path] | None = None


def _load_vfx_dlls() -> tuple[ctypes.CDLL, ctypes.CDLL, Path]:
    global _DLL_CACHE
    if _DLL_CACHE is not None:
        return _DLL_CACHE

    sdk = get_sdk_dir()
    if sdk is None or not is_nvvfx_available():
        raise RuntimeError("NVIDIA Video Effects SDK unavailable. Check NVVFX_SDK_DIR.")

    os.add_dll_directory(str(sdk))
    cv = ctypes.CDLL(str(sdk / "NVCVImage.dll"))
    vfx = ctypes.CDLL(str(sdk / "NVVideoEffects.dll"))

    cv.NvCVImage_Init.argtypes = [
        ctypes.POINTER(NvCVImage),
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.c_int32,
        ctypes.c_void_p,
        ctypes.c_int32,
        ctypes.c_int32,
        ctypes.c_uint32,
        ctypes.c_uint32,
    ]
    cv.NvCVImage_Init.restype = ctypes.c_int

    vfx.NvVFX_CreateEffect.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    vfx.NvVFX_CreateEffect.restype = ctypes.c_int
    vfx.NvVFX_DestroyEffect.argtypes = [ctypes.c_void_p]
    vfx.NvVFX_DestroyEffect.restype = None
    vfx.NvVFX_SetString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
    vfx.NvVFX_SetString.restype = ctypes.c_int
    vfx.NvVFX_SetU32.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
    vfx.NvVFX_SetU32.restype = ctypes.c_int
    vfx.NvVFX_SetImage.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.POINTER(NvCVImage)]
    vfx.NvVFX_SetImage.restype = ctypes.c_int
    vfx.NvVFX_Load.argtypes = [ctypes.c_void_p]
    vfx.NvVFX_Load.restype = ctypes.c_int
    vfx.NvVFX_Run.argtypes = [ctypes.c_void_p, ctypes.c_int]
    vfx.NvVFX_Run.restype = ctypes.c_int

    _DLL_CACHE = (cv, vfx, sdk / "models")
    return _DLL_CACHE


class NvVfxEnhancer:
    """Zero-copy PyTorch CUDA wrapper for NVIDIA Video Effects SDK (SuperRes / ArtifactReduction)."""

    def __init__(self, plan: VfxGeometryPlan, device: torch.device) -> None:
        if not plan.effect_name:
            raise ValueError("Cannot initialize NvVfxEnhancer with effect_name=None")

        self.plan = plan
        self.device = device
        self._converter: SuperResConverter | None = None
        self._last_stream: torch.cuda.Stream | None = None
        self._cv, self._vfx, models_dir = _load_vfx_dlls()
        self._handle = ctypes.c_void_p()

        st = self._vfx.NvVFX_CreateEffect(plan.effect_name.encode("ascii"), ctypes.byref(self._handle))
        if st != 0:
            raise RuntimeError(f"NvVFX_CreateEffect({plan.effect_name}) failed: {st}")

        try:
            st = self._vfx.NvVFX_SetString(self._handle, b"ModelDir", str(models_dir).encode("utf-8"))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetString(ModelDir) failed: {st}")

            st = self._vfx.NvVFX_SetU32(self._handle, b"Mode", int(plan.effect_mode))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetU32(Mode={plan.effect_mode}) failed: {st}")

            # Pre-allocate persistent CUDA float32 planar BGR buffers for zero-allocation per frame
            self._bgr_in = torch.empty((3, plan.dec_h, plan.dec_w), device=device, dtype=torch.float32).contiguous()
            self._bgr_out = torch.empty((3, plan.out_h, plan.out_w), device=device, dtype=torch.float32).contiguous()

            self._src_img = NvCVImage()
            self._dst_img = NvCVImage()
            st = self._cv.NvCVImage_Init(
                ctypes.byref(self._src_img),
                plan.dec_w,
                plan.dec_h,
                plan.dec_w * 4,
                ctypes.c_void_p(self._bgr_in.data_ptr()),
                NVCV_BGR,
                NVCV_F32,
                NVCV_PLANAR,
                NVCV_GPU,
            )
            if st != 0:
                raise RuntimeError(f"NvCVImage_Init(src) failed: {st}")

            st = self._cv.NvCVImage_Init(
                ctypes.byref(self._dst_img),
                plan.out_w,
                plan.out_h,
                plan.out_w * 4,
                ctypes.c_void_p(self._bgr_out.data_ptr()),
                NVCV_BGR,
                NVCV_F32,
                NVCV_PLANAR,
                NVCV_GPU,
            )
            if st != 0:
                raise RuntimeError(f"NvCVImage_Init(dst) failed: {st}")

            st = self._vfx.NvVFX_SetImage(self._handle, b"SrcImage0", ctypes.byref(self._src_img))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetImage(SrcImage0) failed: {st}")

            st = self._vfx.NvVFX_SetImage(self._handle, b"DstImage0", ctypes.byref(self._dst_img))
            if st != 0:
                raise RuntimeError(f"NvVFX_SetImage(DstImage0) failed: {st}")

            st = self._vfx.NvVFX_Load(self._handle)
            if st != 0:
                raise RuntimeError(f"NvVFX_Load({plan.effect_name}) failed: {st}")
        except Exception:
            self.close()
            raise

        if (plan.effect_name, plan.effect_mode, plan.dec_w, plan.dec_h, plan.out_w, plan.out_h) == (
            "SuperRes", 1, 1920, 1080, 3840, 2160,
        ):
            try:
                self._converter = SuperResConverter(self._bgr_in.device)
            except (OSError, AttributeError, RuntimeError) as exc:
                _log.warning("RTX color conversion using PyTorch: %s", exc)

    def _convert(
        self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream, *, to_bgr: bool
    ) -> bool:
        if self._converter is None:
            return False
        try:
            self._converter.convert(src, dst, stream, to_bgr=to_bgr)
            return True
        except (OSError, RuntimeError) as exc:
            _log.warning("RTX color conversion reverting to PyTorch: %s", exc)
            self._converter.close()
            self._converter = None
            return False

    @torch.inference_mode()
    def process_rgb_chw(self, rgb_chw: torch.Tensor, out_dtype: torch.dtype) -> torch.Tensor:
        """
        Enhance a (3, dec_h, dec_w) RGB tensor in [0, 1] on CUDA.
        Returns a (1, 3, out_h, out_w) RGB tensor in [0, 1] with dtype=out_dtype.
        """
        stream = torch.cuda.current_stream(self.device)
        if self._converter is not None:
            if self._last_stream is not None and self._last_stream != stream:
                stream.wait_stream(self._last_stream)
            self._last_stream = stream
        supported = (
            self._converter is not None
            and out_dtype == torch.float16
            and rgb_chw.dtype == torch.float32
            and rgb_chw.device == self._bgr_in.device
            and rgb_chw.shape == (3, 1080, 1920)
            and rgb_chw.stride() in ((1, 1920 * 3, 3), (1920 * 1080, 1920, 1))
        )
        fused = supported and self._convert(rgb_chw, self._bgr_in, stream, to_bgr=True)
        if not fused:
            self._bgr_in[0].copy_(rgb_chw[2])
            self._bgr_in[1].copy_(rgb_chw[1])
            self._bgr_in[2].copy_(rgb_chw[0])

        # Synchronize PyTorch stream before VFX runs on default CUDA stream
        stream.synchronize()
        st = self._vfx.NvVFX_Run(self._handle, 0)
        if st != 0:
            raise RuntimeError(f"NvVFX_Run({self.plan.effect_name}) failed: {st}")

        if fused:
            # RIFE retains the previous frame while enhancing the next one.
            out = torch.empty((1, 3, 2160, 3840), dtype=out_dtype, device=self._bgr_out.device)
            if self._convert(self._bgr_out, out, stream, to_bgr=False):
                return out
            del out

        rgb_out = self._bgr_out.flip(0).clamp_(0.0, 1.0).to(dtype=out_dtype)
        return rgb_out.unsqueeze(0)

    def close(self) -> None:
        if self._converter is not None:
            if self._last_stream is not None:
                try:
                    self._last_stream.synchronize()
                except RuntimeError as exc:
                    _log.warning("RTX stream error during cleanup: %s", exc)
            self._converter.close()
            self._converter = None
        if getattr(self, "_handle", None) and self._handle.value:
            try:
                self._vfx.NvVFX_DestroyEffect(self._handle)
            except Exception:
                pass
            self._handle = ctypes.c_void_p()
