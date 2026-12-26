#!/bin/bash
# Builds Offscreen.app (universal when possible) and a zip for GitHub Releases.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(grep -o 'version = "[^"]*"' Sources/Offscreen/main.swift | cut -d'"' -f2)

if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
  BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Offscreen
else
  echo "Universal build unavailable, building for this Mac only"
  swift build -c release
  BIN=.build/release/Offscreen
fi

APP=dist/Offscreen.app
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Offscreen"

ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
"$BIN" --render-icon "$ICONSET/icon_512x512@2x.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Offscreen</string>
  <key>CFBundleDisplayName</key><string>Offscreen</string>
  <key>CFBundleIdentifier</key><string>io.github.rafaello166.offscreen</string>
  <key>CFBundleExecutable</key><string>Offscreen</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
(cd dist && ditto -c -k --keepParent Offscreen.app "Offscreen-$VERSION.zip")
echo "Built $APP and dist/Offscreen-$VERSION.zip"
