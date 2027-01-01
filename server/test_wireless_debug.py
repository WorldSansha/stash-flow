import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from fastapi import FastAPI

import wireless_debug as debug

app = FastAPI()
app.include_router(debug.router)
EVENT = {"time_ms": 1700000000000, "event": "performance", "values": {"cpu_pct": 15}}
BATCH = {"session": "ab735bed-78be-4c6c-b6c0-2b5158d9a060", "build": "29", "events": [EVENT]}


class WirelessDebugTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.log = Path(folder.name) / "debug_logs" / "events.jsonl"
        override = patch.object(debug, "LOG_PATH", self.log)
        override.start()
        self.addCleanup(override.stop)

    async def post(self, batch=BATCH, host="192.168.1.50", headers=()):
        # Exercise the ASGI route directly, without a running gateway or extra dependencies.
        body = batch if isinstance(batch, bytes) else json.dumps(batch).encode()
        chunks = [(body[:32], True), (body[32:], False)]
        messages = []

        async def receive():
            chunk, more = chunks.pop(0)
            return {"type": "http.request", "body": chunk, "more_body": more}

        async def send(message):
            messages.append(message)

        await app({
            "type": "http", "path": "/api/debug/events", "method": "POST",
            "query_string": b"", "client": (host, 1234),
            "headers": [(b"content-type", b"application/json"), *headers],
        }, receive, send)
        self.assertNotIn(b"SECRET", messages[-1]["body"])
        return messages[0]["status"]

    async def test_write_and_rotate(self):
        batch = dict(BATCH, events=[EVENT, dict(EVENT, event="enabled", values={})])
        self.assertEqual(await self.post(batch), 204)
        records = [json.loads(line) for line in self.log.read_bytes().splitlines()]
        self.assertEqual([record["event"] for record in records], ["performance", "enabled"])
        self.assertGreater(records[0].pop("received_ms"), 0)
        self.assertEqual(records[0], dict(EVENT, build=BATCH["build"], session=BATCH["session"]))
        with patch.object(debug, "LOG_LIMIT", 1):
            for build in ("30", "31", "32"):
                self.assertEqual(await self.post(dict(BATCH, build=build), "127.0.0.1"), 204)
        files = sorted(self.log.parent.iterdir())
        self.assertEqual([json.loads(path.read_bytes())["build"] for path in files], ["32", "31", "30"])

    async def test_invalid_inputs_are_never_echoed_or_written(self):
        for batch in (
            b"{SECRET", dict(BATCH, url="SECRET"), dict(BATCH, session="SECRET"),
            dict(BATCH, build="SECRET"), dict(BATCH, events=[]), dict(BATCH, events=[EVENT] * 41),
            *[dict(BATCH, events=[EVENT, dict(EVENT, **change)]) for change in (
                {"event": "SECRET"}, {"extra": "SECRET"}, {"values": {"SECRET": 1}},
                {"values": {"code": "SECRET"}}, {"values": {"code": True}}, {"time_ms": 1.5},
            )],
        ):
            self.assertEqual(await self.post(batch), 422)
        self.assertEqual(await self.post(b" " * 16385), 413)
        self.assertFalse(self.log.exists())

    async def test_direct_lan_only(self):
        for host in ("203.0.113.10", "172.32.0.1", "100.64.0.1", "example.invalid"):
            self.assertEqual(await self.post(host=host), 403)
        self.assertEqual(await self.post(headers=[(b"x-forwarded-for", b"10.0.0.1")]), 403)
        self.assertFalse(self.log.exists())
        for host in ("10.0.0.1", "172.31.0.1", "::1"):
            self.assertEqual(await self.post(host=host), 204)


if __name__ == "__main__":
    unittest.main()
