"""Synthetic library on the simulator runner's loopback server."""
from collections import Counter
from http.server import BaseHTTPRequestHandler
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
        if self.path == "/counts" or self.path.startswith("/counts/card-"):
            print("Image fixture requests", self.requests, flush=True)
            return self.send_bytes(json.dumps(self.requests).encode(), "application/json")
        if not self.path.startswith("/portrait/"):
            return self.send_error(404)
        self.requests[self.path] += 1
        if self.path == "/portrait/shared":
            time.sleep(0.2)
        self.send_bytes(self.portrait, "image/jpeg")
