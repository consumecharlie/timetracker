import json
import re
import sys
from datetime import date, datetime, time as dtime
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import activity  # noqa: E402
import classify as classify_mod  # noqa: E402
import tt  # noqa: E402
from catalog import Task  # noqa: E402
from config import Config  # noqa: E402

DAY = date(2026, 12, 3)
T0 = datetime.combine(DAY, dtime(9, 0)).astimezone().timestamp()


def at(minutes, seconds=0):
    return T0 + minutes * 60 + seconds


def write_machine(root: Path, machine: str, rows: list[dict]) -> None:
    d = root / "events" / machine
    d.mkdir(parents=True, exist_ok=True)
    (d / f"{DAY.isoformat()}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))


def busy(start_min, end_min, app, title, url="", bundle=None, step=5):
    """Samples every `step` seconds with fresh input (idle ~1s)."""
    rows, t = [], at(start_min)
    while t < at(end_min):
        rows.append({"ts": t, "app": app, "bundle": bundle or app, "title": title, "url": url,
                     "idle": 1.0, "locked": False})
        t += step
    return rows


def idle_after(minute, app, title, until_min, bundle=None):
    """You stop touching the machine at `minute`; idle grows until `until_min`."""
    rows, t = [], at(minute)
    while t < at(until_min):
        rows.append({"ts": t, "app": app, "bundle": bundle or app, "title": title, "url": "",
                     "idle": t - at(minute), "locked": False})
        t += 30
    return rows


@pytest.fixture
def cfg(tmp_path):
    return Config(root=str(tmp_path / "icloud"))


# ------------------------------------------------------------ timeline

def test_idle_time_does_not_count(cfg):
    rows = busy(0, 10, "Mail", "Inbox") + idle_after(10, "Mail", "Inbox", 40)
    write_machine(cfg.root_path, "office", rows)
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    segs = activity.timeline(samples, cfg)
    total = sum(s.duration for s in segs)
    # 10 minutes of work plus the 3-minute reading allowance, nothing for the remaining 27 idle minutes
    assert 12 * 60 <= total <= 13.5 * 60


def test_meetings_count_without_input(cfg):
    rows = busy(0, 1, "zoom.us", "Zoom Meeting", bundle="us.zoom.xos") + \
        idle_after(1, "zoom.us", "Zoom Meeting", 25, bundle="us.zoom.xos")
    write_machine(cfg.root_path, "office", rows)
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    total = sum(s.duration for s in activity.timeline(samples, cfg))
    assert total >= 24 * 60


def test_most_recently_touched_machine_wins(cfg):
    # Office Mac left on Slack, idle; laptop actively used for the same 10 minutes.
    write_machine(cfg.root_path, "office", idle_after(0, "Slack", "general", 10))
    write_machine(cfg.root_path, "laptop", busy(0, 10, "Premiere Pro", "Goldie_v3.prproj"))
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    segs = activity.timeline(samples, cfg)
    by_machine = {}
    for s in segs:
        by_machine[s.machine] = by_machine.get(s.machine, 0) + s.duration
    assert by_machine.get("laptop", 0) >= 9.5 * 60
    assert by_machine.get("office", 0) <= 30


def test_locked_and_sleep_do_not_count(cfg):
    rows = busy(0, 5, "Mail", "Inbox")
    rows.append({"ts": at(5), "event": "locked"})
    rows += [{"ts": at(5, 30 * i), "app": "", "bundle": "", "title": "", "url": "", "idle": 2,
              "locked": True} for i in range(10)]
    write_machine(cfg.root_path, "office", rows)
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    total = sum(s.duration for s in activity.timeline(samples, cfg))
    assert total <= 5 * 60 + 10


def test_flickers_fold_into_previous_segment(cfg):
    rows = busy(0, 5, "Premiere Pro", "Goldie") + busy(5, 5.1, "Slack", "dm") + busy(5.1, 10, "Premiere Pro", "Goldie")
    write_machine(cfg.root_path, "office", rows)
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    segs = activity.timeline(samples, cfg)
    assert len(segs) == 1


def test_private_apps_are_dropped(cfg):
    rows = busy(0, 5, "Passwords", "Bank login", bundle="com.apple.Passwords") + busy(5, 10, "Mail", "Inbox")
    write_machine(cfg.root_path, "office", rows)
    samples, _ = activity.load_samples(cfg.root_path, DAY)
    segs = activity.timeline(samples, cfg)
    assert all("Bank" not in s.title for s in segs)
    assert activity.describe(segs).count("Bank") == 0


def test_subtract_removes_taken_time():
    seg = activity.Segment(0, 600, "m", "a", "b", "t", "")
    out = activity.subtract([seg], [(100, 200), (500, 700)])
    assert [(s.start, s.end) for s in out] == [(0, 100), (200, 500)]


def test_sync_cutoff_waits_for_a_lagging_machine(cfg):
    now = at(60)
    samples = [activity.Sample(ts=at(52), machine="laptop", app="Mail")]
    assert activity.sync_cutoff(samples, now, cfg) == at(50)  # settle window wins
    samples = [activity.Sample(ts=at(45), machine="laptop", app="Mail")]
    assert activity.sync_cutoff(samples, now, cfg) == at(45)  # laptop still syncing
    samples = [activity.Sample(ts=at(45), machine="laptop", event="sleep")]
    assert activity.sync_cutoff(samples, now, cfg) == at(50)  # laptop went to sleep


# ------------------------------------------------------------ classifier validation

def segs(n):
    return [activity.Segment(i * 60, (i + 1) * 60, "m", "app", "b", f"t{i}", "") for i in range(n)]


def test_validate_fills_gaps_and_rejects_unknown_tasks():
    tasks = {"t1": Task(id="t1", name="Morning Catch Up")}
    raw = [
        {"first_segment": 0, "last_segment": 1, "kind": "task", "task_id": "t1", "confidence": 0.9,
         "description": "Email", "reason": "Gmail"},
        {"first_segment": 3, "last_segment": 4, "kind": "task", "task_id": "nope", "confidence": 0.9,
         "description": "?", "reason": "?"},
    ]
    blocks = classify_mod.validate(raw, segs(6), tasks)
    assert [(b.first, b.last, b.kind) for b in blocks] == [
        (0, 1, "task"), (2, 2, "unclear"), (3, 4, "unclear"), (5, 5, "unclear")]


def test_validate_trims_overlaps():
    tasks = {"t1": Task(id="t1", name="A")}
    raw = [
        {"first_segment": 0, "last_segment": 3, "kind": "task", "task_id": "t1", "confidence": 1,
         "description": "", "reason": ""},
        {"first_segment": 2, "last_segment": 5, "kind": "task", "task_id": "t1", "confidence": 1,
         "description": "", "reason": ""},
    ]
    blocks = classify_mod.validate(raw, segs(6), tasks)
    assert [(b.first, b.last) for b in blocks] == [(0, 3), (4, 5)]


# ------------------------------------------------------------ end to end with fakes

class FakeClickUp:
    def __init__(self, existing=None):
        self.existing = existing or []
        self.created = []

    def time_entries(self, start, end):
        return self.existing

    def create_time_entry(self, task_id, start, duration, description, billable, tag):
        self.created.append(dict(task_id=task_id, start=start, duration=duration, description=description,
                                 billable=billable, tag=tag))
        return {"id": str(len(self.created))}


def fake_classifier(assign):
    """assign(segment) -> (kind, task_id, confidence); each segment becomes its own block."""
    def _classify(segments, tasks, rules, context, cfg, client=None):
        raw = []
        for i, s in enumerate(segments):
            kind, tid, conf = assign(s)
            raw.append({"first_segment": i, "last_segment": i, "kind": kind, "task_id": tid,
                        "confidence": conf, "description": s.title, "reason": "test"})
        return classify_mod.validate(raw, segments, tasks), classify_mod.Usage(1000, 0, 0, 200)
    return _classify


@pytest.fixture
def local(tmp_path, monkeypatch):
    monkeypatch.setattr(tt, "LOCAL_DIR", tmp_path / "local")
    monkeypatch.setattr(tt, "STATE_PATH", tmp_path / "local" / "state.json")
    return tmp_path / "local"


TASKS = {
    "mc": Task(id="mc", name="Morning Catch Up", billable=True),
    "ed": Task(id="ed", name="Edit V1", list="Goldie", billable=True),
}


def assign_by_app(s):
    if s.app == "Mail":
        return "task", "mc", 0.95
    if s.app == "Premiere Pro":
        return "task", "ed", 0.6  # not confident enough to auto-post
    return "unclear", "", 0.0


def test_run_posts_confident_entries_and_queues_the_rest(cfg, local, monkeypatch):
    write_machine(cfg.root_path, "office", busy(0, 20, "Mail", "Inbox") + busy(20, 50, "Premiere Pro", "Goldie"))
    monkeypatch.setattr(classify_mod, "classify", fake_classifier(assign_by_app))
    cu = FakeClickUp()
    run = tt.process_day(DAY, cfg, cu, TASKS, None, dry_run=False, now=at(120))

    assert run["posted"] == 1 and run["review"] == 1
    entry = cu.created[0]
    assert entry["task_id"] == "mc" and entry["tag"] == "auto" and entry["billable"] is True
    assert abs(entry["duration"] - 20 * 60) <= 10
    assert len((local / "review.jsonl").read_text().splitlines()) == 1

    # A second run finds nothing new: no duplicate entries, no second Claude call.
    monkeypatch.setattr(classify_mod, "classify", lambda *a, **k: pytest.fail("classified twice"))
    run2 = tt.process_day(DAY, cfg, cu, TASKS, None, dry_run=False, now=at(150))
    assert run2["segments"] == 0 and len(cu.created) == 1


def test_never_overlaps_hand_logged_time(cfg, local, monkeypatch):
    write_machine(cfg.root_path, "office", busy(0, 30, "Mail", "Inbox"))
    monkeypatch.setattr(classify_mod, "classify", fake_classifier(assign_by_app))
    manual = {"start": str(int(at(0) * 1000)), "end": str(int(at(10) * 1000)), "duration": "600000",
              "task": {"id": "mc", "name": "Morning Catch Up"}}
    cu = FakeClickUp([manual])
    tt.process_day(DAY, cfg, cu, TASKS, None, dry_run=False, now=at(120))
    assert len(cu.created) == 1
    assert cu.created[0]["start"] >= at(10) - 1


def test_block_in_progress_waits_for_next_run(cfg, local, monkeypatch):
    write_machine(cfg.root_path, "office", busy(0, 20, "Mail", "Inbox") + busy(20, 60, "Slack", "general"))
    tasks = {**TASKS, "sl": Task(id="sl", name="Slack Response / Catch Up", billable=True)}
    monkeypatch.setattr(classify_mod, "classify", fake_classifier(
        lambda s: ("task", "mc", 0.95) if s.app == "Mail" else ("task", "sl", 0.95)))
    cu = FakeClickUp()
    # Now = 9:62 (cutoff 9:52 after the settle window), Slack still going: only the email block posts.
    tt.process_day(DAY, cfg, cu, tasks, None, dry_run=False, now=at(62))
    assert [c["task_id"] for c in cu.created] == ["mc"]
    # Much later the Slack block has ended; it posts as one entry.
    tt.process_day(DAY, cfg, cu, tasks, None, dry_run=False, now=at(120))
    assert [c["task_id"] for c in cu.created] == ["mc", "sl"]
    assert abs(cu.created[1]["duration"] - 40 * 60) <= 60


def test_dry_run_posts_nothing_and_scores_against_your_entries(cfg, local, monkeypatch):
    write_machine(cfg.root_path, "office", busy(0, 20, "Mail", "Inbox") + busy(20, 50, "Premiere Pro", "Goldie"))
    monkeypatch.setattr(classify_mod, "classify", fake_classifier(assign_by_app))
    manual = [
        {"start": str(int(at(0) * 1000)), "end": str(int(at(20) * 1000)), "duration": "1200000",
         "task": {"id": "mc", "name": "Morning Catch Up"}},
        {"start": str(int(at(20) * 1000)), "end": str(int(at(50) * 1000)), "duration": "1800000",
         "task": {"id": "other", "name": "Client Communication"}},
    ]
    cu = FakeClickUp(manual)
    tt.process_day(DAY, cfg, cu, TASKS, None, dry_run=True, now=at(120))
    assert cu.created == []
    draft = (cfg.root_path / "drafts" / f"{DAY.isoformat()}-opus.md").read_text()
    assert re.search(r"Matched your own entries on (39|40)%", draft)
    assert not (local / "state.json").exists()


# ------------------------------------------------------------ the real SDK, against a fake server

def test_classify_request_shape_with_real_sdk(cfg):
    import anthropic
    import httpx2 as httpx

    seen = {}
    answer = json.dumps({"blocks": [{"first_segment": 0, "last_segment": 1, "kind": "task", "task_id": "mc",
                                     "confidence": 0.93, "description": "Email triage", "reason": "Gmail inbox"}]})

    def sse(event, data):
        return f"event: {event}\ndata: {json.dumps(data)}\n\n"

    def handler(request: httpx.Request):
        seen["body"] = json.loads(request.content)
        seen["beta"] = request.headers.get("anthropic-beta", "")
        usage = {"input_tokens": 900, "output_tokens": 0, "cache_creation_input_tokens": 3000,
                 "cache_read_input_tokens": 0}
        body = (
            sse("message_start", {"type": "message_start", "message": {
                "id": "msg_1", "type": "message", "role": "assistant", "model": cfg.model, "content": [],
                "stop_reason": None, "stop_sequence": None, "usage": usage}})
            + sse("content_block_start", {"type": "content_block_start", "index": 0,
                                          "content_block": {"type": "text", "text": ""}})
            + sse("content_block_delta", {"type": "content_block_delta", "index": 0,
                                          "delta": {"type": "text_delta", "text": answer}})
            + sse("content_block_stop", {"type": "content_block_stop", "index": 0})
            + sse("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn",
                                                                       "stop_sequence": None},
                                    "usage": {"output_tokens": 250}})
            + sse("message_stop", {"type": "message_stop"})
        )
        return httpx.Response(200, headers={"content-type": "text/event-stream"}, content=body.encode())

    cfg.backend = "api"
    client = anthropic.Anthropic(api_key="test", http_client=httpx.Client(transport=httpx.MockTransport(handler)))
    blocks, usage = classify_mod.classify(segs(2), TASKS, "- Gmail before 10am is Morning Catch Up", "", cfg, client)

    body = seen["body"]
    assert body["model"] == "claude-opus-5-5"
    assert body["output_config"]["effort"] == "medium"
    assert body["output_config"]["format"]["type"] == "json_schema"
    assert body["fallbacks"] == "default" and "server-side-fallback-2026-07-01" in seen["beta"]
    assert body["system"][0]["cache_control"] == {"type": "ephemeral", "ttl": "1h"}
    assert "Morning Catch Up" in body["system"][0]["text"] and "Gmail before 10am" in body["system"][0]["text"]
    assert "[0] " in body["messages"][0]["content"]
    assert [(b.task_id, b.confidence) for b in blocks] == [("mc", 0.93)]
    assert usage.cache_write_tokens == 3000 and usage.output_tokens == 250


# ------------------------------------------------------------ the Claude Code backend, with a fake `claude`

FAKE_CLAUDE = """#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
record = {"args": args, "stdin": sys.stdin.read(), "cwd": os.getcwd(),
          "api_key": os.environ.get("ANTHROPIC_API_KEY"),
          "oauth": os.environ.get("CLAUDE_CODE_OAUTH_TOKEN"),
          "system": open(args[args.index("--system-prompt-file") + 1]).read()}
open(os.environ["FAKE_CLAUDE_LOG"], "w").write(json.dumps(record))
print(json.dumps({"type": "result", "is_error": False, "result": "",
                  "structured_output": {"blocks": [{"first_segment": 0, "last_segment": 1, "kind": "task",
                      "task_id": "mc", "confidence": 0.9, "description": "Email", "reason": "Gmail"}]},
                  "usage": {"input_tokens": 1200, "output_tokens": 300, "cache_read_input_tokens": 50}}))
"""


def test_claude_code_backend_uses_your_plan_not_the_api(cfg, tmp_path, monkeypatch):
    fake = tmp_path / "claude"
    fake.write_text(FAKE_CLAUDE)
    fake.chmod(0o755)
    log_path = tmp_path / "claude-call.json"
    monkeypatch.setenv("FAKE_CLAUDE_LOG", str(log_path))
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-should-not-be-passed")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "oauth-from-keychain")
    cfg.claude_path = str(fake)

    blocks, usage = classify_mod.classify(segs(2), TASKS, "- my rule", "", cfg)
    call = json.loads(log_path.read_text())

    assert [(b.task_id, b.confidence) for b in blocks] == [("mc", 0.9)]
    assert usage.input_tokens == 1200 and classify_mod.cost_usd(usage, cfg.model, cfg.backend) == 0
    assert call["api_key"] is None, "API key must not reach Claude Code, or it bills the API"
    assert call["oauth"] == "oauth-from-keychain"
    a = call["args"]
    assert a[a.index("--model") + 1] == "opus"
    assert a[a.index("--tools") + 1] == ""
    assert json.loads(a[a.index("--json-schema") + 1]) == classify_mod.SCHEMA
    assert "--strict-mcp-config" in a and "-p" in a
    assert "Morning Catch Up" in call["system"] and "- my rule" in call["system"]
    assert "[0] " in call["stdin"]
    assert Path(call["cwd"]).name.startswith("tt-claude-")


def test_claude_code_errors_are_reported(cfg, tmp_path):
    fake = tmp_path / "claude"
    fake.write_text("#!/bin/sh\necho '{\"is_error\": true, \"result\": \"Not logged in\"}'\nexit 1\n")
    fake.chmod(0o755)
    cfg.claude_path = str(fake)
    with pytest.raises(RuntimeError, match="Not logged in"):
        classify_mod.classify(segs(2), TASKS, "", "", cfg)


def test_model_option_applies_to_this_run_only(cfg, local, monkeypatch, tmp_path):
    seen = []

    def fake(segments, tasks, rules, context, c, client=None):
        seen.append(c.claude_code_model)
        return [], classify_mod.Usage()

    write_machine(cfg.root_path, "office", busy(0, 20, "Mail", "Inbox"))
    monkeypatch.setattr(classify_mod, "classify", fake)
    monkeypatch.setattr(tt, "clickup_client", lambda c: FakeClickUp())
    monkeypatch.setattr(tt, "get_catalog", lambda cu, c, refresh=False: TASKS)
    monkeypatch.setattr(tt, "load_config", lambda: cfg)
    monkeypatch.setattr(tt.time, "time", lambda: at(120))

    tt.main(["run", "--dry-run", "--date", DAY.isoformat(), "--model", "sonnet"])
    assert seen == ["sonnet"]
    assert (cfg.root_path / "drafts" / f"{DAY.isoformat()}-sonnet.md").exists()
    assert not (tmp_path / "local" / "config.json").exists()  # config untouched
