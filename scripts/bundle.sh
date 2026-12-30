#!/bin/bash
# Builds build/Aurafall.app (release, ad-hoc signed). Usage: scripts/bundle.sh
# AURAFALL_APP_NAME and AURAFALL_BUNDLE_ID make a copy under another name, with its own settings and permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="${AURAFALL_APP_NAME:-Aurafall}"
BUNDLE_ID="${AURAFALL_BUNDLE_ID:-local.aurafall.app}"
[[ "$NAME" =~ ^[A-Za-z0-9][A-Za-z0-9\ -]*$ && "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "The name may only have letters, digits, spaces and -, and the bundle id letters, digits, . and -" >&2; exit 1; }
swift build -c release
BIN=.build/release/Aurafall
OUTPUT="${AURAFALL_OUTPUT_DIR:-build}"
mkdir -p "$OUTPUT"
STAGE=$(mktemp -d "$OUTPUT/.bundle.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Aurafall"
strip -Sx "$APP/Contents/MacOS/Aurafall"   # 8 MB of names; to read a crash report, use the ones in $BIN

ICONSET="$STAGE/Aurafall.iconset" && mkdir -p "$ICONSET"
cp Assets/Logo.png "$APP/Contents/Resources/Logo.png"
cp -R Phone Assets/*.mlmodelc Assets/*.lproj "$APP/Contents/Resources/"
cat > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<STRINGS
"NSMicrophoneUsageDescription" = "$NAME 会在你说出请求时聆听；如果你打开了唤醒功能，也会聆听它的名字。";
"NSSpeechRecognitionUsageDescription" = "$NAME 在这台 Mac 上把你的语音变成请求。";
"NSAppleEventsUsageDescription" = "$NAME 会在你要求时操作浏览器的标签页和网页。";
"NSScreenCaptureUsageDescription" = "$NAME 需要看到屏幕才能进行操作。";
STRINGS
cp Assets/README.md Assets/VoiceCheck-LICENSE.txt "$APP/Contents/Resources/"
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
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Aurafall</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>$NAME listens when you speak a request, and for its name if you turn that on.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>$NAME turns your speech into requests, on this Mac.</string>
  <key>NSAppleEventsUsageDescription</key><string>$NAME controls your browser tabs and pages when you ask it to.</string>
  <key>NSScreenCaptureUsageDescription</key><string>$NAME sees your screen so it can act on it.</string>
</dict></plist>
PLIST
# Ad-hoc signatures change every build, so macOS forgets permission grants; set AURAFALL_SIGN_ID to a stable identity to keep them.
codesign --force --deep --sign "${AURAFALL_SIGN_ID:--}" "$APP"
plutil -lint "$APP/Contents/Info.plist"
codesign --verify --deep --strict "$APP"
"$APP/Contents/MacOS/Aurafall" --check-bundle
# Keep the previous app until the new one has passed all checks.
TARGET="$OUTPUT/$NAME.app"
if [[ -e "$TARGET" ]]; then mv "$TARGET" "$STAGE/previous.app"; fi
if ! mv "$APP" "$TARGET"; then
  if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$TARGET"; fi
  exit 1
fi
echo "Built $TARGET"
