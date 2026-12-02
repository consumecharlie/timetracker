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
# SwiftPM stamps the binary as built with the macOS 14 SDK, which makes macOS draw the old,
# pre-Liquid Glass look. Record the real SDK so the app gets the current design.
SDK_VERSION="$(xcrun --show-sdk-version)"
vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/TimeTracker.tmp" "$APP/Contents/MacOS/TimeTracker"
mv "$APP/Contents/MacOS/TimeTracker.tmp" "$APP/Contents/MacOS/TimeTracker"
chmod +x "$APP/Contents/MacOS/TimeTracker"

# App icon: every size macOS wants, from the 1024px master in Icon/.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for px in 16 32 128 256 512; do
  sips -z $px $px Icon/AppIcon-1024.png --out "$ICONSET/icon_${px}x${px}.png" >/dev/null
  sips -z $((px * 2)) $((px * 2)) Icon/AppIcon-1024.png --out "$ICONSET/icon_${px}x${px}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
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
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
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
