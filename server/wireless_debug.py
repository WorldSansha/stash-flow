from __future__ import annotations

import json
import threading
import time
from ipaddress import ip_address, ip_network
from pathlib import Path
from typing import Annotated, Literal

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field, ValidationError
from starlette.concurrency import run_in_threadpool

router = APIRouter()
LOG_PATH = Path(__file__).resolve().parent / "debug_logs" / "events.jsonl"
LOG_LIMIT = 2 * 1024 * 1024
_write_lock = threading.Lock()
_lan = tuple(map(ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))

Metric = Literal[
    "screen", "action", "service", "operation", "status", "code", "duration_ms",
    "mode", "position_ms", "state", "dropped", "stalls", "buffer_ms", "cpu_pct",
    "memory_mb", "main_delay_ms", "age_ms",
]


class DebugEvent(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    time_ms: int = Field(ge=0, le=2**63 - 1)
    event: Literal[
        "enabled", "foreground", "screen", "action", "request", "playback", "seek",
        "player_state", "player_error", "player_stats", "performance", "memory_warning",
        "previous_exit",
    ]
    values: dict[Metric, Annotated[int, Field(ge=-(2**63), le=2**63 - 1)]]


class DebugBatch(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    session: str = Field(pattern=r"^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
    build: str = Field(pattern=r"^[0-9]{1,18}$")
    events: list[DebugEvent] = Field(min_length=1, max_length=40)


def _append(batch: DebugBatch) -> None:
    metadata = {"received_ms": time.time_ns() // 1_000_000, "session": batch.session, "build": batch.build}
    data = "".join(
        json.dumps({**metadata, **event.model_dump()}, separators=(",", ":")) + "\n"
        for event in batch.events
    ).encode()
    with _write_lock:
        LOG_PATH.parent.mkdir(exist_ok=True)
        if LOG_PATH.exists() and LOG_PATH.stat().st_size + len(data) > LOG_LIMIT:
            previous = LOG_PATH.with_suffix(".jsonl.1")
            if previous.exists():
                previous.replace(LOG_PATH.with_suffix(".jsonl.2"))
            LOG_PATH.replace(previous)
        with LOG_PATH.open("ab") as log:
            log.write(data)


@router.post("/api/debug/events", status_code=204)
async def collect_events(request: Request) -> Response:
    # Only accept direct connections, even behind middleware that rewrites request.client.
    if not request.client or "forwarded" in request.headers or "x-forwarded-for" in request.headers:
        raise HTTPException(403)
    try:
        peer = ip_address(request.client.host)
    except ValueError:
        raise HTTPException(403) from None
    if not peer.is_loopback and not any(peer in network for network in _lan):
        raise HTTPException(403)
    if request.headers.get("content-type", "").partition(";")[0].strip().lower() != "application/json":
        raise HTTPException(415)

    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > 16 * 1024:
            raise HTTPException(413)
        body.extend(chunk)
    try:
        batch = DebugBatch.model_validate_json(body)
    except ValidationError:
        # FastAPI's default 422 response includes the offending input.
        raise HTTPException(422, "Invalid debug events") from None
    try:
        await run_in_threadpool(_append, batch)
    except OSError:
        raise HTTPException(503, "Debug log unavailable") from None
    return Response(status_code=204)
