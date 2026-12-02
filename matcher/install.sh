#!/bin/bash
# Installs the TimeTracker matcher. Run this on ONE Mac only: the one that's on most of the day
# (the office desktop). It reads every Mac's activity from iCloud Drive and posts to ClickUp.
#
#   ./matcher/install.sh
#
# Safe to re-run; it keeps your saved keys unless you choose to replace them.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LOCAL="$HOME/.timetracker"
VENV="$LOCAL/venv"
ROOT="$HOME/Library/Mobile Documents/com~apple~CloudDocs/TimeTracker"
LABEL="com.consumemedia.timetracker.matcher"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$LOCAL" "$ROOT" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

# Python 3.12 (+ the Anthropic SDK, only used if you switch to the API backend) in a private environment, via uv (doesn't touch system Python).
if ! command -v uv >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/uv" ]; then
  echo "Installing uv (Python manager)…"
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi
UV="$(command -v uv || echo "$HOME/.local/bin/uv")"
"$UV" venv --quiet --allow-existing --python 3.12 "$VENV"
"$UV" pip install --quiet --python "$VENV/bin/python" -r "$HERE/requirements.txt"

# Keys go in the macOS Keychain, never in a file.
ask_secret() {  # service, description, where to get it
  if security find-generic-password -s "$1" >/dev/null 2>&1; then
    read -r -p "$2 is already saved. Replace it? [y/N] " yn
    [[ "$yn" =~ ^[Yy]$ ]] || return 0
  fi
  echo "$3"
  security add-generic-password -U -a "$USER" -s "$1" -w
}
ask_secret timetracker-clickup "ClickUp API token" \
  "Paste your ClickUp personal API token (ClickUp > avatar > Settings > Apps > API Token, starts with pk_):"
# Claude runs through Claude Code signed in to your Claude account: it uses your plan, not API billing.
CLAUDE_BIN="$(command -v claude || true)"
for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [ -z "$CLAUDE_BIN" ] && [ -x "$c" ] && CLAUDE_BIN="$c"
done
if [ -z "$CLAUDE_BIN" ]; then
  echo "Claude Code isn't installed on this Mac. Install it (https://code.claude.com), sign in, then run this again."
  exit 1
fi
echo "Using Claude Code at $CLAUDE_BIN"
# The background job can't always reach your normal sign-in, so give it its own long-lived sign-in token.
if ! security find-generic-password -s timetracker-claude-oauth >/dev/null 2>&1; then
  echo
  echo "One-time sign-in for the background job:"
  echo "  1. In another Terminal window run:  claude setup-token"
  echo "  2. Approve it in the browser, then copy the token it prints."
  read -r -p "Save a token now? (No = use your normal Claude Code sign-in) [Y/n] " yn
  if [[ ! "$yn" =~ ^[Nn]$ ]]; then
    echo "Paste the token when asked (twice):"
    security add-generic-password -U -a "$USER" -s timetracker-claude-oauth -w
    echo "Saved to Keychain."
  fi
fi

[ -f "$ROOT/rules.md" ] || cp "$HERE/rules.example.md" "$ROOT/rules.md"

# `tt` command
mkdir -p "$LOCAL/bin"
cat > "$LOCAL/bin/tt" <<SH
#!/bin/bash
exec "$VENV/bin/python" "$HERE/tt.py" "\$@"
SH
chmod +x "$LOCAL/bin/tt"
if ! grep -q '.timetracker/bin' "$HOME/.zshrc" 2>/dev/null; then
  echo 'export PATH="$HOME/.timetracker/bin:$PATH"' >> "$HOME/.zshrc"
fi

# Runs every 30 minutes. Starts paused (auto-posting off) until you've checked a dry run.
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$VENV/bin/python</string><string>$HERE/tt.py</string><string>run</string>
  </array>
  <key>StartInterval</key><integer>1800</integer>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/tt-matcher.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/tt-matcher.log</string>
</dict>
</plist>
PLIST

cat <<MSG

Matcher installed. Open a new Terminal window, then:

  1. Let the recorders collect a normal workday, and keep tracking time by hand that day.
  2. Draft that day without posting anything, scored against what you logged by hand:
       tt run --dry-run --date YYYY-MM-DD
     The draft is also saved to iCloud Drive/TimeTracker/drafts/.
  3. When the drafts look right, turn on automatic posting every 30 minutes:
       launchctl bootstrap gui/\$(id -u) "$PLIST"

Other commands: tt status, tt review, tt undo --date YYYY-MM-DD
Rules Claude follows (edit any time): iCloud Drive/TimeTracker/rules.md
MSG
