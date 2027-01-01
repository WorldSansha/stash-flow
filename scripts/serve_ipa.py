#!/usr/bin/env python3
"""Serve the local StashFlow IPA over LAN for one-tap TrollStore installation."""

from __future__ import annotations

import argparse
import datetime
import html
import plistlib
import socket
import urllib.parse
import zipfile
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DEFAULT_IPA = Path(__file__).resolve().parent.parent / "dist" / "StashFlow.ipa"


def detect_lan_ip() -> str:
    """Detect the primary LAN IPv4 address without sending network traffic."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("192.0.2.1", 80))
            ip = sock.getsockname()[0]
            if ip and not ip.startswith("127."):
                return ip
    except OSError:
        pass
    try:
        for ip in socket.gethostbyname_ex(socket.gethostname())[2]:
            if not ip.startswith("127."):
                return ip
    except OSError:
        pass
    return "127.0.0.1"


def read_ipa_metadata(ipa_path: Path) -> dict[str, str]:
    stat = ipa_path.stat()
    meta = {
        "name": ipa_path.name,
        "version": "unknown",
        "build": "?",
        "size_mb": f"{stat.st_size / (1024 * 1024):.2f} MB",
        "updated": datetime.datetime.fromtimestamp(stat.st_mtime).strftime("%Y-%m-%d %H:%M:%S"),
    }
    try:
        with zipfile.ZipFile(ipa_path, "r") as zf:
            plist_member = next(
                (m for m in zf.namelist() if m.startswith("Payload/") and m.endswith(".app/Info.plist")),
                None,
            )
            if plist_member:
                info = plistlib.loads(zf.read(plist_member))
                meta["name"] = str(info.get("CFBundleDisplayName") or info.get("CFBundleName") or meta["name"])
                meta["version"] = str(info.get("CFBundleShortVersionString") or meta["version"])
                meta["build"] = str(info.get("CFBundleVersion") or meta["build"])
    except (OSError, zipfile.BadZipFile, plistlib.InvalidFileException, KeyError):
        pass
    return meta


def make_handler(ipa_path: Path, advertised_host: str, port: int):
    class IPAServerHandler(BaseHTTPRequestHandler):
        def _base_url(self) -> str:
            host_header = self.headers.get("Host")
            if host_header:
                return f"http://{host_header}"
            return f"http://{advertised_host}:{port}"

        def _trollstore_url(self) -> str:
            ipa_url = f"{self._base_url()}/StashFlow.ipa"
            return "apple-magnifier://install?url=" + urllib.parse.quote(ipa_url, safe="")

        def _send_html(self, body: str, status: HTTPStatus = HTTPStatus.OK) -> None:
            data = body.encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            path = urllib.parse.urlsplit(self.path).path

            if path == "/install":
                if not ipa_path.is_file():
                    self._send_html("<h1>IPA not found</h1>", HTTPStatus.NOT_FOUND)
                    return
                self.send_response(HTTPStatus.FOUND)
                self.send_header("Location", self._trollstore_url())
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                return

            if path == "/StashFlow.ipa":
                if not ipa_path.is_file():
                    self.send_error(HTTPStatus.NOT_FOUND, "StashFlow.ipa not found")
                    return
                stat = ipa_path.stat()
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Disposition", 'attachment; filename="StashFlow.ipa"')
                self.send_header("Content-Length", str(stat.st_size))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                with ipa_path.open("rb") as f:
                    while chunk := f.read(256 * 1024):
                        try:
                            self.wfile.write(chunk)
                        except BrokenPipeError:
                            break
                return

            if path in ("/", "/index.html"):
                if not ipa_path.is_file():
                    self._send_html(
                        "<html><body style='background:#1e1e1e;color:#f5f5f5;font-family:-apple-system;padding:32px'>"
                        "<h2>StashFlow.ipa 尚未生成</h2><p>请先下载 IPA 到 dist/StashFlow.ipa。</p></body></html>",
                        HTTPStatus.NOT_FOUND,
                    )
                    return
                meta = read_ipa_metadata(ipa_path)
                install_href = html.escape(self._trollstore_url(), quote=True)
                page = f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>{html.escape(meta['name'])} LAN Install</title>
  <style>
    body {{
      margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
      background: #141416; color: #f5f5f7; font-family: -apple-system, BlinkMacSystemFont, sans-serif;
    }}
    .card {{
      width: min(92vw, 420px); padding: 28px; border-radius: 20px;
      background: #1e1e22; border: 1px solid rgba(255,255,255,0.1); text-align: center;
    }}
    h1 {{ margin: 0 0 8px; font-size: 24px; }}
    .meta {{ color: #a1a1a6; font-size: 14px; line-height: 1.7; margin-bottom: 24px; }}
    .btn {{
      display: block; padding: 15px 20px; border-radius: 999px; text-decoration: none;
      font-weight: 700; font-size: 16px; margin-bottom: 12px;
    }}
    .primary {{ background: #f5f5f7; color: #0d0d0e; }}
    .secondary {{ background: rgba(255,255,255,0.08); color: #f5f5f7; font-weight: 600; font-size: 14px; }}
  </style>
</head>
<body>
  <div class="card">
    <h1>{html.escape(meta['name'])}</h1>
    <div class="meta">
      版本 {html.escape(meta['version'])} ({html.escape(meta['build'])}) · {html.escape(meta['size_mb'])}<br />
      更新时间：{html.escape(meta['updated'])}
    </div>
    <a class="btn primary" href="{install_href}">一键在 TrollStore 安装</a>
    <a class="btn secondary" href="/StashFlow.ipa">直接下载 StashFlow.ipa</a>
  </div>
</body>
</html>"""
                self._send_html(page)
                return

            self.send_error(HTTPStatus.NOT_FOUND)

    return IPAServerHandler


def main() -> None:
    parser = argparse.ArgumentParser(description="Serve StashFlow.ipa over LAN for TrollStore.")
    parser.add_argument("--ipa", type=Path, default=DEFAULT_IPA, help="Path to StashFlow.ipa")
    parser.add_argument("--host", default="", help="Advertised LAN IP (auto-detected if omitted)")
    parser.add_argument("--port", type=int, default=8765, help="HTTP port (default: 8765)")
    args = parser.parse_args()

    lan_ip = args.host or detect_lan_ip()
    handler = make_handler(args.ipa.resolve(), lan_ip, args.port)
    server = ThreadingHTTPServer(("0.0.0.0", args.port), handler)

    base = f"http://{lan_ip}:{args.port}"
    troll_url = "apple-magnifier://install?url=" + urllib.parse.quote(f"{base}/StashFlow.ipa", safe="")
    print(f"Serving: {args.ipa.resolve()}")
    print(f"Landing page (bookmark on iPad Safari): {base}/")
    print(f"One-tap redirect (Shortcuts / Safari):  {base}/install")
    print(f"Direct TrollStore URL:                  {troll_url}")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
