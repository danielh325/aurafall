#!/bin/bash
# Builds build/Freefall.app (release, ad-hoc signed). Usage: scripts/bundle.sh
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN=.build/release/Freefall
APP=build/Freefall.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Freefall"

ICONSET=$(mktemp -d)/Freefall.iconset && mkdir -p "$ICONSET"
cp Assets/Logo.png "$APP/Contents/Resources/Logo.png"
cp scripts/stt.mjs "$APP/Contents/Resources/stt.mjs"   # Parakeet helper used by Voice
cp Assets/Logo.png "$ICONSET/base.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
rm "$ICONSET/base.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Freefall</string>
  <key>CFBundleDisplayName</key><string>Freefall</string>
  <key>CFBundleIdentifier</key><string>local.freefall.app</string>
  <key>CFBundleExecutable</key><string>Freefall</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Freefall listens when you speak a request.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Freefall turns your speech into requests, on this Mac.</string>
  <key>NSAppleEventsUsageDescription</key><string>Freefall controls your browser tabs and pages when you ask it to.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Freefall sees your screen so it can act on it.</string>
</dict></plist>
PLIST
# Ad-hoc signatures change every build, so macOS forgets permission grants; set FREEFALL_SIGN_ID to a stable identity to keep them.
codesign --force --deep --sign "${FREEFALL_SIGN_ID:--}" "$APP"
echo "Built $APP"
