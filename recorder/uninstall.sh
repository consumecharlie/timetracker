#!/bin/bash
# Stops and removes the recorder from this Mac. Recorded activity in iCloud Drive is left alone.
LABEL="com.consumemedia.timetracker.recorder"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Application Support/TimeTracker"
echo "Recorder removed."
