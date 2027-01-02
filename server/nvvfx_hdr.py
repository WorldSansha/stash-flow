"""NVIDIA VFX SDK 1.3+ TrueHDR (SDR RGBA8 -> 10-bit PQ Rec.2020 P010)."""

from __future__ import annotations

import ctypes as ct
from functools import lru_cache
from pathlib import Path

import torch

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

NVCV_RGB10A2 = 13
NVCV_P32 = 11

_SOURCE = rb"""
__device__ __forceinline__ unsigned short pack10(int v) {
    return (unsigned short)(min(1023, max(0, v)) << 6);
}

// Convert packed 10-bit Rec.2020 PQ RGB10A2 (R=bits 0..9, G=10..19, B=20..29)
// into 10-bit limited-range BT.2020 P010 (MSB-aligned uint16 Y + interleaved UV).
extern "C" __global__ void rgb10a2_to_p010(
        const unsigned *__restrict__ src, unsigned short *__restrict__ p010,
        int width, int height) {
    const int bx = blockIdx.x * blockDim.x + threadIdx.x;
    const int by = blockIdx.y * blockDim.y + threadIdx.y;
    const int half_w = width >> 1;
    if (bx >= half_w || by >= (height >> 1)) return;

    int R = 0, G = 0, B = 0;
    #pragma unroll
    for (int dy = 0; dy < 2; ++dy) {
        const int py = (by << 1) + dy;
        const int row_base = py * width + (bx << 1);
        #pragma unroll
        for (int dx = 0; dx < 2; ++dx) {
            const unsigned p = src[row_base + dx];
            const int r = int(p & 0x3ffu);
            const int g = int((p >> 10) & 0x3ffu);
            const int b = int((p >> 20) & 0x3ffu);
            // BT.2020 NCL limited-range luma (10-bit: [64, 940]):
            // Y = 64 + (0.225613*R + 0.582282*G + 0.050928*B)
            const int y10 = 64 + ((7393 * r + 19080 * g + 1669 * b + 16384) >> 15);
            p010[row_base + dx] = pack10(y10);
            R += r;
            G += g;
            B += b;
        }
    }
    // 2x2 averaged BT.2020 NCL limited-range chroma (10-bit: [64, 960], center 512):
    // Cb = 512 + (-0.121740*R - 0.314196*G + 0.435936*B)
    // Cr = 512 + ( 0.435936*R - 0.400865*G - 0.035071*B)
    const int cb10 = 512 + ((-3989 * R - 10296 * G + 14285 * B + 65536) >> 17);
    const int cr10 = 512 + (( 14285 * R - 13136 * G - 1149 * B + 65536) >> 17);
    const int uv_idx = (height + by) * width + (bx << 1);
    p010[uv_idx] = pack10(cb10);
    p010[uv_idx + 1] = pack10(cr10);
}

__device__ __forceinline__ unsigned char clamp_u8(int n) {
    return (unsigned char)min(max(n, 0), 255);
}

extern "C" __global__ void rgb_f16_to_rgba8(
        const unsigned short *__restrict__ rgb, uchar4 *__restrict__ rgba,
        int plane, int channel_stride) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    float r, g, b;
    asm("cvt.f32.f16 %0, %1;" : "=f"(r) : "h"(rgb[i]));
    asm("cvt.f32.f16 %0, %1;" : "=f"(g) : "h"(rgb[channel_stride + i]));
    asm("cvt.f32.f16 %0, %1;" : "=f"(b) : "h"(rgb[2 * channel_stride + i]));
    rgba[i] = make_uchar4(
        clamp_u8(int(fminf(fmaxf(r, 0.f), 1.f) * 255.f + 0.5f)),
        clamp_u8(int(fminf(fmaxf(g, 0.f), 1.f) * 255.f + 0.5f)),
        clamp_u8(int(fminf(fmaxf(b, 0.f), 1.f) * 255.f + 0.5f)),
        255);
}
"""


def _check(status: int, operation: str) -> None:
    if status:
        raise RuntimeError(f"{operation} failed ({status})")


@lru_cache
def _compile(major: int, minor: int) -> bytes:
    library = next((Path(torch.__file__).parent / "lib").glob("nvrtc64_*.dll"), None)
    if library is None:
        raise OSError("PyTorch NVRTC library unavailable")
    nvrtc = ct.CDLL(str(library))
    program = ct.c_void_p()
    _check(nvrtc.nvrtcCreateProgram(ct.byref(program), _SOURCE, b"truehdr.cu", 0, None, None), "nvrtcCreateProgram")
    try:
        options = (ct.c_char_p * 2)(f"--gpu-architecture=compute_{major}{minor}".encode(), b"--std=c++14")
        _check(nvrtc.nvrtcCompileProgram(program, len(options), options), "nvrtcCompileProgram")
        size = ct.c_size_t()
        _check(nvrtc.nvrtcGetPTXSize(program, ct.byref(size)), "nvrtcGetPTXSize")
        ptx = ct.create_string_buffer(size.value)
        _check(nvrtc.nvrtcGetPTX(program, ptx), "nvrtcGetPTX")
        return ptx.value
    finally:
        nvrtc.nvrtcDestroyProgram(ct.byref(program))


def is_truehdr_available(sdk: Path | None = None) -> bool:
    root = sdk if sdk is not None else get_sdk_dir()
    if root is None or not is_vsr_sdk(root):
        return False
    return (root / "features" / "nvvfxtruehdr" / "bin" / "nvVFXTrueHDR.dll").exists()


class NvVfxTrueHDR:
    """Convert SDR RGBA8 or FP16 RGB frames into 10-bit Rec.2020 PQ P010 surfaces."""

    def __init__(
        self,
        device: torch.device,
        width: int,
        height: int,
        *,
        luminance: int = 1000,
        contrast: int = 100,
        saturation: int = 100,
        debanding: bool = True,
    ) -> None:
        if not is_truehdr_available():
            raise RuntimeError("NVIDIA TrueHDR is unavailable")
        if width % 2 != 0 or height % 2 != 0:
            raise ValueError("TrueHDR P010 output requires even dimensions")

        self.width = width
        self.height = height
        with torch.cuda.device(device):
            self.device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.current_stream(self.device)
            self._stream.query()

            self._cv, self._vfx, _ = _load_vfx_dlls()
            self._driver = ct.WinDLL("nvcuda.dll")
            self._module = ct.c_void_p()
            self._k_p010 = ct.c_void_p()
            self._k_f16 = ct.c_void_p()
            self._handle = ct.c_void_p()

            try:
                ptx = _compile(*torch.cuda.get_device_capability(self.device))
                _check(self._driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
                _check(self._driver.cuModuleGetFunction(ct.byref(self._k_p010), self._module, b"rgb10a2_to_p010"), "cuModuleGetFunction")
                _check(self._driver.cuModuleGetFunction(ct.byref(self._k_f16), self._module, b"rgb_f16_to_rgba8"), "cuModuleGetFunction")

                st = self._vfx.NvVFX_CreateEffect(b"TrueHDR", ct.byref(self._handle))
                if st != 0:
                    raise RuntimeError(f"NvVFX_CreateEffect(TrueHDR) failed: {st}")

                self._rgba_in = torch.empty((height, width, 4), dtype=torch.uint8, device=self.device).contiguous()
                self._rgb10_out = torch.empty((height, width), dtype=torch.int32, device=self.device).contiguous()
                self._src_img = NvCVImage()
                self._dst_img = NvCVImage()
                pitch = width * 4
                _check(self._cv.NvCVImage_Init(
                    ct.byref(self._src_img), width, height, pitch, ct.c_void_p(self._rgba_in.data_ptr()),
                    NVCV_RGBA, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
                ), "NvCVImage_Init(TrueHDR src)")
                _check(self._cv.NvCVImage_Init(
                    ct.byref(self._dst_img), width, height, pitch, ct.c_void_p(self._rgb10_out.data_ptr()),
                    NVCV_RGB10A2, NVCV_P32, NVCV_CHUNKY, NVCV_GPU,
                ), "NvCVImage_Init(TrueHDR dst)")
                _check(self._vfx.NvVFX_SetU32(self._handle, b"Luminance", int(luminance)), "NvVFX_SetU32(Luminance)")
                _check(self._vfx.NvVFX_SetU32(self._handle, b"Contrast", int(contrast)), "NvVFX_SetU32(Contrast)")
                _check(self._vfx.NvVFX_SetU32(self._handle, b"Saturation", int(saturation)), "NvVFX_SetU32(Saturation)")
                _check(self._vfx.NvVFX_SetU32(self._handle, b"DebandingOff", 0 if debanding else 1), "NvVFX_SetU32(DebandingOff)")
                _check(self._vfx.NvVFX_SetImage(self._handle, b"SrcImage0", ct.byref(self._src_img)), "NvVFX_SetImage(SrcImage0)")
                _check(self._vfx.NvVFX_SetImage(self._handle, b"DstImage0", ct.byref(self._dst_img)), "NvVFX_SetImage(DstImage0)")
                _check(self._vfx.NvVFX_SetCudaStream(
                    self._handle, b"CudaStream", ct.c_void_p(self._stream.cuda_stream)
                ), "NvVFX_SetCudaStream(TrueHDR)")
                _check(self._vfx.NvVFX_Load(self._handle), "NvVFX_Load(TrueHDR)")
                self._bound_src_ptr = self._rgba_in.data_ptr()
            except Exception:
                self.close()
                raise

    def _bind_rgba(self, rgba: torch.Tensor) -> None:
        ptr = rgba.data_ptr()
        if ptr == self._bound_src_ptr:
            return
        _check(self._cv.NvCVImage_Init(
            ct.byref(self._src_img), self.width, self.height, self.width * 4, ct.c_void_p(ptr),
            NVCV_RGBA, NVCV_U8, NVCV_CHUNKY, NVCV_GPU,
        ), "NvCVImage_Init(TrueHDR src)")
        _check(self._vfx.NvVFX_SetImage(self._handle, b"SrcImage0", ct.byref(self._src_img)), "NvVFX_SetImage(SrcImage0)")
        self._bound_src_ptr = ptr

    @torch.inference_mode()
    def process_to_p010(self, frame: torch.Tensor) -> torch.Tensor:
        """Accept either (H, W, 4) uint8 RGBA8 or (1, 3, pad_H, W) FP16 RGB and emit (H*3//2, W) uint16 P010."""
        if not self._handle or not self._handle.value:
            raise RuntimeError("TrueHDR is closed")
        if frame.dtype == torch.uint8 and frame.ndim == 3 and frame.shape == (self.height, self.width, 4):
            self._bind_rgba(frame)
        else:
            plane = self.width * self.height
            args = [
                ct.c_void_p(frame.data_ptr()),
                ct.c_void_p(self._rgba_in.data_ptr()),
                ct.c_int(plane),
                ct.c_int(frame.stride(-3)),
            ]
            argv = (ct.c_void_p * len(args))(*(ct.addressof(a) for a in args))
            _check(self._driver.cuLaunchKernel(
                self._k_f16, (plane + 255) // 256, 1, 1, 256, 1, 1, 0,
                ct.c_void_p(self._stream.cuda_stream), argv, None,
            ), "cuLaunchKernel(rgb_f16_to_rgba8)")
            self._bind_rgba(self._rgba_in)

        _check(self._vfx.NvVFX_Run(self._handle, 1), "NvVFX_Run(TrueHDR)")
        p010 = torch.empty((self.height * 3 // 2, self.width), dtype=torch.uint16, device=self.device)
        gx = ((self.width // 2) + 31) // 32
        gy = ((self.height // 2) + 7) // 8
        args = [
            ct.c_void_p(self._rgb10_out.data_ptr()),
            ct.c_void_p(p010.data_ptr()),
            ct.c_int(self.width),
            ct.c_int(self.height),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(a) for a in args))
        _check(self._driver.cuLaunchKernel(
            self._k_p010, gx, gy, 1, 32, 8, 1, 0,
            ct.c_void_p(self._stream.cuda_stream), argv, None,
        ), "cuLaunchKernel(rgb10a2_to_p010)")
        return p010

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
        if getattr(self, "_module", None) and self._module.value:
            try:
                self._driver.cuModuleUnload(self._module)
            except Exception:
                pass
            self._module = ct.c_void_p()
        self._rgba_in = self._rgb10_out = None
