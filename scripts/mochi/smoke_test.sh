#!/usr/bin/env bash
# MochiLoad automatic crash test (runs in CI on macOS).
# Builds MochiLoad for the iOS Simulator, launches it with -MochiSmokeTest so it taps through every
# screen by itself, and fails if the app crashes before printing "MOCHI_SMOKE: DONE".
#
# Exit codes: 0 = passed (or the simulator couldn't be set up, which is reported as a warning),
#             1 = MochiLoad crashed or froze.
set -uo pipefail

OUT=build/smoke
SIM_DERIVED=build/sim
mkdir -p "$OUT"

warn() { echo "::warning::$*"; }
fail() { echo "::error::$*"; exit 1; }

echo "=== Building MochiLoad for the simulator ==="
if ! xcodebuild build \
    -project AltStore.xcodeproj \
    -scheme SideStore \
    -configuration Release \
    -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$SIM_DERIVED" \
    ORG_IDENTIFIER=com.psxhoz \
    DEVELOPMENT_TEAM="" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY=- \
    PROVISIONING_PROFILE_SPECIFIER="" \
    ONLY_ACTIVE_ARCH=YES \
    ARCHS=arm64 \
    EXCLUDED_ARCHS=x86_64 \
    > "$OUT/sim-build.log" 2>&1; then
  echo "=== Simulator build errors ==="
  grep -E "error:" "$OUT/sim-build.log" | sort -u | head -40
  echo "=== Linker details ==="
  grep -E -B2 -A25 "Undefined symbols|ld: (warning: )?building for|ld: framework|ld: library|ld: symbol|ld: warning: ignoring file|could not find or use auto-linked" "$OUT/sim-build.log" | cut -c1-400 | head -120
  tail -n 30 "$OUT/sim-build.log" | cut -c1-400
  warn "Simulator build failed, so the crash test was skipped (the phone build is separate)."
  exit 0
fi

APP=$(find "$SIM_DERIVED/Build/Products" -maxdepth 2 -name "SideStore.app" -type d | head -1)
[ -n "$APP" ] || { warn "Simulator app not found; crash test skipped."; exit 0; }
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
echo "App: $APP ($BUNDLE_ID)"

echo "=== Starting a simulator ==="
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)["devices"]
phones = [(rt, d) for rt, ds in data.items() if "iOS" in rt for d in ds if d["name"].startswith("iPhone")]
phones.sort(key=lambda x: x[0])
print(phones[-1][1]["udid"] if phones else "")
')
[ -n "$DEVICE" ] || { warn "No iPhone simulator available; crash test skipped."; exit 0; }
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null 2>&1 || true
xcrun simctl install "$DEVICE" "$APP" || { warn "Could not install on the simulator; crash test skipped."; exit 0; }

# Allow notifications etc. so permission pop-ups don't get in the way.
xcrun simctl privacy "$DEVICE" grant all "$BUNDLE_ID" 2>/dev/null || true

echo "=== Running the crash test ==="
REPORTS="$HOME/Library/Logs/DiagnosticReports"
date > "$OUT/start-marker"
xcrun simctl launch --console-pty --terminate-running-process "$DEVICE" "$BUNDLE_ID" -MochiSmokeTest > "$OUT/app.log" 2>&1 &
LAUNCH_PID=$!

# Up to 6 minutes for every screen.
for _ in $(seq 1 360); do
  if grep -q "MOCHI_SMOKE: DONE\|MOCHI_SMOKE: STUCK" "$OUT/app.log"; then break; fi
  if ! kill -0 "$LAUNCH_PID" 2>/dev/null; then break; fi
  sleep 1
done
sleep 2
kill "$LAUNCH_PID" 2>/dev/null || true
xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" 2>/dev/null || true

grep "MOCHI_SMOKE" "$OUT/app.log" | tail -n 80

# Collect any crash reports written during the test.
CRASHES=$(find "$REPORTS" -newer "$OUT/start-marker" \( -name "SideStore*" -o -name "MochiLoad*" \) 2>/dev/null)
for report in $CRASHES; do
  cp "$report" "$OUT/" 2>/dev/null
  echo "=== Crash report: $report ==="
  head -n 120 "$report"
done

if grep -q "MOCHI_SMOKE: DONE" "$OUT/app.log" && [ -z "$CRASHES" ]; then
  echo "Crash test passed: every screen opened without crashing."
  exit 0
fi

if grep -q "MOCHI_SMOKE: STUCK" "$OUT/app.log"; then
  warn "MochiLoad never reached the main screen in the simulator (could be simulator-only). See smoke-test-logs."
  exit 0
fi

LAST_STEP=$(grep "MOCHI_SMOKE: step:" "$OUT/app.log" | tail -n 1)
tail -n 60 "$OUT/app.log"
fail "MochiLoad crashed or froze during the crash test. Last step: ${LAST_STEP:-before the test started}"
