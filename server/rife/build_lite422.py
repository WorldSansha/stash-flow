"""Build the shared 4.22 Lite motion engine from a local vs-mlrt rife_v2 ONNX file.

Run with the gateway Python, passing rife_v2/rife_v4.22_lite.onnx. Install
the TensorRT 10.4 CUDA 12 bindings and libraries under train_log/lite422/runtime.
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parent / "train_log" / "lite422"
SOURCE_SHA256 = "2a1eca144923e6f5d9b10c07f8355883361ae378d67539e50bba1616effaa0cc"
HEIGHT, WIDTH = 736, 1280  # 720 active lines and 16 padding lines
OPT_LEVEL = 3
CHANNELS = {"input": 7, "flow": 4, "logits": 1}


def _extract_motion_tensors(network, trt, height: int, width: int):
    """Locate pre-warp flow (1, 4, H, W) and pre-sigmoid logits (1, 1, H, W) in the parsed TRT graph."""
    producers = {}
    grid_samples = []
    sigmoid_layer = None
    for i in range(network.num_layers):
        layer = network.get_layer(i)
        for j in range(layer.num_outputs):
            out = layer.get_output(j)
            if out is not None:
                producers[out.name] = layer
        if layer.type == trt.LayerType.GRID_SAMPLE:
            grid_samples.append(layer)
        elif layer.type == trt.LayerType.ACTIVATION and "Sigmoid" in layer.name:
            sigmoid_layer = layer

    if not grid_samples or sigmoid_layer is None:
        raise ValueError("Unexpected RIFE 4.22 Lite ONNX graph: missing GridSample or Sigmoid")

    # Trace back from final GridSample grid input:
    # GridSample(in1) <- Transpose(in0) <- Add(in1) <- Mul(in0) <- Reshape(in0) <- Add (1,4,H,W)
    cursor = grid_samples[-1].get_input(1)
    for expected_type, input_idx in (
        (trt.LayerType.SHUFFLE, 0),      # Transpose
        (trt.LayerType.ELEMENTWISE, 1),  # Add (grid + scaled_flow)
        (trt.LayerType.ELEMENTWISE, 0),  # Mul (flow * norm_scale)
        (trt.LayerType.SHUFFLE, 0),      # Reshape (1,4,H,W -> 2,2,H,W)
    ):
        layer = producers.get(cursor.name)
        if layer is None or layer.type != expected_type:
            raise ValueError(f"Unexpected RIFE 4.22 Lite flow trace at {cursor.name}")
        cursor = layer.get_input(input_idx)

    flow_tensor = cursor
    logits_tensor = sigmoid_layer.get_input(0)
    if flow_tensor is None or logits_tensor is None:
        raise ValueError("Failed to resolve RIFE 4.22 Lite flow or logits tensor")

    # Slice to exact (1, C, height, width) in case internal padding differs
    def _slice_hw(tensor, channels: int, name: str):
        sl = network.add_slice(tensor, (0, 0, 0, 0), (1, channels, height, width), (1, 1, 1, 1))
        out = sl.get_output(0)
        out.name = name
        network.mark_output(out)
        out.dtype = trt.float16
        return out

    while network.num_outputs > 0:
        network.unmark_output(network.get_output(0))

    _slice_hw(flow_tensor, 4, "flow")
    _slice_hw(logits_tensor, 1, "logits")


def build_engine(path: Path, height: int = HEIGHT, width: int = WIDTH, opt_level: int = OPT_LEVEL) -> bytes:
    import torch

    if height % 32 != 0 or width % 32 != 0:
        raise ValueError("Motion engine height and width must be multiples of 32")

    runtime_dir = ROOT / "runtime"
    if str(runtime_dir) not in sys.path:
        sys.path.insert(0, str(runtime_dir))
    libs = runtime_dir / "tensorrt_libs"
    torch_libs = Path(torch.__file__).parent / "lib"
    os.environ["PATH"] = os.pathsep.join((str(libs), str(torch_libs), os.environ["PATH"]))
    with os.add_dll_directory(str(libs)), os.add_dll_directory(str(torch_libs)):
        import tensorrt_bindings as trt

        print(
            f"Building RIFE 4.22 Lite FP16 ({width}x{height}, opt={opt_level}) with TensorRT {trt.__version__}",
            flush=True,
        )
        log = trt.Logger(trt.Logger.WARNING)
        builder = trt.Builder(log)
        network = builder.create_network(0)
        parser = trt.OnnxParser(network, log)
        if not parser.parse_from_file(str(path)):
            errors = [str(parser.get_error(i)) for i in range(parser.num_errors)]
            raise RuntimeError("TensorRT ONNX parse failed\n" + "\n".join(errors))

        inp = network.get_input(0)
        inp.name = "input"
        inp.shape = (1, 7, height, width)
        inp.dtype = trt.float16

        _extract_motion_tensors(network, trt, height, width)

        config = builder.create_builder_config()
        config.set_flag(trt.BuilderFlag.FP16)
        config.clear_flag(trt.BuilderFlag.TF32)
        config.set_memory_pool_limit(trt.MemoryPoolType.WORKSPACE, 1536 * 1024 * 1024)
        config.builder_optimization_level = opt_level
        plan = builder.build_serialized_network(network, config)
        if plan is None:
            raise RuntimeError("TensorRT could not build the motion engine")
        serialized = bytes(plan)
        runtime = trt.Runtime(log)
        engine = runtime.deserialize_cuda_engine(serialized)
        if engine is None or engine.num_io_tensors != len(CHANNELS):
            raise RuntimeError("Cannot validate the compiled motion engine")
        for name, channels in CHANNELS.items():
            mode = trt.TensorIOMode.INPUT if name == "input" else trt.TensorIOMode.OUTPUT
            if (engine.get_tensor_mode(name) != mode
                    or engine.get_tensor_dtype(name) != trt.float16
                    or tuple(engine.get_tensor_shape(name)) != (1, channels, height, width)):
                raise RuntimeError(f"Invalid motion engine tensor {name}: {tuple(engine.get_tensor_shape(name))}")
        return serialized


def main() -> None:
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("onnx", type=Path)
    cli.add_argument("--width", type=int, default=WIDTH)
    cli.add_argument("--height", type=int, default=HEIGHT)
    cli.add_argument("--opt-level", type=int, default=OPT_LEVEL)
    args = cli.parse_args()

    source = args.onnx.read_bytes()
    if hashlib.sha256(source).hexdigest() != SOURCE_SHA256:
        cli.error("SHA-256 mismatch. Use the vs-mlrt rife_v2/rife_v4.22_lite.onnx model.")

    ROOT.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=ROOT) as folder:
        plan = Path(folder) / "third422.plan"
        plan.write_bytes(build_engine(args.onnx, height=args.height, width=args.width, opt_level=args.opt_level))
        plan.replace(ROOT / plan.name)
    print(f"Validated and installed third422.plan ({args.width}x{args.height}, opt={args.opt_level})")


if __name__ == "__main__":
    main()
