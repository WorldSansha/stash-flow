"""Pack normalized planar FP16 RGB into 8-bit limited-range BT.601 NV12 on CUDA."""

from __future__ import annotations

import ctypes as ct
from functools import lru_cache
from pathlib import Path

import torch


_SOURCE = rb"""
// Horizontal pairs of samples in a planar FP16 image.
// Round *both* FP16 operations as in the PyTorch RGB24 download.
__device__ __forceinline__ int2 quantize(unsigned x) {
    unsigned v;
    asm("max.f16x2 %0, %1, %2;" : "=r"(v) : "r"(x), "r"(0u));
    asm("min.f16x2 %0, %1, %2;" : "=r"(v) : "r"(v), "r"(0x3c003c00u));
    asm("mul.rn.f16x2 %0, %1, %2;" : "=r"(v) : "r"(v), "r"(0x5bf85bf8u));
    asm("add.rn.f16x2 %0, %1, %2;" : "=r"(v) : "r"(v), "r"(0x38003800u));
    int2 result;
    asm("cvt.rzi.s32.f16 %0, %1;" : "=r"(result.x) : "h"((unsigned short)v));
    asm("cvt.rzi.s32.f16 %0, %1;" : "=r"(result.y) : "h"((unsigned short)(v >> 16)));
    return result;
}

__device__ __forceinline__ int y8(int r, int g, int b) {
    return 16 + ((8414*r + 16519*g + 3208*b + 16640) >> 15);
}
template<bool luma>
__device__ __forceinline__ int2 row(const unsigned* rgb, int plane, int i, unsigned short* out) {
    int2 r = quantize(rgb[i]);
    int2 g = quantize(rgb[i+plane]);
    int2 b = quantize(rgb[i+2*plane]);
    if (luma) out[i] = y8(r.x,g.x,b.x) | (y8(r.y,g.y,b.y) << 8);
    int R = r.x+r.y, G = g.x+g.y, B = b.x+b.y;
    int u = (-4857*R - 9535*G + 14392*B + 512) >> 10;
    int v = (14392*R - 12052*G - 2340*B + 512) >> 10;
    return make_int2(u,v);
}
__device__ __forceinline__ int uv8(int a, int b, int c, int d) {
    int v = -58*a - 172*b + 492*c + 1786*d;
    return min(255, max(0, 128 + ((v + 131072) >> 18)));
}
extern "C" __global__ void pack420(const unsigned* __restrict__ rgb, int plane,
                                    unsigned short* __restrict__ out) {
    // The launch grid covers the visible image exactly, excluding RIFE padding.
    const int pitch = gridDim.x * 32; // pairs per row
    const int height = gridDim.y * 24;
    // Each thread emits two luma pairs and one UV pair. Reuse neighbouring
    // lines for the 8-tap vertical filter approximating FFmpeg's RGB24 to 4:2:0 conversion.
    __shared__ int2 chroma[30][32];
    int tx = threadIdx.x, ty = threadIdx.y;
    int x = blockIdx.x*32 + tx, y0 = blockIdx.y*24;
    int i = (y0 + 2*ty)*pitch + x;
    chroma[2*ty+3][tx] = row<true>(rgb,plane,i,out);
    chroma[2*ty+4][tx] = row<true>(rgb,plane,i+pitch,out);
    if (ty < 6) {
        int yy = ty < 3 ? ty : ty+24;
        int iy = max(0, min(height-1, y0+yy-3));
        chroma[yy][tx] = row<false>(rgb,plane,iy*pitch+x,out);
    }
    __syncthreads();
    int2 c[4];
    #pragma unroll
    for (int j=0; j<4; ++j) {
        int2 p=chroma[2*ty+j][tx], q=chroma[2*ty+7-j][tx];
        c[j]=make_int2(p.x+q.x,p.y+q.y);
    }
    int u=uv8(c[0].x,c[1].x,c[2].x,c[3].x);
    int v=uv8(c[0].y,c[1].y,c[2].y,c[3].y);
    out[(height + blockIdx.y*12 + ty)*pitch + x] = u | (v << 8);
}
"""


def check(status: int, operation: str) -> None:
    if status:
        raise RuntimeError(f"{operation} failed ({status})")


@lru_cache
def _compile(major: int, minor: int) -> bytes:
    library = next((Path(torch.__file__).parent / "lib").glob("nvrtc64_*.dll"), None)
    if library is None:
        raise OSError("PyTorch NVRTC library unavailable")
    nvrtc = ct.CDLL(str(library))
    program = ct.c_void_p()
    check(nvrtc.nvrtcCreateProgram(ct.byref(program), _SOURCE, b"pack420.cu", 0, None, None),
          "nvrtcCreateProgram")
    try:
        options = (ct.c_char_p * 2)(f"--gpu-architecture=compute_{major}{minor}".encode(), b"--std=c++14")
        check(nvrtc.nvrtcCompileProgram(program, len(options), options), "nvrtcCompileProgram")
        size = ct.c_size_t()
        check(nvrtc.nvrtcGetPTXSize(program, ct.byref(size)), "nvrtcGetPTXSize")
        ptx = ct.create_string_buffer(size.value)
        check(nvrtc.nvrtcGetPTX(program, ptx), "nvrtcGetPTX")
        return ptx.value
    finally:
        nvrtc.nvrtcDestroyProgram(ct.byref(program))


class Pack420:
    """One CUDA module per session. All calls use the session's CUDA context."""

    def __init__(self, driver, device: torch.device, *, width: int = 3840, height: int = 2160) -> None:
        # The kernel processes whole tiles of 64x24 pixels with no partial blocks.
        if width <= 0 or height <= 0 or width % 64 != 0 or height % 24 != 0:
            raise ValueError("NV12 conversion requires width divisible by 64 and height divisible by 24")
        self._width = width
        self._height = height
        self._driver = driver
        self._device = device
        self._module = ct.c_void_p()
        self._kernel = ct.c_void_p()
        ptx = _compile(*torch.cuda.get_device_capability(device))
        check(driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
        try:
            check(driver.cuModuleGetFunction(ct.byref(self._kernel), self._module, b"pack420"),
                  "cuModuleGetFunction")
        except Exception:
            self.close()
            raise

    def __call__(self, image: torch.Tensor, stream: torch.cuda.Stream) -> torch.Tensor:
        w, h = self._width, self._height
        if (image.device != self._device or image.dtype != torch.float16
                or image.shape not in ((1, 3, h, w), (1, 3, (h + 31) // 32 * 32, w))
                or not image.is_contiguous() or image.data_ptr() % 4):
            raise ValueError(f"NV12 conversion requires contiguous, aligned {w}x{h} FP16 RGB on the encoder GPU")
        # Only the RGB plane stride includes possible bottom padding.
        result = torch.empty((h * 3 // 2, w), dtype=torch.uint8, device=self._device)
        args = (ct.c_void_p(image.data_ptr()), ct.c_int(image.shape[2] * (w // 2)), ct.c_void_p(result.data_ptr()))
        argv = (ct.c_void_p * 3)(*(ct.addressof(arg) for arg in args))
        check(self._driver.cuLaunchKernel(
            self._kernel, w // 64, h // 24, 1, 32, 12, 1, 0, ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")
        image.record_stream(stream)
        return result

    def close(self) -> None:
        if self._module.value:
            self._driver.cuModuleUnload(self._module)
            self._module = ct.c_void_p()
