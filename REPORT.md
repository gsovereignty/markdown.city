# REPORT — Markdown City (Android + macOS + iOS encrypted Nostr notes)

Date of verification: 2026-12-25 (UTC); relay-redundancy follow-up 2026-12-26 (UTC); UX audit follow-up 2026-12-26 (UTC); sync-transparency (UX item #1) follow-up 2026-12-26 (UTC); iOS port 2026-12-28. All paths are absolute on the build host.

## 1. Outcome

Both native apps are built, signed, installed/launched, and verified end-to-end against real relays and each other:

- **Android**: Kotlin + Jetpack Compose + SQLiteOpenHelper, release APK signed with a generated keystore (v2 scheme verified), minSdk 26, targetSdk 36, installed and driven on emulator `mc_api34`.
- **macOS**: Swift + SwiftUI + system SQLite, ad-hoc signed `.app`, launched with `open` and driven via System Events + screenshots.
- **Sync**: one shared identity keypair (Android-generated `nsec` exported via Settings and imported on macOS); encrypted CRUD operations (put + delete tombstone) propagate in both directions; offline concurrent edits converge deterministically to the same notes with no duplicates.
- **Relay redundancy**: 105 public relays probed; 10 reliable relays selected and set as defaults in both apps. Verified end-to-end: a note created on macOS was published to and fetched from all 10 relays; each relay alone rebuilds the note in a fresh DB; reference `nostr-tools` verifies and decrypts the identical wraps on 10/10 relays; Android fetched/applied the macOS note from 10/10 relays and published its own note to 10/10 relays (`evidence/relays/SELECTION.md`, `evidence/relays/redundancy/`).
- **Encryption**: every client-published relay event captured is kind 1059 with one `p` tag = identity pubkey, a distinct ephemeral wrap pubkey, NIP-44 v2 ciphertext, and **zero plaintext leaks** of titles/bodies/tags/note ids/op ids. Reference `nostr-tools` `nip59.unwrapEvent` decrypts all post-fix wraps offline.
- **Tests**: Swift 17/17, Android JVM unit 18/18, Android instrumentation 4/4 (post-fix runs); after the UX-audit fixes: Swift 18/18, Android JVM 23/23 (VectorTest 19 + MarkdownInlineTest 4), Android instrumentation 5/5 (§4.11); after the B14–B18 follow-up rebuild: Swift 19/19, Android JVM 24/24 (VectorTest 20 + MarkdownInlineTest 4), Android instrumentation 6/6 (§4.12); after the sync-transparency (item #1) rebuild: Swift 22/22, Android JVM 27/27 (VectorTest 20 + MarkdownInlineTest 4 + SyncTransparencyTest 3), Android instrumentation 6/6 rerun after the SyncEngine changes (§4.13).
- **One protocol defect found and fixed during verification**: the first seal design used an ephemeral seal key, which reference `nostr-tools` rejected and which did not authenticate authorship. It was changed to a NIP-59-compliant identity-signed seal (spec, both apps, tests, vectors regenerated), and all final evidence was captured after the fix. See §5.
- **UX audit (2026-12-26)**: both rebuilt apps were driven as a real user (macOS AX helper + System Events; Android uiautomator/adb) across onboarding, CRUD, search, preview, sync, settings, rotation/large font and cross-device flows. 13 issues were fixed and retested on the rebuilt apps (B1–B13: silent draft loss on both platforms, stale open note after remote delete/update, Android preview parity, Settings feedback/import-field clearing, relay URL validation, long-tag cards, Unicode search, copy npub/nsec, empty states, accessibility label, large-font title, off-screen settings status); the 5 remaining items documented at the time (B14–B18) were all closed in the follow-up pass (spec §6 retry-model amendment, identity import warning, tag search, Android editor Sync, resurrection reporting). Final DB projections converge identically across macOS and Android. See §4.11, §4.12 and `evidence/ux-audit/bugs.md` / `ux-improvements.md`.
- **Sync transparency (UX item #1, 2026-12-26)**: both apps now persist the last sync summary (`last_sync`), show `Last synced: <time>` and `N notes pending` beneath the existing one-line sync summary, list every relay in a `Sync details` sheet/dialog with status icon, publish/fetch outcome and error text, and offer Retry in the details view and the failure status; Retry republishes unchanged pending wraps under the spec §6 model. Live-verified on rebuilt apps with one unreachable relay among two, including relaunch persistence (§4.13; `evidence/ux-audit/item1/`).
- **iOS port (2026-12-28)**: a SwiftUI iOS 17+ app lives under `ios/MarkdownCity.xcodeproj` on the same shared `MarkdownCityCore` (vendored libsecp256k1 0.6.0 C target; shared `@MainActor` AppModel with injected clipboard and shared MarkdownBlock parser), packaged as the unsigned Simulator build `dist/ios/MarkdownCity.app`. Verified on the iPhone 17 simulator: macOS Swift tests 51/51, iOS package-scheme tests 51/51, app-project unit tests 51/51, four XCUITest UI-flow tests pass (including post-merge note-history preview/restore), and the local-relay E2E passes with 12 kind-1059 wraps, host/iOS create-edit-delete convergence, two tombstones, duplicate sync harmless, reverse-order offline ingest identical, offline relaunch pending + retry, reference `nostr-tools` decrypting 12/12 mc1 ops (10 put, 2 delete), and zero plaintext canaries or UUIDs outside ciphertext. See §8.

## 2. Artifacts

| Artifact | Absolute path | Size / hash / signature |
|---|---|---|
| Android release APK | `/Volumes/SSD/git/markdown.city/dist/android/markdown-city-release.apk` | **Final sync-transparency rebuild (item #1):** 17,254,078 bytes; SHA-256 `685287b831f46d6f134cf3699b3623a4e255d236b31693c0bcaa811a5f4d2790`; `apksigner`: Verifies, v2 true, signer CN=Markdown City (SHA-256 `6cf33581612f778f9c8d4c70d814c65d6a1023632322d1ec106f7f0babb12c2e`); package `city.markdown` 1.0.0, minSdk 26, targetSdk 36 |
| macOS app bundle | `/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app` | **Final sync-transparency rebuild (item #1):** binary 2,593,152 bytes SHA-256 `9704d17ac5f896f4e329ef32b48b2aebf9092beda7ea08e88b7343fb81f1be16`; `codesign --verify --deep --strict`: valid on disk / satisfies its Designated Requirement; ad-hoc signed; id `city.markdown.MarkdownCity` 1.0.0, LSMinimumSystemVersion 13.0 |
| iOS Simulator app bundle | `/Volumes/SSD/git/markdown.city-worktrees/ios-app/dist/ios/MarkdownCity.app` | **iOS port (2026-12-28):** unsigned Debug simulator build (`CODE_SIGNING_ALLOWED=NO`), 5.2 MB; main executable SHA-256 `3c3cea9f3b8a3d75b917bf53749e05b3b39d591704e2c5ea659fa147ec83db43`, `MarkdownCity.debug.dylib` SHA-256 `6051f836846300fe6671889eb470c3302ce127688eb61f4eda8df476dce649e2`; bundle id `city.markdown.ios`, display name "Markdown City", MinimumOSVersion 17.0, universal iPhone/iPad; Debug plist includes local-networking ATS exception for local relay tests; physical-device/archive signing not done |
| Wire spec | `/Volumes/SSD/git/markdown.city/docs/SYNC_SPEC.md` | normative `mc1` format |
| Shared vectors | `/Volumes/SSD/git/markdown.city/shared/vectors/vectors.json` | SHA-256 `552f4035510c413402c1dd401ed40d17a71175010c4b5e9bf9b3fec25f361274` |
| Full build/signature details | `/Volumes/SSD/git/markdown.city/evidence/build-info.txt` | — |
| Evidence index | `/Volumes/SSD/git/markdown.city/evidence/README.md` | — |
| Decisions | `/Volumes/SSD/git/markdown.city/DECISIONS.md` | 34 decisions (19–23 UX-audit fixes; 24–28 B14–B18 follow-up; 29 item #1 sync transparency; 30–34 iOS port) |
| UX audit evidence | `/Volumes/SSD/git/markdown.city/evidence/ux-audit/bugs.md`, `ux-improvements.md`, `before/`, `after/`, `followup/`, `item1/`, `tests/`, `build-verify.txt` | bug register B1–B18 (all fixed), remaining open UX proposals + closed follow-up/item #1 summary, before/after/follow-up/item #1 screenshots, final DB snapshots, capture analysis + reference decryption |
| Sync transparency evidence (item #1) | `/Volumes/SSD/git/markdown.city/evidence/ux-audit/item1/` | `live-checks.md`, `shots/`, `android-ui/`, `relay-capture-20261226.jsonl` + `capture-analysis.txt`, `db-states.txt`, `build-verify.txt`, `tests/` (Swift 22/22, Android JVM 27/27, instrumentation 6/6) |
| Relay selection | `/Volumes/SSD/git/markdown.city/evidence/relays/SELECTION.md` | 10 selected relays; probe rounds 1–5, persistence + burst tests, redundancy verification |
| Clean rebuild verification | `/Volumes/SSD/git/markdown.city/evidence/rebuild/README.md` | build outputs/data removed, both apps rebuilt from scratch, tests + fresh-profile end-to-end verification |

`/Users/gareth/git/markdown.city` → `/Volumes/SSD/git/markdown.city` (symlink verified).

## 3. Environment and disk placement

- Workspace and all heavy state are on `/Volumes/SSD`: project 537 MB, Android SDK 16 GB (`/Volumes/SSD/Android/sdk`), Gradle home 1.6 GB (`/Volumes/SSD/.gradle`), AVD 1.7 GB (`/Volumes/SSD/.android/avd`), DerivedData 76 MB (`/Volumes/SSD/DerivedData/markdown-city-macos`), reference tools 293 MB (`/Volumes/SSD/tools`).
- Baseline recorded at task start: internal volume ~23 GiB free (~99% used), SSD ~78 GiB free.
- Final `df -h / /Volumes/SSD` (evidence/disk-usage.txt):

```
Filesystem        Size    Used   Avail Capacity iused ifree %iused  Mounted on
/dev/disk3s1s1   1.8Ti    12Gi    21Gi    36%    455k  219M    0%   /
/dev/disk7s1     3.6Ti   3.6Ti    57Gi    99%    5.6M  595M    1%   /Volumes/SSD
```

The internal disk was not filled (availability increased to 21 GiB free at the end); all project outputs, caches, emulator, SDK and DerivedData live on the SSD.

## 4. What was verified, with commands and observed outcomes

### 4.1 Android build, install, launch

```bash
./scripts/build-android-apk.sh            # BUILD SUCCESSFUL; dist/android/markdown-city-release.apk produced
adb install -r dist/android/markdown-city-release.apk   # Success
adb shell am start -n city.markdown/.MainActivity       # topResumedActivity=city.markdown/.MainActivity
adb shell am force-stop city.markdown && adb shell am start -n city.markdown/.MainActivity
```

Observed: APK verifies with v2 signature (evidence/build-info.txt, dist/android/apk-signature.txt); app launches to the notes list and after force-stop + restart still shows all persisted notes (screenshots `evidence/android/13-after-force-stop-relaunch.png`, `evidence/android/postfix-12-relaunch-persisted.png`; final pulled DB `evidence/android/android-db-final-dump.txt` shows 8 note rows = 7 active + 1 tombstone, 17 ops, 0 pending outbox).

### 4.2 Android UI: CRUD, search, markdown preview

Driven with `scripts/adb_ui.py` (uiautomator dumps + `adb shell input`) on emulator `mc_api34`:

- Created note "Android Note" with markdown body and tags `android,demo`; Save showed `Saved ✓ (queued for sync)` (`evidence/android/03-editor-saved.png`).
- Preview rendered heading, bold, italic, bullets (`evidence/android/04-preview.png`).
- Search field filtered case-insensitively on title/body (tag search and Unicode case-folding were added later; §4.11 B7, §4.12 B16).
- Delete: Android GUI deleted "Mac Note", confirmation dialog accepted, note disappeared; the delete op propagated to macOS as a tombstone (see 4.4).
- Settings revealed the nsec and edited relays; save applied them (`evidence/android/06-settings.png`).
- Final post-fix round created "Post-fix Android Note" and "Android Public Note" through the UI (`evidence/android/postfix-04-filled.png`, `postfix-05-saved.png`, `postfix-10-public-android-saved.png`), and the list after relaunch shows them (`postfix-12-relaunch-persisted.png`).

### 4.3 macOS build, launch, CRUD, preview, persistence

```bash
./scripts/build-macos-app.sh     # release build + .app assembly + ad-hoc codesign; "valid on disk / satisfies its Designated Requirement"
open dist/macos/MarkdownCity.app
codesign --verify --deep --strict --verbose=2 dist/macos/MarkdownCity.app   # valid on disk
```

macOS GUI was driven via `osascript` System Events (clicks, Tab focus, clipboard paste; Quartz coordinates derived from window bounds 404,239 920×652) and screenshots:

- Clicked toolbar "+ New Note", set title "macOS GUI Note", tags `macgui,evidence`, markdown body, clicked Save; DB row became `macOS GUI Note` with tags and body, outbox marked pending 2 ops (`evidence/macos/gui-title-edit.png`, `gui-filled.png`, `gui-saved.png`; DB inspected with sqlite3).
- Clicked Preview: initial SwiftUI `Text(AttributedString(markdown:))` collapsed newlines/list layout (`evidence/macos/gui-preview.png`, crop `gui-preview-crop.png`). Replaced with an explicit block renderer (`MarkdownPreviewView` in `macos/Sources/MarkdownCity/Views.swift`), rebuilt; Preview then rendered heading, divider, bold and bullet list correctly (`evidence/macos/gui-preview-fixed.png`, `gui-preview-fixed-crop.png`).
- Quit and relaunched: the note persisted with title/tags/body (`evidence/macos/gui-relaunched.png`), and after the post-fix sync/relaunch the list shows all 8 active notes including "Android Public Note" and "Public Relay Note" (`evidence/macos/postfix-05-public-notes.png`).
- Local CLI CRUD on an isolated temp DB (`evidence/macos/cli-crud-check.txt`): create → update → search hit → search miss → get → delete (tombstone row `deleted=1`) → list empty → new process `stats` shows 3 ops persisted.

Note: at this stage macOS GUI search-field focus and the GUI Delete confirmation dialog had not been automated; both were later driven with an Accessibility (AX) helper during the 2026-12-26 UX audit (§4.11), in addition to the CLI/core tests and Android GUI.

### 4.4 Shared identity and cross-platform interop

Identity (test identity only; `nsec` extracted from Android Settings UI dump into `evidence/android/nsec-dump.txt`, never in source):

- npub: `npub1ugn3kuhrfapq6wmwdlnrlpd5r4ac77vfzvh2j870xl2km8etr7dqsmmt38`
- hex pubkey: `e2271b72e34f420d3b6e6fe63f85b41d7b8f7989132ea91fcf37d56d9f2b1f9a`
- Android device id: `6b75218d-a9dc-46cc-8732-0101b9504011`; macOS device id: `d49e3a45-8586-496e-b7f5-842c253ad5ca`.

Android generated the identity on first run; the nsec was revealed in Settings, imported on macOS with `MarkdownCity --cli import-identity --key <nsec>`, and both reported the same npub/pubkey.

**Pre-fix E2E** (local relay 7777 + `wss://nos.lol`; evidence `evidence/e2e/01..12`, Android screenshots `evidence/android/03..13`):

1. macOS fetched Android's 2 ops → "Android Note" appeared on macOS; macOS created "Mac Note" and edited the Android note; Android synced (published 0, applied 2) and showed both changes.
2. Android GUI deleted "Mac Note"; macOS synced and applied the tombstone: `05-macos-tombstone.json` shows `deleted:true`, `win_device 6b75218d…`, `win_op_id 3bf0b2fd207ed14e7ecdd5e2d51d9395`; note left the active list.
3. Offline divergence: Android offline edited the shared note to "Shared Note - Android offline" and created "Android Offline New"; macOS offline edited the shared note to "Shared Note - macOS offline" (later ts 1798213049377) and created "Mac Offline New". After three syncs both sides converged to the same 3 active notes: "Shared Note - macOS offline" (winner op `cb3f5eceaf3126f0668dacc8b4a8398a`, device macOS, `11-shared-winner-macos.json`), "Mac Offline New", "Android Offline New"; `12-macos-ops-log.txt` shows 10 ops, `10-macos-final-list.tsv` shows 3 active notes (plus 1 tombstone row in the DB), no duplicates.

**Post-fix E2E** (new build, fresh local relay capture, `wss://nos.lol` also configured):

1. macOS GUI created "Post-fix macOS Note" → sync published 2 ops → Android UI Sync reported `published 0, fetched 14, applied 2, relays 2/2, pending 0` and displayed the note (`evidence/android/postfix-02-after-sync.png`).
2. Android GUI created "Post-fix Android Note" → sync published 2 → macOS GUI Sync reported `published 0, fetched 16, applied 2, relays 2/2, pending 0` and displayed it (`evidence/macos/postfix-04-after-android-sync.png`).
3. **Public-relay-only path**: macOS relays set to only `wss://nos.lol`; CLI created "Public Relay Note" and `--cli sync` reported `published 1`, `publish_successes 1` on nos.lol only. Android UI Sync (local relay did not have this event) applied 1 and showed "Public Relay Note" (`evidence/android/postfix-09-public-note-visible.png`). Then Android GUI created "Android Public Note" and synced (published 2); macOS CLI (relays = `wss://nos.lol` only) synced with `fetched_events 19, applied_ops 2, duplicates 17` and the note appeared in macOS GUI (`evidence/macos/postfix-05-public-notes.png`).

Final DB state (`evidence/macos/macos-db-final-dump.txt`, `evidence/android/android-db-final-dump.txt`): both platforms share the same 7 active synced notes and the same tombstone (`1a0c2199…`, `deleted=1`); macOS additionally has "macOS GUI Note" (2 wraps published before the seal fix; expected to be rejected by the final strict validator, see §7); `outbox_pending=0` on both.

### 4.5 NIP-59 defect found during verification and fixed

While implementing offline decryption of the relay capture with reference `nostr-tools` 2.27.0, `nip59.unwrapEvent` failed: `rumor pubkey … does not match seal pubkey …`. The initial spec used an ephemeral seal key and signed the seal with that key, which is not NIP-59 (seal pubkey must equal the author/rumor pubkey and the seal is signed by the identity key) and did not authenticate the author (anyone knowing the npub could forge puts/deletes).

Fix applied before any final evidence was captured:

- `docs/SYNC_SPEC.md` §3.2/§3.3/§5 and `PLAN.md`: seal pubkey = identity pubkey, signed by identity key, sealed with conversation key (identity_priv, identity_pub).
- `macos/Sources/MarkdownCityCore/Sync/GiftWrap.swift` and `android/.../core/GiftWrap.kt`: `makeSeal`/`createWrap`/`buildDeterministicWrap`/`open` updated; `open` now requires seal.pubkey == identity and wrap p-tag == identity and rumor.pubkey == identity.
- `tools/gen-vectors.mjs` + `shared/vectors/vectors.json` regenerated; the generator now asserts `nt.nip59.unwrapEvent` succeeds on the reference wrap. New vectors SHA-256: `552f4035…`.
- Both platform test suites and the Swift/Kotlin reference-wrap tests updated and rerun green.

Verification of the fix: reference `nip59.unwrapEvent` successfully decrypts **all** post-fix captured wraps: local capture 6/6 (`evidence/relay/decrypted-capture.txt`), nos.lol post-fix ops 7/7 (`evidence/relay/public-relay-noslol-verify.txt`).

### 4.6 Encryption and raw relay traffic proof

Local relay capture `/Volumes/SSD/git/markdown.city/relay/capture/relay-events.jsonl` (fresh post-fix capture; pre-fix capture archived as `relay-events-pre-fix.jsonl`) analyzed by `evidence/relay/analyze_capture.py` → `evidence/relay/capture-analysis.txt`:

- 28 capture lines; 6 client `["EVENT", …]` frames; all **kind 1059**; no other kinds (no 13 seal, no 30078 rumor, no plaintext note events).
- 6/6 wraps: tags exactly one `["p", identity pubkey]`; 6/6 distinct ephemeral wrap pubkeys; content all base64, decoded first byte `0x02` (NIP-44 v2), b64 length 2140 each.
- Canary scan split into protocol-metadata text vs ciphertext payloads: every note title/body/tag/op-id canary (including "Post-fix macOS Note", "Post-fix Android Note", "Android Public Note", "Public Relay Note", "Untitled", tag values `postfix`, `public`, `macos`, `android`, note UUIDs and op ids, `"title"`, `"body"`, `"action"`, `"op_id"`, `mc1`, `encrypted`, `markdown`, `deleted`) occurs **0 times** outside and inside. The only match is the JSON protocol key `"tags"` (12 occurrences in event frames/stored records — structural Nostr metadata present in every EVENT, not note content; 0 inside ciphertext).
- Offline decryption with reference nostr-tools: 6/6 captured wraps unwrap via `nip59.unwrapEvent` to kind 30078 rumors with tags `d=note:<uuid>`, `v=mc1`, and valid `mc1` op JSON; `decrypted mc1 ops: 6; actions: {"put":6}` (the two ops each for the three post-fix notes). See `evidence/relay/decrypted-capture.txt`.

Automated leak tests also exist in both test suites (`testNoPlaintextLeakInPublishedEvents`, `noPlaintextLeakInPublishedEvents`, `sqliteStoreLeakTestAndRoundtrip`): they scan the signed wrap JSON produced by production code for title/body/tag canaries and verify decryption + wrong-key/tamper rejection.

The pre-fix archived capture (126 lines) was also produced only with kind-1059 NIP-44 ciphertext; its wraps use the old ephemeral-seal layout (not decryptable by NIP-59 `unwrapEvent`, which drove the fix) and are not part of the final build's evidence.

### 4.7 Public relays and graceful degradation

`evidence/relay/probe_relays.mjs` → `evidence/relay/relay-probe.txt` (8 s per relay, from this host):

```
wss://relay.damus.io -> http 503 after 785 ms; kind-1059 events returned: 0
wss://nos.lol -> eose after 3871 ms; kind-1059 events returned: 19
wss://relay.nostr.band -> timeout after 8003 ms; kind-1059 events returned: 0
```

Direct reference verification of `wss://nos.lol` (`evidence/relay/verify_public_noslol.mjs` → `public-relay-noslol-verify.txt`):

- 19 kind-1059 events returned for `#p` = identity pubkey; 19/19 distinct ephemeral wrap pubkeys; 19/19 tags exactly `[["p", identity]]`; 19/19 valid event id + BIP-340 signature.
- `nip59.unwrapEvent` + mc1 parse succeeded for **7** post-fix ops (including "Public Relay Note", "Android Public Note", "Post-fix macOS Note", "Post-fix Android Note"); **12** failed unwrap — these are the legacy pre-fix events (old ephemeral seal) that remain on the public relay from the interim build; the final validator rejects them as intended.
- Public-relay-only delivery was also proven in the app flow (§4.4 item 3): macOS with relays = nos.lol only published "Public Relay Note", Android fetched it from nos.lol (local relay did not have it); Android published "Android Public Note", macOS with relays = nos.lol only applied it.

Graceful degradation: with 3 defaults configured on Android/2 relays on macOS, sync status shows per-relay lines; `wss://relay.damus.io` HTTP 503 and `wss://relay.nostr.band` timeout do not block publishing/fetching via `wss://nos.lol` or the local relay (`relays 2/2` in status = local + nos.lol reachable; the failing defaults are reported as errors and skipped). Outbox behaviour: failed publishes remain pending in the outbox (verified 0 pending after recovery in the UX audit) and are republished as the identical signed wrap on the next sync until at least one relay acks. **B14 (closed by spec amendment, §4.12):** `docs/SYNC_SPEC.md` §6 now defines outbox-republish-on-next-sync as the intended retry model (one attempt per pending wrap per relay per sync; unacknowledged wraps stay pending and are republished unchanged on the next sync); the earlier timed 2-retry/1 s-backoff wording was removed and is not required.

### 4.7.1 Relay selection and redundancy (2026-12-26)

The initial relay defaults proved unreliable from this network, so 105 public relays (public audit dataset + well-known relays) were probed with an isolated probe identity using encrypted NIP-59 kind-1059 wraps (never plaintext; probe pubkey is derived from a fixed probe seed, never the app identity). Full methodology and tables: `evidence/relays/SELECTION.md`; raw results: `evidence/relays/round1.json` … `round5-okhttp-ua.json`, `persistence-check.json`, `burst-test.json`.

| Stage | Scope | Result |
|---|---|---|
| Round 1 | 58 top/known relays | 6 passed all stages |
| Round 2 | 105 non-subpath audit serving + known relays | 28 passed connect + `#p` REQ/EOSE + EVENT OK + read-back by id |
| Round 3 | 28 round-2 passers | 28/28 passed again |
| Round 4 | 28 passers, adds app-shaped `#p`-filter read-back | 28/28 passed |
| Round 5 | 28 passers with Android OkHttp `User-Agent: okhttp/4.12.0` | 27/28 passed; `wss://relay.nostr.wirednet.jp` returned HTTP 403 to OkHttp UA → excluded |
| Persistence recheck | 28 passers, earlier probe wraps re-queried by id | 25/28 full; `wss://memlay.v0l.io` (in-memory relay) retained 2/4 → excluded; `wss://nostr.snowbla.de` timed out → excluded |
| Burst test | final 10, two wraps published 150 ms apart on fresh sockets | 10/10 accepted, stored and decrypted both wraps |

Selected defaults (in order): `wss://nostr.middling.mydns.jp`, `wss://relay.ditto.pub`, `wss://relay.coinos.io`, `wss://nostr.data.haus`, `wss://relay.satlantis.io`, `wss://relay.ru.ac.th`, `wss://relay.carlismo.mx`, `wss://nostr.hifish.org`, `wss://relay.grunq.com`, `wss://relay.notoshi.win` (10 distinct operators; software: nostr-rs-relay ×4, strfry ×3, Ditto Relay, rnostr, coinos; no AUTH/payment/whitelist restrictions; all 10 OkHttp-compatible and 4/4 persistent).

End-to-end redundancy verification (`evidence/relays/redundancy/`):
- `run-macos-redundancy.sh` → fresh macOS CLI DB, `02-relays.json` shows the 10 defaults; `03-create.json` creates "Ten Relay Redundancy Note"; `04-macos-sync-default10.json`: `published:1, pending_remaining:0`, all 10 relays `publish_successes=1`, `fetch_ok=true`, `fetched_events=1`.
- `run-per-relay-rebuild.sh` → `per-relay/1..10-*.json`: 10 separate fresh DBs each syncing from exactly one relay all report `applied_ops=1`, `note_rebuilt=true`.
- `tools/verify-relay-redundancy.mjs` → `05-reference-verify.txt/.json`: reference `nostr-tools` 2.27.0 verified event id + signature + `nip59.unwrapEvent` for the identical wrap on 10/10 relays (kind 1059, single `p` tag, ephemeral wrap pubkey, rumor kind 30078, `d=note:<id>`, `v=mc1`, matching put op/title).
- Android release APK fresh install: `06-android-fresh-settings.txt` shows `settings.relays` equals the same 10 defaults; screenshot `06-android-settings-default-relays.png`. Imported the verification identity via Settings UI, tapped Sync → `07-android-sync-result.txt/.png`: `Synced: published 0, fetched 1, applied 1, relays 10/10, pending 0`, each relay `fetch ok (1)`, note visible.
- Created "Android Ten Relay Note" through the Android UI and tapped Sync → `08-android-publish-sync.txt/.png`: `Synced: published 2, fetched 3, applied 0, relays 10/10, pending 0`, each relay `pub 2/2, fetch ok (3)`; `09-android-db-after-redundancy.txt` shows both ops marked published. Reference verification of the Android update wrap on 10/10 relays: `10-android-reference-verify.txt/.json` (10/10 pass).
- Android instrumentation tests rerun on the emulator against the local relay: 4/4 pass; Swift 17/17 and Android JVM 18/18 rerun after the final build.

Caveats: several popular relays (nos.lol, relay.damus.io, relay.primal.net, relay.snort.social, relay.nostrcheck.me, etc.) could not be probed from this host because the local router DNS returned bogus IPs for them (confirmed against Google DoH); they were neither selected nor claimed reliable. Reliability was measured over roughly one hour of rounds/rechecks; long-term uptime is not guaranteed and relay lists stay editable.

### 4.8 Automated tests and shared vectors

Post-fix final runs (evidence/test-summary.txt, evidence/tests/); all three suites were rerun after the final relay-defaults rebuild on 2026-12-26 with the same results (Swift 17/17, Android JVM 18/18, instrumentation 4/4):

- **Swift** `cd macos && swift test`: **17 tests, 0 failures** — VectorTests (11): keys/bech32, NIP-44 conversation keys/message keys/padding/encrypt/tamper, ChaCha20, event ids, Schnorr, op order, reference wrap exact + open; SyncAndCryptoFlowTests (6): create/edit/delete wrap roundtrip, concurrent offline edits convergence, identity import/export, tampered event rejection, no-plaintext-leak canary, search.
- **Android JVM unit** `./gradlew testDebugUnitTest`: **18 tests, 0 failures** (`VectorTest`: NIP-44 vectors/keys/padding/tamper, ChaCha20, event ids, Schnorr, op order, reference wrap, identity import/export, create/edit/delete roundtrip+conflict, offline concurrent edits convergence, tampered/wrong identity rejection, no plaintext leak, search/ordering, local-relay sync).
- **Android instrumentation** `./gradlew connectedDebugAndroidTest` on `mc_api34` (emulator, local relay `ws://10.0.2.2:7777`): **4 tests, 0 failures** — `StoreAndSyncTest`: SQLite CRUD/search/persistence across reopen, SQLite leak test + roundtrip, deterministic conflict resolution, sync against local relay from emulator.
- **Shared vectors** (`shared/vectors/vectors.json`): 4 keys (nsec/npub), 3 NIP-44 conversation keys, 3 message-key derivations, 31 padding sizes, 2 ChaCha20 keystreams, 16 NIP-44 encrypt vectors (incl. 65536/70000 lengths and self variants), 2 event ids, 2 BIP-340 Schnorr vectors (zero aux), 7 op-order vectors, complete deterministic `wrap_reference` (rumor + seal + wrap with exact ids, ciphertexts, signatures). Generated and sanity-checked with `nostr-tools` 2.27.0 (`tools/gen-vectors.mjs`), consumed unchanged by Kotlin and Swift tests. Both platforms' reference-wrap tests reproduce the reference byte-for-byte and open the reference wrap successfully.
- **Final UX-audit rebuild runs (2026-12-26 ~02:22Z build):** Swift **18/18** (added `testRelayValidationAndPersistence`; `testSearch` now asserts Unicode case-insensitivity), Android JVM **23/23** (`VectorTest` 19 incl. `relayValidationAndPersistence` + Unicode assertions in `searchAndOrdering`, plus new `MarkdownInlineTest` 4 tests), Android instrumentation **5/5** (added `sqliteUnicodeSearchIsCaseInsensitive`). Results in `evidence/ux-audit/tests/`, geometry/signature verification in `evidence/ux-audit/build-verify.txt`.

### 4.9 Configuration, secrets

- Relay defaults: the 10 relays listed in §4.7.1 (built into both apps; fresh-install settings verified on macOS and Android); configurable in both apps and CLI; relay editing verified in Settings and CLI, and earlier switching macOS to `wss://nos.lol` only.
- No hardcoded identity secrets: keys generated at first run; nsec stored in local SQLite settings; no nsec in source or build files. The only repo credential is the throwaway Android dev signing keystore password default (`markdowncity`, env-overridable), documented in DECISIONS #16.

### 4.10 From-scratch clean rebuild verification (2026-12-26)

Existing installs/data were removed and both apps were rebuilt from empty build directories, then re-tested end-to-end (details and outputs in `evidence/rebuild/README.md`):
- Removed: macOS app-support DB (backed up to `/tmp/mc-backup-20261226`), `macos/.build`, `dist/macos`, `dist/android`, `android/app/build`, `android/.gradle`, `android/build`, `android/.kotlin`; Android app uninstalled from the emulator.
- Clean builds: macOS binary SHA-256 `9881deb8…` (unchanged/reproducible, codesign valid); Android release APK 17,221,310 bytes SHA-256 `02156729…`, v2 signature verified.
- Tests forced fresh: Swift 17/17, Android JVM 18/18 (`--rerun-tasks --no-build-cache`), instrumentation 4/4 (`--rerun-tasks`, emulator + local relay).
- Fresh macOS profile: 10 default relays, CLI CRUD (create/update/search/get/delete/persist), create + sync `published:1, relays_ok 10/10`.
- Fresh Android install: 10 default relays in settings and UI; imported macOS identity via Settings UI; Sync fetched/applied the macOS note from `10/10` relays.
- Android UI: created markdown note → Preview rendered bold/italic (`android-preview.png`) → Save → Sync `published 2, pub 2/2 on 10/10 relays`; macOS Sync applied 2 ops, list shows both notes, CLI search hit 1; macOS GUI launched and showed both notes (`macos-gui.png`).
- Android search UI filtered correctly; Delete queued tombstone → Sync `published 1, pub 1/1 on 10/10 relays`; macOS Sync applied 1 tombstone op, active list shows only "Rebuild Verification Note", SQLite row `deleted=1`.
- Final relay probe of all 10 defaults: 10/10 with default UA and 10/10 with Android OkHttp UA (one transient local DNS ENOTFOUND on nostr.data.haus during first probe run; immediate rerun and both app syncs passed).

### 4.11 Real-user UX audit (2026-12-26)

Both rebuilt apps were driven as a real user across onboarding, note CRUD, search, markdown preview, sync UX, settings, layout/accessibility/rotation and cross-device flows; every confirmed bug was fixed in the appropriate layer, covered by tests where practical, rebuilt, and retested on the rebuilt apps. Full register: `evidence/ux-audit/bugs.md`; remaining open UX proposals: `evidence/ux-audit/ux-improvements.md`.

**Method.** macOS: Swift Accessibility (AX) helper + System Events keyboard/paste + `screencapture -l`; separate audit DBs under `/tmp` (existing default DB backed up before testing). Android: rebuilt release APK freshly installed on `mc_api34`, driven with `scripts/adb_ui.py` (uiautomator dumps/taps/`input`), rotation and font-scale via `settings`. Cross-device: local relay `ws://127.0.0.1:7777` (`adb reverse` for Android) plus a second CLI database ("device C") importing the same throwaway audit test identity (`npub17nys8qjs6vv466l5url8k3mur97xe73xk6aupnjam9mntaku50hqtvn73p`; throwaway nsec in `evidence/ux-audit/audit-test-identity-nsec.txt`, never printed).

**Bugs fixed and retested on the rebuilt apps (B1–B13):**

| ID | Issue | Fix layer | After-evidence |
|---|---|---|---|
| B1 | Unsaved edits lost silently: macOS note switch / New Note; Android top-bar Back, system Back (exited app), rotation / font scale reset | macOS `AppModel`/`Views` Save–Discard–Cancel dialog; Android `ViewModel` retention + `BackHandler` + dialog; baseline dirty tracking both | `after/macos/05–11,18,19`; `after/android/08–12` |
| B2 | Open note stale after remote tombstone (Save silently no-oped) / clean draft not reloaded after remote winning update; baseline bug found during after-testing fixed | `reconcileSelection()` in `refresh()` both platforms + deleted-note guard + sync status suffix | `after/macos/15–17`; `after/android/16`; final DBs identical |
| B3 | Android preview: raw `[label](url)`, `_under_` not italic, 1-line blockquote bar | `MarkdownView.kt` + `MarkdownInlineTest` (4 JVM tests) | `after/android/07-preview-rich.png` |
| B4 | Settings: failed import cleared field; macOS result hidden behind sheet; Android status off-screen | macOS `settingsMessage` footer + keep field on failure; Android pinned top status + keep field on failure | `after/macos/12`; `after/android/02` |
| B5 | Relay URL validation inconsistent/none (macOS silent drop, Android accepted `wss://bad url`, CLI partial/empty revert) | `isValidRelayURL/Url` + `setRelays` validation/dedupe/empty rejection + load-time sanitize in both `SyncEngine`s; UI surfaces error | `after/macos/13,14`; `after/android/03,04`; new Swift/Kotlin tests |
| B6 | Long/many tags break cards | macOS fixed date + 2 tags + `+N`; Android `FlowRow`, 3 tags + `+N`, max width/ellipsis | `after/macos/01-initial-fixed.png`; `after/android/14-list-after-font-restore.png` |
| B7 | Unicode case-insensitive search failed on non-ASCII uppercase | `SQLiteStore` (Swift/Kotlin) in-memory `lowercased` fallback when query has code points > 0x7F; ASCII keeps escaped LIKE | `after/macos/03-search-unicode-fixed.png`; Android instrumentation `sqliteUnicodeSearchIsCaseInsensitive` + UI search/no-results checks |
| B8 | Android Settings lacked Copy npub / Copy nsec (spec §7) | Android Copy buttons via `ClipboardManager`; macOS Copy npub added | Android dumps `npub copied to clipboard` / `nsec copied to clipboard`; `after/android/21-settings-copy-buttons.png` |
| B9 | macOS no-results search left sidebar blank | Sidebar empty state ("No notes match your search" / "No notes yet") | `after/macos/02-search-no-results-fixed.png` |
| B10 | macOS whitespace-only preview blank | "Nothing to preview" | `after/macos/04-empty-preview-fixed.png` |
| B11 | macOS search clear button lacked accessibility label | `.accessibilityLabel("Clear search")` | Code + rebuild (AX) |
| B12 | Android editor title wrapped to 2 lines at 150% font | Top-bar title/actions `maxLines = 1` + ellipsis | `after/android/13-font15-editor.png` |
| B13 | Android Settings status off-screen | Pinned status at top of Settings | `after/android/02,03,04` |

**Items B14–B18 (documented as open during the audit; all five closed in the follow-up pass, §4.12):** B14 spec §6 publish retry resolved by spec amendment (outbox-republish-on-next-sync is the intended retry model; no timed in-sync retries); B15 identity import now shows a confirmation warning (no re-wrap/migration); B16 search now includes tags; B17 Android editor now has a draft-safe Sync action; B18 newer edit over tombstone is now detected and reported in the sync summary on both platforms (LWW semantics unchanged).

**Cross-device convergence & encryption checks on final builds:**
- Final syncs: macOS `Synced: published 2, fetched 20, applied 6, relays 1/1, pending 0` (`after/macos/20-final-sync-list.png`); Android `Synced: published 0, fetched 20, applied 2, relays 1/1, pending 0` (`after/android/20-final-sync-converged.png`). Final DB snapshots compared by id/title/deleted/body: **identical** — 9 note rows (6 active: Alpha Markdown Note, Beta Note, Café Ünïcode Search, Gamma Whitespace, Long Tags Note, Preview Test Android; 3 tombstones), 20 ops, 20 processed events, 0 pending outbox, relays `["ws://127.0.0.1:7777"]` (`after/macos-audit-db-dump.sql`, `after/android-audit-db-dump.sql`).
- Audit relay capture (`evidence/ux-audit/relay-capture-ux-audit-20261226.jsonl`): 182 lines, 32 client EVENT frames, **all kind 1059**, 32/32 tags exactly one `p` entry, 32 distinct ephemeral wrap pubkeys, all content base64 with NIP-44 v2 version byte, no other kinds. Plaintext canary scan: 0 occurrences of any tested note title/body/tag/op key outside ciphertext (only the protocol JSON key `tags` appears structurally). Reference `nostr-tools` `nip59.unwrapEvent`: **20/20** mc1 ops addressed to the audit identity decrypted (17 put, 3 delete); the remaining 12 events belong to four pre-import throwaway audit identities and fail only because they are not addressed to the audit identity. Outputs: `capture-analysis.txt`, `decrypted-ux-capture.txt`.
- Final rebuilt artifacts and tests: macOS binary 2,378,784 bytes SHA-256 `96fa0e3a…` (codesign valid/ad-hoc); APK 17,237,694 bytes SHA-256 `570f3867…` (apksigner v2 true); shared vectors unchanged `552f4035…`; Swift 18/18, Android JVM 23/23, instrumentation 5/5 (`evidence/ux-audit/build-verify.txt`, `tests/`). These §4.11 artifacts are superseded by the follow-up rebuild in §4.12 (macOS `9e3ca568…`, APK `a096fc12…`).

### 4.12 UX audit follow-up: B14–B18 closed (2026-12-26)

All five open items from §4.11 were resolved in a follow-up pass, rebuilt, tested, and live-verified on the rebuilt apps. Old evidence and the old relay capture were left untouched; the new run used a fresh relay capture `relay/capture/ux-followup-20261226.jsonl` (copied to `evidence/ux-audit/followup/`). Evidence: `evidence/ux-audit/followup/{live-checks.md,shots/,capture-analysis.txt,decrypted-followup-capture.txt,db-states.txt,build-verify.txt,tests/}`; spec changes in `docs/SYNC_SPEC.md` (§5 reporting, §6 publish retry model, §7 import warning, §8 search tags).

**Changes:**
- **B14 (spec amendment):** `docs/SYNC_SPEC.md` §6 now defines outbox-republish-on-next-sync as the intended retry model: one publish attempt per pending wrap per relay per sync; unacknowledged wraps stay pending and are republished unchanged (same wrap event id) on the next sync; no timed in-sync retries required; failed relays reported per relay.
- **B15 (import warning):** both apps validate the key first and show a confirmation warning before importing over existing local notes or pending outbox entries (`Import new identity?`), with local-note/pending counts and an explanation that local notes stay on the device, queued changes remain addressed to the previous identity and are not published under the new identity, and pre-import notes are not re-published until edited and saved. Cancel keeps identity and field; confirm imports and clears only on success; a fresh DB imports directly. No re-wrap/migration (spec §7 amended).
- **B16 (tag search):** search covers title/body/tags on both platforms; leading `#` accepted for tag match (bare `#` literal in title/body only); ASCII path uses escaped SQLite LIKE over `lower(title)`, `lower(body)`, `lower(tags)`; non-ASCII queries use the in-memory Unicode lowercased filter including parsed tags (spec §8 amended). Tests: Swift `testSearch` tag assertions, Kotlin `searchAndOrdering`/`TestStore`, instrumentation `sqliteSearchIncludesTags`.
- **B17 (Android editor Sync):** editor top bar offers `Sync` using the existing draft-safe syncNow/reconcile path: a clean open note reloads remote updates, a dirty draft is preserved, and a remote tombstone returns to the list with `· open note was deleted on another device`.
- **B18 (resurrection feedback):** both `SyncEngine.ingest` implementations flag an inserted `put` applied over a prior deleted row that yields an active note; `SyncSummary.resurrectedTitles` (CLI JSON `resurrected`) feeds a `· restored by newer edit: <titles>` suffix in both UIs (up to 3 titles + count); LWW semantics unchanged (spec §5 reporting note added). Tests: Swift `testNewerEditOverTombstoneIsReportedAsResurrection`, Kotlin `resurrectedNotesReportedWhenNewerEditWins`.

**Live verification on rebuilt apps** (details `evidence/ux-audit/followup/live-checks.md`): macOS AX-driven + screenshots; Android release APK on `mc_api34` + `adb_ui.py`; CLI devices C/D on local relay `ws://127.0.0.1:7777`.
- B15: macOS with 7 notes / 2 pending showed the warning (counts + full text), invalid key showed inline error without alert, Cancel kept identity and stats, Confirm imported and cleared the field; Android fresh DB imported directly without dialog, with 2 notes / 2 pending showed the dialog, Cancel/Confirm verified, invalid key showed inline error.
- B16: macOS `verylongtagname` → Long Tags Note, `#unicode` → Café Ünïcode Search, `FOOD` → Beta Note, absent tag → no results; Android `followup-tag`/`#followup-tag` → Followup Tag Note, `ANDROIDTMP` → Android Tombstone Note.
- B17: clean remote update reloaded v2 fields; dirty `LOCAL DIRTY DRAFT` preserved across sync while the store advanced to v3; remote tombstone returned to the list with the deleted status suffix.
- B18: macOS tombstone `Mac Resurrect Target` + newer Android edit → macOS sync `... · restored by newer edit: Mac Resurrected…` and active list item; Android tombstone + newer device D edit → Android sync `... · restored by newer edit: Resurrected by Device D`; final macOS and pulled Android projections for the three follow-up notes identical (active resurrected titles, one tombstone row), op logs show tombstone followed by newer put.
- Relay capture (`ux-followup-20261226.jsonl`, 108 lines): 16 EVENT frames, all kind 1059, 16/16 single `p` tag, 16 distinct ephemeral wrap pubkeys, all base64 NIP-44 v2; canary scan 0 note content outside ciphertext; reference nostr-tools decrypted 13/13 audit-identity frames (10 put, 3 delete), 0 non-mc1.
- Rebuilt artifacts and tests: macOS binary 2,399,104 bytes SHA-256 `9e3ca568a026bf8515677ec121bc14c854eb8c1ab5414a47ccf8925d1ef2aae5` (codesign valid/ad-hoc); APK 17,237,694 bytes SHA-256 `a096fc12bfdd4b22ecbdc7c02e34fecaa4f3a2ec7d480fcd3aebab59b87c943b` (apksigner v2 true); vectors unchanged `552f4035…`; Swift 19/19, Android JVM 24/24 (VectorTest 20 + MarkdownInlineTest 4), instrumentation 6/6 (`evidence/ux-audit/followup/build-verify.txt`, `tests/`). These hashes supersede the §4.11 hashes.

### 4.13 UX improvement #1 — Sync transparency (2026-12-26)

Delivered item #1 from `evidence/ux-audit/ux-improvements.md` on both platforms without changing the `mc1` wire format, encryption, the 10 default relays, or the outbox-republish model.

**Changes:**
- **Core (macOS `MarkdownCityCore`, Android `city.markdown.core`):** added a `RelayTransport` seam (`RelayClient` is the production implementation; tests use deterministic fakes); `RelayStatus` exposes `reachable`/`hasFailures`, `SyncSummary` exposes `reachableRelayCount`/`allRelaysFailed`; the completed `SyncSummary` is persisted under settings key `last_sync` (macOS `Codable`, Android `SyncStatusJson.kt` with matching camelCase keys and tolerant parsing that returns null for blank/corrupt JSON) and loaded via `loadLastSync()`.
- **macOS UI:** `AppModel` loads `last_sync` and the pending outbox count at launch, keeps the existing one-line sync summary in the footer, adds `Last synced: <time>` and `N notes pending`, exposes `hasSyncFailures`, and presents a `Sync details` sheet (`RelayStatusRow` + `SyncDetailsView`) listing each relay with a status icon (green check / orange partial / red unreachable), publish/fetch outcome and full error text, the summary line, Retry, and Done; a `Retry` button also appears next to the failure status. Toolbar buttons are unchanged (New Note / Sync / Settings).
- **Android UI:** `AppViewModel` loads `last_sync` and pending count, keeps the one-line status, shows `Last synced: <time>` and `N notes pending`, and opens a `Sync details` AlertDialog with the same per-relay rows (`✓`/`⚠`/`✕`, publish/fetch outcome, errors), Retry and Close; the previous truncated multi-relay text was replaced by the details dialog; a `Retry` button appears next to the failure status. Existing edit/save/delete/sync/unsaved-guard flows and draft tracking were not altered.
- **Retry semantics:** Retry simply runs the existing sync engine again. Unacknowledged wraps stay pending in the outbox and are republished unchanged (same signed wrap JSON/event id); a wrap acknowledged by at least one relay is marked published as before (spec §6 unchanged). No new network retries or wire changes.

**Automated tests:**
- Swift 22/22, 0 failures (`tests/swift-test.txt`): new `testSyncDetailsIdentifyUnreachableRelayAndPersistAcrossReopen` (one good + one unreachable relay; details identify the failing relay with errors; reopened engine decodes identical persisted summary), `testRetryRepublishesUnchangedPendingWraps` (all-relay failure leaves the pending wrap; retry publishes the identical wrap JSON/event id once one relay is reachable; still-unreachable relay identified; summary persists; next sync sends nothing), `testLoadLastSyncHandlesMissingAndCorruptData`.
- Android JVM 27/27, 0 failures (`tests/TEST-*.xml`): VectorTest 20 + MarkdownInlineTest 4 + new `SyncTransparencyTest` 3 (`syncDetailsIdentifyUnreachableRelayAndPersistAcrossReopen`, `retryRepublishesUnchangedPendingWraps`, `syncStatusJsonRoundTripAndCorruptHandling` covering escaping, null fetchError, corrupt JSON and missing optional defaults).
- Android instrumentation: 6/6, 0 failures on `mc_api34(AVD) - 14` (rerun after the SyncEngine changes with `./gradlew connectedDebugAndroidTest`; `tests/TEST-android-instrumentation.xml`), covering CRUD/search persistence across reopen, Unicode/tag search, deterministic conflict resolution, store leak/roundtrip, and sync against the local relay.

**Live verification on rebuilt apps** (details `evidence/ux-audit/item1/live-checks.md`; fresh local relay `ws://127.0.0.1:7778` + intentionally unreachable `ws://127.0.0.1:7999`; isolated fresh DBs):
- macOS: sync with only the unreachable relay → `Sync failed: no relay reachable. Local notes unaffected.`, `Last synced: 26 Dec 2026 at 14:04`, `1 note pending`, Retry visible; `Sync details` showed the relay as Unreachable with `Publish error: c78282b11cc1…: Could not connect to the server.` and `Fetch: failed — …`; after quit/relaunch the same status/time/pending/details persisted; after switching relays in Settings to `7778 + 7999`, Retry produced `Synced: published 1, fetched 1, applied 0, relays 1/2, pending 0` with details showing `7778` OK (`Publish: 1/1 acknowledged`, `Fetch: ok (1 event)`) and `7999` Unreachable; relaunch persisted the retry state (`shots/mac-item1-*.png`; `db-states.txt` shows the persisted `last_sync` JSON).
- Android: fresh install/clear, only `7999` → failed status, `Last synced: Dec 26, 14:08`, `1 note pending`, Retry; `Sync details` dialog identified `ws://127.0.0.1:7999` as Unreachable with publish/fetch errors; force-stop + relaunch persisted the failed status/details; after changing relays in Settings to `7778 + 7999`, Retry produced `Synced: published 1, fetched 1, applied 0, relays 1/2, pending 0` (`Last synced: Dec 26, 14:09`, `0 notes pending`) with details showing `✓ 7778 OK` and `✕ 7999 Unreachable`; force-stop + relaunch persisted the retry state (`shots/android-item1-*.png`, `android-ui/*.txt`).
- Relay capture (`relay-capture-20261226.jsonl`, 10 frames): 2 client EVENT frames (macOS + Android), both kind 1059, single `p` tag each, distinct ephemeral wrap pubkeys, NIP-44 v2 payloads (version byte 0x02), 0 plaintext canary hits (`capture-analysis.txt`).
- Physical Pixel_7a (`3A021JEHN04011`): repeated the same flow on the installed release APK — failed status at `14:38`, `1 note pending`; Sync details identified `7999` as Unreachable; force-stop + reopen preserved the failed status/time/pending/details; switching to `7778 + 7999` and Retry produced `Synced: published 1, fetched 1, applied 0, relays 1/2, pending 0` at `14:39` with details showing `✓ 7778 OK` and `✕ 7999 Unreachable`; capture 1 kind-1059 EVENT. Evidence: `evidence/ux-audit/item1-pixel7a/{README.md,shots/,ui/,capture-analysis.txt}`.
- MacBook ↔ Pixel_7a public-relay sync (2026-12-26): Pixel_7a imported the MacBook identity (both show npub `npub166yh9hg85x0kf82v25ygcyycl9u6elalvantdsfxam0m8p7ypz0szq6xh8`) and both use the same 10 default public relays. MacBook created `MacBook to Pixel sync check` → Sync `published 2, fetched 6, applied 0, relays 10/10, pending 0`; Pixel_7a Sync → `published 0, fetched 6, applied 6, relays 10/10, pending 0` and showed the note/body/`#synccheck`. Pixel_7a created `Pixel 7a to MacBook sync check` → Sync `published 2, fetched 8, applied 0, relays 10/10, pending 0`; MacBook Sync → `published 0, fetched 8, applied 2, relays 10/10, pending 0` and showed the note. Evidence: `evidence/ux-audit/sync-mac-pixel7a/{README.md,*.txt,*.png}`.

**Artifacts:** macOS binary 2,593,152 bytes SHA-256 `9704d17ac5f896f4e329ef32b48b2aebf9092beda7ea08e88b7343fb81f1be16` (codesign valid/ad-hoc); APK 17,254,078 bytes SHA-256 `685287b831f46d6f134cf3699b3623a4e255d236b31693c0bcaa811a5f4d2790` (apksigner v2 true); vectors unchanged `552f4035510c413402c1dd401ed40d17a71175010c4b5e9bf9b3fec25f361274` (`evidence/ux-audit/item1/build-verify.txt`). These hashes supersede the §4.12 hashes.

## 5. Definition of Done audit

| Definition of Done item | Status | Evidence |
|---|---|---|
| Workspace symlink resolves to SSD; project/caches/artifacts on SSD; internal disk not filled; df before/after | Met | `ls -ld`, `readlink`; `evidence/disk-usage.txt`; baseline 23 GiB internal / 78 GiB SSD → now 21 GiB internal / 57 GiB SSD free |
| APK exists at stated path; `adb install -r` succeeds; app launches; create/edit/delete works; markdown renders; survives force-stop/restart | Met | `evidence/build-info.txt`, `evidence/android/03..13*.png`, `postfix-*.png`, `android-db-final-dump.txt` |
| macOS .app exists; `open` launches; local CRUD checks pass; survives relaunch | Met | `evidence/build-info.txt`, `evidence/macos/gui-relaunched.png`, `postfix-05-public-notes.png`, `cli-crud-check.txt`; macOS GUI search/delete/unsaved dialog driven via AX in §4.11 |
| Shared identity export/import; notes appear both ways; edits propagate; deletes via tombstones; offline edits converge with no duplicates | Met | §4.4; `evidence/e2e/*`, `evidence/android/postfix-02-after-sync.png`, `evidence/macos/postfix-04-after-android-sync.png`, final DB dumps |
| Captured raw relay events contain only ciphertext; test/grep proves no title/body/tag leaks; decryption works both directions | Met | §4.6; `evidence/relay/capture-analysis.txt`, `decrypted-capture.txt`, `public-relay-noslol-verify.txt`; leak canary tests in both suites |
| Automated tests pass on both platforms for crypto roundtrip and conflict; shared vectors/interop prove identical wire format | Met | §4.8, §4.11, §4.12; `evidence/test-summary.txt`; clean rebuild Swift 17/17, Android 18/18 + 4/4; UX-audit rebuild Swift 18/18, Android JVM 23/23 + 5/5 instrumentation; follow-up rebuild Swift 19/19, Android JVM 24/24 + 6/6 instrumentation; item #1 rebuild Swift 22/22, Android JVM 27/27 + 6/6 instrumentation rerun |
| No hardcoded secrets; relay list configurable; README and DECISIONS complete | Met | §4.9; `README.md`, `DECISIONS.md` (29 entries) |
| 10 reliable public relays selected and used for redundancy in both apps | Met | §4.7.1; `evidence/relays/SELECTION.md`, `round1-4.json`, `round5-okhttp-ua.json`, `persistence-check.json`, `burst-test.json`, `evidence/relays/redundancy/*` |
| Final report lists artifacts with absolute paths, commands, observed outcomes, remaining caveats | Met | This report |
| Real-user UX audit: both apps exercised as end users; bugs fixed/retested or open with reason; prioritized UX recommendations tied to observed screens; encryption/relay defaults/tests/evidence intact | Met | §4.11, §4.12; `evidence/ux-audit/bugs.md` (B1–B18 fixed and retested), `ux-improvements.md` (remaining open proposals + closed follow-up summary), `before/`, `after/`, `followup/`, `capture-analysis.txt`, `decrypted-ux-capture.txt`, `build-verify.txt`, `tests/` |
| UX follow-up B14–B18: spec amendment (B14), import warning (B15), tag search (B16), Android editor Sync (B17), resurrection feedback (B18); rebuilt and live-verified on both platforms; no secrets in evidence | Met | §4.12; `docs/SYNC_SPEC.md`; `evidence/ux-audit/followup/{live-checks.md,shots/,capture-analysis.txt,decrypted-followup-capture.txt,db-states.txt,build-verify.txt,tests/}`; screenshots cropped/cleared around test nsec |
| UX item #1 sync transparency: per-relay details, last synced, pending count, Retry, persistence; rebuilt and live-verified on both platforms | Met | §4.13; `evidence/ux-audit/item1/{live-checks.md,shots/,android-ui/,capture-analysis.txt,db-states.txt,build-verify.txt,tests/}`; `ux-improvements.md` item #1 marked delivered |

## 6. Caveats and unverified items

1. **Public relay availability (environmental)**: at the original 2026-12-25 verification, `wss://relay.damus.io` returned HTTP 503 and `wss://relay.nostr.band` timed out. On 2026-12-26 the defaults were replaced after multi-round testing of 105 public relays with 10 verified reliable relays (§4.7.1); the old defaults are no longer used. Some popular relays (nos.lol, damus, primal, snort.social, nostrcheck.me, etc.) could not be probed from this host on 2026-12-26 because the local resolver returned bogus IPs (confirmed via Google DoH), so they were not selected; reliability is measured over ~1 hour of rounds/rechecks and long-term uptime is not guaranteed.
2. **Legacy pre-fix test events**: 12 events (and the macOS-only "macOS GUI Note" whose 2 wraps were published before the fix) on `wss://nos.lol`/archived capture use the old ephemeral-seal layout and are rejected by the final NIP-59-strict validator; one such legacy pre-fix event for the old test identity also exists on `wss://relay.ditto.pub` and was rejected as `invalid` during an earlier redundancy run with that identity (the final run used a fresh identity, 0 invalid). They contain no plaintext and predate the fix; no final-build data depends on them. Fresh devices importing the identity will not see "macOS GUI Note" via relay (it still exists locally on macOS).
3. **macOS GUI automation**: earlier System Events attempts could not focus the SwiftUI search field or drive the Delete confirmation dialog. During the 2026-12-26 UX audit a Swift Accessibility (AX) helper was built and used to drive the macOS search field, filters/clear, Settings sheet, unsaved-changes dialog, Delete confirmation dialog, note switching/New Note and sync/browse directly (§4.11; `evidence/ux-audit/before/macos/M_delete-dialog.png`, `after/macos/02,03,06,12,13,15–20`). Core/CLI tests remain as additional coverage. Android GUI search and delete were verified directly.
4. **No background/periodic sync**: sync is an explicit on-demand action (button / CLI), satisfying "explicit on-demand and/or background reconcile"; no timer/background scheduler is implemented.
5. **Search scope**: case-insensitive substring over title, body and tags on both platforms (spec §8 amended 2026-12-26, §4.12 B16); a leading `#` matches tags (bare `#` literal in title/body only); ASCII queries use escaped SQLite LIKE including `lower(tags)`, non-ASCII queries use the in-memory Unicode lowercased filter including parsed tags (Unicode fallback fixed in the UX audit, §4.11 B7).
6. **Android release hardening**: `usesCleartextTraffic=true` is enabled for local `ws://` relay testing; default public relays are `wss://`. Release keystore is a generated dev keystore with password default and env override. Only APK Signature Scheme v2 is present (no v1/v3).
7. **macOS signing**: ad-hoc only (no Developer ID/notarization); app targets macOS 13+; built with Swift 6.3.2 and system libsqlite3 + Homebrew static libsecp256k1.
8. **UI automation identity**: the nsec in `evidence/android/nsec-dump.txt` is a test identity created on the emulator; it is test data, not embedded in the apps.
9. **Disk baseline**: the "before" figures (23 GiB internal free, 78 GiB SSD free) are taken from the session's initial measurements; the "after" figures are captured in `evidence/disk-usage.txt`.
10. **Publish retry model (B14, closed by spec amendment)**: spec §6 was amended on 2026-12-26 to define outbox-republish-on-next-sync as the intended retry model: both sync engines attempt each pending outbox wrap once per configured relay per sync; unacknowledged wraps stay pending and are republished unchanged (same signed wrap event id) on the next sync; failed relays are reported per relay. No timed in-sync retries are implemented or required.
11. **Identity import over existing notes (B15, closed by warning)**: importing an nsec still preserves local notes and does not re-wrap/migrate outbox wraps already created for the previous identity. Both apps now validate the key and show a confirmation warning (with local-note and pending counts, and the consequences for queued/pre-import notes) before importing over existing notes or pending outbox entries; spec §7 was amended accordingly. Fresh DB imports directly. Live evidence in §4.12 / `evidence/ux-audit/followup/live-checks.md`.
12. **Android sync availability (B17, fixed)**: the Android editor top bar now includes a draft-safe `Sync` action using the existing syncNow/reconcile path (clean draft reloads remote updates, dirty draft preserved, remote tombstone returns to the list with the deleted message). No background/periodic sync was added (caveat 4 still applies). Leaving a dirty editor still prompts Save/Discard/Cancel; live evidence in §4.12 / `evidence/ux-audit/followup/live-checks.md`.
13. **Delete vs edit (B18, feedback added)**: under LWW, a newer put can still resurrect a note deleted by another device with an older tombstone (spec §5 semantics unchanged). Both clients now detect this resurrection in `ingest` and report it in the sync summary (`· restored by newer edit: <titles>`, up to 3 titles + count; CLI JSON `resurrected`, spec §5 note). Open-note reconciliation clears selection on applied tombstones and preserves dirty drafts until the user acts; broader change summary/undo remains a UX proposal.
14. **UX audit test data**: the audit identity (npub `npub17nys8qjs6vv466l5url8k3mur97xe73xk6aupnjam9mntaku50hqtvn73p`) and the pre-import identities are throwaway test data; their nsec/key material is only in `evidence/ux-audit/audit-test-identity-nsec.txt` (test data, not embedded in either app). Audit DBs live in `/tmp/mc-ux-*`; snapshots are in `evidence/ux-audit/after/` with the test nsec redacted in the SQL dumps. Follow-up DBs live in `/tmp/mc-ux-followup/`; `followup/` screenshots were captured with the import field cleared/cropped so no nsec appears in them, and its capture analysis/decryption outputs contain only protocol data and test-note operations.
15. **Sync transparency (UX item #1, delivered)**: per-relay status, last-synced time and pending count now persist in `last_sync`/outbox and the details view shows everything the CLI reports. Retry re-runs sync; per spec §6 a wrap acknowledged by at least one relay is marked published and is not re-sent to a still-failing relay (only still-pending wraps are republished), so Retry is not a per-relay backfill of already-published wraps. Live failure was simulated with a closed local port (`ws://127.0.0.1:7999`) rather than a network partition. Android instrumentation tests were rerun after the change (6/6, 0 failures). No wire-format/encryption/default-relay changes.
16. **iOS physical-device/archive signing not done**: the v1 iOS deliverable is the unsigned Debug Simulator bundle `dist/ios/MarkdownCity.app` built with `CODE_SIGNING_ALLOWED=NO`. No provisioning profile, archive, IPA or physical-device install was attempted (`APPLE_TEAM_ID` is present in the environment but was not validated); device/archive signing remains a separate follow-up.
17. **iOS Debug artifact and local relay**: the delivered simulator bundle is Debug and uses `ios/MarkdownCity/Info-Debug.plist` with `NSAppTransportSecurity/NSAllowsLocalNetworking=true` solely so tests can reach `ws://127.0.0.1:7777`; Release `Info.plist` has no ATS exception and the 10 default relays remain public `wss://` URLs. The simulator shares the host loopback, so iOS uses `ws://127.0.0.1:7777` (no `10.0.2.2` mapping).
18. **iOS scope and coverage limits**: no CLI on iOS, no background/periodic sync, identity remains in app-sandbox SQLite (no Keychain migration), and no App Store/TestFlight packaging. XCUITests ran on the iPhone 17 simulator in portrait; iPad layouts, physical devices and other runtime versions (<26.5) were not exercised. Core behavior inherited: for an internally deleted note ingested before any put, the tombstone row's internal `created_at` can be 0; active projections and observable tombstone fields are order-independent and were verified. The app target blueprint name is `MarkdownCityApp` (scheme remains `MarkdownCity`, product `MarkdownCity.app`, bundle `city.markdown.ios`) to avoid colliding with the SwiftPM executable product `MarkdownCity`. Post-merge note-history parity was added on 2026-12-28 after `main` gained note history: the iOS History button opens a version sheet with preview and restore-as-new-edit (`HistoryView.swift`), the shared `AppModel` history API is public, `NoteHistoryTests`/`AppModel` history test cover the model and `testNoteHistoryPreviewAndRestore` covers the UI; the simulator bundle was rebuilt (5.2 MB, debug dylib SHA-256 `6051f836846300fe6671889eb470c3302ce127688eb61f4eda8df476d6ce649e2`) and all suites plus the local-relay E2E were rerun.
19. **iOS local tooling**: local-relay E2E requires `ws` + `nostr-tools` at `/Volumes/SSD/tools/nostr-ref/node_modules` (linked as `relay/node_modules`; the E2E script creates the symlink if missing). Package-scheme simulator tests use `/Volumes/SSD/DerivedData/markdown-city-ios-package` and app-project tests use `/Volumes/SSD/DerivedData/markdown-city-ios` so the package CLI product never collides with the app target. The E2E uses the committed shared test-vector identity (throwaway test data) and the local relay, not public relays; inherited relay caveats above still apply.

## 7. Evidence index (all under `/Volumes/SSD/git/markdown.city/evidence/`)

- `README.md` — index of every evidence file.
- `build-info.txt`, `disk-usage.txt`, `test-summary.txt` — artifacts/signatures/hashes, disk placement, test outcomes.
- `macos/` — GUI screenshots (create/edit/save/preview/relaunch/sync/public notes), `cli-crud-check.txt`, `macos-db-final-dump.txt`.
- `android/` — UI screenshots (create, preview, list, settings, sync, delete, offline edits, convergence, relaunch, post-fix and public-relay flows), `android-db-final.sqlite` + `-wal/-shm`, `android-db-final-dump.txt`, `nsec-dump.txt`.
- `e2e/` — pre-fix cross-platform JSON results, tombstone, offline divergence convergence, winner op, ops log, final list.
- `relay/` — `relay-events.jsonl` (raw captured frames, live), `relay-events-pre-fix.jsonl` (archived), `capture-analysis.txt`, `decrypted-capture.txt`, `relay-probe.txt`, `public-relay-noslol-verify.txt`, and the analysis/verification scripts.
- `relays/` — relay selection dataset, candidate lists, probe rounds 1–5, persistence + burst tests, `SELECTION.md`, `selection.json`, `rebuild-probe-*.json/.txt`, and `redundancy/` (macOS/Android end-to-end redundancy evidence).
- `rebuild/` — from-scratch rebuild evidence (fresh-profile CRUD/sync JSON, Android screenshots/dumps, macOS GUI screenshot, `README.md`).
- `tests/` — copied XML results for Android unit and instrumentation runs (clean-rebuild run refreshed 2026-12-26).
- `ux-audit/` — real-user UX audit (2026-12-26): `bugs.md` (B1–B18, all fixed/retested), `ux-improvements.md` (remaining open UX proposals + closed follow-up summary), `before/{macos,android}/` and `after/{macos,android}/` screenshots, final DB snapshots/dumps, audit relay capture + `capture-analysis.txt` + `decrypted-ux-capture.txt`, `build-verify.txt`, `tests/` (Swift 18, Android JVM 23, instrumentation 5).
- `ux-audit/followup/` — B14–B18 follow-up (2026-12-26): `live-checks.md` (observed outcomes), `shots/` (macOS/Android B15–B18), `relay-capture-ux-followup-20261226.jsonl` + `analyze_followup_capture.py` → `capture-analysis.txt` + `decrypt_followup_capture.mjs` → `decrypted-followup-capture.txt`, `db-states.txt` (macOS vs Android note projections and op logs), `build-verify.txt` (artifact sizes/SHA-256, codesign, apksigner, test counts), `tests/` (Swift 19/19, Android JVM 24/24, instrumentation 6/6).
- `ux-audit/item1/` — item #1 sync transparency (2026-12-26): `live-checks.md` (observed outcomes), `shots/` (macOS cropped + Android), `android-ui/` UI hierarchy dumps, `relay-capture-20261226.jsonl` + `capture-analysis.txt`, `db-states.txt` (persisted `last_sync`/outbox checks), `build-verify.txt`, `tests/` (Swift 22/22, Android JVM 27/27, instrumentation 6/6).
- `ux-audit/item1-pixel7a/` — item #1 sync transparency on physical Pixel_7a (2026-12-26): `README.md`, `shots/`, `ui/`, `relay-capture-pixel7a.jsonl` + `capture-analysis.txt`.
- `ux-audit/sync-mac-pixel7a/` — MacBook ↔ Pixel_7a shared-identity/public-relay sync check (2026-12-26): `README.md`, shared relays/npub, list dumps, screenshots.
- iOS port evidence (in this worktree): `/Volumes/SSD/git/markdown.city-worktrees/ios-app/evidence/ios/` — 30 XCUITest screenshots + `m2-launch-empty-list.png`, `capture-analysis.txt`, `decrypted-capture.txt`, `e2e-verification.txt`, `ios-e2e-relay-capture.jsonl`, `e2e/` run artifacts + DBs, `logs/` test/build logs and attachment manifests; index in the worktree's `evidence/README.md`.

## 8. iOS port verification (2026-12-28)

**Outcome.** The iOS 17+ SwiftUI app is implemented (including post-merge note-history parity with macOS/Android), builds unsigned for the Simulator, passes the shared core and app-project unit suites, passes all XCUITest UI flows, and passes a cross-device local-relay E2E against the macOS CLI using the same test-vector identity. No wire-format, `mc1`, NIP-44/NIP-59 layering, conflict-rule or default-relay changes were made; `docs/SYNC_SPEC.md` and `shared/vectors/vectors.json` are untouched.

**Commands and observed results (all run in `/Volumes/SSD/git/markdown.city-worktrees/ios-app`):**

1. `(cd macos && swift test)` — **51 tests, 0 failures** (macOS regression plus shared `AppModelTests`, `NoteHistoryTests`, and `MarkdownBlockTests`; log `evidence/ios/logs/macos-swift-test.log`).
2. `(cd macos && xcodebuild test -scheme MarkdownCity-Package -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /Volumes/SSD/DerivedData/markdown-city-ios-package)` — **51 tests, 0 failures** on the iPhone 17 Simulator using the vendored libsecp256k1 C target (log `evidence/ios/logs/test-ios-script.log`).
3. App-project unit and UI runs on `-derivedDataPath /Volumes/SSD/DerivedData/markdown-city-ios` — unit (`-only-testing:MarkdownCityTests`): **51 tests / 0 failures** (log `evidence/ios/logs/ios-unit-tests.log`); UI (`-only-testing:MarkdownCityUITests`): **4 passed** — `testNoteHistoryPreviewAndRestore` (90.0 s), `testNoteLifecycleReaderTableDirtyGuardSearchDeleteAndPersistence` (112.1 s), `testSettingsIdentityRevealCopyImportWarningAndRelays` (106.9 s), `testOfflineSyncFailureDetailsRetryAndPending` (59.6 s); `LocalRelayE2ETests.testCrossDeviceSyncWithLocalRelay` skipped in this run because no relay was running on 7777 (it passed in the E2E script run below). Log `evidence/ios/logs/ios-ui-tests.log`; result bundle `/Volumes/SSD/DerivedData/markdown-city-ios/Logs/Test/Test-MarkdownCity-2026.12.28_22-17-24-+0800.xcresult`.
4. `./scripts/build-ios-app.sh` — **BUILD SUCCEEDED**; copied to `dist/ios/MarkdownCity.app` (5.2 MB). `Info.plist`: `CFBundleIdentifier=city.markdown.ios`, `CFBundleDisplayName=Markdown City`, `CFBundleShortVersionString=1.0.0`, `MinimumOSVersion=17.0`, `UIDeviceFamily=[1,2]`, `DTPlatformName=iphonesimulator`, `DTSDKName=iphonesimulator26.5`; main executable SHA-256 `3c3cea9f...`, debug dylib SHA-256 `6051f836...`. Unsigned simulator only; no device/archive signing.
5. `./scripts/test-ios.sh` — exit 0: package-scheme tests 51/51, app-project unit tests 51/51, simulator build succeeded (log `evidence/ios/logs/test-ios-script.log`).
6. `./scripts/e2e-ios-local-relay.sh` — **PASS** on the final post-history build (log `evidence/ios/e2e/ios-e2e-xcodebuild.log`, XCUITest passed in 178.9 s):
   - Relay on `ws://127.0.0.1:7777` captured 12 unique client EVENT wraps (64 JSONL records: `in=32`, `stored=12`, `req=10`, `close=10`).
   - Host macOS CLI (`--db` temp DB, alice test-vector nsec) created `Host Note`, updated it (`updated on host`), created and deleted `Host Gone`, and synced 4 wraps; iOS imported the same nsec, synced, saw `Host Note` (and not the `Host Gone` tombstone), created/updated `iOS Note`, edited `Host Note` (`updated from iOS`), created/updated/deleted `iOS Temp`, switched to an unreachable relay (`ws://127.0.0.1:59999`), created/updated `Retry Note` (pending outbox 2, sync failed), terminated/relaunched with `Retry Note` present and `2 notes pending` + persisted failure, restored the relay, tapped Retry to publish, and ran a second harmless sync.
   - Host sync after iOS: `published=0, pending_remaining=0, fetched_events=12, applied_ops=8, duplicates=4, invalid=0, relays 1/1 fetch ok`. Host duplicate sync: `published=0, applied_ops=0, duplicates=12, invalid=0`. Host active notes converged to `Host Note` (`updated from iOS`), `iOS Note`, `Retry Note`; `Host Gone` and `iOS Temp` are tombstones (host DB: 3 active, 2 deleted, 12 ops, 0 pending outbox).
   - Reverse-order offline ingest of all 12 wraps into a fresh DB: 12/12 `applied`, 3 active + 2 tombstones, active-note projection and observable tombstone fields identical to the host DB.
   - Capture analysis: 12/12 events kind 1059, 12/12 tags exactly one `["p", 1be23a5b...]` (alice pubkey), 12 distinct ephemeral wrap pubkeys and event ids, all content base64 with NIP-44 version byte 2, 12/12 stored, no other kinds; plaintext canary scan (titles, bodies, tags, `"title"`, `"body"`, `"op_id"`, `"op"`, `"action"`, `mc1`, `note:`, canary strings) shows 0 occurrences outside ciphertext and 0 UUID-like strings outside ciphertext.
   - Reference `nostr-tools` offline decryption (`nip59.unwrapEvent`): 12/12 wraps decrypt, 12 mc1 ops (10 put, 2 delete), titles `Host Gone`, `Host Note`, `Retry Note`, `Untitled`, `iOS Note`, `iOS Temp`, non-mc1 0.
   - Evidence: `evidence/ios/capture-analysis.txt`, `decrypted-capture.txt`, `e2e-verification.txt`, `ios-e2e-relay-capture.jsonl`, `e2e/` (`01..16` host/order JSON, `decrypted-ops.json`, `host-db.sqlite`, `order-db.sqlite`, `relay.log`, XCUITest log); raw capture also at `relay/capture/ios-e2e.jsonl`.
7. Screenshots: 30 XCUITest attachments extracted from the final full-test and E2E xcresults into `evidence/ios/screenshots/`: `01-empty-list` … `20-after-retry-list`, `20b-offline-relaunch-pending`, `21-e2e-host-note-fetched` … `25-e2e-relaunch-persisted`, `27-history-list` … `30-history-preview-current`, plus the earlier `m2-launch-empty-list.png`. They cover create/edit/save, Reading mode + GFM table, list/search/empty states, dirty-guard Save/Discard/Cancel dialog, Reading tags/updated title, delete confirmation, note history list/older preview/restore/current-version state, Settings identity reveal/copy/import warning/relay validation/reset, sync failure status/details/per-relay errors/Retry, offline relaunch pending, cross-device fetch/sync OK, failed-relay pending + retry, and relaunch persistence.

**M0–M5 map.** M0 vendored libsecp256k1 0.6.0 source/checksum/LICENSE and SwiftPM C target with macOS+iOS test parity; M1 shared AppModel/parser/date helpers with tests; M2 hand-authored Xcode project, Info.plists, assets, scripts, sandbox DB and simulator launch; M3 SwiftUI screens/flows with mirrored accessibility ids and screenshots; M4 XCUITests + local-relay E2E with offline/relaunch/retry + capture canary/decryption + reverse-order ingestion; M5 README/DECISIONS/PLAN/REPORT/evidence/plan updates. Post-merge (2026-12-28) `main`'s note-history feature was merged into the port and the missing iOS history screen/action was added for full parity. Caveats are §6 items 16–19.

**Evidence index (worktree `evidence/`).**
- `evidence/README.md` — iOS evidence index and pointer to base platform evidence.
- `evidence/ios/screenshots/` — 31 PNGs (30 XCUITest + M2 launch).
- `evidence/ios/{analyze_capture.py,decrypt_capture.mjs,verify_e2e.py}` — reusable iOS capture analysis/decryption/state verification scripts.
- `evidence/ios/{capture-analysis.txt,decrypted-capture.txt,e2e-verification.txt,ios-e2e-relay-capture.jsonl}` — final E2E results.
- `evidence/ios/e2e/` — numbered host/order outputs, `decrypted-ops.json`, `host-db.sqlite`, `order-db.sqlite`, `relay.log`, `ios-e2e-xcodebuild.log`.
- `evidence/ios/logs/` — `macos-swift-test.log`, `ios-unit-tests.log`, `ios-ui-tests.log`, `test-ios-script.log`, `ios-full-test.log` (pre-history full run), `attachments-full-manifest.json`, `attachments-e2e-manifest.json`.
