#!/bin/bash
# Checks what is needed, builds Aurafall, puts it in /Applications and opens it. Run it again to update. Usage: scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="${AURAFALL_APP_NAME:-Aurafall}"
TARGET="${AURAFALL_INSTALL_DIR:-/Applications}/$NAME.app"
stop() { echo; echo "✗ $1" >&2; exit 1; }

[[ "$(uname -m)" == arm64 ]] || stop "Aurafall needs a Mac with Apple silicon."
OS=$(sw_vers -productVersion)
(( ${OS%%.*} >= 26 )) || stop "Aurafall needs macOS 26 or newer; this Mac has $OS."
SDK=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || stop "Xcode is missing. Install it from the App Store, open it once, then run this again."
(( ${SDK%%.*} >= 26 )) || stop "Aurafall needs Xcode 26 or newer. Update it in the App Store, then run this again."

[[ ! -e "$TARGET" || -x "$TARGET/Contents/MacOS/Aurafall" ]] || stop "$TARGET is another app. Set AURAFALL_APP_NAME to install under another name."

echo "Building $NAME. The first time takes a few minutes."
./scripts/bundle.sh

# A running copy would keep the old version in memory.
osascript -e "if application \"$TARGET\" is running then quit application \"$TARGET\"" >/dev/null 2>&1 || true
rm -rf "$TARGET"
ditto "build/$NAME.app" "$TARGET"
# A clean environment, or the app would use the sign-in and settings of whatever ran this script.
env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin open "$TARGET"

cat <<DONE

✓ $NAME is in $(dirname "$TARGET") and open. Two things are left:
  1. Click Grant next to Accessibility and Screen Recording, and follow the bar under System Settings.
  2. Choose your AI: Claude with your plan, or GPT, Gemini, DeepSeek or another one with its key. If Claude Code, which runs
     all of them, is missing, $NAME offers to install it. Only Claude itself needs a Claude account.
Then press Control-Space and ask for something.
DONE
