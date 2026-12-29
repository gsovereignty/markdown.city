#!/bin/bash
# End-to-end: iOS Simulator app (XCUITest) <-> macOS CLI over the local relay on port 7777.
# Runs host setup, the LocalRelayE2ETests XCUITest, convergence checks, reverse-order offline
# ingestion, capture analysis and offline decryption. Evidence is written under evidence/ios/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${MC_IOS_DERIVED_DATA:-/Volumes/SSD/DerivedData/markdown-city-ios}"
DEST="${MC_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
NODE_MODULES="${NODE_PATH:-/Volumes/SSD/tools/nostr-ref/node_modules}"
CAPTURE="${MC_E2E_CAPTURE:-$ROOT/relay/capture/ios-e2e.jsonl}"
EV="$ROOT/evidence/ios"
RUN_DIR="$EV/e2e"
ALICE_NSEC="nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0"
ALICE_NPUB="npub1r03r5k6yqyqu6zw28grzg8888yqxgzzrxa4at406jtxww0fs0zus38quyu"
ALICE_PUBHEX="1be23a5b440101cd09ca3a06241ce73900640843376bd5d5fa92cce73d3078b9"
CLI="$ROOT/macos/.build/debug/MarkdownCity"

cd "$ROOT"
mkdir -p "$RUN_DIR" "$(dirname "$CAPTURE")"
export NODE_PATH="$NODE_MODULES"
# relay.js uses ESM imports (ws/nostr-tools), which ignore NODE_PATH and resolve via
# relay/node_modules. Provide the same symlink layout as the main repo if it is missing.
if [ ! -e "$ROOT/relay/node_modules" ] && [ -d "$NODE_MODULES" ]; then
  ln -s "$NODE_MODULES" "$ROOT/relay/node_modules"
fi

if lsof -nP -iTCP:7777 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port 7777 is already in use; stop the existing relay before running this script." >&2
  exit 1
fi

TMP="$(mktemp -d /tmp/mc-ios-e2e.XXXXXX)"
RELAY_PID=""
cleanup() {
  if [ -n "$RELAY_PID" ] && kill -0 "$RELAY_PID" 2>/dev/null; then
    kill "$RELAY_PID" 2>/dev/null || true
    wait "$RELAY_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "==> Build macOS CLI"
(cd "$ROOT/macos" && swift build)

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
echo "==> Create/edit/delete host notes on macOS CLI and sync"
"$CLI" --cli import-identity --db "$HOST_DB" --key "$ALICE_NSEC" > "$RUN_DIR/01-host-import-identity.json"
if ! grep -q "$ALICE_NPUB" "$RUN_DIR/01-host-import-identity.json"; then
  echo "Host identity mismatch: $(cat "$RUN_DIR/01-host-import-identity.json")" >&2
  exit 1
fi
"$CLI" --cli set-relays --db "$HOST_DB" --relays ws://127.0.0.1:7777 > "$RUN_DIR/02-host-set-relays.json"
echo "==> Pairing QR payload from host identity and relay hints"
"$CLI" --cli pair-qr --db "$HOST_DB" > "$RUN_DIR/02b-host-pair-qr.json"
PAIR_PAYLOAD="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["payload"])' "$RUN_DIR/02b-host-pair-qr.json")"
EXPECTED_PAYLOAD="markdowncity://pair/v1?nsec=$ALICE_NSEC&relay=ws%3A%2F%2F127.0.0.1%3A7777"
if [ "$PAIR_PAYLOAD" != "$EXPECTED_PAYLOAD" ]; then
  echo "Unexpected QR payload: $PAIR_PAYLOAD (expected $EXPECTED_PAYLOAD)" >&2
  exit 1
fi
HOST_BODY="$(printf '# Host Note\n\ncreated on host\n\ncanary-host-body-7f3a')"
"$CLI" --cli create --db "$HOST_DB" --title "Host Note" --body "$HOST_BODY" --tags "host,canary-host-tag-91" > "$RUN_DIR/03-host-create.json"
sleep 0.1
HOST_NOTE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$RUN_DIR/03-host-create.json")"
HOST_BODY_UPDATED="$(printf '# Host Note\n\nupdated on host\n\ncanary-host-body-7f3a')"
"$CLI" --cli update --db "$HOST_DB" --id "$HOST_NOTE_ID" --title "Host Note" --body "$HOST_BODY_UPDATED" --tags "host,canary-host-tag-91" > "$RUN_DIR/04-host-update.json"
HOST_GONE_BODY="$(printf '# Host Gone\n\ndeleted on host\n\ncanary-host-gone-body-2c9d')"
"$CLI" --cli create --db "$HOST_DB" --title "Host Gone" --body "$HOST_GONE_BODY" --tags "gone,canary-host-gone-tag-55" > "$RUN_DIR/05-host-create-gone.json"
HOST_GONE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$RUN_DIR/05-host-create-gone.json")"
"$CLI" --cli delete --db "$HOST_DB" --id "$HOST_GONE_ID" > "$RUN_DIR/06-host-delete-gone.json"
"$CLI" --cli sync --db "$HOST_DB" > "$RUN_DIR/07-host-sync-initial.json"
cat "$RUN_DIR/07-host-sync-initial.json"

echo "==> Run iOS Simulator cross-device XCUITest"
set +e
xcodebuild test \
  -project ios/MarkdownCity.xcodeproj \
  -scheme MarkdownCity \
  -destination "$DEST" \
  -derivedDataPath "$DERIVED" \
  -only-testing:MarkdownCityUITests/LocalRelayE2ETests/testCrossDeviceSyncWithLocalRelay \
  > "$RUN_DIR/ios-e2e-xcodebuild.log" 2>&1
XCODE_STATUS=$?
set -e
grep -E "Test Case|Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)" "$RUN_DIR/ios-e2e-xcodebuild.log" | tail -12 || true
if [ "$XCODE_STATUS" != "0" ]; then
  echo "XCUITest failed (exit $XCODE_STATUS); tail of log:" >&2
  tail -50 "$RUN_DIR/ios-e2e-xcodebuild.log" >&2
  exit "$XCODE_STATUS"
fi

echo "==> Sync macOS host after iOS run (convergence) and duplicate sync"
"$CLI" --cli sync --db "$HOST_DB" > "$RUN_DIR/09-host-sync-after-ios.json"
"$CLI" --cli sync --db "$HOST_DB" > "$RUN_DIR/10-host-sync-duplicate.json"
"$CLI" --cli list --db "$HOST_DB" > "$RUN_DIR/11-host-list-final.json"
"$CLI" --cli stats --db "$HOST_DB" > "$RUN_DIR/12-host-stats-final.json"
cat "$RUN_DIR/09-host-sync-after-ios.json"
cat "$RUN_DIR/10-host-sync-duplicate.json"

echo "==> Pairing QR onboarding on a fresh second device (CLI)"
QR_DB="$TMP/qr.sqlite"
"$CLI" --cli import-qr --db "$QR_DB" --payload "$PAIR_PAYLOAD" > "$RUN_DIR/12b-qr-import.json"
"$CLI" --cli relay-entries --db "$QR_DB" > "$RUN_DIR/12c-qr-relay-entries.json"
"$CLI" --cli sync --db "$QR_DB" > "$RUN_DIR/12d-qr-sync.json"
"$CLI" --cli list --db "$QR_DB" > "$RUN_DIR/12e-qr-list.json"
python3 - "$RUN_DIR/12b-qr-import.json" "$RUN_DIR/12c-qr-relay-entries.json" "$RUN_DIR/12d-qr-sync.json" "$RUN_DIR/12e-qr-list.json" "$ALICE_NPUB" <<'PY'
import json, sys
imp = json.load(open(sys.argv[1]))
relays = json.load(open(sys.argv[2]))
syn = json.load(open(sys.argv[3]))
notes = json.load(open(sys.argv[4]))
npub = sys.argv[5]
failures = []
if imp.get("npub") != npub:
    failures.append("QR import npub mismatch: %s" % imp.get("npub"))
entries = relays.get("relay_entries") or []
if len(entries) != 1 or entries[0].get("url") != "ws://127.0.0.1:7777" or not entries[0].get("read") or not entries[0].get("write"):
    failures.append("QR relay hint not applied: %s" % entries)
if syn.get("pending_remaining") != 0 or syn.get("invalid") != 0:
    failures.append("QR device sync pending/invalid: %s" % syn)
if not syn.get("relays") or not all(r.get("fetch_ok") for r in syn["relays"]):
    failures.append("QR device relay fetch failed: %s" % syn.get("relays"))
titles = {n.get("title") for n in notes}
if titles != {"Host Note", "iOS Note", "Retry Note"}:
    failures.append("QR device active titles mismatch: %s" % sorted(titles))
by_title = {n.get("title"): n for n in notes}
if "updated from iOS" not in by_title.get("Host Note", {}).get("body", ""):
    failures.append("QR device did not receive iOS edit of Host Note")
print("QR onboarding: npub=%s relays=%s synced_ops=%s notes=%s" % (imp.get("npub"), [e.get("url") for e in entries], syn.get("applied_ops"), sorted(titles)))
if failures:
    for f in failures:
        print("  FAIL: " + f)
    sys.exit(1)
PY

echo "==> Reverse-order offline ingest of captured wraps into a fresh DB"
ORDER_DB="$TMP/order.sqlite"
"$CLI" --cli import-identity --db "$ORDER_DB" --key "$ALICE_NSEC" > "$RUN_DIR/13-order-import-identity.json"
python3 - "$CAPTURE" "$RUN_DIR/14-order-events.jsonl" <<'PY'
import json, sys
cap, out = sys.argv[1], sys.argv[2]
events, seen = [], set()
for line in open(cap):
    line = line.strip()
    if not line:
        continue
    r = json.loads(line)
    if r.get("dir") == "in" and isinstance(r.get("raw"), str) and r["raw"].startswith('["EVENT"'):
        ev = json.loads(r["raw"])[1]
        if ev.get("kind") != 1059:
            continue
        if ev["id"] not in seen:
            seen.add(ev["id"])
            events.append(ev)
with open(out, "w") as f:
    for ev in reversed(events):
        f.write(json.dumps(ev, separators=(",", ":")) + "\n")
print("queued %d unique wraps in reverse order" % len(events))
PY
: > "$RUN_DIR/15-order-ingest-outcomes.jsonl"
while IFS= read -r evjson; do
  "$CLI" --cli ingest --db "$ORDER_DB" --event "$evjson" >> "$RUN_DIR/15-order-ingest-outcomes.jsonl"
done < "$RUN_DIR/14-order-events.jsonl"
"$CLI" --cli stats --db "$ORDER_DB" > "$RUN_DIR/16-order-stats.json"

echo "==> Analyze relay capture for wire format + plaintext canaries"
python3 "$EV/analyze_capture.py" "$CAPTURE" "$ALICE_PUBHEX" | tee "$EV/capture-analysis.txt"

echo "==> Offline decryption of captured wraps with reference nostr-tools"
node "$EV/decrypt_capture.mjs" "$CAPTURE" "$ALICE_NSEC" "$EV/decrypted-capture.txt" "$RUN_DIR/decrypted-ops.json" > "$RUN_DIR/decrypt.stdout.txt"
cat "$RUN_DIR/decrypt.stdout.txt"

echo "==> Verify convergence, tombstones, duplicates and reverse-order state"
python3 "$EV/verify_e2e.py" \
  "$RUN_DIR/11-host-list-final.json" \
  "$RUN_DIR/09-host-sync-after-ios.json" \
  "$RUN_DIR/10-host-sync-duplicate.json" \
  "$RUN_DIR/12-host-stats-final.json" \
  "$RUN_DIR/15-order-ingest-outcomes.jsonl" \
  "$RUN_DIR/16-order-stats.json" \
  "$HOST_DB" "$ORDER_DB" "$RUN_DIR/decrypted-ops.json" | tee "$EV/e2e-verification.txt"

echo "==> Save evidence copies"
python3 - "$HOST_DB" "$ORDER_DB" <<'PY'
import sqlite3, sys
for p in sys.argv[1:]:
    con = sqlite3.connect(p)
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    con.commit()
    con.close()
PY
cp "$HOST_DB" "$RUN_DIR/host-db.sqlite"
cp "$ORDER_DB" "$RUN_DIR/order-db.sqlite"
cp "$CAPTURE" "$EV/ios-e2e-relay-capture.jsonl"
echo "E2E PASS. Evidence: $RUN_DIR and $EV/{capture-analysis.txt,decrypted-capture.txt,e2e-verification.txt,ios-e2e-relay-capture.jsonl}"
