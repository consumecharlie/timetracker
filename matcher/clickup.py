"""The handful of ClickUp API v2 calls the matcher needs. Standard library only."""
from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.clickup.com/api/v2"


class ClickUpError(RuntimeError):
    pass


class ClickUp:
    def __init__(self, token: str, team_id: str = ""):
        self.token = token
        self.team_id = team_id

    def _request(self, method: str, path: str, params: dict | list | None = None, body: dict | None = None) -> dict:
        url = API + path
        if params:
            url += "?" + urllib.parse.urlencode(params, doseq=True)
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(5):
            req = urllib.request.Request(url, data=data, method=method, headers={
                "Authorization": self.token, "Content-Type": "application/json",
            })
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    raw = resp.read()
                    return json.loads(raw) if raw else {}
            except urllib.error.HTTPError as e:
                detail = e.read().decode(errors="replace")
                if e.code == 429 or e.code >= 500:
                    reset = e.headers.get("X-RateLimit-Reset")
                    wait = max(1.0, float(reset) - time.time()) if reset and reset.isdigit() else 2 ** attempt
                    time.sleep(min(wait, 60))
                    continue
                raise ClickUpError(f"{method} {path} -> {e.code}: {detail}") from None
            except urllib.error.URLError:
                time.sleep(2 ** attempt)
        raise ClickUpError(f"{method} {path} failed after retries")

    # ------------------------------------------------------------ identity

    def user(self) -> dict:
        return self._request("GET", "/user")["user"]

    def resolve_team_id(self) -> str:
        if not self.team_id:
            teams = self._request("GET", "/team")["teams"]
            if len(teams) != 1:
                names = ", ".join(f"{t['name']} ({t['id']})" for t in teams)
                raise ClickUpError(f"Several workspaces found; set team_id in config.json. Options: {names}")
            self.team_id = str(teams[0]["id"])
        return self.team_id

    # ------------------------------------------------------------ time entries

    def time_entries(self, start: float, end: float) -> list[dict]:
        """The authenticated user's entries overlapping [start, end] (epoch seconds)."""
        data = self._request("GET", f"/team/{self.resolve_team_id()}/time_entries", {
            "start_date": int(start * 1000), "end_date": int(end * 1000),
            "include_location_names": "true", "include_task_tags": "false",
        })
        return data.get("data", [])

    def create_time_entry(self, task_id: str, start: float, duration: float, description: str,
                          billable: bool, tag: str | None) -> dict:
        body = {
            "tid": task_id,
            "start": int(start * 1000),
            "duration": int(duration * 1000),
            "description": description,
            "billable": billable,
        }
        if tag:
            body["tags"] = [{"name": tag}]
        try:
            return self._request("POST", f"/team/{self.resolve_team_id()}/time_entries", body=body).get("data", {})
        except ClickUpError as e:
            if tag and "tag" in str(e).lower():
                body.pop("tags")
                return self._request("POST", f"/team/{self.resolve_team_id()}/time_entries", body=body).get("data", {})
            raise

    def delete_time_entry(self, entry_id: str) -> None:
        self._request("DELETE", f"/team/{self.resolve_team_id()}/time_entries/{entry_id}")

    # ------------------------------------------------------------ tasks

    def assigned_open_tasks(self, user_id: int | str) -> list[dict]:
        tasks: list[dict] = []
        for page in range(50):
            data = self._request("GET", f"/team/{self.resolve_team_id()}/task", [
                ("page", page), ("assignees[]", user_id), ("subtasks", "true"), ("include_closed", "false"),
            ])
            tasks.extend(data.get("tasks", []))
            if data.get("last_page", True) or not data.get("tasks"):
                break
        return tasks

    def task(self, task_id: str) -> dict:
        return self._request("GET", f"/task/{task_id}")


def entry_bounds(entry: dict, now: float) -> tuple[float, float]:
    """(start, end) in epoch seconds. A running timer has a negative duration and no end yet."""
    start = int(entry["start"]) / 1000
    end_raw = entry.get("end")
    dur = int(entry.get("duration") or 0)
    if dur < 0 or not end_raw:
        return start, now
    return start, int(end_raw) / 1000
