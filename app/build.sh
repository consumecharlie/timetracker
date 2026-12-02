#!/bin/bash
# Builds TimeTracker.app and installs it in /Applications.
#   ./build.sh            build, run self-checks, install, open
#   ./build.sh --no-open  same, without launching
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product tt-selftest
.build/release/tt-selftest
swift build -c release --product TimeTracker

APP="build/TimeTracker.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TimeTracker "$APP/Contents/MacOS/TimeTracker"
VERSION="$(date +%Y.%m.%d.%H%M)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.consumemedia.timetracker</string>
  <key>CFBundleName</key><string>TimeTracker</string>
  <key>CFBundleDisplayName</key><string>TimeTracker</string>
  <key>CFBundleExecutable</key><string>TimeTracker</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>TimeTracker reads the current tab's address so it can tell which project or review you're working on.</string>
</dict>
</plist>
PLIST
# Sign with the local certificate from setup-signing.sh if there is one, so macOS keeps the
# Accessibility permission across updates. Otherwise fall back to an ad-hoc signature, which
# macOS treats as a brand-new app every build.
if codesign --force --deep --sign "TimeTracker Local Signing" "$APP" 2>/dev/null; then
  echo "Signed with TimeTracker Local Signing"
else
  codesign --force --deep --sign - "$APP"
  echo "Signed ad-hoc. Run ./setup-signing.sh once so updates keep the Accessibility permission."
fi

if pgrep -x TimeTracker >/dev/null; then pkill -x TimeTracker; sleep 1; fi
rm -rf /Applications/TimeTracker.app
cp -R "$APP" /Applications/
echo "Installed /Applications/TimeTracker.app ($VERSION)"
[ "${1:-}" = "--no-open" ] || open /Applications/TimeTracker.app
