"""Compile the small RIFE CUDA kernels once per device architecture."""
import ctypes as ct
from functools import lru_cache
from pathlib import Path

import torch


def check(status: int, operation: str) -> None:
    if status:
        raise RuntimeError(f"{operation} failed ({status})")


@lru_cache
def compile_ptx(source: bytes, major: int, minor: int) -> bytes:
    library = next((Path(torch.__file__).parent / "lib").glob("nvrtc64_*.dll"), None)
    if library is None:
        raise OSError("PyTorch NVRTC library unavailable")
    nvrtc = ct.CDLL(str(library))
    program = ct.c_void_p()
    check(nvrtc.nvrtcCreateProgram(ct.byref(program), source, b"rife.cu", 0, None, None),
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
