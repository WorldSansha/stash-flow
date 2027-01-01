"""The 1x gateway path must preserve frames without invoking RIFE."""

import io
import tempfile
import threading
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import Mock, patch

import torch
from fastapi import HTTPException

import main
from interpolator import RifeInterpolator
from pipeline import TranscodeSession, VideoInfo


class RtxOnlyTests(unittest.TestCase):
    def test_request_rejected_before_replacing_playback(self):
        with patch.object(main, "active_session") as playing, patch.object(main, "probe_video") as probe, \
                patch.object(main, "is_nvvfx_available", return_value=False):
            for rate, effect, code in ((1, "off", 422), (1, "superres", 503), (2, "superres", 503), (4, "denoise", 503)):
                req = main.StartSessionRequest(scene_id="test", multiplier=rate, enhance=effect)
                with self.assertRaises(HTTPException) as caught:
                    main.start_session(req, Mock())
                self.assertEqual(caught.exception.status_code, code)
                self.assertIn("RTX", caught.exception.detail)
            probe.assert_not_called()
            playing.stop.assert_not_called()

    def test_1x_preserves_input_rate_and_uses_selected_geometry(self):
        model = Mock(device=torch.device("cpu"), fp16=False)
        with tempfile.TemporaryDirectory() as root, patch("nvvfx_enhancer.is_nvvfx_available", return_value=True), \
                patch("pipeline.NvVfxEnhancer"):
            for width, height, cap, expected in (
                (1920, 1080, 0, (3840, 2160)),
                (3840, 2160, 0, (3840, 2160)),
                (3840, 2160, 1080, (1920, 1080)),
            ):
                info = VideoInfo(3, width, height, 29.97, False, "h264", None)
                session = TranscodeSession(model, "synthetic", Path(root), info, 0, 1, cap, 16, enhance="superres")
                try:
                    self.assertEqual((session.out_w, session.out_h), expected)
                    self.assertEqual(session.out_fps, 29.97)
                finally:
                    session.stop()

    def test_1x_enhances_every_frame_including_duplicates_and_scene_changes(self):
        model = Mock(device=torch.device("cpu"), fp16=False)
        effect = Mock()
        effect.process_rgb_chw.side_effect = lambda image, out_dtype: (1 - image).unsqueeze(0)
        worker = RifeInterpolator(model, 2, 2, multiplier=1, enhancer=effect)
        levels = [0, 0, 255, 96, 96, 120, 160, 232]
        source = io.BytesIO(b"".join(bytes([v]) * 12 for v in levels))
        result = bytearray()
        sink = Mock(write=result.extend)
        errors = []
        with patch.object(worker, "_classify_pair") as classify, patch("torch.cuda.stream", return_value=nullcontext()):
            worker.run(source, sink, threading.Event(), errors.append)
        self.assertFalse(errors)
        self.assertEqual(result, b"".join(bytes([255 - v]) * 12 for v in levels))
        self.assertEqual((worker.stats.frames_in, worker.stats.frames_out), (len(levels), len(levels)))
        self.assertEqual(effect.process_rgb_chw.call_count, len(levels))
        classify.assert_not_called()
        model.inference.assert_not_called()
        effect.close.assert_called_once()
