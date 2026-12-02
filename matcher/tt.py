#!/usr/bin/env python3
"""TimeTracker matcher: turns the recorders' activity logs into ClickUp time entries.

  tt.py run                    process today + yesterday and post confident entries (scheduled)
  tt.py run --dry-run [--date YYYY-MM-DD]
                               draft a whole day without posting anything
  tt.py review                 go through entries that weren't confident enough to post
  tt.py undo --date YYYY-MM-DD delete every entry this tool posted that day
  tt.py status                 which Macs are reporting, and what it has posted/cost today
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from dataclasses import asdict
from datetime import date, datetime, timedelta
from pathlib import Path

import activity
import catalog as catalog_mod
from clickup import ClickUp, entry_bounds
from config import LOCAL_DIR, Config, load_config, save_config, secret

STATE_PATH = LOCAL_DIR / "state.json"


# ---------------------------------------------------------------- small helpers

def load_json(path: Path, default):
    try:
        return json.loads(path.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def save_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, indent=1))
    tmp.replace(path)


def append_jsonl(path: Path, record: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as f:
        f.write(json.dumps(record) + "\n")


def notify(message: str) -> None:
    try:
        subprocess.run(["osascript", "-e", f'display notification {json.dumps(message)} with title "TimeTracker"'],
                       capture_output=True, timeout=10)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        pass


def log(msg: str) -> None:
    print(f"{datetime.now():%Y-%m-%d %H:%M:%S} {msg}", flush=True)


def clickup_client(cfg: Config) -> ClickUp:
    cu = ClickUp(secret("timetracker-clickup", "CLICKUP_TOKEN"), cfg.team_id)
    if not cfg.team_id:
        cfg.team_id = cu.resolve_team_id()
        save_config(cfg)
    return cu


def anthropic_client(cfg: Config):
    if cfg.backend != "api":
        return None  # Claude Code backend: no API key involved
    import anthropic
    return anthropic.Anthropic(api_key=secret("timetracker-anthropic", "ANTHROPIC_API_KEY"))


def get_catalog(cu: ClickUp, cfg: Config, refresh: bool = False) -> dict:
    """Rebuilt once a day (or on demand) and cached locally."""
    path = LOCAL_DIR / "cache" / f"catalog-{date.today().isoformat()}.json"
    if path.exists() and not refresh:
        return catalog_mod.load(path)
    me = cu.user()
    tasks = catalog_mod.build_catalog(cu, me["id"], cfg.catalog_lookback_days, cfg.default_billable)
    catalog_mod.save(tasks, path)
    for old in path.parent.glob("catalog-*.json"):
        if old != path:
            old.unlink()
    return tasks


def rules_text(cfg: Config) -> str:
    path = cfg.root_path / "rules.md"
    return path.read_text() if path.exists() else ""


def context_text(entries: list[dict], now: float) -> str:
    lines = []
    for e in sorted(entries, key=lambda e: int(e["start"])):
        s, en = entry_bounds(e, now)
        name = (e.get("task") or {}).get("name", "(no task)")
        where = (e.get("task_location") or {}).get("list_name", "")
        lines.append(f"- {activity.fmt_time(s)}–{activity.fmt_time(en)} {name}" + (f" [{where}]" if where else ""))
    return "\n".join(lines[-15:])


# ---------------------------------------------------------------- the core pass

def entries_from_blocks(blocks, segments, cfg: Config):
    """Split blocks at long breaks and drop slivers. Returns (block, start, end) pieces."""
    pieces = []
    for b in blocks:
        run_start = segments[b.first].start
        run_end = segments[b.first].end
        for seg in segments[b.first + 1:b.last + 1]:
            if seg.start - run_end > cfg.max_gap_inside_entry_seconds:
                pieces.append((b, run_start, run_end))
                run_start = seg.start
            run_end = seg.end
        pieces.append((b, run_start, run_end))
    return [p for p in pieces if p[2] - p[1] >= cfg.min_entry_seconds]


def process_day(day: date, cfg: Config, cu: ClickUp, tasks: dict, client, *, dry_run: bool, now: float) -> dict:
    from classify import classify, cost_usd

    day_start, day_end = activity.day_bounds(day)
    samples, pending = activity.load_samples(cfg.root_path, day)
    if not samples:
        return {"day": day.isoformat(), "segments": 0}

    cutoff = min(day_end, activity.sync_cutoff(samples, now, cfg))
    segments = activity.clip(activity.timeline(samples, cfg), day_start, cutoff)

    existing = cu.time_entries(day_start, day_end)
    state = load_json(STATE_PATH, {})
    if not dry_run:
        # Never overlap anything already in ClickUp, or time this tool already dealt with.
        taken = [entry_bounds(e, now) for e in existing]
        taken += [tuple(h) for h in state.get("handled", {}).get(day.isoformat(), [])]
        segments = activity.subtract(segments, taken)
    # In a dry run we keep everything, so the drafts can be checked against what you logged by hand.
    if not segments:
        return {"day": day.isoformat(), "segments": 0, "pending_machines": pending}

    blocks, usage = classify(segments, tasks, rules_text(cfg), context_text(existing, now), cfg, client)
    pieces = entries_from_blocks(blocks, segments, cfg)

    # The block still in progress at the cutoff waits for the next run, so it posts as one entry.
    if pieces and not dry_run and cutoff - pieces[-1][2] < cfg.hold_trailing_minutes * 60:
        held = pieces.pop()
        log(f"holding {activity.fmt_time(held[1])}–{activity.fmt_time(held[2])} until it finishes")
        hold_from = held[1]
    else:
        hold_from = cutoff

    posted, review, skipped = [], [], []
    for b, start, end in pieces:
        task = tasks.get(b.task_id)
        row = {
            "day": day.isoformat(), "start": start, "end": end, "minutes": round((end - start) / 60, 1),
            "kind": b.kind, "task_id": b.task_id, "task": task.name if task else "",
            "where": task.where if task else "", "confidence": b.confidence,
            "description": b.description, "reason": b.reason,
            "apps": sorted({segments[i].app for i in range(b.first, b.last + 1) if segments[i].app}),
        }
        if dry_run:
            row["actual"] = actual_task(existing, start, end, now)
        if b.kind == "non_work":
            skipped.append(row)
        elif b.kind == "task" and b.confidence >= cfg.confidence_threshold and cfg.auto_post:
            if not dry_run:
                created = cu.create_time_entry(b.task_id, start, end - start, b.description,
                                               bool(task.billable), cfg.entry_tag)
                row["entry_id"] = str(created.get("id", ""))
                append_jsonl(cfg.root_path / "log" / f"{day.isoformat()}.jsonl", {**row, "posted_at": now})
            posted.append(row)
        else:
            review.append(row)

    run = {
        "day": day.isoformat(), "at": now, "segments": len(segments), "posted": len(posted),
        "review": len(review), "non_work": len(skipped), "pending_machines": pending, "model": model_label(cfg),
        "backend": cfg.backend, "usage": asdict(usage),
        "cost_usd": round(cost_usd(usage, cfg.model, cfg.backend), 4),
    }

    if dry_run:
        write_draft(cfg, day, posted, review, skipped, run)
    else:
        for row in review:
            append_jsonl(LOCAL_DIR / "review.jsonl", row)
        # Everything up to the held block is dealt with; don't send it to Claude again.
        state.setdefault("handled", {}).setdefault(day.isoformat(), []).extend(
            [s.start, min(s.end, hold_from)] for s in segments if s.start < hold_from)
        oldest = (date.today() - timedelta(days=3)).isoformat()
        state["handled"] = {d: v for d, v in state["handled"].items() if d >= oldest}
        save_json(STATE_PATH, state)
        append_jsonl(LOCAL_DIR / "usage.jsonl", run)
    return run


def actual_task(existing: list[dict], start: float, end: float, now: float) -> dict:
    """The hand-logged entry that overlaps [start, end] the most, for checking accuracy."""
    best, best_overlap = None, 0.0
    for e in existing:
        s, en = entry_bounds(e, now)
        overlap = min(end, en) - max(start, s)
        if overlap > best_overlap:
            best, best_overlap = e, overlap
    if not best:
        return {"task_id": "", "task": "", "overlap": 0.0}
    return {"task_id": (best.get("task") or {}).get("id", ""), "task": (best.get("task") or {}).get("name", ""),
            "overlap": best_overlap / max(1.0, end - start)}


def accuracy(rows: list[dict]) -> str:
    """Minutes where the draft picked the same task you did, out of minutes you logged anything."""
    logged = [r for r in rows if r.get("actual", {}).get("task_id") and r["kind"] == "task"]
    if not logged:
        return "No hand-logged entries overlap these drafts, so there's nothing to compare against."
    agree = sum(r["minutes"] for r in logged if r["actual"]["task_id"] == r["task_id"])
    total = sum(r["minutes"] for r in logged)
    return (f"Matched your own entries on {agree / total:.0%} of the time you logged "
            f"({agree / 60:.1f}h of {total / 60:.1f}h).")


def write_draft(cfg: Config, day: date, posted, review, skipped, run) -> None:
    def table(rows):
        if not rows:
            return "_none_\n"
        out = ["| Time | Min | Task | Where | Conf. | You logged | What | Why |",
               "|---|---|---|---|---|---|---|---|"]
        for r in rows:
            actual = r.get("actual", {})
            mark = ""
            if actual.get("task_id"):
                mark = ("✅ " if actual["task_id"] == r["task_id"] else "❌ ") + actual["task"]
            out.append(f"| {activity.fmt_time(r['start'])[:5]}–{activity.fmt_time(r['end'])[:5]} | {r['minutes']} "
                       f"| {r['task'] or r['kind']} | {r['where']} | {r['confidence']:.2f} | {mark} "
                       f"| {r['description']} | {r['reason']} |")
        return "\n".join(out) + "\n"

    total = lambda rows: sum(r["minutes"] for r in rows) / 60
    md = (f"# Draft time entries for {day.isoformat()} ({run['model']})\n\n"
          f"Dry run: nothing was posted to ClickUp. "
          + (f"API cost of this run: ${run['cost_usd']:.2f}" if run["backend"] == "api"
             else f"Ran on your Claude plan ({sum(run['usage'].values()):,} tokens)") + "\n\n"
          f"{accuracy(posted + review)}\n\n"
          f"## Would post automatically ({total(posted):.1f}h)\n\n{table(posted)}\n"
          f"## Would ask you about ({total(review):.1f}h)\n\n{table(review)}\n"
          f"## Looked personal, not logged ({total(skipped):.1f}h)\n\n{table(skipped)}")
    # One file per model, so a Sonnet run and an Opus run of the same day sit side by side.
    path = cfg.root_path / "drafts" / f"{day.isoformat()}-{run['model']}.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(md)
    print(md)
    log(f"draft written to {path}")


# ---------------------------------------------------------------- commands

def model_label(cfg: Config) -> str:
    return cfg.model if cfg.backend == "api" else cfg.claude_code_model


def cmd_run(args, cfg: Config) -> None:
    if args.model:
        # Only for this run; config.json is left alone.
        if cfg.backend == "api":
            cfg.model = args.model
        else:
            cfg.claude_code_model = args.model
    cu = clickup_client(cfg)
    tasks = get_catalog(cu, cfg, refresh=args.refresh_tasks)
    client = anthropic_client(cfg)
    now = time.time()
    if args.date:
        days = [date.fromisoformat(args.date)]
    else:
        days = [date.today() - timedelta(days=1), date.today()]
    total_review = 0
    for day in days:
        run = process_day(day, cfg, cu, tasks, client, dry_run=args.dry_run, now=now)
        log(json.dumps(run))
        total_review += run.get("review", 0)
    if total_review and not args.dry_run:
        notify(f"{total_review} time entr{'y' if total_review == 1 else 'ies'} need a quick look: tt review")


def cmd_review(args, cfg: Config) -> None:
    path = LOCAL_DIR / "review.jsonl"
    rows = [json.loads(l) for l in path.read_text().splitlines()] if path.exists() else []
    if not rows:
        print("Nothing to review.")
        return
    cu = clickup_client(cfg)
    tasks = get_catalog(cu, cfg)
    remaining = []
    for i, r in enumerate(rows):
        print(f"\n[{i + 1}/{len(rows)}] {r['day']} {activity.fmt_time(r['start'])[:5]}–"
              f"{activity.fmt_time(r['end'])[:5]} ({r['minutes']} min)  apps: {', '.join(r['apps'])}")
        print(f"  {r['description']}  —  {r['reason']}")
        if r["task"]:
            print(f"  Suggested: {r['task']}  [{r['where']}]  (confidence {r['confidence']:.2f})")
        answer = input("  Enter = accept suggestion, task ID = use that task, s = skip, q = stop: ").strip()
        if answer == "q":
            remaining.extend(rows[i:])
            break
        if answer == "s" or (answer == "" and not r["task_id"]):
            continue
        task_id = r["task_id"] if answer == "" else answer
        task = tasks.get(task_id)
        if task is None:
            try:
                t = cu.task(task_id)
            except Exception as e:  # noqa: BLE001 - show the reason and keep the item
                print(f"  Couldn't find task {task_id}: {e}")
                remaining.append(r)
                continue
            task = catalog_mod.Task(id=t["id"], name=t["name"], list=(t.get("list") or {}).get("name", ""),
                                    billable=cfg.default_billable)
        created = cu.create_time_entry(task.id, r["start"], r["end"] - r["start"], r["description"],
                                       bool(task.billable), cfg.entry_tag)
        append_jsonl(cfg.root_path / "log" / f"{r['day']}.jsonl",
                     {**r, "task_id": task.id, "task": task.name, "entry_id": str(created.get("id", "")),
                      "posted_at": time.time(), "reviewed": True})
        if task.id != r["task_id"]:
            with (cfg.root_path / "rules.md").open("a") as f:
                f.write(f"- Correction {r['day']}: \"{r['description']}\" (apps: {', '.join(r['apps'])}) "
                        f"belongs to {task.name} [{task.where}]"
                        + (f", not {r['task']}" if r["task"] else "") + ".\n")
        print(f"  Logged to {task.name}.")
    save_json_lines(path, remaining)


def save_json_lines(path: Path, rows: list[dict]) -> None:
    path.write_text("".join(json.dumps(r) + "\n" for r in rows))


def cmd_undo(args, cfg: Config) -> None:
    path = cfg.root_path / "log" / f"{args.date}.jsonl"
    rows = [json.loads(l) for l in path.read_text().splitlines()] if path.exists() else []
    rows = [r for r in rows if r.get("entry_id") and not r.get("undone")]
    if not rows:
        print(f"Nothing posted by TimeTracker on {args.date}.")
        return
    if not args.yes:
        mins = sum(r["minutes"] for r in rows)
        if input(f"Delete {len(rows)} entries ({mins / 60:.1f}h) posted on {args.date}? [y/N] ").lower() != "y":
            return
    cu = clickup_client(cfg)
    for r in rows:
        cu.delete_time_entry(r["entry_id"])
        append_jsonl(path, {**r, "undone": True, "undone_at": time.time()})
    # Let the next run reconsider that time.
    state = load_json(STATE_PATH, {})
    state.get("handled", {}).pop(args.date, None)
    save_json(STATE_PATH, state)
    print(f"Deleted {len(rows)} entries.")


def cmd_status(args, cfg: Config) -> None:
    today = date.today()
    samples, pending = activity.load_samples(cfg.root_path, today)
    last: dict[str, activity.Sample] = {}
    for s in samples:
        last[s.machine] = s
    print(f"iCloud folder: {cfg.root_path}")
    for m, s in sorted(last.items()):
        age = (time.time() - s.ts) / 60
        print(f"  {m}: last seen {age:.0f} min ago ({s.event if s.event != 'sample' else s.app})")
    for m in pending:
        print(f"  {m}: still downloading from iCloud")
    attended = sum(seg.duration for seg in activity.timeline(samples, cfg))
    print(f"Attended time today: {activity.fmt_dur(attended)}")
    runs = [json.loads(l) for l in (LOCAL_DIR / "usage.jsonl").read_text().splitlines()] \
        if (LOCAL_DIR / "usage.jsonl").exists() else []
    todays = [r for r in runs if datetime.fromtimestamp(r["at"]).date() == today]
    week = [r for r in runs if time.time() - r["at"] < 7 * 86400]
    def tokens(rows):
        return sum(sum(r["usage"].values()) for r in rows)
    if cfg.backend == "api":
        print(f"Claude API cost: today ${sum(r['cost_usd'] for r in todays):.2f}, "
              f"last 7 days ${sum(r['cost_usd'] for r in week):.2f}")
    else:
        print(f"Claude plan usage: {tokens(todays):,} tokens today, {tokens(week):,} in the last 7 days "
              f"({len(todays)} runs today)")
    pending_review = (LOCAL_DIR / "review.jsonl")
    n = len(pending_review.read_text().splitlines()) if pending_review.exists() else 0
    print(f"Waiting for review: {n}")


def main(argv=None) -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--dry-run", action="store_true")
    r.add_argument("--date")
    r.add_argument("--refresh-tasks", action="store_true")
    r.add_argument("--model", help="use this model for this run only, e.g. sonnet or opus "
                                   "(compare with: tt run --dry-run --date D --model sonnet)")
    sub.add_parser("review")
    u = sub.add_parser("undo")
    u.add_argument("--date", required=True)
    u.add_argument("--yes", action="store_true")
    sub.add_parser("status")
    args = p.parse_args(argv)

    cfg = load_config()
    {"run": cmd_run, "review": cmd_review, "undo": cmd_undo, "status": cmd_status}[args.cmd](args, cfg)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).parent))
    main()
