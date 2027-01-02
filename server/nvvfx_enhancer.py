from __future__ import annotations

import ctypes
import logging
import os
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Literal

import torch
import torch.nn.functional as F

if __package__:
    from .nvvfx_cuda import SuperResConverter
else:
    from nvvfx_cuda import SuperResConverter

_log = logging.getLogger(__name__)

EnhanceMode = Literal["off", "denoise", "denoise_strong", "superres"]

# NvCVImage enum constants (from nvCVImage.h)
NVCV_BGR = 5
NVCV_RGBA = 6
NVCV_U8 = 1
NVCV_F32 = 7
NVCV_CHUNKY = 0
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


def is_vsr_sdk(sdk: Path | None = None) -> bool:
    """Return True if the configured SDK is modular VFX SDK 1.3+ with VideoSuperRes."""
    root = sdk if sdk is not None else get_sdk_dir()
    if root is None:
        return False
    return (
        (root / "bin" / "NVVideoEffects.dll").exists()
        and (root / "bin" / "NVCVImage.dll").exists()
        and (root / "features" / "nvvfxvideosuperres" / "bin" / "nvVFXVideoSuperRes.dll").exists()
    )


def _vsr_quality_level(out_h: int = 0, target_fps: float = 0.0, override: int | None = None) -> int:
    if override in (1, 2, 3, 4, 21, 23):
        return int(override)
    env = os.environ.get("NVVFX_VSR_QUALITY")
    if env:
        try:
            val = int(env)
            if val in (1, 2, 3, 4, 21, 23):
                return val
        except ValueError:
            pass
    # Balance quality vs real-time headroom:
    # - Up to 1440p (any FPS) and 4K <= 75 fps: Quality 4 (Ultra)
    # - 4K > 75 fps (e.g. 4K 96/100/120 fps): Quality 3 (High)
    if out_h > 1440 and target_fps > 75.0:
        return 3
    return 4


def is_nvvfx_available() -> bool:
    if os.name != "nt" or not torch.cuda.is_available():
        return False
    sdk = get_sdk_dir()
    if sdk is None:
        return False
    if is_vsr_sdk(sdk):
        return True
    return (
        (sdk / "NVVideoEffects.dll").exists()
        and (sdk / "NVCVImage.dll").exists()
        and (sdk / "models").is_dir()
    )


def _even(n: int) -> int:
    return max(2, (n // 2) * 2)


def _align(n: int, step: int) -> int:
    return max(step, (n // step) * step)


def _fit_screen_bounds(src_w: int, src_h: int, target_w: int, target_h: int) -> tuple[int, int]:
    """Fit source aspect ratio pixel-for-pixel inside the device screen (matching orientation)."""
    scr_long = max(target_w, target_h)
    scr_short = min(target_w, target_h)
    if src_w >= src_h:
        box_w, box_h = min(scr_long, 3840), min(scr_short, 2160)
    else:
        box_w, box_h = min(scr_short, 3840), min(scr_long, 2160)
    scale = min(box_w / max(1, src_w), box_h / max(1, src_h))
    out_w = _even(min(3840, int(round(src_w * scale))))
    out_h = _even(min(2160, int(round(src_h * scale))))
    return out_w, out_h


def plan_vfx_geometry(
    src_w: int,
    src_h: int,
    max_height: int,
    enhance: EnhanceMode,
    target_fps: float = 0.0,
    vsr_quality: int | None = None,
    target_width: int = 0,
    target_height: int = 0,
) -> VfxGeometryPlan:
    """Decide decoder resolution, VFX effect, and final output resolution."""
    has_screen_target = target_width > 0 and target_height > 0
    if has_screen_target:
        fit_w, fit_h = _fit_screen_bounds(src_w, src_h, target_width, target_height)
        if src_w > fit_w or src_h > fit_h:
            base_w, base_h = fit_w, fit_h
        else:
            base_w, base_h = _even(src_w), _even(src_h)
    elif max_height > 0 and src_h > max_height:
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

    use_vsr = is_vsr_sdk()
    vsr_base_q = _vsr_quality_level(base_h, target_fps, vsr_quality) if use_vsr else 1

    if enhance == "denoise":
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name="VideoSuperRes" if use_vsr else "ArtifactReduction",
            effect_mode=2 if use_vsr else 0,
            label="RTX 去噪",
        )

    if enhance == "denoise_strong":
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name="VideoSuperRes" if use_vsr else "ArtifactReduction",
            effect_mode=vsr_base_q if use_vsr else 1,
            label="RTX 强力去噪",
        )

    # enhance == "superres"
    # Cap upscaled height at screen fit (when point-to-point target is given) or max_height.
    if has_screen_target:
        cap_w, cap_h = _fit_screen_bounds(src_w, src_h, target_width, target_height)
    else:
        cap_h = max_height if max_height > 0 else min(2160, src_h * 2)
        cap_w = _even(min(3840, int(round(src_w * (cap_h / max(1, src_h))))))
    sr_effect = "VideoSuperRes" if use_vsr else "SuperRes"

    # Modular VideoSuperRes (VFX 1.3+) supports arbitrary scale factors up to 4K,
    # removing the legacy 2x / 1.5x / 1.33x fixed-ratio restriction.
    if use_vsr:
        target_h = _even(min(cap_h, 2160))
        target_w = _even(min(cap_w, 3840))
        if target_h > src_h or target_w > src_w:
            dec_w, dec_h = _even(src_w), _even(src_h)
            out_h = target_h
            out_w = target_w if has_screen_target else _even(int(round(dec_w * (out_h / dec_h))))
            sr_mode = _vsr_quality_level(out_h, target_fps, vsr_quality)
            factor = out_h / dec_h
            ratio_str = f"{factor:.0f}x" if abs(factor - round(factor)) < 0.05 else f"{factor:.2g}x"
            return VfxGeometryPlan(
                dec_w=dec_w,
                dec_h=dec_h,
                out_w=out_w,
                out_h=out_h,
                effect_name=sr_effect,
                effect_mode=sr_mode,
                label=f"RTX VSR {ratio_str} Q{sr_mode}",
            )
        return VfxGeometryPlan(
            dec_w=base_w,
            dec_h=base_h,
            out_w=base_w,
            out_h=base_h,
            effect_name="VideoSuperRes",
            effect_mode=vsr_base_q,
            label="RTX 去噪 (已达上限)",
        )

    sr_mode = 1

    # Legacy SuperRes supports 4/3x, 1.5x, 2x, 3x, 4x upscaling.
    # Pick the largest supported SuperRes factor that fits within cap_h
    if src_h * 2 <= cap_h and src_h <= 1080:
        dec_w, dec_h = _even(src_w), _even(src_h)
        out_w, out_h = dec_w * 2, dec_h * 2
        return VfxGeometryPlan(
            dec_w=dec_w,
            dec_h=dec_h,
            out_w=out_w,
            out_h=out_h,
            effect_name=sr_effect,
            effect_mode=sr_mode,
            label="RTX VSR 2x" if use_vsr else "RTX 超分 2x",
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
            effect_name=sr_effect,
            effect_mode=sr_mode,
            label="RTX VSR 1.5x" if use_vsr else "RTX 超分 1.5x",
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
            effect_name=sr_effect,
            effect_mode=sr_mode,
            label="RTX VSR 1.33x" if use_vsr else "RTX 超分 1.33x",
        )

    # Source is already at/above cap_h (e.g. 1080p video with 1080p cap):
    # seamlessly apply NVIDIA ArtifactReduction / 1:1 VSR to clean compression noise.
    return VfxGeometryPlan(
        dec_w=base_w,
        dec_h=base_h,
        out_w=base_w,
        out_h=base_h,
        effect_name="VideoSuperRes" if use_vsr else "ArtifactReduction",
        effect_mode=sr_mode,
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

    if is_vsr_sdk(sdk):
        bin_dir = sdk / "bin"
        extra_dirs = [bin_dir]
        features_dir = sdk / "features"
        if features_dir.is_dir():
            for child in features_dir.iterdir():
                fbin = child / "bin"
                if fbin.is_dir():
                    extra_dirs.append(fbin)
        for d in extra_dirs:
            os.add_dll_directory(str(d))
        os.environ["PATH"] = os.pathsep.join([*(str(d) for d in extra_dirs), os.environ.get("PATH", "")])
        cv = ctypes.CDLL(str(bin_dir / "NVCVImage.dll"))
        vfx = ctypes.CDLL(str(bin_dir / "NVVideoEffects.dll"))
        models_dir = bin_dir / "models"
    else:
        os.add_dll_directory(str(sdk))
        cv = ctypes.CDLL(str(sdk / "NVCVImage.dll"))
        vfx = ctypes.CDLL(str(sdk / "NVVideoEffects.dll"))
        models_dir = sdk / "models"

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
    if hasattr(vfx, "NvVFX_SetCudaStream") and hasattr(vfx, "NvVFX_GetCudaStream"):
        vfx.NvVFX_SetCudaStream.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_void_p]
        vfx.NvVFX_SetCudaStream.restype = ctypes.c_int
        vfx.NvVFX_GetCudaStream.argtypes = [
            ctypes.c_void_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p),
        ]
        vfx.NvVFX_GetCudaStream.restype = ctypes.c_int
    vfx.NvVFX_Load.argtypes = [ctypes.c_void_p]
    vfx.NvVFX_Load.restype = ctypes.c_int
    vfx.NvVFX_Run.argtypes = [ctypes.c_void_p, ctypes.c_int]
    vfx.NvVFX_Run.restype = ctypes.c_int

    _DLL_CACHE = (cv, vfx, models_dir)
    return _DLL_CACHE


def _tile_axis(length: int, limit: int) -> tuple[int, list[tuple[slice, slice, slice]]]:
    """Map input window, valid SDK core, and destination at native pixel pitch."""
    if length <= limit:
        whole = slice(0, length)
        return length, [(whole, whole, whole)]
    border = 64
    usable = limit - 2 * border
    count = (length + usable - 1) // usable
    step = (length + count - 1) // count
    size = min(limit, (step + 15) // 16 * 16 + 2 * border)
    windows = []
    for start in range(0, length, step):
        end = min(start + step, length)
        origin = min(max(0, start - border), length - size)
        windows.append((slice(origin, origin + size), slice(start - origin, end - origin), slice(start, end)))
    return size, windows


class NvVfxEnhancer:
    """Zero-copy PyTorch CUDA wrapper for NVIDIA Video Effects SDK (SuperRes / ArtifactReduction)."""

    def __init__(
        self,
        plan: VfxGeometryPlan,
        device: torch.device,
        stream: torch.cuda.Stream | None = None,
        nv12_matrix: str | None = None,
    ) -> None:
        if not plan.effect_name:
            raise ValueError("Cannot initialize NvVfxEnhancer with effect_name=None")

        self.plan = plan
        self.device = device
        self._tiles = []
        if plan.effect_name == "ArtifactReduction" and (
            plan.dec_w > 1920 or plan.dec_h > 1080 or stream is not None
        ):
            # The SDK accepts up to 1080p per call. Any smaller captured frame uses
            # one full-frame tile, with the same stream and padding as UHD.
            w, columns = _tile_axis(plan.dec_w, 1920)
            h, rows = _tile_axis(plan.dec_h, 1080)
            self._tiles = [(row, col) for row in rows for col in columns]
            plan = replace(plan, dec_w=w, dec_h=h, out_w=w, out_h=h)
        self._converter: SuperResConverter | None = None
        self._effect_stream = stream
        self._last_stream = stream
        self._is_vsr = plan.effect_name == "VideoSuperRes"
        self._nv12_bt709: bool | None = (
            (nv12_matrix == "bt709")
            if nv12_matrix in ("bt601", "bt709")
            and plan.effect_name in ("SuperRes", "VideoSuperRes")
            and plan.dec_w % 2 == 0
            and plan.dec_h % 2 == 0
            else None
        )
        self._frame_input: torch.Tensor | None = None
        self._frame_buffers: tuple[torch.Tensor, ...] = ()
        self._motion_buffers: tuple[torch.Tensor, ...] = ()
        self._last_motion: torch.Tensor | None = None
        self._emit_nv12 = False
        self._need_rgb = True
        self._rgba_only = False
        self._rgba_buffers: tuple[torch.Tensor, ...] = ()
        self._last_nv12: torch.Tensor | None = None
        self._frame_graphs: tuple[torch.cuda.CUDAGraph, ...] = ()
        self._slot = 0
        self._cv, self._vfx, models_dir = _load_vfx_dlls()
        self._handle = ctypes.c_void_p()

        st = self._vfx.NvVFX_CreateEffect(plan.effect_name.encode("ascii"), ctypes.byref(self._handle))
        if st != 0:
            raise RuntimeError(f"NvVFX_CreateEffect({plan.effect_name}) failed: {st}")

        try:
            if self._is_vsr:
                st = self._vfx.NvVFX_SetU32(self._handle, b"QualityLevel", int(plan.effect_mode))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetU32(QualityLevel={plan.effect_mode}) failed: {st}")
                self._bgr_in = torch.empty((plan.dec_h, plan.dec_w, 4), device=device, dtype=torch.uint8).contiguous()
                self._bgr_out = torch.empty((plan.out_h, plan.out_w, 4), device=device, dtype=torch.uint8).contiguous()
                in_pitch, out_pitch = plan.dec_w * 4, plan.out_w * 4
                pix_fmt, comp_type, layout = NVCV_RGBA, NVCV_U8, NVCV_CHUNKY
            else:
                st = self._vfx.NvVFX_SetString(self._handle, b"ModelDir", str(models_dir).encode("utf-8"))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetString(ModelDir) failed: {st}")

                st = self._vfx.NvVFX_SetU32(self._handle, b"Mode", int(plan.effect_mode))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetU32(Mode={plan.effect_mode}) failed: {st}")

                # Pre-allocate persistent CUDA float32 planar BGR buffers for zero-allocation per frame
                self._bgr_in = torch.empty((3, plan.dec_h, plan.dec_w), device=device, dtype=torch.float32).contiguous()
                self._bgr_out = torch.empty((3, plan.out_h, plan.out_w), device=device, dtype=torch.float32).contiguous()
                in_pitch, out_pitch = plan.dec_w * 4, plan.out_w * 4
                pix_fmt, comp_type, layout = NVCV_BGR, NVCV_F32, NVCV_PLANAR

            self._src_img = NvCVImage()
            self._dst_img = NvCVImage()
            st = self._cv.NvCVImage_Init(
                ctypes.byref(self._src_img),
                plan.dec_w,
                plan.dec_h,
                in_pitch,
                ctypes.c_void_p(self._bgr_in.data_ptr()),
                pix_fmt,
                comp_type,
                layout,
                NVCV_GPU,
            )
            if st != 0:
                raise RuntimeError(f"NvCVImage_Init(src) failed: {st}")

            st = self._cv.NvCVImage_Init(
                ctypes.byref(self._dst_img),
                plan.out_w,
                plan.out_h,
                out_pitch,
                ctypes.c_void_p(self._bgr_out.data_ptr()),
                pix_fmt,
                comp_type,
                layout,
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

            # The SDK must be bound before Load. Verify that it accepted the
            # requested stream before issuing any asynchronous work.
            if stream is not None:
                if not stream.cuda_stream or stream.device != self._bgr_in.device:
                    raise ValueError("RTX capture requires a non-default stream on the effect device")
                if not all(hasattr(self._vfx, name) for name in ("NvVFX_SetCudaStream", "NvVFX_GetCudaStream")):
                    raise RuntimeError("NvVFX CUDA stream selection unavailable")
                st = self._vfx.NvVFX_SetCudaStream(self._handle, b"CudaStream", ctypes.c_void_p(stream.cuda_stream))
                if st != 0:
                    raise RuntimeError(f"NvVFX_SetCudaStream failed: {st}")
                actual = ctypes.c_void_p()
                st = self._vfx.NvVFX_GetCudaStream(self._handle, b"CudaStream", ctypes.byref(actual))
                if st != 0 or actual.value != stream.cuda_stream:
                    raise RuntimeError(f"NvVFX_GetCudaStream failed to confirm the requested stream: {st}")

            st = self._vfx.NvVFX_Load(self._handle)
            if st != 0:
                raise RuntimeError(f"NvVFX_Load({plan.effect_name}) failed: {st}")
        except Exception:
            self.close()
            raise

        if plan.effect_name in ("SuperRes", "VideoSuperRes") and self._bgr_in.device.type == "cuda":
            try:
                self._converter = SuperResConverter(
                    self._bgr_in.device, plan.dec_w, plan.dec_h, plan.out_w, plan.out_h
                )
            except (OSError, AttributeError, RuntimeError) as exc:
                _log.warning("RTX color conversion using PyTorch: %s", exc)

    @property
    def frame_buffers(self) -> tuple[torch.Tensor, ...]:
        """Stable, read-only RIFE inputs in replay order, empty until prepared."""
        return self._frame_buffers

    @property
    def uses_nv12(self) -> bool:
        """Whether the captured SuperRes graph expects NV12 input frames."""
        return self._nv12_bt709 is not None and bool(self._frame_graphs)

    @property
    def last_motion(self) -> torch.Tensor | None:
        """Downsampled FP16 RGB motion frame produced by the most recent process_frame()."""
        return self._last_motion

    @property
    def last_nv12(self) -> torch.Tensor | None:
        """Fused NV12 surface produced by the most recent process_frame(), when enabled."""
        return self._last_nv12

    def _denoise_tiles(self, rgb: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream) -> None:
        # The shared input and output buffers are consumed in stream order.
        # Discard each interior border instead of filtering across a tile seam.
        async_run = self._effect_stream is not None
        for (iy, cy, oy), (ix, cx, ox) in self._tiles:
            for c in range(3):
                self._bgr_in[c].copy_(rgb[2 - c, iy, ix])
            if rgb.dtype == torch.uint8:
                self._bgr_in.mul_(1.0 / 255.0)
            if not async_run:
                stream.synchronize()
            st = self._vfx.NvVFX_Run(self._handle, int(async_run))
            if st != 0:
                raise RuntimeError(f"NvVFX_Run(ArtifactReduction) failed: {st}")
            core = self._bgr_out[:, cy, cx].clamp_(0.0, 1.0)
            for c in range(3):
                dst[0, c, oy, ox].copy_(core[2 - c])

    @torch.inference_mode()
    def prepare_double_buffer(
        self,
        stream: torch.cuda.Stream,
        motion_size: tuple[int, int] | None = None,
        *,
        emit_nv12: bool = False,
        need_rgb: bool = True,
        rgba_only: bool = False,
    ) -> bool:
        """Capture RTX and both conversions once per output slot, before playback.

        When rgba_only=True on VideoSuperRes, output slots stay in native 8-bit RGBA
        so VideoFrameGeneration can consume them directly with zero FP16 bounce.
        """
        converter = self._converter
        if (converter is None and not self._tiles) or self._effect_stream is None or stream != self._effect_stream:
            return False
        if self._frame_graphs:
            return True
        plan = self.plan
        padded_h = (plan.out_h + 31) // 32 * 32
        use_nv12 = self._nv12_bt709 is not None and converter is not None and not self._tiles
        use_rgba_slots = rgba_only and self._is_vsr and converter is not None and not self._tiles
        capture_motion = motion_size is not None and converter is not None and not self._tiles and not use_rgba_slots
        fuse_nv12 = (
            emit_nv12
            and self._is_vsr
            and converter is not None
            and not self._tiles
            and plan.out_w % 2 == 0
            and plan.out_h % 2 == 0
        )
        try:
            with torch.cuda.stream(stream):
                in_shape = (plan.dec_h * 3 // 2, plan.dec_w) if use_nv12 else (plan.dec_h, plan.dec_w, 3)
                rgb = torch.zeros(in_shape, device=self.device, dtype=torch.uint8)
                rgba_buffers: tuple[torch.Tensor, ...] = ()
                if use_rgba_slots:
                    rgba_buffers = tuple(
                        torch.empty((plan.out_h, plan.out_w, 4), device=self.device, dtype=torch.uint8).contiguous()
                        for _ in range(2)
                    )
                # The output kernel writes visible rows only. Padding stays zero
                # for the lifetime of these read-only inputs to RIFE.
                buffers = (
                    tuple(
                        torch.zeros((1, 3, padded_h, plan.out_w), device=self.device, dtype=torch.float16)
                        for _ in range(2)
                    )
                    if (not use_rgba_slots and (need_rgb or not fuse_nv12))
                    else ()
                )
                motion_buffers: tuple[torch.Tensor, ...] = ()
                if capture_motion:
                    mw, mh = motion_size
                    th, tw = (mw, mh) if mh > mw else (mh, mw)
                    motion_buffers = tuple(
                        torch.zeros((1, 3, th, tw), device=self.device, dtype=torch.float16)
                        for _ in range(2)
                    )

                def render(
                    dst: torch.Tensor | None,
                    motion_dst: torch.Tensor | None,
                    rgba_dst: torch.Tensor | None,
                ) -> None:
                    if self._tiles:
                        self._denoise_tiles(rgb.permute(2, 0, 1), dst, stream)
                        return
                    if self._is_vsr:
                        if use_nv12:
                            converter.convert_to_rgba_nv12(rgb, self._bgr_in, stream, bt709=bool(self._nv12_bt709))
                        else:
                            converter.convert_to_rgba_u8(rgb, self._bgr_in, stream)
                        if motion_dst is not None:
                            mw, mh = motion_size
                            src_rgb = self._bgr_in[:, :, :3].permute(2, 0, 1).unsqueeze(0).to(torch.float16).mul_(1.0 / 255.0)
                            if (mw, mh) != (plan.dec_w, plan.dec_h):
                                src_rgb = F.interpolate(src_rgb, (mh, mw), mode="bilinear", align_corners=False)
                            if mh > mw:
                                src_rgb = src_rgb.transpose(-1, -2)
                            motion_dst.copy_(src_rgb)
                        if rgba_dst is not None:
                            dst_img = NvCVImage()
                            st = self._cv.NvCVImage_Init(
                                ctypes.byref(dst_img),
                                plan.out_w,
                                plan.out_h,
                                plan.out_w * 4,
                                ctypes.c_void_p(rgba_dst.data_ptr()),
                                NVCV_RGBA,
                                NVCV_U8,
                                NVCV_CHUNKY,
                                NVCV_GPU,
                            )
                            if st != 0:
                                raise RuntimeError(f"NvCVImage_Init(dst_slot) failed: {st}")
                            st = self._vfx.NvVFX_SetImage(self._handle, b"DstImage0", ctypes.byref(dst_img))
                            if st != 0:
                                raise RuntimeError(f"NvVFX_SetImage(DstImage0) failed: {st}")
                            st = self._vfx.NvVFX_Run(self._handle, 1)
                            if st != 0:
                                raise RuntimeError(f"NvVFX_Run({plan.effect_name}) failed: {st}")
                            return
                        st = self._vfx.NvVFX_Run(self._handle, 1)
                        if st != 0:
                            raise RuntimeError(f"NvVFX_Run({plan.effect_name}) failed: {st}")
                        # When fused NV12 emission is active, process_frame() runs the fused
                        # RGBA8 -> (optional FP16 RGB + fresh NV12) kernel right after replay.
                        if not fuse_nv12 and dst is not None:
                            converter.convert_from_rgba(self._bgr_out, dst, stream)
                        return
                    if use_nv12:
                        converter.convert_nv12(rgb, self._bgr_in, stream, bt709=bool(self._nv12_bt709))
                    else:
                        converter.convert(rgb, self._bgr_in, stream, to_bgr=True)
                    if motion_dst is not None:
                        mw, mh = motion_size
                        # Interpolate first on 1080p BGR, then flip channels at 720p
                        # to avoid an extra full-1080p float32 copy.
                        src_bgr = self._bgr_in.unsqueeze(0)
                        if (mw, mh) != (plan.dec_w, plan.dec_h):
                            src_bgr = F.interpolate(src_bgr, (mh, mw), mode="bilinear", align_corners=False)
                        src_rgb = src_bgr.flip(1)
                        if mh > mw:
                            src_rgb = src_rgb.transpose(-1, -2)
                        motion_dst.copy_(src_rgb.to(torch.float16))
                    st = self._vfx.NvVFX_Run(self._handle, 1)
                    if st != 0:
                        raise RuntimeError(f"NvVFX_Run({plan.effect_name}) failed: {st}")
                    converter.convert(self._bgr_out, dst, stream, to_bgr=False)

                # Let the SDK finish lazy initialization outside of capture.
                for idx in range(2):
                    dst = buffers[idx] if buffers else None
                    rdst = rgba_buffers[idx] if rgba_buffers else None
                    render(dst, motion_buffers[idx] if motion_buffers else None, rdst)
                stream.synchronize()
                graphs = []
                for idx in range(2):
                    dst = buffers[idx] if buffers else None
                    rdst = rgba_buffers[idx] if rgba_buffers else None
                    graph = torch.cuda.CUDAGraph()
                    with torch.cuda.graph(graph, stream=stream, capture_error_mode="thread_local"):
                        render(dst, motion_buffers[idx] if motion_buffers else None, rdst)
                    graph.replay()
                    graphs.append(graph)
                stream.synchronize()
        except (OSError, AttributeError, RuntimeError) as exc:
            _log.warning("RTX CUDA graph preparation failed: %s", exc)
            return False
        self._frame_input = rgb
        self._frame_buffers = buffers
        self._rgba_buffers = rgba_buffers
        self._motion_buffers = motion_buffers
        self._last_motion = None
        self._emit_nv12 = fuse_nv12
        self._need_rgb = (need_rgb or not fuse_nv12) and not use_rgba_slots
        self._rgba_only = use_rgba_slots
        self._last_nv12 = None
        self._frame_graphs = tuple(graphs)
        return True

    @torch.inference_mode()
    def process_frame(self, frame: torch.Tensor) -> torch.Tensor:
        """Run full RTX for one CPU RGB24/NV12 frame. The result lives for two calls.

        Keep pinned input storage unchanged until the upload completes. Consume
        the returned tensor on this same stream before its slot is overwritten.
        """
        if self._frame_input is None or torch.cuda.current_stream(self.device) != self._effect_stream:
            raise RuntimeError("RTX double buffering requires its prepared CUDA stream")
        if frame.device.type != "cpu" or frame.dtype != torch.uint8 or frame.shape != self._frame_input.shape:
            raise ValueError(f"Expected a CPU uint8 frame of shape {tuple(self._frame_input.shape)}")
        slot = self._slot
        self._frame_input.copy_(frame, non_blocking=True)
        self._frame_graphs[slot].replay()
        self._slot = 1 - slot
        self._last_motion = self._motion_buffers[slot] if self._motion_buffers else None
        if self._rgba_only:
            rgba_slot = self._rgba_buffers[slot]
            if self._emit_nv12 and self._converter is not None:
                nv12 = torch.empty((self.plan.out_h * 3 // 2, self.plan.out_w), dtype=torch.uint8, device=self.device)
                self._converter.convert_from_rgba_and_nv12(rgba_slot, None, nv12, self._effect_stream)
                self._last_nv12 = nv12
            else:
                self._last_nv12 = None
            return rgba_slot
        dst_rgb = self._frame_buffers[slot] if self._frame_buffers else None
        if self._emit_nv12 and self._converter is not None:
            nv12 = torch.empty((self.plan.out_h * 3 // 2, self.plan.out_w), dtype=torch.uint8, device=self.device)
            self._converter.convert_from_rgba_and_nv12(
                self._bgr_out, dst_rgb if self._need_rgb else None, nv12, self._effect_stream
            )
            self._last_nv12 = nv12
            return dst_rgb if dst_rgb is not None else nv12
        self._last_nv12 = None
        return dst_rgb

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
            self._release_converter()
            return False

    @torch.inference_mode()
    def process_rgb_chw(self, rgb_chw: torch.Tensor, out_dtype: torch.dtype) -> torch.Tensor:
        """
        Enhance a (3, dec_h, dec_w) RGB tensor in [0, 1] on CUDA.
        Returns a (1, 3, out_h, out_w) RGB tensor in [0, 1] with dtype=out_dtype.
        """
        stream = torch.cuda.current_stream(self.device)
        if self._effect_stream is not None and stream != self._effect_stream:
            raise RuntimeError("Use the CUDA stream bound to this RTX effect")
        if self._tiles:
            out = rgb_chw.new_empty((1, 3, self.plan.out_h, self.plan.out_w), dtype=out_dtype)
            self._denoise_tiles(rgb_chw, out, stream)
            return out
        if self._is_vsr:
            u8 = (rgb_chw.clamp(0.0, 1.0) * 255.0 + 0.5).to(torch.uint8).permute(1, 2, 0)
            self._bgr_in[:, :, :3].copy_(u8)
            self._bgr_in[:, :, 3].fill_(255)
            stream.synchronize()
            st = self._vfx.NvVFX_Run(self._handle, 0)
            if st != 0:
                raise RuntimeError(f"NvVFX_Run({self.plan.effect_name}) failed: {st}")
            rgb_out = self._bgr_out[:, :, :3].permute(2, 0, 1).to(dtype=out_dtype).mul_(1.0 / 255.0)
            return rgb_out.unsqueeze(0)
        if self._converter is not None:
            if self._last_stream is not None and self._last_stream != stream:
                stream.wait_stream(self._last_stream)
            self._last_stream = stream
        supported = (
            self._converter is not None
            and out_dtype == torch.float16
            and rgb_chw.dtype == torch.float32
            and rgb_chw.device == self._bgr_in.device
            and rgb_chw.shape == (3, self.plan.dec_h, self.plan.dec_w)
            and rgb_chw.stride() in (
                (1, self.plan.dec_w * 3, 3),
                (self.plan.dec_w * self.plan.dec_h, self.plan.dec_w, 1),
            )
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
            out = torch.empty(
                (1, 3, self.plan.out_h, self.plan.out_w), dtype=out_dtype, device=self._bgr_out.device
            )
            if self._convert(self._bgr_out, out, stream, to_bgr=False):
                return out
            del out

        rgb_out = self._bgr_out.flip(0).clamp_(0.0, 1.0).to(dtype=out_dtype)
        return rgb_out.unsqueeze(0)

    def _release_converter(self) -> None:
        if self._last_stream is not None:
            try:
                self._last_stream.synchronize()
            except RuntimeError as exc:
                _log.warning("RTX stream error during cleanup: %s", exc)
            self._last_stream = None
        # Captured kernels refer to both the SDK and converter modules.
        self._frame_graphs = ()
        self._frame_buffers = ()
        self._rgba_buffers = ()
        self._motion_buffers = ()
        self._last_motion = None
        self._emit_nv12 = False
        self._rgba_only = False
        self._last_nv12 = None
        self._frame_input = None
        if self._converter is not None:
            self._converter.close()
            self._converter = None

    def close(self) -> None:
        self._release_converter()
        if getattr(self, "_handle", None) and self._handle.value:
            try:
                self._vfx.NvVFX_DestroyEffect(self._handle)
            except Exception:
                pass
            self._handle = ctypes.c_void_p()
