"""Behavioral checks for repeated-frame recovery, independent of CUDA."""
import io
import subprocess
import threading
import unittest
from unittest.mock import Mock, patch

import numpy as np
import torch

from frame_cadence import Cadence, FrameSelector, classify_sample, detect_cadence
from interpolator import RifeInterpolator
from rife.lite422 import Lite422


def sample(levels):
    return np.broadcast_to(np.uint8(levels)[:, None, None], (len(levels), 112, 192)).tobytes()


class CadenceTests(unittest.TestCase):
    def test_recompression_and_fractional_rates(self):
        rng = np.random.default_rng(8)
        frames = rng.integers(5, 245, (36, 112, 192), dtype=np.uint8)
        pixels = np.repeat(frames, 2, axis=0)
        pixels[1::2, :, ::6] += 1
        for rate in (50, 59.94, 60):
            self.assertEqual(classify_sample(pixels.tobytes(), rate).pattern, "2:2")

    def test_no_positive_evidence_means_no_change(self):
        for frames in (range(72), [20] * 72, [20] * 36 + [80] * 36,
                       np.repeat(np.arange(10), 2), [v // 2 if v < 40 else v for v in range(72)]):
            self.assertEqual(classify_sample(sample(frames), 60), Cadence())
        small = np.zeros((72, 112, 192), dtype=np.uint8)
        for i in range(72):
            small[i, 16:18, i:i+2] = 255
        self.assertEqual(classify_sample(small.tobytes(), 60), Cadence())

    def test_optional_probe_fails_open_and_checks_later_motion(self):
        with patch("frame_cadence.subprocess.run") as probe:
            self.assertEqual(detect_cadence("video", 0, 80, 30), Cadence())
            probe.assert_not_called()
            probe.side_effect = subprocess.TimeoutExpired("ffmpeg", 1)
            self.assertEqual(detect_cadence("video", 0, 80, 60), Cadence())
            probe.side_effect = [
                Mock(returncode=0, stdout=sample(np.repeat(np.arange(36), 2))),
                Mock(returncode=0, stdout=sample(range(72))),
            ]
            self.assertEqual(detect_cadence("video", 5, 80, 60), Cadence())

    def test_seek_into_every_phase_of_film(self):
        film = np.repeat(np.arange(40, dtype=np.uint8) * 4, [2, 3] * 20)
        for offset in range(5):
            part = film[offset:offset+80]
            cadence = classify_sample(sample(part), 59.94)
            self.assertEqual(cadence.pattern, "3:2")
            selector = FrameSelector(cadence, 2, 32, 32)
            kept = [v for v in part if selector.accept(np.full((32, 32), v, np.uint8))]
            self.assertEqual(len(kept), 32)
            np.testing.assert_array_equal(np.diff(kept), 4)
            self.assertEqual(selector.ticks + selector.tail(), 64)

    def test_25_in_60_after_seek_and_recompression(self):
        # Generate the source by sampling a 25 Hz clock at 60 Hz, then
        # seek without aligning to the original conversion's first frame.
        original = np.arange(50, dtype=np.uint8) * 4
        video = original[np.arange(120) * 25 // 60]
        for start in range(12):
            part = video[start:start+96]
            pixels = np.repeat(part[:, None, None], 112 * 192, axis=1).reshape(-1, 112, 192)
            pixels[1::3, :, ::4] += 1
            pixels[22, :8, :8] += 12
            cadence = classify_sample(pixels[:72].tobytes(), 60)
            self.assertEqual(cadence.pattern, "12:5")
            self.assertEqual(cadence.ratio * 60, 25)
            for multiple in (2, 4):
                selector = FrameSelector(cadence, multiple, 192, 112)
                kept = [v for frame, v in zip(pixels, part) if selector.accept(frame)]
                np.testing.assert_array_equal(kept, original[part[0]//4:part[0]//4+40])
                self.assertEqual(selector.ticks + selector.tail(), 40 * multiple)

    def test_12_to_5_keeps_timeline_and_rejects_irregular_holds(self):
        source = np.repeat(np.arange(30) * 4, [2, 3, 2, 2, 3] * 6)
        cadence = classify_sample(sample(source), 60)
        self.assertEqual(cadence.pattern, "12:5")
        self.assertEqual(self.interpolate(source, 2, cadence), [*range(0, 117, 2), 116])
        irregular = np.repeat(np.arange(30) * 4, [2, 2, 2, 3, 3] * 6)
        self.assertEqual(classify_sample(sample(irregular), 60), Cadence())
        self.assertEqual(classify_sample(sample(source), 50), Cadence())

    def interpolate(self, levels, multiplier, cadence):
        # A linear stand-in makes the exact time of each emitted frame visible.
        model = Mock(spec=Lite422, device=torch.device("cpu"), fp16=False)
        model.inference.side_effect = lambda a, b, timestep: torch.lerp(a, b, timestep)
        worker = RifeInterpolator(model, 32, 32, multiplier, cadence=cadence)
        source = io.BytesIO(b"".join(bytes([v]) * (32 * 32 * 3) for v in levels))
        result = bytearray()
        errors = []
        worker.run(source, Mock(write=result.extend), threading.Event(), errors.append)
        self.assertEqual(errors, [])
        self.assertEqual(worker.stats.frames_in + worker.stats.dups_skipped, len(levels))
        return list(result[::32*32*3])

    def test_doubled_then_native_retains_unique_frames_and_wall_clock(self):
        source = [0, 0, 20, 20, 40, 50, 60, 70, 80, 80, 100, 100]
        self.assertEqual(self.interpolate(source, 2, Cadence("2:2")), [*range(0, 101, 10), 100])
        self.assertEqual(self.interpolate(source, 4, Cadence("2:2")), [*range(0, 101, 5), 100, 100, 100])
        self.assertEqual(self.interpolate([0, 10, 10, 30], 2, Cadence("2:2")), [0, 10, 20, 30])

    def test_film_and_cuts_do_not_blend_scene_changes(self):
        self.assertEqual(self.interpolate([0, 0, 20, 20, 20, 40, 40, 60, 60, 60], 2,
                                          Cadence("3:2", 2)), [0, 10, 20, 30, 40, 50, 60, 60])
        self.assertEqual(self.interpolate([0, 0, 255, 255], 2, Cadence("2:2")), [0, 0, 255, 255])

    def test_noisy_fake_50fps_and_slow_second_probe(self):
        rng = np.random.default_rng(12)
        frames = rng.integers(20, 230, (36, 112, 192), dtype=np.uint8)
        pixels = np.repeat(frames, 2, axis=0).astype(np.int16)
        # Simulate re-encoding / bob noise (~0.8 mean diff on duplicate frames).
        noise = rng.integers(-1, 2, size=pixels[1::2].shape)
        pixels[1::2] = np.clip(pixels[1::2] + noise, 0, 255)
        raw = pixels.astype(np.uint8).tobytes()
        self.assertEqual(classify_sample(raw, 50.0).pattern, "2:2")

        with patch("frame_cadence.subprocess.run") as probe:
            # Static intro at t=0, 2:2 at midpoint -> still detects 2:2.
            probe.side_effect = [
                Mock(returncode=0, stdout=sample([16] * 72)),
                Mock(returncode=0, stdout=raw),
            ]
            self.assertEqual(detect_cadence("video", 0, 80, 50.0).pattern, "2:2")

            # Confirmed 2:2 at start, timeout at midpoint -> keeps 2:2.
            probe.side_effect = [
                Mock(returncode=0, stdout=raw),
                subprocess.TimeoutExpired("ffmpeg", 4),
            ]
            self.assertEqual(detect_cadence("video", 10, 80, 50.0).pattern, "2:2")
