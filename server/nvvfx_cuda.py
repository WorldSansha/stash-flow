"""Optional RGB/BGR conversions for 1080p -> 4K SuperRes on Windows."""

from __future__ import annotations

import ctypes as ct
from functools import lru_cache
from pathlib import Path

import torch


_SOURCE = rb"""
extern "C" __global__ void input_bgr(
        const float *rgb, float *bgr, int w, int h, int sc, int sy, int sx) {
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    int plane = w * h;
    #pragma unroll
    for (int k = 0; k < 3; ++k)
        bgr[k * plane + y * w + x] = rgb[(2 - k) * sc + y * sy + x * sx];
}

// Contiguous RGB24 from the decoder. Keep the original float32 scaling.
extern "C" __global__ void input_bgr_u8(const unsigned char *rgb, float *bgr, int plane) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    #pragma unroll
    for (int k = 0; k < 3; ++k)
        bgr[k * plane + i] = rgb[3 * i + 2 - k] * (1.0f / 255.0f);
}

__device__ __forceinline__ float norm_u8(int n) {
    return float(min(max(n, 0), 255)) * (1.0f / 255.0f);
}

// Limited-range 4:2:0 NV12 -> planar float32 BGR in [0, 1].
// One thread writes a 2x2 pixel block; width and height must be even.
extern "C" __global__ void input_bgr_nv12(
        const uchar2 *__restrict__ nv12, float *__restrict__ bgr,
        int width, int height, int bt709) {
    const int pitch = width >> 1;
    const int x = blockIdx.x * blockDim.x + threadIdx.x;
    const int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= pitch || y >= (height >> 1)) return;

    const uchar2 uv = nv12[(height + y) * pitch + x];
    const int u = int(uv.x) - 128, v = int(uv.y) - 128;
    const int r = ((bt709 ? 14686 : 13075) * v) >> 13;
    const int g = (((bt709 ? -1747 : -3209) * u) >> 13)
                + (((bt709 ? -4366 : -6660) * v) >> 13);
    const int b = ((bt709 ? 17305 : 16525) * u) >> 13;
    const int plane = width * height;
    const int px = x << 1;

    #pragma unroll
    for (int j = 0; j < 2; ++j) {
        const int row = (y << 1) + j;
        const uchar2 yy = nv12[row * pitch + x];
        const int l = ((int(yy.x) - 16) * 9539) >> 13;
        const int h = ((int(yy.y) - 16) * 9539) >> 13;
        const int idx = row * width + px;
        bgr[idx] = norm_u8(l + b);
        bgr[idx + 1] = norm_u8(h + b);
        bgr[plane + idx] = norm_u8(l + g);
        bgr[plane + idx + 1] = norm_u8(h + g);
        bgr[2 * plane + idx] = norm_u8(l + r);
        bgr[2 * plane + idx + 1] = norm_u8(h + r);
    }
}

extern "C" __global__ void output_rgb(
        const float *bgr, unsigned short *rgb, int plane, int channel_stride) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    #pragma unroll
    for (int k = 0; k < 3; ++k) {
        float value = bgr[(2 - k) * plane + i];
        value = value < 0.f ? 0.f : (value > 1.f ? 1.f : value);
        unsigned short half_bits;
        asm("cvt.rn.f16.f32 %0, %1;" : "=h"(half_bits) : "f"(value));
        rgb[k * channel_stride + i] = half_bits;
    }
}

__device__ __forceinline__ unsigned pack_half2(float a, float b) {
    a = fminf(fmaxf(a, 0.f), 1.f);
    b = fminf(fmaxf(b, 0.f), 1.f);
    unsigned short ha, hb;
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(ha) : "f"(a));
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hb) : "f"(b));
    return unsigned(ha) | (unsigned(hb) << 16);
}

// Vectorized 4-pixel-per-thread BGR f32 -> RGB f16 for 4-aligned planes/strides.
extern "C" __global__ void output_rgb_vec4(
        const float4 *__restrict__ bgr, uint2 *__restrict__ rgb,
        int plane4, int stride4) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane4) return;
    #pragma unroll
    for (int k = 0; k < 3; ++k) {
        float4 v = bgr[(2 - k) * plane4 + i];
        uint2 out;
        out.x = pack_half2(v.x, v.y);
        out.y = pack_half2(v.z, v.w);
        rgb[k * stride4 + i] = out;
    }
}

__device__ __forceinline__ unsigned char clamp_u8(int n) {
    return (unsigned char)min(max(n, 0), 255);
}

// Padded planar FP16 RGB in [0, 1] -> interleaved RGBA8 (A=255) for VideoFrameGeneration.
extern "C" __global__ void input_rgba_from_rgb_f16(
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

// Contiguous RGB24 -> interleaved RGBA8 (A=255) for VideoSuperRes.
extern "C" __global__ void input_rgba_u8(
        const unsigned char *__restrict__ rgb, uchar4 *__restrict__ rgba, int plane) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    rgba[i] = make_uchar4(rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2], 255);
}

// Limited-range 4:2:0 NV12 -> interleaved RGBA8 (A=255) for VideoSuperRes.
extern "C" __global__ void input_rgba_nv12(
        const uchar2 *__restrict__ nv12, uchar4 *__restrict__ rgba,
        int width, int height, int bt709) {
    const int pitch = width >> 1;
    const int x = blockIdx.x * blockDim.x + threadIdx.x;
    const int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= pitch || y >= (height >> 1)) return;

    const uchar2 uv = nv12[(height + y) * pitch + x];
    const int u = int(uv.x) - 128, v = int(uv.y) - 128;
    const int r = ((bt709 ? 14686 : 13075) * v) >> 13;
    const int g = (((bt709 ? -1747 : -3209) * u) >> 13)
                + (((bt709 ? -4366 : -6660) * v) >> 13);
    const int b = ((bt709 ? 17305 : 16525) * u) >> 13;
    const int px = x << 1;

    #pragma unroll
    for (int j = 0; j < 2; ++j) {
        const int row = (y << 1) + j;
        const uchar2 yy = nv12[row * pitch + x];
        const int l = ((int(yy.x) - 16) * 9539) >> 13;
        const int h = ((int(yy.y) - 16) * 9539) >> 13;
        const int idx = row * width + px;
        rgba[idx] = make_uchar4(clamp_u8(l + r), clamp_u8(l + g), clamp_u8(l + b), 255);
        rgba[idx + 1] = make_uchar4(clamp_u8(h + r), clamp_u8(h + g), clamp_u8(h + b), 255);
    }
}

// Interleaved RGBA8 -> planar FP16 RGB in [0, 1] with padded channel stride.
extern "C" __global__ void output_rgba_to_rgb_f16(
        const uchar4 *__restrict__ rgba, unsigned short *__restrict__ rgb,
        int plane, int channel_stride) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= plane) return;
    uchar4 p = rgba[i];
    const float inv = 1.0f / 255.0f;
    unsigned short hr, hg, hb;
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hr) : "f"(float(p.x) * inv));
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hg) : "f"(float(p.y) * inv));
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hb) : "f"(float(p.z) * inv));
    rgb[i] = hr;
    rgb[channel_stride + i] = hg;
    rgb[2 * channel_stride + i] = hb;
}

__device__ __forceinline__ int y_bt601_u8(int r, int g, int b) {
    return 16 + ((8414 * r + 16519 * g + 3208 * b + 16640) >> 15);
}

// Fast dedicated 2x2-block RGBA8 -> BT.601 limited-range NV12 using 64-bit uint2 loads.
extern "C" __global__ void output_rgba_to_nv12_fast(
        const uint2 *__restrict__ rgba2, unsigned short *__restrict__ nv12,
        int width, int height) {
    const int bx = blockIdx.x * blockDim.x + threadIdx.x;
    const int by = blockIdx.y * blockDim.y + threadIdx.y;
    const int pitch = width >> 1;
    if (bx >= pitch || by >= (height >> 1)) return;

    int R = 0, G = 0, B = 0;
    #pragma unroll
    for (int dy = 0; dy < 2; ++dy) {
        const int py = (by << 1) + dy;
        const uint2 pair = rgba2[py * pitch + bx];
        const unsigned p0 = pair.x;
        const unsigned p1 = pair.y;
        const int r0 = p0 & 0xff, g0 = (p0 >> 8) & 0xff, b0 = (p0 >> 16) & 0xff;
        const int r1 = p1 & 0xff, g1 = (p1 >> 8) & 0xff, b1 = (p1 >> 16) & 0xff;
        const int y0 = y_bt601_u8(r0, g0, b0);
        const int y1 = y_bt601_u8(r1, g1, b1);
        nv12[py * pitch + bx] = (unsigned short)(y0 | (y1 << 8));
        R += r0 + r1;
        G += g0 + g1;
        B += b0 + b1;
    }
    const int u = min(255, max(0, 128 + ((-4857 * R - 9535 * G + 14392 * B + 65536) >> 17)));
    const int v = min(255, max(0, 128 + ((14392 * R - 12052 * G - 2340 * B + 65536) >> 17)));
    nv12[(height + by) * pitch + bx] = (unsigned short)(u | (v << 8));
}

// Fused 2x2-block RGBA8 -> optional planar FP16 RGB + BT.601 limited-range NV12.
// Avoids re-reading the 4K FP16 RGB frame in Pack420 (~50 MB saved per input frame).
extern "C" __global__ void output_rgba_to_rgb_f16_and_nv12(
        const uchar4 *__restrict__ rgba, unsigned short *__restrict__ rgb,
        unsigned short *__restrict__ nv12, int width, int height, int channel_stride) {
    const int bx = blockIdx.x * blockDim.x + threadIdx.x;
    const int by = blockIdx.y * blockDim.y + threadIdx.y;
    const int pitch = width >> 1;
    if (bx >= pitch || by >= (height >> 1)) return;

    const float inv = 1.0f / 255.0f;
    int R = 0, G = 0, B = 0;
    #pragma unroll
    for (int dy = 0; dy < 2; ++dy) {
        const int py = (by << 1) + dy;
        const int row_base = py * width + (bx << 1);
        uchar4 p0 = rgba[row_base];
        uchar4 p1 = rgba[row_base + 1];
        if (rgb != nullptr) {
            unsigned short hr0, hg0, hb0, hr1, hg1, hb1;
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hr0) : "f"(float(p0.x) * inv));
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hg0) : "f"(float(p0.y) * inv));
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hb0) : "f"(float(p0.z) * inv));
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hr1) : "f"(float(p1.x) * inv));
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hg1) : "f"(float(p1.y) * inv));
            asm("cvt.rn.f16.f32 %0, %1;" : "=h"(hb1) : "f"(float(p1.z) * inv));
            rgb[row_base] = hr0;
            rgb[row_base + 1] = hr1;
            rgb[channel_stride + row_base] = hg0;
            rgb[channel_stride + row_base + 1] = hg1;
            rgb[2 * channel_stride + row_base] = hb0;
            rgb[2 * channel_stride + row_base + 1] = hb1;
        }
        int y0 = y_bt601_u8(p0.x, p0.y, p0.z);
        int y1 = y_bt601_u8(p1.x, p1.y, p1.z);
        nv12[py * pitch + bx] = (unsigned short)(y0 | (y1 << 8));
        R += int(p0.x) + int(p1.x);
        G += int(p0.y) + int(p1.y);
        B += int(p0.z) + int(p1.z);
    }
    int u = min(255, max(0, 128 + ((-4857 * R - 9535 * G + 14392 * B + 65536) >> 17)));
    int v = min(255, max(0, 128 + ((14392 * R - 12052 * G - 2340 * B + 65536) >> 17)));
    nv12[(height + by) * pitch + bx] = (unsigned short)(u | (v << 8));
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
    def __init__(
        self,
        device: torch.device,
        dec_w: int = 1920,
        dec_h: int = 1080,
        out_w: int = 3840,
        out_h: int = 2160,
    ) -> None:
        self._dec_w = dec_w
        self._dec_h = dec_h
        self._out_w = out_w
        self._out_h = out_h
        self._driver = ct.WinDLL("nvcuda.dll")
        self._module = ct.c_void_p()
        self._input = ct.c_void_p()
        self._input_u8 = ct.c_void_p()
        self._input_nv12 = ct.c_void_p()
        self._input_rgba_u8 = ct.c_void_p()
        self._input_rgba_nv12 = ct.c_void_p()
        self._input_rgba_f16 = ct.c_void_p()
        self._output = ct.c_void_p()
        self._output_vec4 = ct.c_void_p()
        self._output_rgba_f16 = ct.c_void_p()
        self._output_rgba_f16_nv12 = ct.c_void_p()
        self._output_rgba_nv12_fast = ct.c_void_p()
        ptx = _compile(*torch.cuda.get_device_capability(device))
        _check(self._driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
        try:
            for kernel, name in (
                (self._input, b"input_bgr"),
                (self._input_u8, b"input_bgr_u8"),
                (self._input_nv12, b"input_bgr_nv12"),
                (self._input_rgba_u8, b"input_rgba_u8"),
                (self._input_rgba_nv12, b"input_rgba_nv12"),
                (self._input_rgba_f16, b"input_rgba_from_rgb_f16"),
                (self._output, b"output_rgb"),
                (self._output_vec4, b"output_rgb_vec4"),
                (self._output_rgba_f16, b"output_rgba_to_rgb_f16"),
                (self._output_rgba_f16_nv12, b"output_rgba_to_rgb_f16_and_nv12"),
                (self._output_rgba_nv12_fast, b"output_rgba_to_nv12_fast"),
            ):
                _check(self._driver.cuModuleGetFunction(ct.byref(kernel), self._module, name),
                       "cuModuleGetFunction")
        except Exception:
            self.close()
            raise

    def convert(self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream, *, to_bgr: bool) -> None:
        args = [ct.c_void_p(src.data_ptr()), ct.c_void_p(dst.data_ptr())]
        if to_bgr and src.dtype == torch.uint8:
            plane = self._dec_w * self._dec_h
            kernel, grid, block = self._input_u8, ((plane + 255) // 256, 1), (256, 1)
            args.append(ct.c_int(plane))
        elif to_bgr:
            kernel = self._input
            grid = ((self._dec_w + 31) // 32, (self._dec_h + 7) // 8)
            block = (32, 8)
            args.extend([ct.c_int(self._dec_w), ct.c_int(self._dec_h)])
            args.extend(ct.c_int(s) for s in src.stride())
        else:
            plane = self._out_w * self._out_h
            stride = dst.stride(-3)
            if plane % 4 == 0 and stride % 4 == 0 and src.data_ptr() % 16 == 0 and dst.data_ptr() % 8 == 0:
                plane4 = plane // 4
                kernel, grid, block = self._output_vec4, ((plane4 + 255) // 256, 1), (256, 1)
                args.append(ct.c_int(plane4))
                args.append(ct.c_int(stride // 4))
            else:
                kernel, grid, block = self._output, ((plane + 255) // 256, 1), (256, 1)
                args.append(ct.c_int(plane))
                # A padded RIFE frame has a gap between the visible color planes.
                args.append(ct.c_int(stride))
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            kernel, *grid, 1, *block, 1, 0, ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_nv12(
        self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream, *, bt709: bool
    ) -> None:
        pitch = self._dec_w // 2
        half_h = self._dec_h // 2
        grid = ((pitch + 31) // 32, (half_h + 7) // 8)
        args = [
            ct.c_void_p(src.data_ptr()),
            ct.c_void_p(dst.data_ptr()),
            ct.c_int(self._dec_w),
            ct.c_int(self._dec_h),
            ct.c_int(1 if bt709 else 0),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._input_nv12, *grid, 1, 32, 8, 1, 0, ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_to_rgba_u8(self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream) -> None:
        plane = self._dec_w * self._dec_h
        args = [ct.c_void_p(src.data_ptr()), ct.c_void_p(dst.data_ptr()), ct.c_int(plane)]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._input_rgba_u8, (plane + 255) // 256, 1, 1, 256, 1, 1, 0,
            ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_to_rgba_nv12(
        self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream, *, bt709: bool
    ) -> None:
        pitch = self._dec_w // 2
        half_h = self._dec_h // 2
        grid = ((pitch + 31) // 32, (half_h + 7) // 8)
        args = [
            ct.c_void_p(src.data_ptr()),
            ct.c_void_p(dst.data_ptr()),
            ct.c_int(self._dec_w),
            ct.c_int(self._dec_h),
            ct.c_int(1 if bt709 else 0),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._input_rgba_nv12, *grid, 1, 32, 8, 1, 0, ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_from_rgba(self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream) -> None:
        plane = self._out_w * self._out_h
        args = [
            ct.c_void_p(src.data_ptr()),
            ct.c_void_p(dst.data_ptr()),
            ct.c_int(plane),
            ct.c_int(dst.stride(-3)),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._output_rgba_f16, (plane + 255) // 256, 1, 1, 256, 1, 1, 0,
            ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_from_rgba_and_nv12(
        self,
        src: torch.Tensor,
        dst_rgb: torch.Tensor | None,
        dst_nv12: torch.Tensor,
        stream: torch.cuda.Stream,
    ) -> None:
        pitch = self._out_w // 2
        half_h = self._out_h // 2
        grid = ((pitch + 31) // 32, (half_h + 7) // 8)
        if dst_rgb is None and src.data_ptr() % 8 == 0:
            args = [
                ct.c_void_p(src.data_ptr()),
                ct.c_void_p(dst_nv12.data_ptr()),
                ct.c_int(self._out_w),
                ct.c_int(self._out_h),
            ]
            argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
            _check(self._driver.cuLaunchKernel(
                self._output_rgba_nv12_fast, *grid, 1, 32, 8, 1, 0,
                ct.c_void_p(stream.cuda_stream), argv, None,
            ), "cuLaunchKernel")
            return
        args = [
            ct.c_void_p(src.data_ptr()),
            ct.c_void_p(dst_rgb.data_ptr() if dst_rgb is not None else 0),
            ct.c_void_p(dst_nv12.data_ptr()),
            ct.c_int(self._out_w),
            ct.c_int(self._out_h),
            ct.c_int(dst_rgb.stride(-3) if dst_rgb is not None else 0),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._output_rgba_f16_nv12, *grid, 1, 32, 8, 1, 0,
            ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def convert_rgb_f16_to_rgba(
        self, src: torch.Tensor, dst: torch.Tensor, stream: torch.cuda.Stream
    ) -> None:
        plane = self._dec_w * self._dec_h
        args = [
            ct.c_void_p(src.data_ptr()),
            ct.c_void_p(dst.data_ptr()),
            ct.c_int(plane),
            ct.c_int(src.stride(-3)),
        ]
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._input_rgba_f16, (plane + 255) // 256, 1, 1, 256, 1, 1, 0,
            ct.c_void_p(stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")

    def close(self) -> None:
        if self._module.value:
            self._driver.cuModuleUnload(self._module)
            self._module = ct.c_void_p()
