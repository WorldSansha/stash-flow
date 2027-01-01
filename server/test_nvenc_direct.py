"""CPU-only checks for the NVENC session's CUDA and packet boundaries."""

import ctypes as ct
import io
import unittest
from contextlib import ExitStack
from types import SimpleNamespace
from unittest.mock import Mock, patch

import torch

if __package__:
    from . import nvenc_direct as direct
    from . import nvenc_pack
else:
    import nvenc_direct as direct
    import nvenc_pack


class DirectEncoderTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.driver = Mock()

        def current(ptr):
            ct.cast(ptr, ct.POINTER(ct.c_void_p))[0] = 7
            return 0

        self.driver.cuCtxGetCurrent.side_effect = current
        self.driver.cuCtxPushCurrent_v2.return_value = 0
        self.driver.cuCtxPopCurrent_v2.return_value = 0
        stack.enter_context(patch.object(ct, "WinDLL", return_value=self.driver, create=True))
        self.cuda = stack.enter_context(patch.object(torch, "cuda"))
        self.cuda.current_device.return_value = 1
        self.packer = stack.enter_context(patch.object(direct, "Pack420")).return_value
        self.packer.return_value.data_ptr.return_value = 4096
        self.packer.return_value.shape = (3240, 3840)
        self.nvc = Mock()
        stack.enter_context(patch.dict("sys.modules", PyNvVideoCodec=self.nvc))
        self.native = self.nvc.CreateEncoder.return_value
        self.params = SimpleNamespace(averageBitrate=16_000_000, maxBitRate=24_000_000,
                                      vbvBufferSize=32_000_000, targetQuality=0)
        self.native.GetEncodeReconfigureParams.return_value = self.params

    def create(self, fps=60):
        encoder = direct.DirectEncoder(torch.device("cuda"), fps, 16, round(fps * 1.5))
        self.addCleanup(encoder.close)
        return encoder

    def test_vbr_and_nominal_frame_rate(self):
        for fps, nominal in ((60, 60), (60000 / 1001, 60), (48000 / 1001, 48)):
            with self.subTest(fps=fps):
                self.create(fps).close()
                opts = self.nvc.CreateEncoder.call_args.kwargs
                self.assertEqual((opts["gpu_id"], opts["cudacontext"]), (1, 7))
                self.assertEqual((opts["fps"], opts["gop"], opts["bf"]), (nominal, nominal * 3 // 2, 0))
                self.assertEqual(opts["rc"], "vbr")
                self.assertNotIn("cq", opts)
                self.assertEqual((opts["bitrate"], opts["maxbitrate"], opts["vbvbufsize"]),
                                 (16_000_000, 24_000_000, 32_000_000))

    def test_bad_rate_control_releases_module_and_raises_for_fallback(self):
        self.params.averageBitrate = 0
        with self.assertRaisesRegex(RuntimeError, "VBR"):
            self.create()
        self.packer.close.assert_called_once()

    def test_1080p_padding_is_excluded_from_nv12_planes(self):
        self.cuda.get_device_capability.return_value = (8, 0)
        self.cuda.current_stream.return_value.cuda_stream = 123
        self.driver.cuModuleLoadData.return_value = self.driver.cuModuleGetFunction.return_value = 0
        image = Mock(device=torch.device("cuda:1"), dtype=torch.float16, shape=(1, 3, 1088, 1920))
        image.data_ptr.return_value = 8192

        def launch(kernel, gx, gy, gz, bx, by, bz, shared, stream, argv, extra):
            self.assertEqual((gx * bx * 2, gy * by * 2), (1920, 1080))
            self.assertEqual(ct.cast(argv[1], ct.POINTER(ct.c_int))[0], 1088 * 960)
            return 0

        self.driver.cuLaunchKernel.side_effect = launch
        with patch.object(direct, "Pack420", nvenc_pack.Pack420), patch.object(nvenc_pack, "_compile"):
            encoder = direct.DirectEncoder(torch.device("cuda"), 60, 16, 90, width=1920, height=1080)
        self.addCleanup(encoder.close)
        self.assertEqual(self.nvc.CreateEncoder.call_args.args[:3], (1920, 1080, "NV12"))
        with patch.object(torch, "empty") as allocate:
            allocate.return_value.shape = (1620, 1920)
            allocate.return_value.data_ptr.return_value = 4096
            frame = encoder.pack(image)
        self.assertEqual(allocate.call_args.args[0], (1620, 1920))
        y, uv = (plane.__cuda_array_interface__ for plane in frame.cuda())
        self.assertEqual((y["shape"], y["strides"]), ((1080, 1920, 1), (1920, 1, 1)))
        self.assertEqual((uv["shape"], uv["strides"], uv["data"]),
                         ((540, 960, 2), (1920, 2, 1), (4096 + 1920 * 1080, False)))
        image.shape = (1, 3, 2176, 3840)
        with self.assertRaises(ValueError):
            encoder.pack(image)

    def test_nv12_layout_and_delayed_packets_including_duplicate(self):
        encoder = self.create()
        frame = encoder.pack(Mock())
        y, uv = (plane.__cuda_array_interface__ for plane in frame.cuda())
        self.assertEqual((y["shape"], y["strides"], y["data"]),
                         ((2160, 3840, 1), (3840, 1, 1), (4096, False)))
        self.assertEqual((uv["shape"], uv["strides"], uv["data"]),
                         ((1080, 1920, 2), (3840, 2, 1), (4096 + 3840 * 2160, False)))
        output = io.BytesIO()
        self.native.Encode.side_effect = [[], [{"data": b"first"}]]
        self.native.EndEncode.return_value = [{"data": b"last"}]
        encoder.write(frame, output)
        encoder.write(frame, output)
        self.assertEqual(output.getvalue(), b"first")
        self.assertEqual(frame.ready.synchronize.call_count, 2)
        frame.surface.record_stream.assert_called_with(self.cuda.Stream.return_value)
        encoder.finish(output)
        encoder.finish(output)
        self.assertEqual(output.getvalue(), b"firstlast")
        self.native.EndEncode.assert_called_once()
        encoder.close()
        encoder.close()
        self.packer.close.assert_called_once()
        self.assertEqual(self.driver.cuCtxPushCurrent_v2.call_count, self.driver.cuCtxPopCurrent_v2.call_count)

    def test_drain_detects_missing_output(self):
        encoder = self.create()
        self.native.Encode.return_value = []
        self.native.EndEncode.return_value = []
        output = io.BytesIO()
        encoder.write(encoder.pack(Mock()), output)
        with self.assertRaisesRegex(RuntimeError, "1 frame"):
            encoder.finish(output)

    def test_broken_pipe_restores_context_before_abort(self):
        encoder = self.create()
        self.native.Encode.return_value = [{"data": b"packet"}]
        output = Mock()
        output.write.side_effect = BrokenPipeError
        with self.assertRaises(BrokenPipeError):
            encoder.write(encoder.pack(Mock()), output)
        self.assertEqual(self.driver.cuCtxPushCurrent_v2.call_count, self.driver.cuCtxPopCurrent_v2.call_count)
        encoder.close()
        self.packer.close.assert_called_once()
