#!/usr/bin/env python3
"""Serve the local StashFlow IPA (TrollStore) and Android APK over LAN."""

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

ROOT_DIR = Path(__file__).resolve().parent.parent
DEFAULT_IPA = ROOT_DIR / "dist" / "StashFlow.ipa"
DEFAULT_APK = ROOT_DIR / "dist" / "Stashy-RTX-debug.apk"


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


def read_apk_metadata(apk_path: Path) -> dict[str, str]:
    stat = apk_path.stat()
    return {
        "name": apk_path.stem,
        "filename": apk_path.name,
        "size_mb": f"{stat.st_size / (1024 * 1024):.2f} MB",
        "updated": datetime.datetime.fromtimestamp(stat.st_mtime).strftime("%Y-%m-%d %H:%M:%S"),
    }


def make_handler(ipa_path: Path, apk_path: Path, advertised_host: str, port: int):
    class PackageServerHandler(BaseHTTPRequestHandler):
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

        def _send_file(self, file_path: Path, content_type: str, download_name: str) -> None:
            if not file_path.is_file():
                self.send_error(HTTPStatus.NOT_FOUND, f"{download_name} not found")
                return
            stat = file_path.stat()
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Disposition", f'attachment; filename="{download_name}"')
            self.send_header("Content-Length", str(stat.st_size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            with file_path.open("rb") as f:
                while chunk := f.read(256 * 1024):
                    try:
                        self.wfile.write(chunk)
                    except BrokenPipeError:
                        break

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
                self._send_file(ipa_path, "application/octet-stream", "StashFlow.ipa")
                return

            if path in ("/Stashy-RTX-debug.apk", "/android.apk"):
                self._send_file(
                    apk_path,
                    "application/vnd.android.package-archive",
                    apk_path.name if apk_path.is_file() else "Stashy-RTX-debug.apk",
                )
                return

            if path in ("/", "/index.html"):
                has_ipa = ipa_path.is_file()
                has_apk = apk_path.is_file()
                if not has_ipa and not has_apk:
                    self._send_html(
                        "<html><body style='background:#1e1e1e;color:#f5f5f5;font-family:-apple-system;padding:32px'>"
                        "<h2>暂无可下载的安装包</h2><p>请先将 IPA 或 APK 放入 dist/ 目录。</p></body></html>",
                        HTTPStatus.NOT_FOUND,
                    )
                    return

                cards: list[str] = []
                if has_ipa:
                    meta = read_ipa_metadata(ipa_path)
                    install_href = html.escape(self._trollstore_url(), quote=True)
                    cards.append(
                        f"""  <div class="card">
    <div class="badge">iPadOS / TrollStore</div>
    <h1>{html.escape(meta['name'])}</h1>
    <div class="meta">
      版本 {html.escape(meta['version'])} ({html.escape(meta['build'])}) · {html.escape(meta['size_mb'])}<br />
      更新时间：{html.escape(meta['updated'])}
    </div>
    <a class="btn primary" href="{install_href}">一键在 TrollStore 安装</a>
    <a class="btn secondary" href="/StashFlow.ipa">直接下载 StashFlow.ipa</a>
  </div>"""
                    )
                if has_apk:
                    apk_meta = read_apk_metadata(apk_path)
                    cards.append(
                        f"""  <div class="card">
    <div class="badge android">Android APK</div>
    <h1>{html.escape(apk_meta['name'])}</h1>
    <div class="meta">
      {html.escape(apk_meta['filename'])} · {html.escape(apk_meta['size_mb'])}<br />
      更新时间：{html.escape(apk_meta['updated'])}
    </div>
    <a class="btn primary" href="/Stashy-RTX-debug.apk">下载并安装 Android APK</a>
  </div>"""
                    )

                page = f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>StashFlow LAN Install</title>
  <style>
    body {{
      margin: 0; min-height: 100vh; display: flex; flex-direction: column; gap: 18px;
      align-items: center; justify-content: center; padding: 24px 16px; box-sizing: border-box;
      background: #141416; color: #f5f5f7; font-family: -apple-system, BlinkMacSystemFont, sans-serif;
    }}
    .card {{
      width: min(92vw, 420px); padding: 26px 28px; border-radius: 20px; box-sizing: border-box;
      background: #1e1e22; border: 1px solid rgba(255,255,255,0.1); text-align: center;
    }}
    .badge {{
      display: inline-block; padding: 4px 10px; border-radius: 999px; font-size: 12px;
      font-weight: 600; background: rgba(255,255,255,0.1); color: #d1d1d6; margin-bottom: 10px;
    }}
    .badge.android {{ background: rgba(52,199,89,0.16); color: #6ee79a; }}
    h1 {{ margin: 0 0 8px; font-size: 22px; }}
    .meta {{ color: #a1a1a6; font-size: 14px; line-height: 1.7; margin-bottom: 22px; }}
    .btn {{
      display: block; padding: 14px 20px; border-radius: 999px; text-decoration: none;
      font-weight: 700; font-size: 15px; margin-bottom: 10px;
    }}
    .btn:last-child {{ margin-bottom: 0; }}
    .primary {{ background: #f5f5f7; color: #0d0d0e; }}
    .secondary {{ background: rgba(255,255,255,0.08); color: #f5f5f7; font-weight: 600; font-size: 14px; }}
  </style>
</head>
<body>
{chr(10).join(cards)}
</body>
</html>"""
                self._send_html(page)
                return

            self.send_error(HTTPStatus.NOT_FOUND)

    return PackageServerHandler


def main() -> None:
    parser = argparse.ArgumentParser(description="Serve StashFlow.ipa and Android APK over LAN.")
    parser.add_argument("--ipa", type=Path, default=DEFAULT_IPA, help="Path to StashFlow.ipa")
    parser.add_argument("--apk", type=Path, default=DEFAULT_APK, help="Path to Android APK")
    parser.add_argument("--host", default="", help="Advertised LAN IP (auto-detected if omitted)")
    parser.add_argument("--port", type=int, default=8765, help="HTTP port (default: 8765)")
    args = parser.parse_args()

    lan_ip = args.host or detect_lan_ip()
    handler = make_handler(args.ipa.resolve(), args.apk.resolve(), lan_ip, args.port)
    server = ThreadingHTTPServer(("0.0.0.0", args.port), handler)

    base = f"http://{lan_ip}:{args.port}"
    troll_url = "apple-magnifier://install?url=" + urllib.parse.quote(f"{base}/StashFlow.ipa", safe="")
    print(f"Serving IPA: {args.ipa.resolve()}")
    print(f"Serving APK: {args.apk.resolve()}")
    print(f"Landing page (iPad / Android browser): {base}/")
    print(f"One-tap TrollStore redirect:           {base}/install")
    print(f"Direct Android APK download:           {base}/Stashy-RTX-debug.apk")
    print(f"Direct TrollStore URL:                 {troll_url}")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
