# Markdown City

Local-first markdown notes for **Android** (Kotlin + Jetpack Compose, SQLite) and **macOS** (Swift + SwiftUI, SQLite), synced between devices as **encrypted Nostr CRUD events** (NIP-44 v2 inside NIP-59 gift wraps, one shared wire format `mc1`).

One person, two devices, one shared identity keypair: generate on first run, export/import `nsec` in Settings, and every note operation is encrypted end-to-end before it reaches a relay.

## Deliverables (absolute paths)

| Deliverable | Path | Details |
|---|---|---|
| Android release APK | `/Volumes/SSD/git/markdown.city/dist/android/markdown-city-release.apk` | 17,254,082 bytes; SHA-256 `70f4b1691b91ae948a6e0f597d105ed493f0ffc4cbc41a6dfc2cc2cddbfe64b9`; versionName 1.0.1 (versionCode 2); signed with APK Signature Scheme v2; package `city.markdown`; minSdk 26; targetSdk 36 |
| macOS app bundle | `/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app` | binary 2,399,104 bytes; SHA-256 `9e3ca568a026bf8515677ec121bc14c854eb8c1ab5414a47ccf8925d1ef2aae5`; ad-hoc signed (`codesign --verify` valid); bundle id `city.markdown.MarkdownCity`; macOS 13+ |
| Normative wire spec | `/Volumes/SSD/git/markdown.city/docs/SYNC_SPEC.md` | event kinds, tags, ciphertext format, conflict order, relay protocol, visible metadata |
| Shared test vectors | `/Volumes/SSD/git/markdown.city/shared/vectors/vectors.json` | generated with reference `nostr-tools` 2.27.0 by `tools/gen-vectors.mjs` |
| Evidence | `/Volumes/SSD/git/markdown.city/evidence/` | screenshots, DB dumps, raw relay capture and analyses; index in `evidence/README.md` |
| Verification report | `/Volumes/SSD/git/markdown.city/REPORT.md` | commands, observed outcomes, caveats |
| Decision log | `/Volumes/SSD/git/markdown.city/DECISIONS.md` | every design decision and rationale |
| Plan | `/Volumes/SSD/git/markdown.city/PLAN.md` | architecture, schema, algorithms, milestones, verification plan |

`/Users/gareth/git/markdown.city` is a symlink to `/Volumes/SSD/git/markdown.city`, so both paths resolve to the same files (project, caches, and build artifacts live on the SSD).

## Features

- **Local-first notes**: create, read, edit, delete, list, search by title/body/tags substring (leading `#` matches tags; Unicode case-insensitive, spec §8); markdown editing plus a Reading mode (headings, lists, code fences, quotes, rules, tables, bold/italic/code/strikethrough); note titles are derived from the markdown heading, tags, created/updated timestamps; SQLite persistence across restarts; fully usable offline.
- **Shared identity**: secp256k1 keypair generated on first run; Settings shows npub, reveals/copies `nsec`, imports `nsec1…` or 64-char hex. Both devices import the same `nsec` and can decrypt each other's wraps.
- **Encrypted Nostr CRUD**: each operation is an inner operation object (`put`/`delete`) in an unsigned rumor (kind 30078, tags `[["d","note:<uuid>"],["v","mc1"]]`) → seal (kind 13, pubkey = identity pubkey, signed by the identity key, NIP-44 v2 to self) → wrap (kind 1059, fresh ephemeral key, randomized `created_at`, single tag `["p", identity_pub]`, NIP-44 v2 ciphertext). Only the wrap is published.
- **Conflict rule**: per note id, the operation with greatest `(ts, rank, device, op_id)` wins (`ts` in ms; rank delete=1 > put=0). Order-independent, idempotent, deterministic; tombstones are permanent. Full schema in `docs/SYNC_SPEC.md`.
- **Relays**: defaults are 10 multi-round-tested public relays — `wss://nostr.middling.mydns.jp`, `wss://relay.ditto.pub`, `wss://relay.coinos.io`, `wss://nostr.data.haus`, `wss://relay.satlantis.io`, `wss://relay.ru.ac.th`, `wss://relay.carlismo.mx`, `wss://nostr.hifish.org`, `wss://relay.grunq.com`, `wss://relay.notoshi.win` (selection in `evidence/relays/SELECTION.md`); editable in both apps. Publish pending outbox wraps to all relays (marked published after ≥1 OK), fetch `{"kinds":[1059],"#p":[identity]}` from all relays, dedupe by event id, keep unacknowledged wraps pending and republish the identical signed wrap on the next sync (outbox-republish-on-next-sync, spec §6), show per-relay status, and degrade gracefully when a relay fails.
- **Explicit sync**: Sync in the macOS toolbar, Android note list and Android editor (draft-safe) / `--cli sync`; explicit on-demand only (no background timer), runs off the UI thread and never blocks local edits.

## Repository layout

```
docs/SYNC_SPEC.md          normative wire format (mc1)
PLAN.md, DECISIONS.md      architecture, plan, decisions
shared/vectors/vectors.json  shared vectors for Kotlin + Swift (NIP-44 v2, event ids, Schnorr, padding, op order, wrap_reference)
tools/gen-vectors.mjs      regenerates vectors with nostr-tools 2.27.0
relay/relay.js             minimal local NIP-01 relay with raw frame capture
relay/capture/             raw relay JSONL captures (relay-events*.jsonl, ux-audit-20261226.jsonl, ux-followup-20261226.jsonl)
android/                   Kotlin + Compose app (core + UI + JVM tests + instrumentation tests)
macos/                     SwiftPM package: MarkdownCityCore (core) + MarkdownCity (SwiftUI app + CLI)
scripts/                   build-macos-app.sh, build-android-apk.sh, test-android.sh, adb_ui.py
dist/android/              markdown-city-release.apk + apk-signature.txt
dist/macos/                MarkdownCity.app
evidence/                  screenshots, DB dumps, capture analyses, test summaries
```

## Build, test, run

### macOS

Requirements: macOS 13+, Xcode command-line tools (Swift 6.x tested), system `libsqlite3`, Homebrew `secp256k1` static library at `/opt/homebrew/lib/libsecp256k1.a` with headers in `/opt/homebrew/include/secp256k1*.h`.

```bash
cd /Volumes/SSD/git/markdown.city
# unit tests (19 tests: vectors, wrap reference, crypto, conflict, leak canary, identity import/export, relay validation, tag search, resurrection reporting, identity parsing)
(cd macos && swift test)
# build release .app (uses scratch path /Volumes/SSD/DerivedData/markdown-city-macos) and ad-hoc sign
./scripts/build-macos-app.sh
# launch GUI
open dist/macos/MarkdownCity.app
```

Default GUI/CLI database: `~/Library/Application Support/MarkdownCity/markdowncity.sqlite` (override CLI with `--db <path>`). The CLI drives the same core/store/engine as the GUI:

```bash
CLI=/Volumes/SSD/git/markdown.city/macos/.build/release/MarkdownCity
# (use macos/.build/debug/MarkdownCity if release is absent)
$CLI --cli create --title "Note" --body "# Hi" --tags a,b
$CLI --cli list
$CLI --cli search --query Hi
$CLI --cli sync --relays wss://nos.lol
$CLI --cli identity            # {"npub":...,"pubkey":...,"nsec":...,"device_id":...}
$CLI --cli import-identity --key nsec1...
$CLI --cli set-relays --relays wss://nos.lol,wss://relay.damus.io
$CLI --cli stats
```

Commands: `create update delete list get search sync identity import-identity set-relays relays dump-outbox ingest stats`. Option order is `--cli <command> [--db path] [options]`.

### Android

Requirements: JDK 17 (`/Applications/Android Studio.app/Contents/jbr/Contents/Home`), Android SDK at `/Volumes/SSD/Android/sdk` (platform 36, build-tools 36.0.0, emulator + AVD `mc_api34` in `/Volumes/SSD/.android/avd`), `GRADLE_USER_HOME=/Volumes/SSD/.gradle`.

```bash
cd /Volumes/SSD/git/markdown.city
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export ANDROID_HOME=/Volumes/SSD/Android/sdk
export ANDROID_AVD_HOME=/Volumes/SSD/.android/avd
export GRADLE_USER_HOME=/Volumes/SSD/.gradle

# JVM unit tests (24 tests: shared vectors, wrap reference, leak canary, conflict, relay client, relay validation, tag search/resurrection, markdown inline rendering)
./scripts/test-android.sh
# instrumentation tests (6 tests; needs the emulator booted and local relay on port 7777 — emulator uses ws://10.0.2.2:7777)
(cd android && ./gradlew connectedDebugAndroidTest --console=plain)
# build signed release APK
./scripts/build-android-apk.sh
# install + launch
/Volumes/SSD/Android/sdk/platform-tools/adb install -r dist/android/markdown-city-release.apk
/Volumes/SSD/Android/sdk/platform-tools/adb shell am start -n city.markdown/.MainActivity
```

Release signing uses `android/keystore/markdowncity-release.jks` (alias `markdowncity`); passwords default to `markdowncity` for this throwaway dev keystore and can be overridden with `MC_KEYSTORE_PASSWORD` / `MC_KEY_PASSWORD`. The manifest sets `usesCleartextTraffic="true"` only to reach the local `ws://` relay during tests; public default relays are `wss://`. The app DB is `/data/data/city.markdown/databases/markdowncity.sqlite`.

UI automation helper (used for evidence): `python3 scripts/adb_ui.py dump|tap|tapxy|type|key|wait|screenshot ...`.

### Local relay and capture

```bash
# requires Node + ws/nostr-tools (relay/node_modules symlinks to /Volumes/SSD/tools/nostr-ref/node_modules)
node relay/relay.js --port 7777 --capture /Volumes/SSD/git/markdown.city/relay/capture/relay-events.jsonl
# from the emulator, the host relay is ws://10.0.2.2:7777; from macOS CLI/GUI it is ws://127.0.0.1:7777
```

The relay validates event ids/signatures, serves `EVENT/REQ/EOSE/CLOSE/OK`, and appends every client frame and stored event as a JSONL record for analysis.

### Shared test vectors

```bash
# tools/node_modules -> /Volumes/SSD/tools/nostr-ref/node_modules (nostr-tools 2.27.0)
cd /Volumes/SSD/git/markdown.city/tools && node gen-vectors.mjs
```

Vectors cover deterministic keys/nsec/npub, NIP-44 v2 conversation keys and message keys, padding table (31 sizes), ChaCha20 keystreams, 16 NIP-44 encrypt vectors (including long and self-encrypted), event ids, BIP-340 Schnorr with zero aux, operation ordering, and a complete deterministic `wrap_reference` (rumor/seal/wrap exact ids, ciphertexts, signatures). The generator also sanity-checks the reference wrap by decrypting it and by calling `nostr-tools` `nip59.unwrapEvent`.

### Capture analysis / verification scripts

```bash
python3 evidence/relay/analyze_capture.py          # canary scan + ciphertext-only assertions -> evidence/relay/capture-analysis.txt
node evidence/relay/decrypt_capture.mjs            # reference decryption of captured wraps -> evidence/relay/decrypted-capture.txt
node evidence/relay/probe_relays.mjs               # public relay reachability probe -> evidence/relay/relay-probe.txt
node evidence/relay/verify_public_noslol.mjs       # direct nos.lol fetch + reference verify/decrypt -> evidence/relay/public-relay-noslol-verify.txt

# relay selection probe (from tools/; requires ws + nostr-tools via tools/node_modules)
cd tools && node relay-probe.mjs --candidates ../evidence/relays/candidates-all.json --out ../evidence/relays/round2.json --label round2 --timeout 12000 --concurrency 8
node relay-probe.mjs --candidates ../evidence/relays/candidates-28.json --out ../evidence/relays/round4.json --label round4 --timeout 10000 --concurrency 7
node relay-probe.mjs --candidates ../evidence/relays/candidates-28.json --out ../evidence/relays/round5-okhttp-ua.json --label round5-okhttp-ua --timeout 10000 --concurrency 7 --ua okhttp/4.12.0
node relay-persistence-check.mjs ../evidence/relays candidates-28.json --out ../evidence/relays/persistence-check.json
node relay-burst-test.mjs $(node -e 'console.log(require("../evidence/relays/selection.json").selected.map(s=>s.url).join(" "))') --out ../evidence/relays/burst-test.json
node verify-relay-redundancy.mjs --nsec-file ../evidence/android/nsec-dump.txt --wrap-id <id> --note-id <id> --relays <comma-separated> --out ../evidence/relays/redundancy/verify.json
```

## Using the apps

1. **First run** generates an identity keypair locally and stores it in the local SQLite settings table. Open **Settings** to see the npub; **Reveal** shows the nsec, **Copy** copies it, and the import field accepts `nsec1…` or hex.
2. **Pair devices**: reveal/copy nsec on device A, paste into the import field on device B (or on macOS use `MarkdownCity --cli import-identity --key <nsec>`). Both now share one identity and can decrypt each other's wraps.
3. **Relays**: Settings lists relays one per line; save to apply. Defaults are the 10 relays listed under Features (all `wss://`, tested in `evidence/relays/SELECTION.md`).
4. **Notes**: New note creates an "Untitled" op immediately; editing tags/body and pressing Save emits an update op (the stored title is derived from the markdown heading for compatibility); Delete creates a tombstone. Reading mode renders markdown on both platforms.
5. **Sync**: tap Sync. The app publishes pending outbox wraps, fetches all kind-1059 events addressed to the identity pubkey, decrypts/validates each (wrap sig/id → seal sig/id/kind/tags/identity pubkey → rumor id/kind/tags/op validation), inserts new ops, recomputes notes, and shows per-relay status (published/fetched/applied/pending + per-relay lines).

## Wire format summary (normative: `docs/SYNC_SPEC.md`)

- **Rumor** (never published, unsigned): kind 30078, `pubkey` = identity pubkey, `created_at` = floor(op_ts/1000), tags `[["d","note:<note-id>"],["v","mc1"]]`, content = compact operation JSON, id = SHA-256 of NIP-01 serialization.
- **Seal** (encrypted inside wrap): kind 13, `pubkey` = identity pubkey (NIP-59), `created_at` randomized in the last 48h, tags `[]`, content = NIP-44 v2(rumor JSON, conversation key identity_priv × identity_pub), signed by identity key.
- **Wrap** (the only published event): kind 1059, fresh ephemeral `pubkey`, `created_at` randomized in the last 48h, tags `[["p", identity_pub]]`, content = NIP-44 v2(seal JSON, conversation key wrap_priv × identity_pub), signed by wrap key.
- **Operation JSON**: `v:1, op:"put"|"delete", id, title, body, tags, created_at, updated_at|deleted_at, device, op_id` in fixed field order.
- **Conflict order**: `(ts, rank, device, op_id)` descending; `ts` = updated_at or deleted_at (ms), rank delete=1 > put=0; ties broken by device then op_id. Notes projection stores the winning op; tombstone rows stay forever.
- **Visible metadata** (documented in spec §7): outer kind 1059, outer ephemeral pubkey, randomized outer timestamp, the single `p` tag = identity pubkey, ciphertext length, connection metadata. Note ids, d-tags, titles, bodies, tags, timestamps, device id, op ids, schema version and operation type are only inside the ciphertext.

## Security and privacy notes

- No hardcoded identity secrets: the nsec is generated on first run and stored locally (see DECISIONS #10); the only secrets in the repo are the throwaway Android dev signing keystore password defaults.
- Local notes are stored in local SQLite for offline use; outbox rows store only the signed encrypted wrap; relays receive only kind-1059 NIP-44 v2 ciphertext (verified in REPORT.md and `evidence/relay/`).
- Identity and relay settings live in the app-private local SQLite database. macOS app is ad-hoc signed (not notarized).

## Caveats

See `REPORT.md` ("Caveats and unverified items") for the complete list. In short: the original defaults (`relay.damus.io`, `nos.lol`, `relay.nostr.band`) were replaced on 2026-12-26 by 10 multi-round-verified relays (`evidence/relays/SELECTION.md`); popular relays that failed from this host due to local DNS poisoning were not selected, and long-term relay uptime is not guaranteed; 12 legacy events from the pre-fix build remain on nos.lol (and one on relay.ditto.pub for the old test identity) and are rejected by the final strict NIP-59 validator; macOS GUI search, Delete confirmation and the unsaved-changes dialog were driven during the 2026-12-26 UX audit with an Accessibility helper (REPORT.md §4.11; evidence/ux-audit/); sync is explicit (no background timer); spec §6 now defines outbox-republish-on-next-sync as the intended retry model (B14, no timed in-sync retries); the Android editor has a draft-safe Sync action (B17); search includes tags (B16); identity import warns before replacing the identity when local notes or pending outbox entries exist and does not re-wrap old outbox wraps (B15); a newer edit winning over a tombstone is detected and reported in the sync summary (`· restored by newer edit: …`, B18).
