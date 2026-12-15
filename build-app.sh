#!/usr/bin/env bash
# Build "VPS Panel.app" into ./build without Xcode (Command Line Tools are enough).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product VPSPanel
bin="$(swift build -c release --show-bin-path)"
app="build/VPS Panel.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/VPSPanel" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# SwiftPM resource bundles, if any package ships one.
find "$bin" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$app/Contents/Resources/" \;
# Ad-hoc signature: runs locally, no Apple account needed, no sandbox (it shells out to ssh).
codesign --force --sign - "$app"
echo "Built $app"
