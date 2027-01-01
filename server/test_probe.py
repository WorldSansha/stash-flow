"""Check probe diagnostics before replacing any active playback."""
import json
import shutil
import subprocess
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace
from unittest.mock import Mock, patch

from fastapi import HTTPException

import main
from pipeline import ProbeError, probe_video


class ProbeTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("ffprobe"), "Requires FFprobe")
    def test_missing_source_keeps_playback_and_hides_the_address(self):
        class Missing(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_error(404)

            def log_message(self, *args):
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Missing) as server, \
                patch.object(main, "rife_model", SimpleNamespace(engine=object())), \
                patch.object(main, "active_session") as playing, patch.object(main, "last_probe_error", None):
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                url = f"http://127.0.0.1:{server.server_port}/unavailable.mp4?test=private"
                req = main.StartSessionRequest(scene_id="test", stream_url=url)
                with self.assertRaises(HTTPException) as error:
                    main.start_session(req, Mock())
                self.assertEqual(error.exception.status_code, 502)
                self.assertIn("HTTP 404", error.exception.detail)
                self.assertEqual(main.last_probe_error["detail"], error.exception.detail)
                for part in ("127.0.0.1", "unavailable.mp4", "private"):
                    self.assertNotIn(part, json.dumps(main.last_probe_error))
                playing.stop.assert_not_called()
            finally:
                server.shutdown()
                thread.join()

    def test_timeout_and_corrupt_media_do_not_disclose_paths(self):
        with patch("pipeline.subprocess.run") as run:
            run.side_effect = subprocess.TimeoutExpired(["ffprobe", "private"], 15)
            with self.assertRaisesRegex(ProbeError, "超时") as timeout:
                probe_video("private")
            self.assertNotIn("private", str(timeout.exception))
            run.side_effect = None
            for diagnostic, expected in (("Server returned 403 Forbidden", "HTTP 403"),
                                         ("moov atom not found", "MP4"),
                                         ("Invalid data found when processing input", "无法解析")):
                run.return_value = SimpleNamespace(returncode=1, stderr="private: " + diagnostic)
                with self.assertRaisesRegex(ProbeError, expected) as error:
                    probe_video("private")
                self.assertNotIn("private", str(error.exception))
