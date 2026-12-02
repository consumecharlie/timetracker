#!/bin/bash
# Installs the TimeTracker recorder on this Mac. Run it once on every Mac you work on:
#
#   ./recorder/install.sh                 # uses this Mac's name, e.g. "Michael's MacBook Pro"
#   ./recorder/install.sh "Office iMac"   # or pick a name
#
# Safe to re-run (for example after pulling an update).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MACHINE="${1:-$(scutil --get ComputerName)}"
ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
ROOT="$ICLOUD/TimeTracker"
BIN_DIR="$HOME/Library/Application Support/TimeTracker"
BIN="$BIN_DIR/tt-recorder"
LABEL="com.consumemedia.timetracker.recorder"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

if [ ! -d "$ICLOUD" ]; then
  echo "iCloud Drive isn't turned on for this Mac."
  echo "Turn it on in System Settings > [your name] > iCloud > iCloud Drive, then run this again."
  exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Installing Apple's command line tools (needed once to build the recorder)."
  echo "Click Install in the window that appears, wait for it to finish, then run this script again."
  xcode-select --install || true
  exit 1
fi

echo "Building the recorder…"
mkdir -p "$BIN_DIR" "$ROOT/events" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
swiftc -O "$HERE/Recorder.swift" -o "$BIN"
codesign --force --sign - --identifier "$LABEL" "$BIN" >/dev/null 2>&1 || true

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--machine</string><string>$MACHINE</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/tt-recorder.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

cat <<MSG

Recorder installed and running as "$MACHINE".

Two permissions to grant (once per Mac):
  1. Accessibility: System Settings > Privacy & Security > Accessibility.
     Turn on "tt-recorder". If it isn't listed, click +, press Cmd-Shift-G and paste:
       $BIN
     This lets it read window titles. Without it you'll only see app names.
  2. Browsers: the first time Chrome/Safari/Arc is in front, macOS asks whether
     tt-recorder may control it. Click OK. This is how it reads the current tab's URL.

After granting Accessibility, restart the recorder so it picks the permission up:
  launchctl kickstart -k gui/$(id -u)/$LABEL

Check it's working (should show your current app, title and URL):
  "$BIN" --once

Activity is written to: $ROOT/events/$MACHINE/
MSG
open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true
