#!/bin/bash
# End-to-end Agent Tooling local-relay test:
#   Swift Writer CLI (mcode + claude-code agents) -> local relay -> Android instrumentation
#   (AgentRelayE2ETest: sync/outbox/convergence/history/gate) -> iOS Simulator XCUITest
#   (AgentToolingUITests: history attribution/diff/deleted-note resurrect/Agents roster/forget).
# Evidence is written under evidence/agent-tooling/e2e/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${MC_IOS_DERIVED_DATA:-/Volumes/SSD/DerivedData/markdown-city-ios}"
DEST="${MC_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
NODE_MODULES="${NODE_PATH:-/Volumes/SSD/tools/nostr-ref/node_modules}"
EV="$ROOT/evidence/agent-tooling"
RUN_DIR="$EV/e2e"
CAPTURE="${MC_E2E_CAPTURE:-$RUN_DIR/relay-capture.jsonl}"
ANDROID_SERIAL="${ANDROID_SERIAL:-emulator-5554}"
ALICE_NSEC="nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0"
ALICE_NPUB="npub1r03r5k6yqyqu6zw28grzg8888yqxgzzrxa4at406jtxww0fs0zus38quyu"

cd "$ROOT"
mkdir -p "$RUN_DIR" "$(dirname "$CAPTURE")"
export NODE_PATH="$NODE_MODULES"
if [ ! -e "$ROOT/relay/node_modules" ] && [ -d "$NODE_MODULES" ]; then
  ln -s "$NODE_MODULES" "$ROOT/relay/node_modules"
fi
if lsof -nP -iTCP:7777 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port 7777 is already in use; stop the existing relay before running this script." >&2
  exit 1
fi

TMP="$(mktemp -d /tmp/mc-agent-e2e.XXXXXX)"
RELAY_PID=""
cleanup() {
  if [ -n "$RELAY_PID" ] && kill -0 "$RELAY_PID" 2>/dev/null; then
    kill "$RELAY_PID" 2>/dev/null || true
    wait "$RELAY_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

json_field() {
  python3 - "$1" "$2" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
for key in sys.argv[2].split("."):
    value = value[key]
print(value)
PY
}

echo "==> Build Swift CLI/Writer"
(cd "$ROOT/macos" && swift build)
CLI="$ROOT/macos/.build/debug/MarkdownCity"

echo "==> Start local relay capturing to $CAPTURE"
node relay/relay.js --port 7777 --capture "$CAPTURE" > "$RUN_DIR/relay.log" 2>&1 &
RELAY_PID=$!
ready=0
i=0
while [ "$i" -lt 50 ]; do
  if node -e 'const net=require("net");const s=net.connect(7777,"127.0.0.1",()=>{s.end();process.exit(0)});s.on("error",()=>process.exit(1));' >/dev/null 2>&1; then
    ready=1
    break
  fi
  i=$((i + 1))
  sleep 0.2
done
if [ "$ready" != "1" ]; then
  echo "Relay did not start on port 7777" >&2
  cat "$RUN_DIR/relay.log" >&2
  exit 1
fi

HOST_DB="$TMP/host.sqlite"
PEER_DB="$TMP/peer.sqlite"
TOOLING="$TMP/tooling"
echo "==> Host identity and local relay"
"$CLI" --cli import-identity --db "$HOST_DB" --key "$ALICE_NSEC" > "$RUN_DIR/01-host-import-identity.json"
if ! grep -q "$ALICE_NPUB" "$RUN_DIR/01-host-import-identity.json"; then
  echo "Host identity mismatch: $(cat "$RUN_DIR/01-host-import-identity.json")" >&2
  exit 1
fi
"$CLI" --cli set-relays --db "$HOST_DB" --relays ws://127.0.0.1:7777 > "$RUN_DIR/02-host-set-relays.json"

mdc() { python3 "$ROOT/tools/notes-bridge/mdc.py" --db "$HOST_DB" --writer "$CLI" --tooling-dir "$TOOLING" "$@"; }
export MDC_WRITE_MODE=full MDC_WRITER_PATH="$CLI" MDC_TOOLING_DIR="$TOOLING"

echo "==> Queue Agent Device Roster Records for mcode and claude-code"
mdc agent init --name mcode > "$RUN_DIR/03-agent-init-mcode.json"
mdc agent init --name claude-code > "$RUN_DIR/04-agent-init-claude-code.json"

echo "==> Writer creates/updates with mcode + claude-code"
export MDC_AGENT_PROFILE=mcode
mdc create --title "Agent Relay Note" --body $'# Agent Relay Note\n\nline one' --tags "agent,relay" > "$RUN_DIR/05-agent-create-live.json"
N1="$(json_field "$RUN_DIR/05-agent-create-live.json" note.id)"
R1="$(json_field "$RUN_DIR/05-agent-create-live.json" revision)"
sleep 0.05
export MDC_AGENT_PROFILE=claude-code
mdc preview-update --id "$N1" --expected-op-id "$R1" --title "Agent Relay Note" --body $'# Agent Relay Note\n\nline two' --tags "agent,relay,edited" > "$RUN_DIR/06-agent-preview-update.json"
T1="$(json_field "$RUN_DIR/06-agent-preview-update.json" change_token)"
mdc apply-update --change-token "$T1" --id "$N1" --expected-op-id "$R1" --title "Agent Relay Note" --body $'# Agent Relay Note\n\nline two' --tags "agent,relay,edited" > "$RUN_DIR/07-agent-apply-update.json"

echo "==> Writer creates + deletes a note (deleted-note history reachable)"
export MDC_AGENT_PROFILE=mcode
sleep 0.05
mdc create --title "Agent Gone Note" --body $'# Agent Gone Note\n\ngone body' --tags "gone" > "$RUN_DIR/08-agent-create-gone.json"
N2="$(json_field "$RUN_DIR/08-agent-create-gone.json" note.id)"
R2="$(json_field "$RUN_DIR/08-agent-create-gone.json" revision)"
export MDC_AGENT_PROFILE=claude-code
sleep 0.05
mdc preview-delete --id "$N2" --expected-op-id "$R2" > "$RUN_DIR/09-agent-preview-delete.json"
T2="$(json_field "$RUN_DIR/09-agent-preview-delete.json" change_token)"
mdc apply-delete --change-token "$T2" --id "$N2" --expected-op-id "$R2" > "$RUN_DIR/10-agent-apply-delete.json"

echo "==> Writer creates + deletes + resurrects a note (mcode delete, claude-code resurrect)"
export MDC_AGENT_PROFILE=mcode
sleep 0.05
mdc create --title "Agent Revived Note" --body $'# Agent Revived Note\n\nrevived body' --tags "revive" > "$RUN_DIR/11-agent-create-revive.json"
N3="$(json_field "$RUN_DIR/11-agent-create-revive.json" note.id)"
R3="$(json_field "$RUN_DIR/11-agent-create-revive.json" revision)"
sleep 0.05
mdc preview-delete --id "$N3" --expected-op-id "$R3" > "$RUN_DIR/12-agent-preview-delete-revive.json"
T3="$(json_field "$RUN_DIR/12-agent-preview-delete-revive.json" change_token)"
mdc apply-delete --change-token "$T3" --id "$N3" --expected-op-id "$R3" > "$RUN_DIR/13-agent-apply-delete-revive.json"
D3="$(json_field "$RUN_DIR/13-agent-apply-delete-revive.json" revision)"
export MDC_AGENT_PROFILE=claude-code
sleep 0.05
mdc resurrect --id "$N3" --version-op-id "$R3" --expected-op-id "$D3" > "$RUN_DIR/14-agent-resurrect.json"

python3 - "$RUN_DIR/03-agent-init-mcode.json" "$RUN_DIR/04-agent-init-claude-code.json" "$N1" "$N2" "$N3" > "$RUN_DIR/prep-summary.json" <<'PY'
import json, sys
print(json.dumps({
    "mcode_device_id": json.load(open(sys.argv[1]))["agent"]["device_id"],
    "claude_code_device_id": json.load(open(sys.argv[2]))["agent"]["device_id"],
    "live_note_id": sys.argv[3],
    "deleted_note_id": sys.argv[4],
    "resurrected_note_id": sys.argv[5],
}, indent=2))
PY

echo "==> Host sync publishes Writer wraps and agent roster records"
"$CLI" --cli sync --db "$HOST_DB" > "$RUN_DIR/15-host-sync.json"
python3 - "$RUN_DIR/15-host-sync.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s["pending_remaining"] == 0, s
assert s["invalid"] == 0, s
assert s["published"] >= 8, s
assert s["relays"] and all(r["fetch_ok"] for r in s["relays"]), s
print("host sync published=%s pending=%s" % (s["published"], s["pending_remaining"]))
PY

echo "==> Second Swift peer converges and bridge history resolves agent labels"
"$CLI" --cli import-identity --db "$PEER_DB" --key "$ALICE_NSEC" > "$RUN_DIR/16-peer-import-identity.json"
"$CLI" --cli set-relays --db "$PEER_DB" --relays ws://127.0.0.1:7777 > "$RUN_DIR/17-peer-set-relays.json"
"$CLI" --cli sync --db "$PEER_DB" > "$RUN_DIR/18-peer-sync.json"
"$CLI" --cli list --db "$PEER_DB" > "$RUN_DIR/19-peer-list.json"
python3 "$ROOT/tools/notes-bridge/mdc.py" --db "$PEER_DB" history --id "$N1" > "$RUN_DIR/20-peer-history-live.json"
python3 "$ROOT/tools/notes-bridge/mdc.py" --db "$PEER_DB" history --id "$N2" > "$RUN_DIR/21-peer-deleted-note.json"
python3 - "$RUN_DIR/19-peer-list.json" "$RUN_DIR/20-peer-history-live.json" "$RUN_DIR/21-peer-deleted-note.json" <<'PY'
import json, sys
notes = json.load(open(sys.argv[1]))
hist = json.load(open(sys.argv[2]))
deleted = json.load(open(sys.argv[3]))
titles = {n["title"] for n in notes}
assert "Agent Relay Note" in titles and "Agent Revived Note" in titles, titles
assert "Agent Gone Note" not in titles, titles
actors = [r["actor"]["device_label"] for r in hist["revisions"]]
assert actors[:2] == ["claude-code (agent)", "mcode (agent)"], actors
assert hist["revisions"][0]["action"] == "edited", hist["revisions"][0]
assert deleted["deleted"] is True, deleted
assert [r["action"] for r in deleted["revisions"]] == ["deleted", "created"], deleted["revisions"]
assert [r["actor"]["device_label"] for r in deleted["revisions"]] == ["claude-code (agent)", "mcode (agent)"], deleted["revisions"]
print("peer converged: titles=%s history_actors=%s" % (sorted(titles), actors))
PY

if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
if [ -z "${ANDROID_HOME:-}" ]; then
  if [ -d "/Volumes/SSD/Android/sdk" ]; then export ANDROID_HOME="/Volumes/SSD/Android/sdk"; fi
fi
if [ -z "${GRADLE_USER_HOME:-}" ] && [ -d "/Volumes/SSD/.gradle" ]; then
  export GRADLE_USER_HOME="/Volumes/SSD/.gradle"
fi
if [ -n "${JAVA_HOME:-}" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi

echo "==> Android instrumentation Writer-driven relay E2E on $ANDROID_SERIAL"
set +e
(cd "$ROOT/android" && ANDROID_SERIAL="$ANDROID_SERIAL" ./gradlew :app:connectedDebugAndroidTest \
  -Pandroid.testInstrumentationRunnerArguments.class=city.markdown.AgentRelayE2ETest --console=plain) \
  > "$RUN_DIR/22-android-e2e.log" 2>&1
ANDROID_STATUS=$?
set -e
tail -40 "$RUN_DIR/22-android-e2e.log"
if [ "$ANDROID_STATUS" != "0" ]; then
  echo "Android relay E2E failed (exit $ANDROID_STATUS)" >&2
  exit "$ANDROID_STATUS"
fi

echo "==> Re-sync host and Swift peer so their roster frontiers include Android's published note"
"$CLI" --cli sync --db "$HOST_DB" > "$RUN_DIR/23-host-resync.json"
"$CLI" --cli sync --db "$PEER_DB" > "$RUN_DIR/24-peer-resync.json"
python3 - "$RUN_DIR/23-host-resync.json" "$RUN_DIR/24-peer-resync.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    s = json.load(open(path))
    assert s["pending_remaining"] == 0 and s["invalid"] == 0, (path, s)
    assert s["relays"] and all(r["fetch_ok"] for r in s["relays"]), (path, s)
print("host and Swift peer frontiers re-synced")
PY

echo "==> iOS Simulator XCUITest (agent history, diff, deleted resurrect, Agents roster, Forget)"
export MC_GIT_COMMIT="${MC_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
set +e
xcodebuild test \
  -project "$ROOT/ios/MarkdownCity.xcodeproj" \
  -scheme MarkdownCity \
  -destination "$DEST" \
  -derivedDataPath "$DERIVED" \
  -only-testing:MarkdownCityUITests/AgentToolingUITests/testAgentHistoryRosterDeletedNoteAndForgetLabelRetention \
  > "$RUN_DIR/25-ios-ui-xcodebuild.log" 2>&1
IOS_STATUS=$?
set -e
grep -E "Test Case|Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)" "$RUN_DIR/25-ios-ui-xcodebuild.log" | tail -12 || true
if [ "$IOS_STATUS" != "0" ]; then
  echo "iOS UI test failed (exit $IOS_STATUS); tail of log:" >&2
  tail -80 "$RUN_DIR/25-ios-ui-xcodebuild.log" >&2
  exit "$IOS_STATUS"
fi

cp "$HOST_DB" "$RUN_DIR/host-db.sqlite" 2>/dev/null || true
cp "$CAPTURE" "$EV/relay-capture.jsonl" 2>/dev/null || true
echo "AGENT TOOLING E2E PASS. Evidence: $RUN_DIR"
