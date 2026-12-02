"""Turn the recorders' raw samples from every Mac into one timeline of what you were attending to.

Rules:
- A moment counts only if you touched that Mac recently (see Config.idle_seconds), or
  you were in a call / watching a cut (Config.long_idle_*), and the screen wasn't locked.
- If two Macs both count at the same moment, the one you touched most recently wins.
- Claude Code (or anything else) working on its own doesn't count: no input, no time.
"""
from __future__ import annotations

import json
import math
import subprocess
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from pathlib import Path
from urllib.parse import urlsplit

from config import Config

SLOT = 5  # seconds; the timeline's resolution
MAX_SAMPLE_SPAN = 45  # a sample vouches for at most this long (heartbeat is 30s)
MIN_SEGMENT = 15  # shorter flickers (an alt-tab through an app) are folded into the segment before them


@dataclass
class Sample:
    ts: float
    machine: str
    app: str = ""
    bundle: str = ""
    title: str = ""
    url: str = ""
    idle: float = 0.0
    locked: bool = False
    event: str = "sample"


@dataclass
class Segment:
    start: float
    end: float
    machine: str
    app: str
    bundle: str
    title: str
    url: str

    @property
    def duration(self) -> float:
        return self.end - self.start

    def key(self) -> tuple:
        return (self.machine, self.bundle, self.title, self.url)


# ---------------------------------------------------------------- loading

def day_bounds(day: date) -> tuple[float, float]:
    start = datetime.combine(day, time.min).astimezone()
    return start.timestamp(), (start + timedelta(days=1)).timestamp()


def load_samples(root: Path, day: date) -> tuple[list[Sample], list[str]]:
    """Read every machine's file for `day`. Returns (samples, machines still downloading from iCloud)."""
    samples: list[Sample] = []
    pending: list[str] = []
    events = root / "events"
    if not events.exists():
        return samples, pending
    name = f"{day.isoformat()}.jsonl"
    for machine_dir in sorted(p for p in events.iterdir() if p.is_dir()):
        machine = machine_dir.name
        path = machine_dir / name
        placeholder = machine_dir / f".{name}.icloud"
        if not path.exists() and placeholder.exists():
            # iCloud evicted the file to save space; ask for it and pick it up next run.
            subprocess.run(["brctl", "download", str(path)], capture_output=True)
            pending.append(machine)
            continue
        if not path.exists():
            continue
        for line in path.read_text(errors="replace").splitlines():
            try:
                d = json.loads(line)
            except json.JSONDecodeError:
                continue  # a half-synced last line
            samples.append(Sample(
                ts=float(d.get("ts", 0)), machine=machine,
                app=d.get("app", ""), bundle=d.get("bundle", ""),
                title=d.get("title", ""), url=d.get("url", ""),
                idle=float(d.get("idle", 0)), locked=bool(d.get("locked", False)),
                event=d.get("event", "sample"),
            ))
    samples.sort(key=lambda s: (s.machine, s.ts))
    return samples, pending


# ---------------------------------------------------------------- attention

def _host(url: str) -> str:
    try:
        return (urlsplit(url).hostname or "").lower()
    except ValueError:
        return ""


def _host_matches(host: str, hosts: list[str]) -> bool:
    return any(host == h or host.endswith("." + h) for h in hosts)


def idle_limit(s: Sample, cfg: Config) -> float:
    if s.bundle in cfg.long_idle_bundles or _host_matches(_host(s.url), cfg.long_idle_url_hosts):
        return cfg.long_idle_seconds
    return cfg.idle_seconds


def is_private(s: Sample | Segment, cfg: Config) -> bool:
    return s.bundle in cfg.private_bundles or _host_matches(_host(s.url), cfg.private_url_hosts)


def timeline(samples: list[Sample], cfg: Config) -> list[Segment]:
    """Merge every machine's samples into non-overlapping segments of attended time."""
    by_machine: dict[str, list[Sample]] = {}
    for s in samples:
        by_machine.setdefault(s.machine, []).append(s)

    # slot index -> (idle at that slot, sample)
    best: dict[int, tuple[float, Sample]] = {}
    for rows in by_machine.values():
        for i, s in enumerate(rows):
            if s.event != "sample" or s.locked or is_private(s, cfg):
                continue
            nxt = rows[i + 1].ts if i + 1 < len(rows) else math.inf
            end = min(nxt, s.ts + MAX_SAMPLE_SPAN)
            limit = idle_limit(s, cfg)
            for k in range(math.ceil(s.ts / SLOT), math.ceil(end / SLOT)):
                idle_now = s.idle + (k * SLOT - s.ts)
                if idle_now >= limit:
                    break
                cur = best.get(k)
                if cur is None or idle_now < cur[0]:
                    best[k] = (idle_now, s)

    segments: list[Segment] = []
    prev_k = None
    for k in sorted(best):
        s = best[k][1]
        seg_key = (s.machine, s.bundle, s.title, s.url)
        if segments and prev_k == k - 1 and segments[-1].key() == seg_key:
            segments[-1].end = (k + 1) * SLOT
        else:
            segments.append(Segment(k * SLOT, (k + 1) * SLOT, s.machine, s.app, s.bundle, s.title, s.url))
        prev_k = k
    return fold_flickers(segments)


def fold_flickers(segments: list[Segment]) -> list[Segment]:
    """Fold sub-MIN_SEGMENT blips (an alt-tab through an app) into the segment before them."""
    out: list[Segment] = []
    for seg in segments:
        if out and seg.duration < MIN_SEGMENT and math.isclose(out[-1].end, seg.start):
            out[-1].end = seg.end
            continue
        if out and math.isclose(out[-1].end, seg.start) and out[-1].key() == seg.key():
            out[-1].end = seg.end
            continue
        out.append(seg)
    return out


# ---------------------------------------------------------------- interval helpers

def subtract(segments: list[Segment], taken: list[tuple[float, float]]) -> list[Segment]:
    """Remove time already covered (existing ClickUp entries, already-handled blocks)."""
    taken = sorted(taken)
    out: list[Segment] = []
    for seg in segments:
        pieces = [(seg.start, seg.end)]
        for a, b in taken:
            nxt = []
            for s, e in pieces:
                if b <= s or a >= e:
                    nxt.append((s, e))
                    continue
                if s < a:
                    nxt.append((s, a))
                if b < e:
                    nxt.append((b, e))
            pieces = nxt
        for s, e in pieces:
            if e - s >= SLOT:
                out.append(Segment(s, e, seg.machine, seg.app, seg.bundle, seg.title, seg.url))
    return out


def clip(segments: list[Segment], start: float, end: float) -> list[Segment]:
    out = []
    for seg in segments:
        s, e = max(seg.start, start), min(seg.end, end)
        if e > s:
            out.append(Segment(s, e, seg.machine, seg.app, seg.bundle, seg.title, seg.url))
    return out


def sync_cutoff(samples: list[Sample], now: float, cfg: Config) -> float:
    """Latest moment we trust every Mac's data to have arrived for.

    A Mac that was in use recently but whose newest line is a few minutes old is
    probably still syncing, so we stop there. A Mac that went to sleep, locked, or
    hasn't written in 30 minutes doesn't hold anything up.
    """
    cutoff = now - cfg.settle_minutes * 60
    last: dict[str, Sample] = {}
    for s in samples:
        if s.machine not in last or s.ts > last[s.machine].ts:
            last[s.machine] = s
    for s in last.values():
        if s.event != "sample" or s.locked:
            continue
        if now - s.ts < 30 * 60:
            cutoff = min(cutoff, s.ts)
    return cutoff


# ---------------------------------------------------------------- prompt formatting

def short_url(url: str) -> str:
    if not url:
        return ""
    try:
        p = urlsplit(url)
    except ValueError:
        return url[:120]
    path = p.path if len(p.path) <= 90 else p.path[:90] + "…"
    out = (p.hostname or "") + path
    # Gmail and some apps keep the useful part in the fragment.
    if p.fragment and len(p.fragment) < 60:
        out += "#" + p.fragment
    return out


def fmt_time(ts: float) -> str:
    return datetime.fromtimestamp(ts).astimezone().strftime("%H:%M:%S")


def fmt_dur(seconds: float) -> str:
    m, s = divmod(int(round(seconds)), 60)
    h, m = divmod(m, 60)
    return f"{h}h{m:02d}m" if h else (f"{m}m{s:02d}s" if m else f"{s}s")


def describe(segments: list[Segment]) -> str:
    lines = []
    for i, seg in enumerate(segments):
        title = seg.title.replace("\n", " ")[:160]
        parts = [f"[{i}] {fmt_time(seg.start)}–{fmt_time(seg.end)} ({fmt_dur(seg.duration)})",
                 f"{seg.app or seg.bundle}", f"machine={seg.machine}"]
        if title:
            parts.append(f'title="{title}"')
        if seg.url:
            parts.append(f"url={short_url(seg.url)}")
        lines.append(" | ".join(parts))
    return "\n".join(lines)
