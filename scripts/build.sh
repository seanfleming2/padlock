#!/bin/bash
# Builds build/Padlock.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Padlock
APP=build/Padlock.app
mkdir -p build; rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Padlock" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp scripts/recover.py "$APP/Contents/Resources/"
if [ ! -f build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
