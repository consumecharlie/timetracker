"""The list of ClickUp tasks your time can go to, built from your own recent history.

Two sources:
1. every task you've logged time to in the last N days (with how often and how long), and
2. every open task assigned to you.
Billable comes from your most recent entry on that task, else from the rest of its list.
"""
from __future__ import annotations

import json
import time
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass
from pathlib import Path

from clickup import ClickUp


@dataclass
class Task:
    id: str
    name: str
    list: str = ""
    folder: str = ""
    space: str = ""
    uses: int = 0
    seconds: float = 0.0
    last_used: float = 0.0
    billable: bool | None = None
    assigned: bool = False
    status: str = ""

    @property
    def where(self) -> str:
        return " / ".join(p for p in (self.space, self.folder, self.list) if p and p != "hidden")


def build_catalog(cu: ClickUp, user_id: int | str, lookback_days: int, default_billable: bool) -> dict[str, Task]:
    now = time.time()
    tasks: dict[str, Task] = {}
    list_votes: dict[str, Counter] = defaultdict(Counter)

    entries = sorted(cu.time_entries(now - lookback_days * 86400, now), key=lambda e: int(e["start"]))
    for e in entries:
        t = e.get("task") or {}
        tid = t.get("id")
        if not tid:
            continue
        loc = e.get("task_location") or {}
        rec = tasks.setdefault(tid, Task(
            id=tid, name=t.get("name", ""), list=loc.get("list_name", "") or "",
            folder=loc.get("folder_name", "") or "", space=loc.get("space_name", "") or "",
            status=(t.get("status") or {}).get("status", ""),
        ))
        rec.uses += 1
        rec.seconds += max(0, int(e.get("duration") or 0)) / 1000
        rec.last_used = int(e["start"]) / 1000
        rec.billable = bool(e.get("billable"))  # entries are sorted, so the latest wins
        list_votes[rec.list][bool(e.get("billable"))] += 1

    for t in cu.assigned_open_tasks(user_id):
        rec = tasks.get(t["id"])
        if rec is None:
            rec = tasks[t["id"]] = Task(
                id=t["id"], name=t.get("name", ""),
                list=(t.get("list") or {}).get("name", "") or "",
                folder=(t.get("folder") or {}).get("name", "") or "",
                status=(t.get("status") or {}).get("status", ""),
            )
        rec.assigned = True

    for rec in tasks.values():
        if rec.billable is None:
            votes = list_votes.get(rec.list)
            rec.billable = votes.most_common(1)[0][0] if votes else default_billable
    return tasks


def save(tasks: dict[str, Task], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps([asdict(t) for t in tasks.values()], indent=1))


def load(path: Path) -> dict[str, Task]:
    return {d["id"]: Task(**d) for d in json.loads(path.read_text())}


def describe(tasks: dict[str, Task]) -> str:
    """Task list for the prompt, grouped by location, most-used groups first."""
    groups: dict[str, list[Task]] = defaultdict(list)
    for t in tasks.values():
        groups[t.where or "(no location)"].append(t)

    def group_weight(item):
        return -sum(t.seconds for t in item[1]), item[0]

    lines = []
    for where, items in sorted(groups.items(), key=group_weight):
        lines.append(f"## {where}")
        for t in sorted(items, key=lambda t: (-t.seconds, t.name)):
            bits = []
            if t.uses:
                bits.append(f"logged {t.uses}x, {t.seconds / 3600:.1f}h in last 30d")
            if t.assigned:
                bits.append("assigned to you")
            if t.status:
                bits.append(f"status: {t.status}")
            lines.append(f"- {t.id} :: {t.name}" + (f"  ({'; '.join(bits)})" if bits else ""))
    return "\n".join(lines)
