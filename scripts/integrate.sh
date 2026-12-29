#!/bin/bash
# Full local release gate. SwiftPM holds its build lock through the tests, so
# run the Swift suites in order and build release only after they finish.
set -euo pipefail
cd "$(dirname "$0")/.."
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
unset AURAFALL_E2E AURAFALL_OSWORLD_DIR AURAFALL_MAC AURAFALL_CODE
PY=.build/benchmark/osworld/.venv/bin/python
[[ -x "$PY" ]] || { echo 'Run scripts/osworld/setup.sh to install the offline benchmark checks.' >&2; exit 1; }
swift test -j 4 --no-parallel 2>&1 | tee .build/tests.log
# Whatever ends the test program early can look like a success.
grep -q 'Test run with .* passed' .build/tests.log || { echo 'The tests stopped before the last one.' >&2; exit 1; }
"$PY" -m pytest -q scripts/osworld/test_bench.py .build/benchmark/osworld/tests/test_benchmark_v21.py
scripts/osworld/osworld smoke
scripts/test-ios-host.sh
bun scripts/test-desktop-tasks.mjs
(cd Android/Jarvis && ./gradlew --max-workers=2 --console=plain testDebugUnitTest assemblePersonal)
AURAFALL_E2E=1 swift test --skip-build --no-parallel --filter 'e2ePhoneApp|e2eAndroidApp|e2eKokoroSpeaksClearly'
APK=Android/Jarvis/build/outputs/apk/personal/Jarvis-personal.apk
"$ANDROID_HOME/build-tools/37.0.0/apksigner" verify "$APK"
scripts/release.sh
echo "Android companion: $APK"
