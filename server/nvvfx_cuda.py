"""Optional RGB/BGR conversions for 1080p -> 4K SuperRes on Windows."""

from __future__ import annotations

import ctypes as ct
from functools import lru_cache
from pathlib import Path

import torch


_SOURCE = rb"""
extern "C" __global__ void input_bgr(
        const float *rgb, float *bgr, int sc, int sy, int sx) {
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= 1920 || y >= 1080) return;
    #pragma unroll
    for (int k = 0; k < 3; ++k)
        bgr[k * 1920 * 1080 + y * 1920 + x] = rgb[(2 - k) * sc + y * sy + x * sx];
}

extern "C" __global__ void output_rgb(const float *bgr, unsigned short *rgb) {
    constexpr int plane = 3840 * 2160;
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    #pragma unroll
    for (int k = 0; k < 3; ++k) {
        float value = bgr[(2 - k) * plane + i];
        value = value < 0.f ? 0.f : (value > 1.f ? 1.f : value);
        unsigned short half_bits;
        asm("cvt.rn.f16.f32 %0, %1;" : "=h"(half_bits) : "f"(value));
        rgb[k * plane + i] = half_bits;
    }
}
"""


def _check(status: int, operation: str) -> None:
    if status:
        raise RuntimeError(f"{operation} failed ({status})")


@lru_cache
def _compile(major: int, minor: int) -> bytes:
    # Cache code only. Each playback session owns its CUDA module and buffers.
    library = next((Path(torch.__file__).parent / "lib").glob("nvrtc64_*.dll"), None)
    if library is None:
        raise OSError("PyTorch NVRTC library unavailable")
    nvrtc = ct.CDLL(str(library))
    program = ct.c_void_p()
    _check(nvrtc.nvrtcCreateProgram(ct.byref(program), _SOURCE, b"nvvfx.cu", 0, None, None),
           "nvrtcCreateProgram")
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


class SuperResConverter:
    def __init__(self, device: torch.device) -> None:
        self._driver = ct.WinDLL("nvcuda.dll")
        self._module = ct.c_void_p()
        self._input = ct.c_void_p()
        self._output = ct.c_void_p()
        ptx = _compile(*torch.cuda.get_device_capability(device))
        _check(self._driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
        try:
            for kernel, name in ((self._input, b"input_bgr"), (self._output, b"output_rgb")):
                _check(self._driver.cuModuleGetFunction(ct.byref(kernel), self._module, name),
                       "cuModuleGetFunction")
        except Exception:
            self.close()
            raise

    def convert(self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream, *, to_bgr: bool) -> None:
        args = [ct.c_void_p(src.data_ptr()), ct.c_void_p(dst.data_ptr())]
        if to_bgr:
            kernel, grid, block = self._input, (1920 // 32, 1080 // 8), (32, 8)
            args.extend(ct.c_int(s) for s in src.stride())
        else:
            kernel, grid, block = self._output, (3840 * 2160 // 256, 1), (256, 1)
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            kernel, *grid, 1, *block, 1, 0, ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def close(self) -> None:
        if self._module.value:
            self._driver.cuModuleUnload(self._module)
            self._module = ct.c_void_p()
