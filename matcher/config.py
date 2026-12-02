"""Settings, file locations and secrets for the matcher."""
from __future__ import annotations

import json
import os
import subprocess
from dataclasses import dataclass, field, fields
from pathlib import Path

HOME = Path.home()
LOCAL_DIR = HOME / ".timetracker"  # this Mac only: config, state, logs
ICLOUD_DIR = HOME / "Library/Mobile Documents/com~apple~CloudDocs/TimeTracker"


@dataclass
class Config:
    # Where the recorders write. Shared across all Macs through iCloud Drive.
    root: str = str(ICLOUD_DIR)

    # Claude. "claude-code" runs the Claude Code CLI signed in to your Claude account, so it uses
    # your plan's usage instead of API billing. "api" calls the Claude API with an API key.
    backend: str = "claude-code"
    claude_code_model: str = "opus"
    claude_path: str = ""  # found automatically if empty
    # API backend only
    model: str = "claude-opus-5-5"
    effort: str = "medium"
    use_fallbacks: bool = True  # server-side refusal fallback (see README)

    # ClickUp
    team_id: str = ""  # filled in automatically on first run
    entry_tag: str = "auto"
    default_billable: bool = True
    catalog_lookback_days: int = 30

    # Posting
    auto_post: bool = True
    confidence_threshold: float = 0.8
    min_entry_seconds: int = 60
    max_gap_inside_entry_seconds: int = 300  # longer breaks split an entry in two

    # Attention: how long without keyboard/mouse input still counts as you working.
    idle_seconds: int = 180
    # Watching a call or a cut needs no input, so these get a longer allowance.
    long_idle_seconds: int = 1800
    long_idle_bundles: list[str] = field(default_factory=lambda: [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
        "com.adobe.PremierePro", "com.apple.QuickTimePlayerX", "com.frameio.frameio",
    ])
    long_idle_url_hosts: list[str] = field(default_factory=lambda: [
        "meet.google.com", "zoom.us", "app.frame.io", "next.frame.io", "f.io", "teams.microsoft.com",
    ])

    # Never send these to Claude: titles/URLs are replaced with "(private)" and the time is not logged.
    private_bundles: list[str] = field(default_factory=lambda: ["com.apple.Passwords", "com.1password.1password"])
    private_url_hosts: list[str] = field(default_factory=list)

    # Scheduling safety: leave the last few minutes alone so other Macs can finish syncing.
    settle_minutes: int = 10
    # A block still going at the cutoff waits for the next run, unless it ended this long ago.
    hold_trailing_minutes: int = 10

    @property
    def root_path(self) -> Path:
        return Path(self.root).expanduser()


def load_config(path: Path | None = None) -> Config:
    path = path or LOCAL_DIR / "config.json"
    cfg = Config()
    if path.exists():
        data = json.loads(path.read_text())
        known = {f.name for f in fields(Config)}
        for k, v in data.items():
            if k in known:
                setattr(cfg, k, v)
    return cfg


def save_config(cfg: Config, path: Path | None = None) -> None:
    path = path or LOCAL_DIR / "config.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({f.name: getattr(cfg, f.name) for f in fields(Config)}, indent=2) + "\n")


def optional_secret(name: str, env: str) -> str | None:
    try:
        return secret(name, env)
    except SystemExit:
        return None


def secret(name: str, env: str) -> str:
    """Read a secret from the environment, else from the macOS Keychain."""
    if os.environ.get(env):
        return os.environ[env]
    try:
        out = subprocess.run(
            ["security", "find-generic-password", "-s", name, "-w"],
            capture_output=True, text=True, check=True,
        )
        return out.stdout.strip()
    except (FileNotFoundError, subprocess.CalledProcessError):
        raise SystemExit(
            f"Missing secret '{name}'. Run matcher/install.sh again, or set {env} in the environment."
        )
