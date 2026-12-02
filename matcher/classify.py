"""Ask Claude which ClickUp task each stretch of activity belongs to."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path

from activity import Segment, describe as describe_segments
from catalog import Task, describe as describe_catalog
from config import Config

SYSTEM = """\
You turn a computer activity log into ClickUp time entries for Michael Rosenberg at Consume Media, \
a video production company. The goal is an honest record of where Michael's own attention went: \
reading, writing, reviewing, editing, meeting. Time only appears in the log when he was actively \
using a Mac, so every segment is his time.

You get:
- A numbered list of activity segments (time range, app, window title, URL, which Mac).
- The ClickUp tasks the time can go to, with how much Michael has used each recently.
- Michael's own rules and past corrections. Follow them over your own judgment.
- Entries already logged today, for context.

Group consecutive segments into blocks of one coherent activity and pick a task for each block.
- A block is a contiguous run of segments, given as first_segment..last_segment (inclusive). \
Blocks must not overlap and must be in order. Every segment belongs to exactly one block.
- Prefer fewer, longer blocks. Brief detours (a 1-2 minute Slack check in the middle of an edit) \
stay inside the surrounding block unless they are clearly separate work worth their own entry. \
A block shorter than about 3 minutes should be rare.
- Use specific project tasks when the evidence points at a project (client name, project name, \
Frame.io review, a project's ClickUp list, an email thread with that client). Many projects have \
tasks with the same name (e.g. "Edit V1"); choose by the project location, not just the name.
- Use Michael's standing tasks for general activity: inbox and Slack triage, ClickUp catch-up, \
internal meetings, automating, admin. Lean on what he has used most for similar activity.
- kind = "non_work" for clearly personal activity (shopping, personal social media, news). \
kind = "unclear" when you can't tell what it was for. Otherwise kind = "task" with a task_id \
copied exactly from the list.
- confidence (0 to 1) is how likely Michael would agree with the task you picked. Be calibrated: \
0.9+ only when the log names the project or the activity unmistakably matches a standing task.
- description: under 12 words, what he was doing, e.g. "Replied to Goldie client email about revisions".
- reason: one short sentence on the evidence.
"""

SCHEMA = {
    "type": "object",
    "properties": {
        "blocks": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "first_segment": {"type": "integer"},
                    "last_segment": {"type": "integer"},
                    "kind": {"type": "string", "enum": ["task", "non_work", "unclear"]},
                    "task_id": {"type": "string"},
                    "confidence": {"type": "number"},
                    "description": {"type": "string"},
                    "reason": {"type": "string"},
                },
                "required": ["first_segment", "last_segment", "kind", "task_id", "confidence",
                             "description", "reason"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["blocks"],
    "additionalProperties": False,
}


@dataclass
class Block:
    first: int
    last: int
    kind: str
    task_id: str
    confidence: float
    description: str
    reason: str
    start: float = 0.0
    end: float = 0.0


@dataclass
class Usage:
    input_tokens: int = 0
    cache_write_tokens: int = 0
    cache_read_tokens: int = 0
    output_tokens: int = 0


def classify(segments: list[Segment], tasks: dict[str, Task], rules: str, context: str,
             cfg: Config, client=None) -> tuple[list[Block], Usage]:
    if not segments:
        return [], Usage()
    # Stable within a day, so it goes first (and is cached between runs on the API backend).
    system_text = (SYSTEM + "\n# ClickUp tasks\n" + describe_catalog(tasks)
                   + "\n\n# Michael's rules and corrections\n" + (rules.strip() or "(none yet)"))
    user_text = (
        "# Already logged today\n" + (context or "(nothing yet)") +
        "\n\n# Activity segments\n" + describe_segments(segments)
    )
    if cfg.backend == "api":
        raw, usage = _via_api(system_text, user_text, cfg, client)
    else:
        raw, usage = _via_claude_code(system_text, user_text, cfg)
    return validate(raw, segments, tasks), usage


# ---------------------------------------------------------------- backend 1: your Claude plan, via Claude Code

COMMON_CLAUDE_PATHS = ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude",
                       "/usr/local/bin/claude"]


def find_claude(cfg: Config) -> str:
    candidates = [cfg.claude_path] if cfg.claude_path else []
    candidates += [shutil.which("claude") or ""] + COMMON_CLAUDE_PATHS
    for c in candidates:
        if c and os.access(os.path.expanduser(c), os.X_OK):
            return os.path.expanduser(c)
    raise RuntimeError("Claude Code isn't installed on this Mac (no `claude` command found). "
                       "Install it, or set claude_path in ~/.timetracker/config.json.")


def claude_code_env(oauth_token: str | None) -> dict:
    env = dict(os.environ)
    # An API key in the environment would win over your Claude login and bill the API instead.
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("ANTHROPIC_AUTH_TOKEN", None)
    if oauth_token:
        env["CLAUDE_CODE_OAUTH_TOKEN"] = oauth_token
    return env


def _via_claude_code(system_text: str, user_text: str, cfg: Config) -> tuple[list[dict], Usage]:
    from config import optional_secret

    with tempfile.TemporaryDirectory(prefix="tt-claude-") as tmp:
        prompt_file = Path(tmp) / "system.md"
        prompt_file.write_text(system_text)
        cmd = [
            find_claude(cfg), "-p",
            "Turn the activity segments below into time-entry blocks. Reply only with the structured output.",
            "--output-format", "json",
            "--json-schema", json.dumps(SCHEMA),
            "--system-prompt-file", str(prompt_file),
            "--model", cfg.claude_code_model,
            "--tools", "",                 # pure classification: no files, no shell, no web
            "--strict-mcp-config",         # don't start your MCP servers
            "--setting-sources", "user",   # ignore project settings from wherever this runs
            "--max-turns", "5",
        ]
        # Runs in an empty folder so no CLAUDE.md or project files are picked up.
        proc = subprocess.run(cmd, input=user_text, capture_output=True, text=True, cwd=tmp,
                              env=claude_code_env(optional_secret("timetracker-claude-oauth", "CLAUDE_CODE_OAUTH_TOKEN")),
                              timeout=900)
    try:
        out = json.loads(proc.stdout)
    except json.JSONDecodeError:
        raise RuntimeError(f"Claude Code failed (exit {proc.returncode}): {(proc.stderr or proc.stdout)[-1500:]}")
    if proc.returncode != 0 or out.get("is_error") or not isinstance(out.get("structured_output"), dict):
        raise RuntimeError(f"Claude Code didn't return entries: {str(out.get('result') or proc.stderr)[-1500:]}")
    u = out.get("usage") or {}
    usage = Usage(
        input_tokens=u.get("input_tokens", 0) or 0,
        cache_write_tokens=u.get("cache_creation_input_tokens", 0) or 0,
        cache_read_tokens=u.get("cache_read_input_tokens", 0) or 0,
        output_tokens=u.get("output_tokens", 0) or 0,
    )
    return out["structured_output"]["blocks"], usage


# ---------------------------------------------------------------- backend 2: the Claude API (pay per token)

def _via_api(system_text: str, user_text: str, cfg: Config, client=None) -> tuple[list[dict], Usage]:
    import anthropic

    client = client or anthropic.Anthropic()
    kwargs = dict(
        model=cfg.model,
        max_tokens=32000,
        output_config={"effort": cfg.effort, "format": {"type": "json_schema", "schema": SCHEMA}},
        system=[{"type": "text", "text": system_text, "cache_control": {"type": "ephemeral", "ttl": "1h"}}],
        messages=[{"role": "user", "content": user_text}],
    )
    if cfg.use_fallbacks:
        stream = client.beta.messages.stream(
            betas=["server-side-fallback-2026-07-01"], fallbacks="default", **kwargs)
    else:
        stream = client.messages.stream(**kwargs)
    with stream as s:
        msg = s.get_final_message()

    if msg.stop_reason == "refusal":
        raise RuntimeError(f"Claude declined to classify this batch: {getattr(msg, 'stop_details', None)}")
    if msg.stop_reason == "max_tokens":
        raise RuntimeError("Claude's answer was cut off (max_tokens); try a shorter window.")
    text = next(b.text for b in msg.content if b.type == "text")
    u = msg.usage
    usage = Usage(
        input_tokens=u.input_tokens or 0,
        cache_write_tokens=getattr(u, "cache_creation_input_tokens", 0) or 0,
        cache_read_tokens=getattr(u, "cache_read_input_tokens", 0) or 0,
        output_tokens=u.output_tokens or 0,
    )
    return json.loads(text)["blocks"], usage


def validate(raw: list[dict], segments: list[Segment], tasks: dict[str, Task]) -> list[Block]:
    """Keep blocks that make sense; anything Claude skipped or mangled becomes 'unclear'."""
    n = len(segments)
    blocks: list[Block] = []
    covered_to = -1
    for r in sorted(raw, key=lambda r: r.get("first_segment", 0)):
        first, last = int(r["first_segment"]), int(r["last_segment"])
        first = max(first, covered_to + 1)
        last = min(last, n - 1)
        if first > last:
            continue
        if first > covered_to + 1:
            blocks.append(_unclear(covered_to + 1, first - 1, "Not assigned by the model"))
        kind = r["kind"]
        task_id = r["task_id"]
        if kind == "task" and task_id not in tasks:
            kind, task_id = "unclear", ""
        blocks.append(Block(first, last, kind, task_id, max(0.0, min(1.0, float(r["confidence"]))),
                            r["description"].strip(), r["reason"].strip()))
        covered_to = last
    if covered_to < n - 1:
        blocks.append(_unclear(covered_to + 1, n - 1, "Not assigned by the model"))
    for b in blocks:
        b.start, b.end = segments[b.first].start, segments[b.last].end
    return blocks


def _unclear(first: int, last: int, reason: str) -> Block:
    return Block(first, last, "unclear", "", 0.0, "Unassigned activity", reason)


def cost_usd(u: Usage, model: str, backend: str = "api") -> float:
    """Rough API cost for the usage log. Zero on the Claude Code backend: that's covered by your plan."""
    if backend != "api":
        return 0.0
    prices = {
        "claude-opus-5-5": (4.0, 20.0), "claude-sonnet-5-5": (2.0, 10.0), "claude-haiku-5-5": (0.10, 0.50),
    }
    inp, out = prices.get(model, (4.0, 20.0))
    return (u.input_tokens * inp + u.cache_write_tokens * inp * 2.0 + u.cache_read_tokens * inp * 0.05
            + u.output_tokens * out) / 1e6
