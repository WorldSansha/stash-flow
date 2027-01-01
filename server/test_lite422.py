"""CPU checks for RIFE routing, color handling, and fine motion."""

from contextlib import nullcontext
import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import Mock, patch

import torch

from interpolator import RifeInterpolator
from pipeline import TranscodeSession, VideoInfo, probe_video
from rife.lite422 import Lite422, motion_size


class NativeLiteTests(unittest.TestCase):
    def test_color_route(self):
        source = {"codec_type": "video", "pix_fmt": "yuv420p", "color_range": "tv"}
        for values, expected in (
            ({}, "bt601"), ({"color_space": "bt709"}, "bt709"),
            ({"color_range": "pc"}, None), ({"pix_fmt": "yuv420p10le"}, None),
            ({"color_space": "bt2020nc"}, None), ({"color_transfer": "smpte2084"}, None),
            ({"side_data_list": [{"rotation": 90}]}, None),
        ):
            with self.subTest(values=values), patch("pipeline.subprocess.run") as probe:
                probe.return_value.returncode = 0
                probe.return_value.stdout = json.dumps({"streams": [{**source, **values}]})
                self.assertEqual(probe_video("sample").nv12_matrix, expected)

    def test_small_subject_and_scene_change(self):
        lite = Mock(spec=Lite422, device=torch.device("cpu"), fp16=False)
        worker = RifeInterpolator(lite, 256, 256, 2)
        a = torch.zeros(1, 3, 256, 256)
        b = a.clone()
        b[:, :, 24:29, 30:35] = 1
        self.assertEqual(worker._classify_pair(a, b), "interpolate")
        self.assertEqual(worker._classify_pair(a, torch.ones_like(a)), "cut")

    def test_motion_size_preserves_aspect_and_orientation(self):
        for w, h, expected in ((3840, 2160, (1280, 720)), (1920, 1080, (1280, 720)),
                               (1080, 1920, (720, 1280)), (1080, 1080, (720, 720)),
                               (4096, 1728, (1280, 540)), (854, 480, (854, 480))):
            self.assertEqual(motion_size(w, h), expected)

    def test_2x_and_4x_all_sizes_with_and_without_rtx(self):
        model = SimpleNamespace(device=torch.device("cuda"), engine=object(), fp16=True)
        with (tempfile.TemporaryDirectory() as folder, patch("pipeline.os") as system,
              patch("pipeline.Lite422") as lite, patch("pipeline.Nv12Input"),
              patch("pipeline.DirectEncoder"), patch("pipeline.RifeInterpolator") as worker,
              patch("pipeline.torch.cuda.Stream"), patch("pipeline.torch.cuda.current_stream"),
              patch("pipeline.torch.cuda.stream", return_value=nullcontext()),
              patch("nvvfx_enhancer.is_nvvfx_available", return_value=True),
              patch("nvvfx_enhancer.is_vsr_sdk", return_value=False),
              patch("pipeline.NvVfxEnhancer") as vfx):
            system.name = "nt"
            lite.return_value.version = 4.22
            lite.return_value.mw = 1280
            vfx.return_value.prepare_double_buffer.return_value = True
            for mult in (2, 4):
                for w, h, cap, mode, out, nv12 in (
                    (3840, 2160, 0, "off", (3840, 2160), True),
                    (3840, 2160, 1080, "off", (1920, 1080), False),
                    (1920, 1080, 1080, "off", (1920, 1080), True),
                    (1920, 1080, 1080, "superres", (1920, 1080), False),
                    (1920, 1080, 0, "superres", (3840, 2160), True),
                    (3840, 2160, 0, "denoise", (3840, 2160), False),
                    (720, 1280, 0, "denoise_strong", (720, 1280), False),
                ):
                    info = VideoInfo(60, w, h, 30, True, "h264", "aac", "bt709")
                    session = TranscodeSession(model, "sample", Path(folder), info, 4.5, mult, cap, 16, enhance=mode)
                    self.assertIs(worker.call_args.kwargs["model"], lite.return_value)
                    self.assertEqual((session.out_w, session.out_h), out)
                    self.assertEqual((session.rife_version, session.out_fps), (4.22, mult*30))
                    self.assertEqual(session.nv12_decode, nv12)
                    self.assertEqual(worker.call_args.kwargs["enhancer"] is not None, mode != "off")
                    self.assertIn("4.500", session._decoder_command())
                    session.stop()

    def test_missing_engine_does_not_replace_an_active_session(self):
        import main
        from fastapi import HTTPException
        with (patch.object(main, "rife_model", SimpleNamespace(engine=None)),
              patch.object(main, "active_session") as playing, patch.object(main, "probe_video") as probe):
            for mult in (2, 4):
                with self.assertRaises(HTTPException) as error:
                    main.start_session(main.StartSessionRequest(scene_id="test", multiplier=mult), Mock())
                self.assertEqual(error.exception.status_code, 503)
                self.assertIn("4.22", error.exception.detail)
            probe.assert_not_called()
            playing.stop.assert_not_called()
