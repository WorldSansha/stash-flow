"""Recognize repeated progressive frames before fixing a session's HLS time base."""
from __future__ import annotations

import subprocess
import time
from dataclasses import dataclass

import numpy as np


@dataclass(frozen=True)
class Cadence:
    pattern: str = "none"
    second: int = 0  # Second retained frame within a five-frame 3:2 cycle.
    phase: int = 0  # Starting offset for 25 fps stored in a 60 fps stream.

    @property
    def ratio(self) -> float:
        return {"none": 1.0, "2:2": 0.5, "3:2": 0.4, "12:5": 5 / 12}[self.pattern]


class FrameSelector:
    """Return the number of output ticks up to this frame, or zero to skip it."""

    def __init__(self, cadence: Cadence, multiplier: int, width: int, height: int):
        self.cadence = cadence
        self.multiplier = multiplier
        self.height = height
        self.stride = (max(1, height // 144), max(1, width // 256))
        self.previous = None
        self.index = -1
        self.last = 0
        self.ticks = 0

    def accept(self, image: np.ndarray) -> int:
        self.index += 1
        if self.cadence.pattern == "12:5":
            # Original number = floor((5*n + phase)/12). Sample near the
            # middle of each run, keeping frame zero even after a seek.
            offset = min(4, max(0, self.cadence.phase - 4))
            if (5 * self.index + offset) % 12 >= 5:
                return 0
            if self.index:
                self.ticks += self.multiplier
            return self.multiplier
        film = self.cadence.pattern == "3:2"
        if film:
            # One pair per five source ticks. Recheck which copy to take
            # after edits, where the three-frame run can change phase.
            pos = self.index % 5
            if pos in (1, 4) or (pos == 3 and self.last == self.index - 1):
                return 0
        dy, dx = self.stride
        sample = image[:self.height:dy, ::dx].astype(np.int16)
        gap = self.index - self.last
        if self.previous is not None and ((film and pos == 2) or (not film and gap == 1)):
            diff = np.abs(sample - self.previous)
            similar = diff.mean() < 0.7 and np.count_nonzero(diff > 12) < diff.size * 0.004
            if film:
                if similar and (self.cadence.second == 3 or diff.mean() < 0.1):
                    return 0
            elif similar:
                return 0
        self.previous = sample
        self.last = self.index
        # A genuine 60 fps passage in a doubled clip keeps both originals.
        # 2x needs no insertion there, 4x needs just the midpoint.
        ticks = self.multiplier if film or gap != 1 else self.multiplier // 2
        if self.index:
            self.ticks += ticks
        return ticks

    def tail(self) -> int:
        target = round((self.index + 1) * self.multiplier * self.cadence.ratio)
        return max(1, target - self.ticks)


def classify_sample(pixels: bytes, fps: float) -> Cadence:
    # Small luma images are sufficient to confirm a *periodic* large change.
    # A still, fade or tiny moving detail alone must not trigger downsampling.
    if len(pixels) < 36 * 192 * 112 or len(pixels) % (192 * 112):
        return Cadence()
    images = np.frombuffer(pixels, dtype=np.uint8).reshape(-1, 112, 192)
    delta = np.abs(np.diff(images.astype(np.int16), axis=0))
    mean = delta.mean(axis=(1, 2))
    peak = delta.reshape(len(delta), 14, 8, 24, 8).mean(axis=(2, 4)).max(axis=(1, 2))
    change = (mean > 0.6) | (peak > 9)
    repeated = (mean < 0.55) & (peak < 7)
    index = np.arange(1, len(images))
    for period in (2, 5):
        if period == 5 and not 59 <= fps <= 61:
            continue
        for phase in range(period):
            slot = (index - phase) % period
            moving = (slot == 0) if period == 2 else ((slot == 0) | (slot == 2))
            if change[moving].mean() < 0.7 or repeated[~moving].mean() < 0.95:
                continue
            if np.median(mean[moving]) < max(0.12, 5 * np.median(mean[~moving])):
                continue
            if period == 2:
                return Cadence("2:2")
            # Keep frame zero even when a seek lands inside the three-frame run.
            return Cadence("3:2", 3 if phase == 3 else 2)
    if 59 <= fps <= 61 and len(images) >= 60:
        # Five advances in twelve ticks (2, 3, 2, 3, 2 in cyclic order).
        # Fit the phase rather than treating occasional compression changes
        # as extra originals. Require evidence on both sides of the split.
        masks = (5 * index[None, :] + np.arange(12)[:, None]) % 12 < 5
        phase = int(np.argmax(np.where(masks, change, repeated).sum(axis=1)))
        moving = masks[phase]
        if (change[moving].mean() >= 0.85 and repeated[~moving].mean() >= 0.90
                and np.median(mean[moving]) >= max(0.12, 5 * np.median(mean[~moving]))):
            return Cadence("12:5", phase=phase)
    return Cadence()


def detect_cadence(source: str, start: float, duration: float, fps: float) -> Cadence:
    if not 47 <= fps <= 61:
        return Cadence()
    deadline = time.monotonic() + 2.5
    times = [start]
    if duration - start > 5:
        times.append(start + (duration - start) / 2)
    first = Cadence()
    for t in times:
        # Use the same seek and passthrough clock as the real decoder. Never
        # let optional detection hide a playable source behind an HTTP error.
        try:
            probe = subprocess.run([
                "ffmpeg", "-v", "error", "-nostdin", "-threads", "4", "-ss", f"{t:.3f}",
                "-i", source, "-an", "-sn", "-dn", "-filter_threads", "1",
                "-vf", "scale=192:112:flags=area,format=gray", "-frames:v", "72",
                "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1",
            ], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=max(0.01, deadline - time.monotonic()))
        except (OSError, subprocess.TimeoutExpired):
            return Cadence()
        sample = classify_sample(probe.stdout, fps) if not probe.returncode else Cadence()
        if sample.pattern == "none" or first.pattern not in ("none", sample.pattern):
            return Cadence()
        if t == start:
            first = sample
    return first
