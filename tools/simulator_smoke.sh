#!/bin/bash
# Installs the app on a simulator (default: iPhone Duo; pass another name as $1),
# launches it with demo channels,
# checks it stays running, and captures screenshots.
set -euo pipefail
DEVICE="${1:-iPhone Duo}"
mkdir -p screenshots
xcodebuild -project SportzX.xcodeproj -scheme SportzX -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build-sim \
  CODE_SIGNING_ALLOWED=NO build -quiet
xcrun simctl list devices available | grep -F "$DEVICE ("
UDID=$(xcrun simctl list devices available | grep -F "$DEVICE (" | tail -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" build-sim/Build/Products/Debug-iphonesimulator/SportzX.app
xcrun simctl io "$UDID" enumerate | tee screenshots/displays.txt
for screen in home live detail sources; do
  PID=$(xcrun simctl launch --terminate-running-process "$UDID" com.sportzx.live \
        -demoChannels YES -demoScreen "$screen" | awk '{print $NF}')
  sleep 12
  kill -0 "$PID" || { echo "App exited on screen: $screen"; exit 1; }
  xcrun simctl io "$UDID" screenshot "screenshots/$screen.png"
  sips -g pixelWidth -g pixelHeight "screenshots/$screen.png"
done
