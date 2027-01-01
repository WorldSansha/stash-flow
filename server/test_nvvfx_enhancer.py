import unittest
from unittest.mock import Mock, patch

import torch

import nvvfx_enhancer as vfx


class StreamBindingTests(unittest.TestCase):
    def test_denoise_crops_cover_each_pixel_once_without_rescaling(self):
        for length, limit in [(1080, 1080), (1082, 1080), (1440, 1080), (2160, 1080),
                              (1920, 1920), (3840, 1920), (4096, 1920)]:
            with self.subTest(length=length, limit=limit):
                size, tiles = vfx._tile_axis(length, limit)
                self.assertLessEqual(size, limit)
                pixels = list(range(length))
                restored = []
                for window, core, destination in tiles:
                    self.assertEqual(len(pixels[window]), size)
                    self.assertEqual(pixels[window][core], pixels[destination])
                    if destination.start:
                        self.assertGreaterEqual(core.start, 64)
                    if destination.stop < length:
                        self.assertGreaterEqual(size - core.stop, 64)
                    restored.extend(pixels[window][core])
                self.assertEqual(restored, pixels)

    def test_unconfirmed_stream_aborts_before_load_and_allows_default_retry(self):
        # Some SDKs acknowledge the setter but retain the default stream.
        cv, sdk = Mock(), Mock()
        cv.NvCVImage_Init.return_value = 0
        for name in ("SetString", "SetU32", "SetImage", "SetCudaStream", "GetCudaStream", "Load"):
            getattr(sdk, "NvVFX_" + name).return_value = 0

        def create(name, handle):
            handle._obj.value = 1
            return 0

        sdk.NvVFX_CreateEffect.side_effect = create
        stream = Mock(cuda_stream=123, device=torch.device("cpu"))
        plan = vfx.VfxGeometryPlan(8, 8, 16, 16, "SuperRes", 1, "")
        with patch.object(vfx, "_load_vfx_dlls", return_value=(cv, sdk, "models")):
            with self.assertRaisesRegex(RuntimeError, "GetCudaStream"):
                vfx.NvVfxEnhancer(plan, stream.device, stream=stream)
            sdk.NvVFX_Load.assert_not_called()
            sdk.NvVFX_DestroyEffect.assert_called_once()
            effect = vfx.NvVfxEnhancer(plan, stream.device)
            self.addCleanup(effect.close)
            sdk.NvVFX_Load.assert_called_once()
            self.assertFalse(effect.prepare_double_buffer(stream))


@unittest.skipUnless(vfx.is_nvvfx_available(), "Requires NVIDIA Video Effects SDK and CUDA")
class SuperResConversionTests(unittest.TestCase):
    @torch.inference_mode()
    def test_native_4k_keeps_resolution_and_matches_across_denoise_seams(self):
        device = torch.device("cuda")
        plan = vfx.plan_vfx_geometry(3840, 2160, 0, "superres")
        expected_effect = "VideoSuperRes" if vfx.is_vsr_sdk() else "ArtifactReduction"
        self.assertEqual(plan.effect_name, expected_effect)
        frame = torch.randint(256, (2160, 3840, 3), dtype=torch.uint8, pin_memory=True)
        src = frame.to(device).permute(2, 0, 1).float().mul_(1.0 / 255.0)
        effect = vfx.NvVfxEnhancer(plan, device)
        try:
            expected = effect.process_rgb_chw(src, torch.float16)
            self.assertEqual(expected.shape, (1, 3, 2160, 3840))
        finally:
            effect.close()
        if not vfx.is_vsr_sdk():
            # Compare the first four-tile junction with the centre of an
            # independent native-scale crop that has no seam in this region.
            crop_plan = vfx.plan_vfx_geometry(1280, 704, 0, "denoise_strong")
            crop = vfx.NvVfxEnhancer(crop_plan, device)
            try:
                reference = crop.process_rgb_chw(src[:, 368:1072, 640:1920], torch.float16)
                seam = expected[:, :, 656:784, 1216:1344].float()
                delta = (seam - reference[:, :, 288:416, 576:704]).abs()
                self.assertLess(delta.mean().item(), 1.0 / 255)
                self.assertLess(delta.max().item(), 5.0 / 255)
            finally:
                crop.close()

        stream = torch.cuda.Stream()
        with torch.cuda.stream(stream):
            graph = vfx.NvVfxEnhancer(plan, device, stream=stream)
            self.addCleanup(graph.close)
            self.assertTrue(graph.prepare_double_buffer(stream))
            for _ in range(2):
                actual = graph.process_frame(frame)
                self.assertTrue(torch.equal(actual[:, :, :2160], expected))
                self.assertEqual(torch.count_nonzero(actual[:, :, 2160:]).item(), 0)

    def test_double_buffer_matches_each_original_rtx_frame(self):
        for mode in ("superres", "denoise", "denoise_strong"):
            with self.subTest(mode=mode):
                self._check_double_buffer(vfx.plan_vfx_geometry(1920, 1080, 0, mode))

    @torch.inference_mode()
    def _check_double_buffer(self, plan):
        h, w = plan.out_h, plan.out_w
        device = torch.device("cuda")
        stream = torch.cuda.Stream(device=device)
        rgb = torch.randint(256, (1080, 1920, 3), dtype=torch.uint8)
        frames = (rgb, (255 - rgb).pin_memory(), rgb.roll(13, dims=1))
        expected = []
        original = vfx.NvVfxEnhancer(plan, device)
        try:
            for frame in frames:
                chw = frame.to(device).permute(2, 0, 1).float() * (1.0 / 255.0)
                expected.append(original.process_rgb_chw(chw, torch.float16).cpu())
        finally:
            original.close()

        with torch.cuda.stream(stream):
            effect = vfx.NvVfxEnhancer(plan, device, stream=stream)
            self.addCleanup(effect.close)
            self.assertTrue(effect.prepare_double_buffer(stream))
            first, second = effect.frame_buffers
            self.assertNotEqual(first.data_ptr(), second.data_ptr())
            for i, frame in enumerate(frames):
                result = effect.process_frame(frame)
                self.assertIs(result, effect.frame_buffers[i % 2])
                self.assertEqual(result.shape, (1, 3, 2176 if h == 2160 else 1088, w))
                self.assertEqual(result.dtype, torch.float16)
                self.assertTrue(result.is_contiguous())
                self.assertTrue(torch.equal(result[:, :, :h].cpu(), expected[i]))
                self.assertEqual(torch.count_nonzero(result[:, :, h:]).item(), 0)
                if i:
                    previous = effect.frame_buffers[(i - 1) % 2]
                    self.assertTrue(torch.equal(previous[:, :, :h].cpu(), expected[i - 1]))

        with self.assertRaisesRegex(RuntimeError, "prepared CUDA stream"):
            effect.process_frame(rgb)
        effect.close()
        self.assertEqual(effect.frame_buffers, ())

    @torch.inference_mode()
    def test_partial_capture_is_not_published(self):
        plan = vfx.plan_vfx_geometry(1920, 1080, 0, "superres")
        stream = torch.cuda.Stream()
        with torch.cuda.stream(stream):
            effect = vfx.NvVfxEnhancer(plan, torch.device("cuda"), stream=stream)
            self.addCleanup(effect.close)
            with patch.object(torch.cuda, "CUDAGraph", side_effect=[torch.cuda.CUDAGraph(), RuntimeError("failed")]):
                with self.assertLogs(vfx.__name__, level="WARNING"):
                    self.assertFalse(effect.prepare_double_buffer(stream))
            self.assertEqual(effect.frame_buffers, ())
            with self.assertRaisesRegex(RuntimeError, "prepared CUDA stream"):
                effect.process_frame(torch.empty(0))

    @torch.inference_mode()
    def test_rgb_layouts_and_recovery(self):
        plan = vfx.plan_vfx_geometry(1920, 1080, 0, "superres")
        effect = vfx.NvVfxEnhancer(plan, torch.device("cuda"))
        self.addCleanup(effect.close)
        converter = effect._converter
        self.assertIsNotNone(converter)
        # Interleaved RGB from the decoder, followed by planar input with different colors.
        rgb = torch.rand((1080, 1920, 3), device="cuda").permute(2, 0, 1)
        previous = None
        for src in (rgb, (1 - rgb).contiguous()):
            with patch.object(effect, "_converter", None):
                reference = effect.process_rgb_chw(src, torch.float16)
            with patch.object(converter, "convert", wraps=converter.convert) as calls:
                result = effect.process_rgb_chw(src, torch.float16)
                if not vfx.is_vsr_sdk():
                    self.assertEqual(calls.call_count, 2)
            self.assertTrue(torch.equal(result, reference))
            if previous is not None:
                self.assertTrue(torch.equal(previous, saved))
            previous, saved = result, result.clone()

        if not vfx.is_vsr_sdk():
            with patch.object(converter, "convert", side_effect=RuntimeError("unavailable kernel")):
                with self.assertLogs(vfx.__name__, level="WARNING"):
                    fallback = effect.process_rgb_chw(src, torch.float16)
            self.assertIsNone(effect._converter)
            self.assertTrue(torch.equal(fallback, reference))
