"""RIFE 4.22 Lite motion estimation and full-resolution FP32 sampling."""

from __future__ import annotations

import ctypes as ct
import importlib.util
import os
from functools import lru_cache
from importlib.machinery import PathFinder
from pathlib import Path

import torch
import torch.nn.functional as F

from .cuda_kernels import check as _check, compile_ptx

ENGINE_PATH = Path(__file__).resolve().parent / "train_log" / "lite422" / "third422.plan"

_SOURCE = rb"""
typedef unsigned short h16;
__device__ inline float readh(const h16 *p,int i){
    float x;
    asm("cvt.f32.f16 %0, %1;" : "=f"(x) : "h"(p[i]));
    return x;
}
__device__ inline h16 writeh(float x){
    h16 h;
    asm("cvt.rn.f16.f32 %0, %1;" : "=h"(h) : "f"(x));
    return h;
}
struct Bilinear {
    int a,b,c,d;
    float p,q,r,s;
    __device__ Bilinear(float x,float y,int w,int h) {
        x=fminf(fmaxf(x,0.f),float(w-1)); y=fminf(fmaxf(y,0.f),float(h-1));
        int x0=(int)x,y0=(int)y,x1=min(x0+1,w-1),y1=min(y0+1,h-1);
        a=y0*w+x0; b=y0*w+x1; c=y1*w+x0; d=y1*w+x1;
        float fx=x-x0,fy=y-y0;
        p=(1.f-fx)*(1.f-fy);q=fx*(1.f-fy);r=(1.f-fx)*fy;s=fx*fy;
    }
    __device__ float val(const h16 *v) const {
        return p*readh(v,a)+q*readh(v,b)+r*readh(v,c)+s*readh(v,d);
    }
};
__device__ inline float unnorm(float g,float delta,float span,float ratio) {
    float grid=g+ratio*delta/(span*0.5f);
    return ((grid+1.f)*0.5f)*span;
}
extern "C" __global__ void render(const h16* a,const h16* b,const h16* f,const h16* m,
                                   const float* gx,const float* gy,h16* out,
                                   int w,int h,int mw,int mh,float rx,float ry){
    int x=blockIdx.x*blockDim.x+threadIdx.x;
    int y=blockIdx.y*blockDim.y+threadIdx.y;
    constexpr int n=1280*736;
    bool portrait=mh>mw;
    float cx=(x+.5f)/rx-.5f,cy=(y+.5f)/ry-.5f;
    Bilinear coarse(portrait?cy:cx,portrait?cx:cy,1280,736);
    const h16* fx=f+(portrait?n:0);
    const h16* fy=f+(portrait?0:n);
    float u0=unnorm(gx[x],coarse.val(fx),w-1,rx);
    float v0=unnorm(gy[y],coarse.val(fy),h-1,ry);
    float u1=unnorm(gx[x],coarse.val(fx+2*n),w-1,rx);
    float v1=unnorm(gy[y],coarse.val(fy+2*n),h-1,ry);
    float k=1.f/(1.f+expf(-coarse.val(m)));
    Bilinear left(u0,v0,w,h),right(u1,v1,w,h);
    #pragma unroll
    for(int ch=0;ch<3;ch++) {
        int offset=ch*w*h;
        out[offset+y*w+x]=writeh(left.val(a+offset)*k+right.val(b+offset)*(1.f-k));
    }
}

__device__ __forceinline__ int q255(float v) {
    v = fminf(fmaxf(v, 0.f), 1.f) * 255.f + 0.5f;
    return min(255, max(0, int(v)));
}

__device__ __forceinline__ int y_bt601(int r, int g, int b) {
    return 16 + ((8414*r + 16519*g + 3208*b + 16640) >> 15);
}

// Fused 2x2-block warp directly into limited-range BT.601 NV12, skipping
// the intermediate 4K FP16 RGB buffer write+read (~100 MB saved per frame).
extern "C" __global__ void render_nv12(const h16* __restrict__ a, const h16* __restrict__ b,
                                       const h16* __restrict__ f, const h16* __restrict__ m,
                                       const float* __restrict__ gx, const float* __restrict__ gy,
                                       unsigned short* __restrict__ nv12,
                                       int w, int h, int vis_w, int vis_h,
                                       int mw, int mh, float rx, float ry) {
    const int bx = blockIdx.x * blockDim.x + threadIdx.x;
    const int by = blockIdx.y * blockDim.y + threadIdx.y;
    const int pitch = vis_w >> 1;
    if (bx >= pitch || by >= (vis_h >> 1)) return;

    constexpr int n = 1280 * 736;
    const bool portrait = mh > mw;
    const h16* fx = f + (portrait ? n : 0);
    const h16* fy = f + (portrait ? 0 : n);
    const int plane = w * h;

    int R = 0, G = 0, B = 0;
    #pragma unroll
    for (int dy = 0; dy < 2; ++dy) {
        const int py = (by << 1) + dy;
        const float cy = (py + .5f) / ry - .5f;
        const float gyy = gy[py];
        int ypair[2];
        #pragma unroll
        for (int dx = 0; dx < 2; ++dx) {
            const int px = (bx << 1) + dx;
            const float cx = (px + .5f) / rx - .5f;
            Bilinear coarse(portrait ? cy : cx, portrait ? cx : cy, 1280, 736);
            float u0 = unnorm(gx[px], coarse.val(fx), w - 1, rx);
            float v0 = unnorm(gyy, coarse.val(fy), h - 1, ry);
            float u1 = unnorm(gx[px], coarse.val(fx + 2 * n), w - 1, rx);
            float v1 = unnorm(gyy, coarse.val(fy + 2 * n), h - 1, ry);
            float k = 1.f / (1.f + expf(-coarse.val(m)));
            float ik = 1.f - k;
            Bilinear left(u0, v0, w, h), right(u1, v1, w, h);
            int r = q255(left.val(a) * k + right.val(b) * ik);
            int g = q255(left.val(a + plane) * k + right.val(b + plane) * ik);
            int bl = q255(left.val(a + 2 * plane) * k + right.val(b + 2 * plane) * ik);
            ypair[dx] = y_bt601(r, g, bl);
            R += r; G += g; B += bl;
        }
        nv12[py * pitch + bx] = (unsigned short)(ypair[0] | (ypair[1] << 8));
    }
    int u = min(255, max(0, 128 + ((-4857 * R - 9535 * G + 14392 * B + 65536) >> 17)));
    int v = min(255, max(0, 128 + ((14392 * R - 12052 * G - 2340 * B + 65536) >> 17)));
    nv12[(vis_h + by) * pitch + bx] = (unsigned short)(u | (v << 8));
}
"""


@lru_cache(maxsize=1)
def _bindings():
    # The wheel's wrapper searches PATH for every DLL, including unrelated
    # SDKs. Load only the native extension with scoped search directories.
    root = ENGINE_PATH.parent / "runtime"
    spec = PathFinder.find_spec("_rife422.tensorrt", [str(root / "tensorrt_bindings")])
    if spec is None or spec.loader is None:
        raise ImportError("RIFE 4.22 TensorRT bindings are unavailable")
    with os.add_dll_directory(str(root / "tensorrt_libs")), os.add_dll_directory(
        str(Path(torch.__file__).parent / "lib")
    ):
        trt = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(trt)
    return trt, trt.Logger(trt.ILogger.Severity.WARNING)


class MotionEngine:
    """Share the validated, immutable TensorRT engine across playback sessions."""

    version = 4.22

    def __init__(self) -> None:
        self.device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
        self.fp16 = self.device.type == "cuda"
        self.engine = None
        self._runtime = None

    def load(self) -> None:
        if not self.fp16 or os.name != "nt":
            raise RuntimeError("RIFE 4.22 Lite requires CUDA on Windows")
        if not ENGINE_PATH.is_file():
            raise FileNotFoundError("RIFE 4.22 Lite engine is unavailable")
        with torch.cuda.device(self.device):
            torch.cuda.current_stream(self.device).query()
            trt, logger = _bindings()
            self._runtime = trt.Runtime(logger)
            engine = self._runtime.deserialize_cuda_engine(ENGINE_PATH.read_bytes())
            if engine is None or engine.num_io_tensors != 3:
                raise RuntimeError("Incompatible RIFE 4.22 Lite engine")
            for name, channels in (("input", 7), ("flow", 4), ("logits", 1)):
                mode = trt.TensorIOMode.INPUT if name == "input" else trt.TensorIOMode.OUTPUT
                if (tuple(engine.get_tensor_shape(name)) != (1, channels, 736, 1280)
                        or engine.get_tensor_dtype(name) != trt.DataType.HALF
                        or engine.get_tensor_format(name) != trt.TensorFormat.LINEAR
                        or engine.get_tensor_mode(name) != mode):
                    raise RuntimeError(f"Invalid RIFE 4.22 Lite tensor: {name}")
            self.engine = engine


def motion_size(width: int, height: int, scale: float = 1.0) -> tuple[int, int]:
    # Fit the long edge to the engine width. Portrait frames are transposed
    # only for motion estimation, then both displacement channels are swapped.
    factor = min(scale, 1280 / max(width, height), 720 / min(width, height))
    return max(1, round(width * factor)), max(1, round(height * factor))


class Lite422:
    """One session on one CUDA stream. Both graph directions reuse the motion buffers."""

    fp16 = True
    version = MotionEngine.version

    def __init__(self, model: MotionEngine, width: int, height: int, scale: float = 1.0) -> None:
        if model.engine is None:
            raise RuntimeError("RIFE 4.22 Lite is not loaded")
        device = model.device
        self.width, self.height = width, height
        self.mw, self.mh = motion_size(width, height, scale)
        self.pad_w, self.pad_h = (width + 31) // 32 * 32, (height + 31) // 32 * 32
        self._geometry = (ct.c_int(self.pad_w), ct.c_int(self.pad_h), ct.c_int(self.mw), ct.c_int(self.mh),
                          ct.c_float(width / self.mw), ct.c_float(height / self.mh))
        self._nv12_geometry = (ct.c_int(self.pad_w), ct.c_int(self.pad_h),
                               ct.c_int(self.width), ct.c_int(self.height),
                               ct.c_int(self.mw), ct.c_int(self.mh),
                               ct.c_float(width / self.mw), ct.c_float(height / self.mh))
        with torch.cuda.device(device):
            self.device = torch.device("cuda", torch.cuda.current_device())
            self._stream = torch.cuda.current_stream(self.device)
            self._stream.query()
            self._model = model
            self._context = model.engine.create_execution_context()
            if self._context is None:
                raise RuntimeError("Cannot create RIFE 4.22 Lite execution context")
            self._pair = torch.zeros((1, 7, 736, 1280), dtype=torch.float16, device=self.device)
            self._flow = torch.empty((1, 4, 736, 1280), dtype=torch.float16, device=self.device)
            self._mask = torch.empty((1, 1, 736, 1280), dtype=torch.float16, device=self.device)
            for name, tensor in (("input", self._pair), ("flow", self._flow), ("logits", self._mask)):
                if not self._context.set_tensor_address(name, tensor.data_ptr()):
                    raise RuntimeError(f"Invalid RIFE 4.22 Lite tensor binding: {name}")
            self._gx = torch.linspace(-1, 1, self.pad_w, device=self.device, dtype=torch.float32)
            self._gy = torch.linspace(-1, 1, self.pad_h, device=self.device, dtype=torch.float32)
            self._driver = ct.WinDLL("nvcuda.dll")
            self._module = ct.c_void_p()
            self._kernel = ct.c_void_p()
            self._kernel_nv12 = ct.c_void_p()
            ptx = compile_ptx(_SOURCE, *torch.cuda.get_device_capability(self.device))
            _check(self._driver.cuModuleLoadData(ct.byref(self._module), ptx), "cuModuleLoadData")
            try:
                _check(self._driver.cuModuleGetFunction(ct.byref(self._kernel), self._module, b"render"),
                       "cuModuleGetFunction")
                _check(self._driver.cuModuleGetFunction(ct.byref(self._kernel_nv12), self._module, b"render_nv12"),
                       "cuModuleGetFunction")
            except Exception:
                self.close()
                raise

    @torch.inference_mode()
    def downsample_motion(self, img: torch.Tensor, dst: torch.Tensor | None = None) -> torch.Tensor:
        """Downsample one padded FP16 RGB frame to the engine's motion layout."""
        rgb = img[:, :, :self.height, :self.width]
        if self.width == 3 * self.mw and self.height == 3 * self.mh:
            rgb = F.avg_pool2d(rgb, 3)
        elif (self.mw, self.mh) != (self.width, self.height):
            rgb = F.interpolate(rgb, (self.mh, self.mw), mode="bilinear", align_corners=False)
        if self.mh > self.mw:
            rgb = rgb.transpose(-1, -2)
        if dst is not None:
            dst.copy_(rgb)
            return dst
        return rgb

    @torch.inference_mode()
    def estimate_motion(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float = 0.5,
        motion0: torch.Tensor | None = None,
        motion1: torch.Tensor | None = None,
    ) -> None:
        """Run TensorRT motion estimation into self._flow / self._mask."""
        if timestep not in (0.25, 0.5, 0.75):
            raise ValueError("Unsupported RIFE timestep")
        if self._context is None or torch.cuda.current_stream(self.device) != self._stream:
            raise RuntimeError("RIFE 4.22 Lite requires its active session stream")
        for offset, img, motion in ((0, img0, motion0), (3, img1, motion1)):
            if (img.device != self.device or img.dtype != torch.float16
                    or img.shape != (1, 3, self.pad_h, self.pad_w) or not img.is_contiguous()):
                raise ValueError("RIFE 4.22 Lite requires padded, contiguous FP16 inputs")
            rgb = motion if motion is not None else self.downsample_motion(img)
            self._pair[:, offset:offset+3, :rgb.size(2), :rgb.size(3)].copy_(rgb)
        self._pair[:, 6].fill_(timestep)
        if not self._context.execute_async_v3(self._stream.cuda_stream):
            raise RuntimeError("RIFE 4.22 Lite failed to estimate motion")

    @torch.inference_mode()
    def render_nv12(self, img0: torch.Tensor, img1: torch.Tensor) -> torch.Tensor:
        """Fused warp of the latest motion estimate directly to (height*3//2, width) NV12."""
        out = torch.empty((self.height * 3 // 2, self.width), dtype=torch.uint8, device=self.device)
        args = [ct.c_void_p(t.data_ptr()) for t in
                (img0, img1, self._flow, self._mask, self._gx, self._gy, out)]
        args.extend(self._nv12_geometry)
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        gx = ((self.width // 2) + 31) // 32
        gy = ((self.height // 2) + 7) // 8
        _check(self._driver.cuLaunchKernel(
            self._kernel_nv12, gx, gy, 1, 32, 8, 1, 0,
            ct.c_void_p(self._stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")
        return out

    @torch.inference_mode()
    def inference(
        self,
        img0: torch.Tensor,
        img1: torch.Tensor,
        timestep: float = 0.5,
        motion0: torch.Tensor | None = None,
        motion1: torch.Tensor | None = None,
    ) -> torch.Tensor:
        self.estimate_motion(img0, img1, timestep=timestep, motion0=motion0, motion1=motion1)
        out = torch.empty_like(img0)
        args = [ct.c_void_p(t.data_ptr()) for t in
                (img0, img1, self._flow, self._mask, self._gx, self._gy, out)]
        args.extend(self._geometry)
        argv = (ct.c_void_p * len(args))(*(ct.addressof(arg) for arg in args))
        _check(self._driver.cuLaunchKernel(
            self._kernel, self.pad_w // 32, self.pad_h // 8, 1, 32, 8, 1, 0,
            ct.c_void_p(self._stream.cuda_stream), argv, None,
        ), "cuLaunchKernel")
        return out

    def close(self) -> None:
        if not self._module.value:
            return
        with torch.cuda.device(self.device):
            try:
                self._stream.synchronize()
            finally:
                self._driver.cuModuleUnload(self._module)
                self._module = ct.c_void_p()
                self._context = self._model = None
                self._pair = self._flow = self._mask = self._gx = self._gy = None
