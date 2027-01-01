#!/bin/bash
# Local-relay E2E for docs/MARKDOWN_CITY_ISSUES_PLAN.md:
#   Android IssuePlanLocalRelayTest via emulator (10.0.2.2:7777) -> local relay capture.
# Verifies auto-sync on close publishes pending wraps, edit-during-sync stays queued then
# publishes on the next sync, and the capture contains no plaintext note content.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/evidence/ux-audit/issue-plan"
CAPTURE="$OUT/relay-capture.jsonl"
NODE_MODULES="${NODE_PATH:-/Volumes/SSD/tools/nostr-ref/node_modules}"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-/Volumes/SSD/Android/sdk}"
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-/Volumes/SSD/.gradle}"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
mkdir -p "$OUT"
cd "$ROOT"
export NODE_PATH="$NODE_MODULES"
if [ ! -e "$ROOT/relay/node_modules" ] && [ -d "$NODE_MODULES" ]; then
  ln -s "$NODE_MODULES" "$ROOT/relay/node_modules"
fi
if lsof -nP -iTCP:7777 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port 7777 is already in use; stop the existing relay first." >&2
  exit 1
fi
rm -f "$CAPTURE"
RELAY_PID=""
cleanup() {
  if [ -n "$RELAY_PID" ] && kill -0 "$RELAY_PID" 2>/dev/null; then
    kill "$RELAY_PID" 2>/dev/null || true
    wait "$RELAY_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "==> Start local relay capturing to $CAPTURE"
node relay/relay.js --port 7777 --capture "$CAPTURE" > "$OUT/relay.log" 2>&1 &
RELAY_PID=$!
ready=0
for i in $(seq 1 50); do
  if node -e 'const net=require("net");const s=net.connect(7777,"127.0.0.1",()=>{s.end();process.exit(0)});s.on("error",()=>process.exit(1));' >/dev/null 2>&1; then
    ready=1; break
  fi
  sleep 0.2
done
if [ "$ready" != "1" ]; then
  echo "Relay did not start" >&2; cat "$OUT/relay.log" >&2; exit 1
fi

echo "==> Run Android local-relay issue-plan E2E"
(cd "$ROOT/android" && ./gradlew connectedDebugAndroidTest --console=plain \
  -Pandroid.testInstrumentationRunnerArguments.class=city.markdown.IssuePlanLocalRelayTest) \
  > "$OUT/android-local-relay-e2e.log" 2>&1
tail -20 "$OUT/android-local-relay-e2e.log"

echo "==> Analyze relay capture (ciphertext-only)"
python3 "$ROOT/scripts/analyze_issue_plan_capture.py" "$CAPTURE" "$OUT/relay-capture-analysis.txt"
