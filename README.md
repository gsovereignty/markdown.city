# Markdown City

Local-first markdown notes for **Android** (Kotlin + Jetpack Compose, SQLite), **macOS** (Swift + SwiftUI, SQLite), **iOS** (Swift + SwiftUI, SQLite) and **Web** (installable React + TypeScript PWA at https://markdown.city/), synced between devices as **encrypted Nostr CRUD events** (NIP-44 v2 inside NIP-59 gift wraps): **Note Operations**, **Note Summary Sidecars** and **Device Roster Records** over the same encrypted path (wire ids `mc1`, `mc2`, `mc3`; terminology in [docs/AGENT_TOOLING_SPEC.md](docs/AGENT_TOOLING_SPEC.md) §2.1).

One person, two devices, one shared identity keypair: generate on first run, export/import `nsec` in Settings, and every note operation is encrypted end-to-end before it reaches a relay.

## Deliverables (absolute paths)

| Deliverable | Path | Details |
|---|---|---|
| Android release APK | `/Volumes/SSD/git/markdown.city/dist/android/markdown-city-release.apk` | **Issue plan rebuild (2027-01-01):** 19,925,890 bytes; SHA-256 `4b92decfa3e6576f77fa97e6f305c800051cc2917c0ac79a7db10cd8958fc735`; versionName 0.2.0 (versionCode 20000); embedded git commit `f3606ea2a69191e8f5b3345305881e6ecd1391c7`; signed with APK Signature Scheme v2; package `city.markdown`; minSdk 26; targetSdk 36 |
| macOS app bundle | `/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app` | **Issue plan rebuild (2027-01-01):** binary 5,948,064 bytes; SHA-256 `742ffdd6b9ec1e417673b111d886261f837cf6a8ff4fd5e83dfb23ea48141b8f`; embedded git commit `f3606ea2a69191e8f5b3345305881e6ecd1391c7`; ad-hoc signed (`codesign --verify --deep --strict` valid); bundle id `city.markdown.MarkdownCity`; macOS 13+; includes `--cli agent-write` Writer |
| macOS DMG | `/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.dmg` | **Issue plan rebuild (2027-01-01):** 3,673,931 bytes; SHA-256 `ae3da69c79ca068413c58e3d0d4e1e1d20acb1b0fba3580ad7de3945b96888d6`; `hdiutil verify` valid |
| iOS Simulator app bundle | `/Volumes/SSD/git/markdown.city/dist/ios/MarkdownCity.app` | **Follow-up rebuild (2027-01-01, from `./scripts/test-ios.sh`):** unsigned Debug simulator build (`CODE_SIGNING_ALLOWED=NO`), 11 MB; main executable SHA-256 `3c3cea9f3b8a3d75b917bf53749e05b3b39d591704e2c5ea659fa147ec83db43`, `MarkdownCity.debug.dylib` SHA-256 `202cac42b25e7041d8204bc72e0ca2584465986f201ce9f2525cabadebacfd51` (embedded git commit `f3606ea2a69191e8f5b3345305881e6ecd1391c7`); bundle id `city.markdown.ios`; display name "Markdown City"; iOS 17.0+ universal iPhone/iPad; `NSCameraUsageDescription` present. A signed Debug device build (Team `VK6NTMV4U5`) was built and installed on Gareth's iPhone on 2026-12-29 for the previous feature build; archive/IPA/App Store signing not done. The macOS app/DMG and Android release APK rows above remain the earlier issue-plan rebuilds and were not rebuilt in the follow-up pass |
| Web app (GitHub Pages) | `https://markdown.city/` | **Published 2027-01-01:** production PWA built from `web/` at commit `e5a9f65` by the CI `pages` job; GitHub Pages source is GitHub Actions with custom domain `markdown.city` (Let's Encrypt certificate covers `markdown.city` + `www.markdown.city`, HTTPS enforced; HTTP and `www` 301 to the apex). Verification in `REPORT.md` §11 |
| Normative wire spec | `/Volumes/SSD/git/markdown.city/docs/SYNC_SPEC.md` | event kinds, tags, ciphertext format, conflict order, relay protocol, visible metadata, Note Summary Sidecar / Device Roster Record dispatch |
| Client-state + gate spec | `/Volumes/SSD/git/markdown.city/docs/CLIENT_STATE_SPEC.md` | Device Roster Record canonical JSON, validation, merge, build metadata, publish cadence, readiness/caught-up gate, repair migration, UI ids |
| Note Summary Sidecar spec | `/Volumes/SSD/git/markdown.city/docs/MC2_SIDECAR_SPEC.md` | Note Summary Sidecar content/merge and computed Device Roster Record sharing gate (§7.1); legacy filename |
| Agent tooling spec | `/Volumes/SSD/git/markdown.city/docs/AGENT_TOOLING_SPEC.md` | end-to-end MCP/CLI read + safe reversible write tooling, per-agent attribution, terminology §2 |
| Notes bridge spec | `/Volumes/SSD/git/markdown.city/docs/NOTES_BRIDGE_SPEC.md` | read-only notes bridge contract for agents (§11 points to the agent tooling spec) |
| Shared test vectors | `/Volumes/SSD/git/markdown.city/shared/vectors/vectors.json` | generated with reference `nostr-tools` 2.27.0 by `tools/gen-vectors.mjs` |
| Client-state vectors | `/Volumes/SSD/git/markdown.city/shared/vectors/client_state_vectors.json` | shared Device Roster Record canonical JSON, validation, merge, frontier and gate vectors for Kotlin + Swift |
| Evidence | `/Volumes/SSD/git/markdown.city/evidence/` | screenshots, DB dumps, raw relay capture and analyses; index in `evidence/README.md` |
| Verification report | `/Volumes/SSD/git/markdown.city/REPORT.md` | commands, observed outcomes, caveats |
| Decision log | `/Volumes/SSD/git/markdown.city/DECISIONS.md` | every design decision and rationale |
| Plan | `/Volumes/SSD/git/markdown.city/PLAN.md` | architecture, schema, algorithms, milestones, verification plan |

`/Users/gareth/git/markdown.city` is a symlink to `/Volumes/SSD/git/markdown.city`, so both paths resolve to the same files (project, caches, and build artifacts live on the SSD).

The QR onboarding + dynamic relay discovery work lives on branch `feature/qr-relay-discovery` in the worktree `/Volumes/SSD/git/markdown.city-worktrees/qr-relay-discovery`; its rebuilt macOS/iOS/Android artifacts are under that worktree's `dist/` with sizes/hashes and verification results in `REPORT.md` §9. On 2026-12-29 those feature builds were also copied into the main worktree's `dist/` and installed on the running devices: main macOS app (replaced and relaunched), Pixel 7a `3A021JEHN04011` (release APK installed and launched; offline emulator `emulator-5554` skipped) and Gareth's iPhone (signed Debug device build installed and launched). The main worktree's `dist/` artifacts in the table above were then rebuilt from the Device Roster Record / readiness gate change (2026-12-29) with `scripts/build-android-apk.sh`, `scripts/build-macos-app.sh`, `scripts/package-macos-dmg.sh` and `scripts/test-ios.sh`, and again on 2027-01-01 for the descriptive-terminology UI/error label update, then for the agent tooling History/Agents UI update, then after the forgotten-agent gate exclusion, e-ink superseded marker and Forget accessibility label changes, and finally for the Markdown City issue plan (MC-1–MC-9) with `scripts/build-android-apk.sh`, `scripts/build-macos-app.sh`, `scripts/package-macos-dmg.sh` and `scripts/build-ios-app.sh`; the feature worktree keeps its own builds. `dist/` is git-ignored.

## Features

- **Local-first notes**: create, read, edit, delete, list, search by title/body/tags substring (leading `#` matches tags; Unicode case-insensitive, spec §8); live-styled Markdown editing (in-place heading/bold/italic/inline-code/checkbox styling while raw Markdown markers stay visible and editable; fenced code stays plain) plus a Reading mode (headings, lists/☐-☑ checkboxes, code fences, quotes, rules, tables, bold/italic/code/strikethrough); existing notes default to Edit mode (per-device `ui_open_notes_in_edit` setting, new notes always Edit); editors open at the top with the caret/selection at the start and wrapped heading lines keep non-overlapping line height; persistent saved/unsaved editor chip and Save button state (`Unsaved changes` / `Saved ✓ · queued for sync` / `Saved ✓ · synced`); new notes are unsaved in-memory drafts—blank new drafts are never persisted (leaving one creates no note or tombstone) and an existing note cannot be saved empty; **Inbox** quick-append from the list/toolbar next to Sync and `+` appends plain text (no checkbox) to the newest note titled/tagged `inbox` or creates `# inbox`; Android edit mode shows only the keyboard and full-screen auto-focused edit box (cursor kept visible) while Reading mode keeps the full chrome; note titles are derived from the markdown heading, tags, created/updated timestamps; per-note saved-version history (newest-first list, markdown preview, restore as a new edit) on macOS, Android and iOS; SQLite persistence across restarts; fully usable offline.
- **Shared identity + QR pairing**: secp256k1 keypair generated on first run; Settings shows npub, reveals/copies `nsec`, imports `nsec1…` or 64-char hex, and offers **Show pairing QR** / **Scan pairing QR**. The QR payload is `markdowncity://pair/v1?nsec=…&relay=…` (up to 10 relay hints) with an explicit secret-key warning; scanning uses AVFoundation (macOS/iOS) or CameraX + ZXing (Android), and the import field also accepts a pasted pairing payload. Importing a QR applies the identity and relay hints, keeps the local-notes/pending replacement warning, and triggers a sync to pull shared notes. The pairing payload parser also accepts raw nsec/hex, `nostr:nsec…` and bare `nsec=…&relay=…` query payloads.
- **Encrypted Nostr CRUD**: each Note Operation is an inner operation object (`put`/`delete`) in an unsigned rumor (kind 30078, tags `[["d","note:<uuid>"],["v","mc1"]]`) → seal (kind 13, pubkey = identity pubkey, signed by the identity key, NIP-44 v2 to self) → wrap (kind 1059, fresh ephemeral key, randomized `created_at`, single tag `["p", identity_pub]`, NIP-44 v2 ciphertext). Only the wrap and public NIP-65 relay-list metadata (kind 10002, no note content) are published.
- **Conflict rule**: per note id, the operation with greatest `(ts, rank, device, op_id)` wins (`ts` in ms; rank delete=1 > put=0). Order-independent, idempotent, deterministic; tombstones are permanent. Full schema in `docs/SYNC_SPEC.md`.
- **Relays (inbox/outbox + dynamic discovery)**: defaults are 10 multi-round-tested public relays — `wss://nostr.middling.mydns.jp`, `wss://relay.ditto.pub`, `wss://relay.coinos.io`, `wss://nostr.data.haus`, `wss://relay.satlantis.io`, `wss://relay.ru.ac.th`, `wss://relay.carlismo.mx`, `wss://nostr.hifish.org`, `wss://relay.grunq.com`, `wss://relay.notoshi.win` (selection in `evidence/relays/SELECTION.md`); editable in all apps as one entry per line with optional NIP-65 roles (`URL` = both, `URL read` = inbox, `URL write` = outbox; at least one write relay required). Pending wraps and signed NIP-65 kind-10002 relay-list metadata publish to write/outbox relays; wraps and kind-10002 fetch from all configured entries; the newest valid kind-10002 is adopted across devices unless a newer local edit (including QR hints or discovery replacements) is dirty and wins; pending metadata retries across syncs. Relay reliability uses persisted health hysteresis (only counted when a healthy quorum exists; >=3 failures spanning >=1h before a relay is eligible), then queries healthy peers for NIP-66 kind-30166 events (`#N=59`), requires a verified fresh public clearnet `wss://` relay with `N` tags 59+1, no positive `R` restriction, >=2 distinct monitors, live-probes both the old relay and the candidate, replaces at most one relay per sync while preserving its roles, and keeps the old relay when no verified candidate is available (1h cooldown). Each sync dedupes by event id, keeps unacknowledged wraps pending and republishes the identical signed wrap on the next sync (spec §6), reports per-relay status and any replaced relay, and degrades gracefully when a relay fails.
- **Sync**: explicit Sync in the macOS/iOS toolbar, Android note list/editor (draft-safe), drawer/list, Sync details/Retry, and `--cli sync`; plus configurable foreground **auto-sync when closing an edited note** (`ui_auto_sync_on_close`, default on, local per-device setting; triggers after that open session created a local op, suppressed for Discard, deferred while a sync is running). No periodic/background timer; sync runs off the UI thread and never blocks local edits. Standard sync controls animate while syncing; e-ink shows a static `Syncing…` state. Edits saved during a sync stay queued and publish on the next sync (status explains this). iOS opens notes in Edit by default like macOS/Android, with the same markdown blocks/GFM tables, tags, dirty guard, note history viewer, settings and sync-details screens as macOS.
- **Device Roster Record + readiness gate**: each device publishes an encrypted **Device Roster Record** (wire id `mc3`; platform, build version/version code/full git commit/build type, capabilities, monotonically increasing `seq`, last synced time and per-author operation frontier) after a successful sync when first published, build/capabilities changed, its own frontier advanced or >24h heartbeat, never after a failed sync. Settings shows a **Devices** roster (standard and e-ink Android, macOS, iOS) with each known device's short id, platform, app version + short git hash, capabilities, last synced time and stale/caught-up/blocked indicators plus a **Forget device** action (local exclusion; own device cannot be forgotten). The **Note Summary Sidecar** sharing toggle (`share_meta`, default off) is gated by the computed readiness rule: every known non-forgotten device must have a valid record, the required capability (`mc2`, Note Summary Sidecar support) and a frontier caught up to the account frontier, evaluated after a fresh sync; otherwise blockers are listed and Note Summary Sidecar publishing re-checks the gate and refuses to publish. Unknown-`v` wraps are deferred (not marked processed) and a one-time `client_state_rescan_v1` migration recovers Device Roster Record wraps skipped by older builds. Spec: `docs/CLIENT_STATE_SPEC.md`.
- **Web app (installable PWA)**: static React + TypeScript PWA in `web/` with local-first IndexedDB storage in a dedicated Worker, encrypted Nostr sync (same Note Operations/sidecars/Device Roster Record wire format as native), Markdown reading/editing, history, QR sign-in/account sharing, passphrase vault, encrypted backup, themes, offline shell and install prompt, under a strict CSP. Published at https://markdown.city/; its public reader at `#/a/<naddr>` and `#/e/<nevent>` presents a reading-room article plate, a collapsed `About this document` colophon, and a `What is Markdown City?` dialog while staying identity-free, Worker-free, and IndexedDB-free. See `web/README.md` for its architecture, security model and limitations.

## Repository layout

```
docs/SYNC_SPEC.md          normative wire format (Note Operations, Note Summary Sidecars, Device Roster Record dispatch)
docs/CLIENT_STATE_SPEC.md  normative Device Roster Record, readiness/caught-up gate, UI ids
docs/MC2_SIDECAR_SPEC.md   normative Note Summary Sidecar format and sharing gate (legacy filename)
docs/NOTES_BRIDGE_SPEC.md  read-only notes bridge contract for agents
docs/AGENT_TOOLING_SPEC.md  end-to-end read + safe write MCP/CLI tooling spec, agent attribution, terminology
PLAN.md, DECISIONS.md      architecture, plan, decisions
shared/vectors/vectors.json  shared vectors for Kotlin + Swift (NIP-44 v2, event ids, Schnorr, padding, op order, wrap_reference)
shared/vectors/client_state_vectors.json  shared Device Roster Record vectors (canonical JSON, validation, frontier, readiness, gate, merge)
tools/gen-vectors.mjs      regenerates vectors with nostr-tools 2.27.0
relay/relay.js             minimal local NIP-01 relay with raw frame capture
relay/capture/             raw relay JSONL captures (relay-events*.jsonl, ux-audit-20261226.jsonl, ux-followup-20261226.jsonl, ios-e2e.jsonl)
android/                   Kotlin + Compose app (core + UI + JVM tests + instrumentation tests)
macos/                     SwiftPM package: MarkdownCityCore (shared Apple core: crypto/store/sync/AppModel/parser) + MarkdownCity (macOS SwiftUI app + CLI); vendored libsecp256k1 C target
ios/                       Hand-authored Xcode project + SwiftUI iOS 17+ app (target MarkdownCityApp, scheme MarkdownCity) + XCUITests
web/                       static React + TypeScript PWA (GitHub Pages source; https://markdown.city/)
.github/workflows/ci.yml   CI: Android tests/APK, Apple tests/app/DMG only when Apple-relevant paths change (always on v* tags/manual dispatch), web tests/build/audit; pages deploy on main; tagged release
scripts/                   build-macos-app.sh, build-android-apk.sh, test-android.sh, adb_ui.py, build-ios-app.sh, test-ios.sh, e2e-ios-local-relay.sh, e2e-agent-tooling-local-relay.sh
dist/android/              markdown-city-release.apk + apk-signature.txt
dist/macos/                MarkdownCity.app
dist/ios/                  MarkdownCity.app (unsigned iOS Simulator Debug build)
evidence/                  iOS evidence under evidence/ios/ (screenshots, E2E capture/analysis, logs); base platform evidence in the main workspace
```

## Build, test, run

### macOS

Requirements: macOS 13+, Xcode command-line tools (Swift 6.x tested), system `libsqlite3`. libsecp256k1 **0.6.0** is vendored under `macos/Sources/CSecp256k1/vendor` (MIT, pinned tarball SHA-256 + `PIN.md`) and compiled as the SwiftPM C target `CSecp256k1`; no Homebrew `secp256k1` library, `/opt/homebrew` paths or `unsafeFlags` are used.

```bash
cd /Volumes/SSD/git/markdown.city
# unit tests (95 shared Swift tests: vectors, wrap reference, crypto, conflict, leak canary, identity import/export, relay validation/roles, QR encode/parse/renderer/import, NIP-65/NIP-66 discovery and health hysteresis, tag search, resurrection reporting, identity parsing, AppModel state incl. agent history/roster/deleted-note/resurrect, MarkdownBlock parser/table/title, note history, agent write/roster/gate operations, Device Roster Record canonical JSON/validation/merge, publish cadence, readiness/caught-up/stale/forgotten gate, Note Summary Sidecar revalidation and repair migration)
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
$CLI --cli set-relays --spec $'wss://relay.one.example read\nwss://relay.two.example write'
$CLI --cli relays
$CLI --cli relay-entries
$CLI --cli pair-qr            # {"payload":"markdowncity://pair/v1?nsec=…&relay=…",…}
$CLI --cli import-qr --payload 'markdowncity://pair/v1?nsec=…&relay=…'
$CLI --cli stats
```

Commands: `create update delete list get search sync identity import-identity pair-qr import-qr set-relays relays relay-entries dump-outbox ingest stats`. Build metadata (`MC_GIT_COMMIT` or `git rev-parse HEAD`, falling back to `unknown`) is embedded at build time and reported in the device's Device Roster Record (wire id `mc3`); local builds work without git. `set-relays --relays a,b` sets both-roles URLs; `set-relays --spec` parses role lines. `sync` JSON also includes `replaced_relays: [{old,new}]` when NIP-66 discovery replaced a relay. Option order is `--cli <command> [--db path] [options]`.

### Notes bridge (agent consumption)

Bridge that exposes the macOS app's live SQLite notes to agent harnesses (MiniMax Code/mcode, Claude Code, Codex, Cursor, shell scripts) with compact summaries and snippets plus safe, reversible, attributed writes. Full contracts: `docs/NOTES_BRIDGE_SPEC.md` (read) and `docs/AGENT_TOOLING_SPEC.md` (read additions, write tooling, attribution, harness setup, Swift Writer protocol). Python 3 standard library only; all reads open the DB `mode=ro` + `query_only=ON` per call, so it is safe while the GUI is open (WAL). Only the Swift Writer mutates the DB inside the app's core transaction/outbox; the bridge never opens SQLite read-write, never touches the identity key, and never syncs automatically.

```bash
MDC="python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py"
$MDC status                                  # db path, live count, schema version, freshness
$MDC search --query "project idea" --tag todo --limit 20
$MDC get --id <note-uuid>                   # full markdown body + revision (CAS token)
$MDC history --id <note-uuid> --limit 20    # puts/deletes, actors, superseded/current
$MDC recent --limit 5
$MDC tags
python3 -m unittest discover -s tools/notes-bridge -p 'test_*.py' -v
```

Agent profiles and write commands (shell workflow in `AGENTS.md`; `MDC_WRITE_MODE` defaults to `off`; `append` exposes create/append/restore/undo, `full` adds preview/apply update/delete and resurrect):

```bash
$MDC agent init --name mcode [--display-name "MiniMax Code"]
$MDC agent list
$MDC agent show --name mcode
export MDC_WRITE_MODE=append MDC_AGENT_PROFILE=mcode \
       MDC_WRITER_PATH=/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity
$MDC create --title "Groceries" --body $'# List\n\n- milk' --tags todo
$MDC append --id <note-uuid> --expected-op-id <revision> --text "- eggs"
$MDC preview-update --id <note-uuid> --expected-op-id <revision> --title "New title"   # full mode
$MDC apply-update --change-token <mdt1-token> --id <note-uuid> --expected-op-id <revision> --title "New title"
$MDC preview-delete --id <note-uuid> --expected-op-id <revision>
$MDC apply-delete --change-token <mdt1-token> --id <note-uuid> --expected-op-id <revision>
$MDC restore --id <note-uuid> --version-op-id <put-op-id> --expected-op-id <revision>
$MDC resurrect --id <note-uuid> --version-op-id <put-op-id> --expected-op-id <delete-revision>
$MDC undo --undo-token <mdu1-token>
```

MCP stdio server (read server: `search_notes`, `get_note`, `list_recent`, `list_tags`, `notes_status`, `get_note_history`, all read-only; write tools appear only with `MDC_WRITE_MODE` = `append`/`full` and an agent profile):

```bash
# generic local stdio server command
python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py mcp
# mcode: ~/.minimax/mcp.json registers separate entries
#   markdown-city-notes (read-only) and
#   markdown-city-notes-write (MDC_WRITE_MODE=append, MDC_AGENT_PROFILE=mcode, MDC_WRITER_PATH=...)
# Claude Code (write server):
claude mcp add --scope user markdown-city-notes-write -e MDC_WRITE_MODE=append -e MDC_AGENT_PROFILE=mcode -e MDC_WRITER_PATH=<writer> -- python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py mcp
```

Each accepted write is exactly one Note Operation attributed to the profile's Agent Device ID, atomically stored with its encrypted outbox wrap by `MarkdownCity --cli agent-write --db <path>`, plus a queued Device Roster Record with capabilities `["agent","agent-name-<slug>","agent-write-1","client-state-1","mc1","mc2"]`. The apps show `<agent_name> (agent)` in History (all puts and deletes, superseded/current markers, diff toggle, restore/resurrect, deleted-note history) and under Devices → Agents, and exclude agent devices from the Note Summary Sidecar readiness gate. Local-only audit files live in `~/Library/Application Support/MarkdownCity/agent-tooling/` (`agents.json`, `writes.jsonl`).

Options/env: global `--db PATH` (before the subcommand) > `MDC_DB_PATH` > default DB; `--pretty`; `--tooling-dir PATH`; `--writer PATH`; `--agent-profile NAME`; `MDC_MAX_BODY_CHARS` (default 200000, 1000..5000000) caps `get_note` bodies with `body_truncated`; `MDC_MAX_WRITE_BODY_BYTES`; `MDC_WRITE_TAG`/`MDC_WRITE_NOTE_IDS` scope allowlists; `MDC_WRITER_TIMEOUT_MS`; `MDC_HARNESS`/`MDC_AGENT_MODEL` journal metadata; `MDC_DEBUG=1` stderr diagnostics. Output is compact JSON on stdout (or MCP tool text); errors are `{"error":{"code","message","details"?}}` on stderr (exit 1 domain, 2 usage/`invalid_arguments`, 3 `conflict`/`undo_conflict`).

### Agent tooling local-relay E2E

`./scripts/e2e-agent-tooling-local-relay.sh` builds the Swift Writer, starts a local relay capture, initializes `mcode`/`claude-code` agent profiles, has the Writer create/update/delete/resurrect notes, syncs the host and a second Swift peer, checks bridge history labels and deleted-note envelopes, runs the Android `AgentToolingUiTest`/`AgentRelayE2ETest` instrumentation suites on a booted emulator, re-syncs both human peers, and runs the iOS `AgentToolingUITests` XCUITest. Evidence is written under `evidence/agent-tooling/e2e/` (`prep-summary.json`, numbered host/peer/bridge JSON, `host-db.sqlite`, `relay-capture.jsonl`, `relay.log`, `22-android-e2e.log`, `25-ios-ui-xcodebuild.log`).

### iOS

Requirements: macOS with Xcode 26.5 (iOS 26.5 SDK tested; deployment target iOS 17.0), iPhone 17 Simulator, no XcodeGen/Tuist (project is checked in). Node + `ws`/`nostr-tools` are needed only for the local-relay E2E (`relay/node_modules` symlinks to `/Volumes/SSD/tools/nostr-ref/node_modules`; `scripts/e2e-ios-local-relay.sh` creates the link if missing).

```bash
cd /Volumes/SSD/git/markdown.city-worktrees/ios-app
# shared core tests on iOS Simulator (package scheme; separate DerivedData avoids the CLI product name)
(cd macos && xcodebuild test -scheme MarkdownCity-Package -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /Volumes/SSD/DerivedData/markdown-city-ios-package)
# app-project tests: 95 shared unit tests (incl. Device Roster Record / gate and agent write/roster/gate) + XCUITest UI flows incl. QR sheet/relay roles and agent History/Agents/Forget label retention (local-relay E2E test skips unless ws://127.0.0.1:7777 is up)
xcodebuild test -project ios/MarkdownCity.xcodeproj -scheme MarkdownCity -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /Volumes/SSD/DerivedData/markdown-city-ios
# build unsigned Simulator app -> dist/ios/MarkdownCity.app
./scripts/build-ios-app.sh
# helper: package tests + app unit tests + build (RUN_UI_TESTS=1 adds UI flows)
./scripts/test-ios.sh
# install and launch on a booted simulator
xcrun simctl boot "iPhone 17" 2>/dev/null || true
xcrun simctl install booted dist/ios/MarkdownCity.app
xcrun simctl launch booted city.markdown.ios
# DB is inside the app sandbox: <container>/Library/Application Support/MarkdownCity/markdowncity.sqlite
xcrun simctl get_app_container booted city.markdown.ios data
# full local-relay E2E (host CLI + iOS XCUITest + convergence + capture analysis/decryption)
./scripts/e2e-ios-local-relay.sh
```

Notes: the app target's blueprint name is `MarkdownCityApp` (to avoid a `TEST_TARGET_NAME` collision with the SwiftPM executable product `MarkdownCity` when both share DerivedData); the scheme is still `MarkdownCity`, the product is `MarkdownCity.app`, bundle id `city.markdown.ios`, display name "Markdown City". The app links the shared `MarkdownCityCore` package product from `../macos`. `Info-Debug.plist` adds `NSAppTransportSecurity/NSAllowsLocalNetworking=true` only for `ws://127.0.0.1:7777` local-relay tests; Release `Info.plist` has no ATS exception. The DB path is `<sandbox>/Library/Application Support/MarkdownCity/markdowncity.sqlite` (`MC_DB_PATH` overrides; DEBUG `--ui-testing-reset` starts clean for UI tests). The simulator shares the host loopback, so the local relay is `ws://127.0.0.1:7777` (not `10.0.2.2`). XCUITest evidence (including QR/relay-role screenshots from the local run) is under `evidence/ios/`.

### Android

Requirements: JDK 17 (`/Applications/Android Studio.app/Contents/jbr/Contents/Home`), Android SDK at `/Volumes/SSD/Android/sdk` (platform 36, build-tools 36.0.0, emulator + AVD `mc_api34` in `/Volumes/SSD/.android/avd`), `GRADLE_USER_HOME=/Volumes/SSD/.gradle`.

```bash
cd /Volumes/SSD/git/markdown.city
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export ANDROID_HOME=/Volumes/SSD/Android/sdk
export ANDROID_AVD_HOME=/Volumes/SSD/.android/avd
export GRADLE_USER_HOME=/Volumes/SSD/.gradle

# JVM unit tests (95 tests: shared vectors, wrap reference, leak canary, conflict, relay client, relay validation/roles, QR encode/parse/import, NIP-65/NIP-66 discovery and health hysteresis, tag search/resurrection, markdown/table/title/e-ink rendering, Note History/diff builder, Device Roster Record canonical JSON/validation/merge, agent gate exclusion, publish cadence, readiness/caught-up/stale/forgotten gate, Note Summary Sidecar revalidation and repair migration)
./scripts/test-android.sh
# instrumentation tests (17 tests: SQLite/search/conflict/leak/migration/relay sync, Device Roster Record gate/forget/publish revalidation, standard + e-ink Devices roster and agent History/Agents Compose UI, and the Writer-driven agent-tooling local-relay E2E; needs the emulator booted and local relay on port 7777 — emulator uses ws://10.0.2.2:7777)
(cd android && ./gradlew connectedDebugAndroidTest --console=plain)
# build signed release APK (embeds full git commit; falls back to unknown without git)
./scripts/build-android-apk.sh
# install + launch
/Volumes/SSD/Android/sdk/platform-tools/adb install -r dist/android/markdown-city-release.apk
/Volumes/SSD/Android/sdk/platform-tools/adb shell am start -n city.markdown/.MainActivity
```

Release signing uses `android/keystore/markdowncity-release.jks` (alias `markdowncity`); passwords default to `markdowncity` for this throwaway dev keystore and can be overridden with `MC_KEYSTORE_PASSWORD` / `MC_KEY_PASSWORD`. The manifest sets `usesCleartextTraffic="true"` only to reach the local `ws://` relay during tests; public default relays are `wss://`. The app DB is `/data/data/city.markdown/databases/markdowncity.sqlite`.

UI automation helper (used for evidence): `python3 scripts/adb_ui.py dump|tap|tapxy|type|key|wait|screenshot ...`.

### Web app

Requires Node.js 22.12+ and npm; run from `web/` (full details in [web/README.md](web/README.md)):

```bash
cd web
npm ci
npm run dev            # Vite dev server at http://127.0.0.1:5173/
npm run build          # typecheck + production PWA in web/dist/
npm run check:dist     # static/CSP/bundle/source audit
npm test               # Vitest unit/vector/model/store/sync/security tests
npm run test:e2e:install && npm run build:e2e && npx playwright test  # Chromium/Firefox/WebKit E2E against local relay
```

GitHub Pages deployment is automatic: pushes to `main` (and manual `workflow_dispatch`) run the `web` job's typecheck/tests/E2E/`check:dist`, upload `web/dist` as the Pages artifact, and the `pages` job deploys it to https://markdown.city/. PRs and tag pushes never deploy. The custom domain `markdown.city` and Enforce HTTPS are configured in repository Pages settings with GitHub Actions as the source (for Actions deployments GitHub ignores `CNAME` files, so none is committed).

### Local relay and capture

```bash
# requires Node + ws/nostr-tools (relay/node_modules symlinks to /Volumes/SSD/tools/nostr-ref/node_modules)
node relay/relay.js --port 7777 --capture /Volumes/SSD/git/markdown.city/relay/capture/relay-events.jsonl
# from the Android emulator, the host relay is ws://10.0.2.2:7777; from macOS CLI/GUI and the iOS Simulator it is ws://127.0.0.1:7777
```

The relay validates event ids/signatures, serves `EVENT/REQ/EOSE/CLOSE/OK`, and appends every client frame and stored event as a JSONL record for analysis.

### Shared test vectors

```bash
# tools/node_modules -> /Volumes/SSD/tools/nostr-ref/node_modules (nostr-tools 2.27.0)
cd /Volumes/SSD/git/markdown.city/tools && node gen-vectors.mjs
```

Vectors cover deterministic keys/nsec/npub, NIP-44 v2 conversation keys and message keys, padding table (31 sizes), ChaCha20 keystreams, 16 NIP-44 encrypt vectors (including long and self-encrypted), event ids, BIP-340 Schnorr with zero aux, operation ordering, and a complete deterministic `wrap_reference` (rumor/seal/wrap exact ids, ciphertexts, signatures). The generator also sanity-checks the reference wrap by decrypting it and by calling `nostr-tools` `nip59.unwrapEvent`. `shared/vectors/client_state_vectors.json` holds shared Device Roster Record canonical JSON, validation, merge, frontier and gate vectors consumed by both Kotlin and Swift tests.

### Capture analysis / verification scripts

```bash
python3 evidence/relay/analyze_capture.py          # canary scan + ciphertext-only assertions -> evidence/relay/capture-analysis.txt
node evidence/relay/decrypt_capture.mjs            # reference decryption of captured wraps -> evidence/relay/decrypted-capture.txt
node evidence/relay/probe_relays.mjs               # public relay reachability probe -> evidence/relay/relay-probe.txt
node evidence/relay/verify_public_noslol.mjs       # direct nos.lol fetch + reference verify/decrypt -> evidence/relay/public-relay-noslol-verify.txt

# iOS local-relay E2E evidence (scripts/e2e-ios-local-relay.sh runs all of these and writes evidence/ios/)
python3 evidence/ios/analyze_capture.py relay/capture/ios-e2e.jsonl 1be23a5b440101cd09ca3a06241ce73900640843376bd5d5fa92cce73d3078b9
node evidence/ios/decrypt_capture.mjs relay/capture/ios-e2e.jsonl nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0 evidence/ios/decrypted-capture.txt evidence/ios/e2e/decrypted-ops.json
python3 evidence/ios/verify_e2e.py  # see scripts/e2e-ios-local-relay.sh for the nine state paths

# relay selection probe (from tools/; requires ws + nostr-tools via tools/node_modules)
cd tools && node relay-probe.mjs --candidates ../evidence/relays/candidates-all.json --out ../evidence/relays/round2.json --label round2 --timeout 12000 --concurrency 8
node relay-probe.mjs --candidates ../evidence/relays/candidates-28.json --out ../evidence/relays/round4.json --label round4 --timeout 10000 --concurrency 7
node relay-probe.mjs --candidates ../evidence/relays/candidates-28.json --out ../evidence/relays/round5-okhttp-ua.json --label round5-okhttp-ua --timeout 10000 --concurrency 7 --ua okhttp/4.12.0
node relay-persistence-check.mjs ../evidence/relays candidates-28.json --out ../evidence/relays/persistence-check.json
node relay-burst-test.mjs $(node -e 'console.log(require("../evidence/relays/selection.json").selected.map(s=>s.url).join(" "))') --out ../evidence/relays/burst-test.json
node verify-relay-redundancy.mjs --nsec-file ../evidence/android/nsec-dump.txt --wrap-id <id> --note-id <id> --relays <comma-separated> --out ../evidence/relays/redundancy/verify.json
```

## Using the apps

1. **First run** generates an identity keypair locally and stores it in the local SQLite settings table. Open **Settings** to see the npub; **Reveal** shows the nsec, **Copy** copies it, and the import field accepts `nsec1…`, hex, or a pasted pairing payload.
2. **Pair devices**: on device A open **Show pairing QR** (the code embeds the secret key and relay hints and carries an explicit warning) and scan it on device B with **Scan pairing QR**; devices without a camera can paste the pairing payload into the import field, or use `MarkdownCity --cli pair-qr` / `--cli import-qr --payload …` (or `--cli import-identity --key <nsec>`). QR import also imports relay hints, warns before replacing an identity over local notes/pending changes, and syncs shared notes. All devices now share one identity and can decrypt each other's wraps.
3. **Relays**: Settings lists relays one per line with optional `read`/`write` roles; save to apply (at least one write relay). Defaults are the 10 relays listed under Features (all `wss://`, tested in `evidence/relays/SELECTION.md`). The list is shared across devices as a signed NIP-65 kind-10002 event; confirmed-unusable relays can be replaced through NIP-66 kind-30166 discovery under the conservative safeguards in the Features section.
4. **Notes**: New note opens an unsaved in-memory draft; pressing Save creates the note with one op (the stored title is derived from the markdown heading for compatibility). Blank new drafts cannot be saved and leaving one creates no note or tombstone; an existing note cannot be saved with an empty body and no tags. Editing tags/body and pressing Save emits an update op; Delete creates a tombstone. Reading mode renders markdown on all three apps; editing is live-styled and existing notes open in Edit by default (Settings → Open notes in Edit mode opts out; new notes always open Edit). The **Inbox** button (next to Sync and `+`; Android e-ink footer: Sync, Inbox, + New note, Deleted) appends plain text without a checkbox to the newest note titled or tagged `inbox`, creating `# inbox` when none exists.
5. **Sync**: tap Sync (or close an edited note with `Sync when closing edited note` enabled). The app publishes pending outbox wraps, fetches all kind-1059 events addressed to the identity pubkey, decrypts/validates each (wrap sig/id → seal sig/id/kind/tags/identity pubkey → rumor id/kind/tags/op validation), inserts new ops and valid Device Roster Records without touching notes, recomputes notes, and shows per-relay status (published/fetched/applied/pending + per-relay lines). A successful sync may publish the device's own Device Roster Record per the cadence rules (never after a failed sync); pending Note Summary Sidecar wraps are skipped while sharing is off or the readiness gate is blocked. Edits saved while sync is in flight are queued for the next sync (the completion summary reports them).
6. **Devices and Note Summary Sidecar sharing**: Settings → **Devices** lists every known device with version + short git hash, capabilities, last synced time and readiness/caught-up indicators; **Forget device** excludes a stale or retired device locally (the own device cannot be forgotten). **Share note metadata** (Note Summary Sidecar sharing, capability `mc2`) stays off by default and can only be enabled when a fresh sync shows every known non-forgotten device is ready and caught up; blockers name each failing device and reason (`missing record`, `old capability`, `not caught up`, `stale`).

## Wire format summary (normative: `docs/SYNC_SPEC.md`)

- **Rumor** (never published, unsigned): kind 30078, `pubkey` = identity pubkey, `created_at` = floor(op_ts/1000). For Note Operations (wire v-tag `mc1`): tags `[["d","note:<note-id>"],["v","mc1"]]`, content = compact operation JSON; id = SHA-256 of NIP-01 serialization.
- **Note Summary Sidecar rumor** (wire v-tag `mc2`, when sharing is enabled and the readiness gate passes): same kind 30078 and tag shape (`d` = sidecar/note id, `v` = `mc2`), content = compact Note Summary Sidecar JSON; detail in `docs/MC2_SIDECAR_SPEC.md`; stored outside notes/ops.
- **Device Roster rumor** (Device Roster Record, wire v-tag `mc3`, never plaintext on relays): kind 30078, `pubkey` = identity pubkey, tags exactly `[["d","client:<device-id>"],["v","mc3"]]`, content = canonical compact Device Roster Record JSON (`v`, `device`, `platform`, `build{version_name,version_code,git_commit,build_type}`, sorted unique `capabilities`, `seq`, `updated_at`, `last_synced_at`, `frontier{ops{<author>{count,latest_key:[ts,rank,device,op_id]}}}`), stored in the dedicated `client_states` table and merged by highest `seq`/`updated_at`/device/rumor id; detail in `docs/CLIENT_STATE_SPEC.md`. Unknown-`v` wraps return `.unsupported` (not marked processed, retried next sync), and the one-time `client_state_rescan_v1` migration clears `processed_events` once so previously skipped Device Roster Record wraps are ingested.
- **Seal** (encrypted inside wrap): kind 13, `pubkey` = identity pubkey (NIP-59), `created_at` randomized in the last 48h, tags `[]`, content = NIP-44 v2(rumor JSON, conversation key identity_priv × identity_pub), signed by identity key.
- **Wrap** (the only published event): kind 1059, fresh ephemeral `pubkey`, `created_at` randomized in the last 48h, tags `[["p", identity_pub]]`, content = NIP-44 v2(seal JSON, conversation key wrap_priv × identity_pub), signed by wrap key.
- **Operation JSON**: `v:1, op:"put"|"delete", id, title, body, tags, created_at, updated_at|deleted_at, device, op_id` in fixed field order.
- **Conflict order**: `(ts, rank, device, op_id)` descending; `ts` = updated_at or deleted_at (ms), rank delete=1 > put=0; ties broken by device then op_id. Notes projection stores the winning op; tombstone rows stay forever.
- **Relay-list metadata** (NIP-65): kind 10002 signed by the identity key, empty content, tags `["r", url]` (both roles) or `["r", url, "read"|"write"]`. This public event is the sole exception to ciphertext-only traffic and contains only relay URLs and roles (spec §6.2).
- **Visible metadata** (documented in spec §6.1): outer kind 1059, outer ephemeral pubkey, randomized outer timestamp, the single `p` tag = identity pubkey, ciphertext length, connection metadata; plus kind-10002 relay-list tags. Note ids, d-tags, titles, bodies, tags, timestamps, device id, op ids, schema version and operation type are only inside the ciphertext.

## Security and privacy notes

- No hardcoded identity secrets: the nsec is generated on first run and stored locally (see DECISIONS #10); the only secrets in the repo are the throwaway Android dev signing keystore password defaults.
- Local notes are stored in local SQLite for offline use; outbox rows store only the signed encrypted wrap; relays receive only kind-1059 NIP-44 v2 ciphertext plus optional public kind-10002 relay-list metadata (relay URLs/roles only; no note content; verified in REPORT.md and `evidence/relay/`). Device Roster Records (wire v-tag `mc3`) ride inside the same kind-1059 wrap: device id, platform, build/git hash, capabilities and frontier are never visible on relays.
- Identity and relay settings live in the app-private local SQLite database. macOS app is ad-hoc signed (not notarized).

## Caveats

See `REPORT.md` ("Caveats and unverified items") for the complete list. In short: the original defaults (`relay.damus.io`, `nos.lol`, `relay.nostr.band`) were replaced on 2026-12-26 by 10 multi-round-verified relays (`evidence/relays/SELECTION.md`); popular relays that failed from this host due to local DNS poisoning were not selected, and long-term relay uptime is not guaranteed; 12 legacy events from the pre-fix build remain on nos.lol (and one on relay.ditto.pub for the old test identity) and are rejected by the final strict NIP-59 validator; macOS GUI search, Delete confirmation and the unsaved-changes dialog were driven during the 2026-12-26 UX audit with an Accessibility helper (REPORT.md §4.11; evidence/ux-audit/); sync is manual by default plus an optional local foreground auto-sync on closing an edited note (no background/periodic timer); spec §6 now defines outbox-republish-on-next-sync as the intended retry model (B14, no timed in-sync retries); the Android editor has a draft-safe Sync action (B17); search includes tags (B16); identity import warns before replacing the identity when local notes or pending outbox entries exist and does not re-wrap old outbox wraps (B15); a newer edit winning over a tombstone is detected and reported in the sync summary (`· restored by newer edit: …`, B18).

QR/dynamic-relay caveats: camera QR scanning was verified through unit tests and simulator UI permission/denied/unavailable states, not with a physical camera; NIP-66 discovery is covered by deterministic tests with signed fake kind-30166 monitor events, and live relay replacement depends on public monitor availability. Relay-list metadata (kind 10002) is intentionally public and contains only relay URLs/roles. See REPORT.md §9 for the feature verification summary.

iOS port caveats: the v1 deliverable `/Volumes/SSD/git/markdown.city/dist/ios/MarkdownCity.app` is an unsigned **Debug Simulator** build (`CODE_SIGNING_ALLOWED=NO`); no archive/IPA/App Store/TestFlight packaging, CLI on iOS, background sync or Keychain migration was done. A signed Debug device build (Team `VK6NTMV4U5`, `NSCameraUsageDescription` present) was installed and launched on Gareth's physical iPhone on 2026-12-29, but camera QR scanning was not physically exercised and UI automation ran on the iPhone 17 simulator only (iPad layout unverified). `Info-Debug.plist` has `NSAppTransportSecurity/NSAllowsLocalNetworking=true` only for `ws://127.0.0.1` local-relay tests; Release `Info.plist` has no ATS exception. Local-relay E2E uses the committed shared test-vector identity and the local relay, not public relays; the relay caveats above are inherited.

Web app caveats: the web app is alpha; without the optional passphrase vault its identity key is stored unencrypted in browser IndexedDB, and there is no background sync, push, or NIP-07/NIP-46 signer support. GitHub Pages does not support custom response headers, so the CSP is enforced by the `index.html` meta tag and default Pages caching applies (`Cache-Control: max-age=600` observed); the service worker update prompt handles new deployments. See `web/README.md` and `REPORT.md` §11.
