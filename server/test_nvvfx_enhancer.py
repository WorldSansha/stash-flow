import unittest
from unittest.mock import patch

import torch

import nvvfx_enhancer as vfx


@unittest.skipUnless(vfx.is_nvvfx_available(), "Requires NVIDIA Video Effects SDK and CUDA")
class SuperResConversionTests(unittest.TestCase):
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
                self.assertEqual(calls.call_count, 2)
            self.assertTrue(torch.equal(result, reference))
            if previous is not None:
                self.assertTrue(torch.equal(previous, saved))
            previous, saved = result, result.clone()

        with patch.object(converter, "convert", side_effect=RuntimeError("unavailable kernel")):
            with self.assertLogs(vfx.__name__, level="WARNING"):
                fallback = effect.process_rgb_chw(src, torch.float16)
        self.assertIsNone(effect._converter)
        self.assertTrue(torch.equal(fallback, reference))
