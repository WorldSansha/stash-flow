"""Gateway routing for current and legacy playback clients."""
from contextlib import nullcontext
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

from fastapi import HTTPException
import torch

import main
from pipeline import TranscodeSession, VideoInfo


class FrameGenTests(unittest.TestCase):
    def test_all_starts_and_seeks_use_balanced(self):
        info = VideoInfo(60, 1920, 1080, 30, True, "h264", "aac", "bt709")
        with (TemporaryDirectory() as root,
              patch.multiple(main, HLS_ROOT=Path(root), active_session=None, probe_video=lambda _: info,
                             is_framegen_available=lambda: True, is_nvvfx_available=lambda: True),
              patch.multiple("nvvfx_enhancer", is_nvvfx_available=lambda: True, is_vsr_sdk=lambda: True),
              patch.multiple("pipeline", is_framegen_available=lambda: True, DirectEncoder=Mock(),
                             Nv12Input=Mock(), NvVfxEnhancer=Mock()),
              patch("torch.cuda.is_available", return_value=True), patch("torch.cuda.current_stream"),
              patch("torch.cuda.Stream"), patch("torch.cuda.stream", return_value=nullcontext()),
              patch("pipeline.NvVfxFrameGen") as nvfg, patch("pipeline.Lite422") as lite,
              patch("pipeline.RifeInterpolator") as worker, patch.object(TranscodeSession, "start"),
              patch.object(TranscodeSession, "wait_until_ready")):
            for engine, mult, enhance, start in (
                (None, 2, "off", 0), ("rife", 4, "denoise", 4.5),
                ("nvfg_low", 2, "superres", 2), ("nvfg_high", 4, "off", 0),
                ("nvfg_med", 2, "denoise_strong", 0),
            ):
                with self.subTest(engine=engine, multiplier=mult, enhance=enhance):
                    fields = {"interp_engine": engine} if engine else {}
                    req = main.StartSessionRequest(scene_id="sample", multiplier=mult, enhance=enhance,
                                                   start_sec=start, max_height=0, **fields)
                    reply = main.start_session(req, Mock(base_url="http://localhost/"))
                    session = main.active_session
                    main.active_session = None
                    self.assertEqual(reply["interp_engine"], "nvfg_med")
                    self.assertIsNone(reply["rife_version"])
                    self.assertEqual(reply["start_sec"], start)
                    self.assertEqual(reply["out_fps"], 30 * mult)
                    self.assertEqual(reply["enhance"], enhance)
                    self.assertEqual(reply["out_height"], 2160 if enhance == "superres" else 1080)
                    self.assertIs(worker.call_args.kwargs["model"], nvfg.return_value)
                    nvfg.assert_called_once_with(torch.device("cuda"), reply["out_width"], reply["out_height"],
                                                engine_mode="nvfg_med", multiplier=mult)
                    nvfg.reset_mock()
                    session.stop()
            lite.assert_not_called()

    def test_missing_framegen_does_not_replace_active_playback(self):
        with (patch.object(main, "is_framegen_available", return_value=False),
              patch.object(main, "active_session") as playing, patch.object(main, "probe_video") as probe):
            for mult in (2, 4):
                req = main.StartSessionRequest(scene_id="test", multiplier=mult, interp_engine="rife")
                with self.assertRaises(HTTPException) as error:
                    main.start_session(req, Mock())
                self.assertEqual(error.exception.status_code, 503)
                self.assertIn("NV 均衡", error.exception.detail)
            probe.assert_not_called()
            playing.stop.assert_not_called()
