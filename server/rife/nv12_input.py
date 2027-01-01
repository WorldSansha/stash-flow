"""Upload limited-range 1080p or UHD NV12 into two padded FP16 RGB slots for RIFE."""

from __future__ import annotations

import ctypes as ct

import torch

from .cuda_kernels import check as _check, compile_ptx


_SOURCE = rb"""
__device__ __forceinline__ unsigned short normalize(int n) {
    float val = min(max(n, 0), 255) * (1.f / 255.f);
    unsigned short v;
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(v) : "f"(val));
    return v;
}

__device__ __forceinline__ unsigned pair(int a, int b, int c) {
    return unsigned(normalize(a+c)) | (unsigned(normalize(b+c)) << 16);
}

// One thread writes a 2x2 RGB block. All pitches are in horizontal pixel pairs.
extern "C" __global__ void unpack420(const uchar2* __restrict__ nv12,
                                     unsigned* __restrict__ rgb, int bt709) {
    constexpr int pitch = WIDTH / 2;
    constexpr int plane = PADDED_HEIGHT * pitch;
    const int x = blockIdx.x * 32 + threadIdx.x;
    const int y = blockIdx.y * 8 + threadIdx.y;
    const int row = 2*y*pitch + x;
    if (y >= HEIGHT / 2) {
        #pragma unroll
        for (int c = 0; c < 3; ++c) {
            rgb[c*plane + row] = 0;
            rgb[c*plane + row + pitch] = 0;
        }
        return;
    }

    // Match FFmpeg's unscaled limited yuv420p -> rgb24 conversion. Truncate
    // each fixed-point contribution separately, including both green terms.
    const uchar2 uv = nv12[(HEIGHT+y)*pitch+x];
    const int u = int(uv.x)-128, v = int(uv.y)-128;
    const int r = ((bt709 ? 14686 : 13075) * v) >> 13;
    const int g = (((bt709 ? -1747 : -3209) * u) >> 13)
                + (((bt709 ? -4366 : -6660) * v) >> 13);
    const int b = ((bt709 ? 17305 : 16525) * u) >> 13;
    #pragma unroll
    for (int j = 0; j < 2; ++j) {
        const int i = row + j*pitch;
        const uchar2 yy = nv12[i];
        const int l = ((int(yy.x)-16)*9539) >> 13;
        const int h = ((int(yy.y)-16)*9539) >> 13;
        rgb[i] = pair(l,h,r);
        rgb[plane+i] = pair(l,h,g);
        rgb[2*plane+i] = pair(l,h,b);
    }
}
"""


class Nv12Input:
    """Create and consume on one CUDA stream. Each result survives one more upload."""

    def __init__(self, device: torch.device, bt709: bool = False,
                 width: int = 3840, height: int = 2160) -> None:
        if (width, height) not in ((1920, 1080), (3840, 2160)):
            raise ValueError("NV12 input requires 1920x1080 or 3840x2160")
        padded_h = (height + 31) // 32 * 32
        # Each 32x8 block covers 64x16 pixels, including the zero-padded rows.
        self._grid = (width // 64, padded_h // 16)
        source = (f"#define WIDTH {width}\n#define HEIGHT {height}\n"
                  f"#define PADDED_HEIGHT {padded_h}\n").encode() + _SOURCE
        self._driver = ct.WinDLL("nvcuda.dll")
        self._module = ct.c_void_p()
        self._kernel = ct.c_void_p()
        self._bt709 = ct.c_int(bt709)
        self._index = 0
        with torch.cuda.device(device):
            self._stream = torch.cuda.current_stream(device)
            self._stream.query()  # Bind the CUDA primary context on this thread.
            ptx = compile_ptx(source, *torch.cuda.get_device_capability(device))
            self._nv12 = torch.empty((height * 3 // 2, width), device=device, dtype=torch.uint8)
            self._slots = [torch.empty((1, 3, padded_h, width), device=device, dtype=torch.float16)
                           for _ in range(2)]
            _check(self._driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
            try:
                _check(self._driver.cuModuleGetFunction(ct.byref(self._kernel), self._module,
                                                        b"unpack420"), "cuModuleGetFunction")
            except Exception:
                self.close()
                raise

    def process_frame(self, raw: torch.Tensor) -> torch.Tensor:
        if not self._module.value:
            raise RuntimeError("NV12 input already closed")
        if torch.cuda.current_stream() != self._stream:
            raise RuntimeError("NV12 input must use the stream that owns its buffers")
        if (raw.device.type != "cpu" or raw.dtype != torch.uint8 or raw.shape != self._nv12.shape
                or not raw.is_contiguous() or not raw.is_pinned()):
            raise ValueError(f"Expected a contiguous, pinned NV12 CPU tensor of shape {tuple(self._nv12.shape)}")

        # The PyTorch pinned allocator tracks the asynchronous transfer. Reuse
        # the upload buffer in stream order, keeping both RGB addresses fixed.
        self._nv12.copy_(raw, non_blocking=True)
        slot = self._slots[self._index]
        args = (ct.c_void_p(self._nv12.data_ptr()), ct.c_void_p(slot.data_ptr()), self._bt709)
        argv = (ct.c_void_p * 3)(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._kernel, *self._grid, 1, 32, 8, 1, 0, ct.c_void_p(self._stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")
        self._index ^= 1
        return slot

    def close(self) -> None:
        if self._module.value:
            with torch.cuda.device(self._stream.device):
                try:
                    self._stream.synchronize()
                finally:
                    self._driver.cuModuleUnload(self._module)
                    self._module = ct.c_void_p()
                    self._slots.clear()
                    self._nv12 = None
