#!/bin/bash
# Builds build/Aurafall.app (release, ad-hoc signed). Usage: scripts/bundle.sh
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN=.build/release/Aurafall
APP=build/Aurafall.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Aurafall"

ICONSET=$(mktemp -d)/Aurafall.iconset && mkdir -p "$ICONSET"
cp Assets/Logo.png "$APP/Contents/Resources/Logo.png"
cp scripts/stt.mjs "$APP/Contents/Resources/stt.mjs"   # Parakeet helper used by Voice
cp Assets/Logo.png "$ICONSET/base.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
rm "$ICONSET/base.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# The bundle ID keeps the old name so existing installs keep their settings and memory.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Aurafall</string>
  <key>CFBundleDisplayName</key><string>Aurafall</string>
  <key>CFBundleIdentifier</key><string>local.freefall.app</string>
  <key>CFBundleExecutable</key><string>Aurafall</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Aurafall listens when you speak a request.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Aurafall turns your speech into requests, on this Mac.</string>
  <key>NSAppleEventsUsageDescription</key><string>Aurafall controls your browser tabs and pages when you ask it to.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Aurafall sees your screen so it can act on it.</string>
</dict></plist>
PLIST
# Ad-hoc signatures change every build, so macOS forgets permission grants; set AURAFALL_SIGN_ID to a stable identity to keep them.
codesign --force --deep --sign "${AURAFALL_SIGN_ID:--}" "$APP"
echo "Built $APP"
