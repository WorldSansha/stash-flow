"""Exercise the actual HLS mux command without a GPU or any external media."""

import json
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace

from pipeline import TranscodeSession


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "Requires FFmpeg")
class DirectHlsTests(unittest.TestCase):
    def test_annex_b_has_real_audio_packets_and_fractional_timestamps(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            audio = root / "audio.wav"
            subprocess.run([
                "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
                # After the seek, audio runs out before the last video packet.
                "-t", "4.2", str(audio),
            ], check=True)
            # Model NVENC's integer nominal rate and an un-timestamped pipe.
            video = subprocess.check_output([
                "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=160x90:r=60",
                "-frames:v", "241", "-c:v", "libx264", "-bf", "0", "-g", "90",
                "-f", "h264", "pipe:1",
            ])
            session = SimpleNamespace(
                direct=True, multiplier=2, out_fps=59.94, gop=90, hls_dir=root, start_sec=0.5,
                video_info=SimpleNamespace(has_audio=True, duration=0.5 + 241/59.94), stream_url=str(audio),
            )
            timestamp, mux = TranscodeSession._encoder_commands(session)
            manifest = root / "index.m3u8"
            with subprocess.Popen(timestamp, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as source:
                with subprocess.Popen(mux, stdin=source.stdout) as sink:
                    source.stdout.close()
                    try:
                        source.stdin.write(video)
                        source.stdin.flush()
                        # Keep the input open. Waiting for EOF would mask a
                        # scheduler stall on long videos with an audio track.
                        deadline = time.monotonic() + 5
                        while time.monotonic() < deadline:
                            if (root / "seg_00001.ts").exists():
                                break
                            time.sleep(0.05)
                        self.assertTrue((root / "seg_00001.ts").exists(), "No live second segment")
                    finally:
                        source.stdin.close()
                    self.assertEqual(source.wait(10), 0)
                    self.assertEqual(sink.wait(10), 0)
            self.assertEqual(manifest.read_text().count("#EXTINF:"), 3)
            packets = json.loads(subprocess.check_output([
                "ffprobe", "-v", "error", "-show_entries", "packet=codec_type,pts_time",
                "-of", "json", manifest.name,
            ], cwd=root))["packets"]
            pts = {k: [float(p["pts_time"]) for p in packets if p["codec_type"] == k]
                   for k in ("video", "audio")}
            self.assertEqual(len(pts["video"]), 241)
            self.assertGreater(len(pts["audio"]), 180)
            for index in (0, -1):
                self.assertLess(abs(pts["video"][index] - pts["audio"][index]), 0.06)
            for i, timestamp in enumerate(pts["video"]):
                self.assertAlmostEqual(timestamp - pts["video"][0], i / 59.94, delta=0.00003)
