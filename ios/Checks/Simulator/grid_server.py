"""Synthetic library on the simulator runner's loopback server."""
from collections import Counter
from http.server import BaseHTTPRequestHandler
from pathlib import Path
import base64
import json
import time


class GridFixture(BaseHTTPRequestHandler):
    requests = Counter()
    portrait = b""

    def send_bytes(self, body, mime):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/fixture":
            GridFixture.portrait = body
            self.requests.clear()
            return self.send_bytes(b"ok", "text/plain")
        if self.path != "/graphql":
            return self.send_error(404)
        request = json.loads(body)
        if "query Stats" in request["query"]:
            stats = dict(scene_count=1, scenes_size=10798, scenes_duration=60, performer_count=52,
                         studio_count=0, tag_count=0, total_o_count=0, total_play_count=0)
            return self.send_bytes(json.dumps({"data": {"stats": stats}}).encode(), "application/json")
        if "findScenes(" in request["query"] or "findScene(" in request["query"]:
            scene = dict(id="clip", title="Return test", files=[dict(path="clip.mp4", duration=60)],
                         paths=dict(stream="/preview.mp4"))
            if "findScenes(" in request["query"]:
                scenes = [scene] if request["variables"]["filter"]["page"] == 1 else []
                data = {"findScenes": {"count": 1, "scenes": scenes}}
            else:
                # Make the collapsed detail scrollable even on the largest iPad.
                scene["details"] = "\n".join(f"Test paragraph {n}" for n in range(24))
                data = {"findScene": scene}
            return self.send_bytes(json.dumps({"data": data}).encode(), "application/json")
        if "findPerformers" not in request["query"]:
            return self.send_error(400)
        args = request["variables"]["filter"]
        limit = args["per_page"]
        start = (args["page"] - 1) * limit
        self.requests["page" + str(args["page"])] += 1
        people = [
            dict(id=str(i), name=f"Actor {i:02d}", image_path=f"/portrait/{i}",
                 favorite=False, scene_count=i)
            for i in range(start + 1, min(start + limit, 52) + 1)
        ]
        result = {"data": {"findPerformers": {"count": 52, "performers": people}}}
        self.send_bytes(json.dumps(result).encode(), "application/json")

    def do_GET(self):
        if self.path == "/studio/1/image":
            # Extensionless, looping GIF with red (250 ms) and blue (350 ms) frames.
            self.requests[self.path] += 1
            return self.send_bytes(base64.b64decode(
                "R0lGODlhAQABAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEGQAAACwAAAAAAQABAAAC"
                "AkQBACH5BAQjAAAALAAAAAABAAEAAAICTAEAOw=="
            ), "image/gif")
        if self.path.partition("?")[0] == "/preview.mp4":
            # AVPlayer probes byte ranges before requesting the clip.
            media = {"/preview.mp4?clip=2": "orange.mp4", "/preview.mp4?clip=8": "short.mp4"}
            data = Path(media.get(self.path, "clip.mp4")).read_bytes()
            start, end = 0, len(data) - 1
            requested = self.headers.get("Range")
            if requested:
                first, _, last = requested.removeprefix("bytes=").partition("-")
                start = int(first) if first else max(0, len(data) - int(last))
                if first and last:
                    end = min(end, int(last))
                if start > end:
                    return self.send_error(416)
            self.send_response(206 if requested else 200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(end - start + 1))
            if requested:
                self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
            self.end_headers()
            self.wfile.write(data[start:end + 1])
            return
        if self.path == "/counts" or self.path.startswith("/counts/card-"):
            print("Image fixture requests", self.requests, flush=True)
            return self.send_bytes(json.dumps(self.requests).encode(), "application/json")
        if not self.path.startswith("/portrait/"):
            return self.send_error(404)
        self.requests[self.path] += 1
        if self.path == "/portrait/shared":
            time.sleep(0.2)
        self.send_bytes(self.portrait, "image/jpeg")
