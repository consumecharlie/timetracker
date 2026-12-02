"""Ask Claude which ClickUp task each stretch of activity belongs to."""
from __future__ import annotations

import json
from dataclasses import dataclass

import anthropic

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
             cfg: Config, client: anthropic.Anthropic | None = None) -> tuple[list[Block], Usage]:
    if not segments:
        return [], Usage()
    client = client or anthropic.Anthropic()

    # Stable within a day, so it goes first and is cached between runs.
    system_text = SYSTEM + "\n# ClickUp tasks\n" + describe_catalog(tasks) + "\n\n# Michael's rules and corrections\n" + (rules.strip() or "(none yet)")
    user_text = (
        "# Already logged today\n" + (context or "(nothing yet)") +
        "\n\n# Activity segments\n" + describe_segments(segments)
    )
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
    raw = json.loads(text)["blocks"]

    u = msg.usage
    usage = Usage(
        input_tokens=u.input_tokens or 0,
        cache_write_tokens=getattr(u, "cache_creation_input_tokens", 0) or 0,
        cache_read_tokens=getattr(u, "cache_read_input_tokens", 0) or 0,
        output_tokens=u.output_tokens or 0,
    )
    return validate(raw, segments, tasks), usage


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


def cost_usd(u: Usage, model: str) -> float:
    """Rough cost for the usage log. Prices per million tokens (input, output)."""
    prices = {
        "claude-opus-5-5": (4.0, 20.0), "claude-sonnet-5-5": (2.0, 10.0), "claude-haiku-5-5": (0.10, 0.50),
    }
    inp, out = prices.get(model, (4.0, 20.0))
    return (u.input_tokens * inp + u.cache_write_tokens * inp * 2.0 + u.cache_read_tokens * inp * 0.05
            + u.output_tokens * out) / 1e6
