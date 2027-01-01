# PLAN — Markdown City (Android + macOS + iOS, encrypted Nostr CRUD sync)

Status (2026-12-28): all original Android/macOS milestones below are implemented and verified, the iOS 17+ port (M0–M5 in `docs/ios-port-plan.md`) is implemented and verified on the iOS Simulator (see `REPORT.md` §8 and `evidence/ios/`), and the QR onboarding + dynamic relay discovery work (milestones 14–15; `REPORT.md` §9) is implemented on macOS, iOS and Android. Physical-device signing remains a follow-up. Current verified behavior, artifacts and caveats are in `REPORT.md`; remaining open UX proposals are in `evidence/ux-audit/ux-improvements.md`.

## Architecture

Monorepo at /Users/gareth/git/markdown.city (symlink -> /Volumes/SSD/git/markdown.city).

- docs/SYNC_SPEC.md — single normative wire format shared by both apps (rumor kind 30078 inside NIP-59 seal kind 13 inside gift wrap kind 1059, NIP-44 v2 payloads, op schema v1, LWW total-order conflict rule, relay protocol).
- shared/vectors/vectors.json — deterministic test vectors generated from nostr-tools 2.27.0 by tools/gen-vectors.mjs; consumed by both the Kotlin and Swift test suites.
- android/ — Kotlin + Jetpack Compose app (minSdk 26, target/compile 36). Local store: SQLite via android.database.sqlite (satisfies "Room/SQLite"). Crypto: fr.acinq.secp256k1:secp256k1-kmp-jni-android (libsecp256k1 JNI: pubkey, Schnorr sign/verify, ECDH). Pure Kotlin NIP-44 (ChaCha20 + HMAC-SHA256 + HKDF + padding), pure Kotlin bech32. WebSocket: OkHttp. Tests: JVM unit tests against shared vectors, instrumentation tests on the emulator, plus adb-driven UI verification.
- macos/ — multiplatform SwiftPM package: library target MarkdownCityCore (shared Apple core: crypto, SQLite store, sync engine, `@MainActor` AppModel with injected clipboard, MarkdownBlock parser/title helpers; unit-tested) and executable target MarkdownCity (macOS SwiftUI app + `--cli`). Local store: SQLite via system libsqlite3. Crypto: vendored libsecp256k1 **0.6.0** compiled as SwiftPM C target CSecp256k1 (no Homebrew `/opt/homebrew` paths or unsafeFlags), pure Swift ChaCha20, CryptoKit SHA-256/HMAC/HKDF, pure Swift NIP-44 + bech32. WebSocket: URLSessionWebSocketTask. Platforms: macOS 13 + iOS 17. Tests: swift test against shared vectors and shared state/parser/history/QR/relay-discovery tests (68 total).
- ios/ — hand-authored `ios/MarkdownCity.xcodeproj`: iOS 17.0+ SwiftUI app target `MarkdownCityApp` (scheme `MarkdownCity`, product `MarkdownCity.app`, bundle id `city.markdown.ios`, display name "Markdown City", universal iPhone/iPad, Swift 5 mode), linking `../macos` product `MarkdownCityCore`; `MarkdownCityTests` shares the core test files and `MarkdownCityUITests` drives the UI flows + local-relay E2E. Includes the note-history sheet (version list, markdown preview, restore as a new edit), QR pairing sheets/scanner and relay-role settings matching macOS/Android. DB in app sandbox Application Support; no CLI/background sync/Keychain in v1. Debug-only ATS local-networking exception for `ws://127.0.0.1` relay tests.
- relay/ — small local Nostr relay used for deterministic end-to-end and raw-traffic verification (NIP-01 EVENT/REQ/EOSE/OK, writes raw events to a JSONL capture file); 10 public relays are configured as defaults and exercised end-to-end (selection in `evidence/relays/SELECTION.md`).
- scripts/ — build, test, and cross-platform verification scripts, including `build-ios-app.sh`, `test-ios.sh` and `e2e-ios-local-relay.sh`.

## Event schema (summary; full details in docs/SYNC_SPEC.md)

- Rumor (never published): kind 30078, tags [["d","note:<uuid>"],["v","mc1"]], content = op JSON, unsigned, id = sha256(NIP-01 serialization).
- Seal: kind 13, identity pubkey (same as rumor, NIP-59), randomized created_at, tags [], content = NIP-44(rumor, identity_priv -> identity_pub), Schnorr-signed by the identity key.
- Wrap (published): kind 1059, independent ephemeral pubkey, randomized created_at, tags [["p", identity_pub]], content = NIP-44(seal, wrap_priv -> identity_pub), Schnorr-signed.
- Op: {v:1, op:"put"|"delete", id, title, body, tags, created_at, updated_at | deleted_at, device, op_id}.

## Sync / conflict algorithm

- Local-first: all edits write SQLite immediately (ops log + notes projection + outbox). Sync is an explicit on-demand action (macOS toolbar, Android list/editor, CLI); no background timer is implemented. Sync runs off the UI thread and never blocks local edits.
- Outbox stores the exact signed wrap JSON per local op. Sync attempts pending wraps once per configured relay per sync, marks published after >=1 OK, and leaves unacknowledged wraps pending to be republished unchanged (same signed wrap event id) on the next sync (docs/SYNC_SPEC.md §6); no timed in-sync retries.
- Sync status transparency (item #1): every sync builds a per-relay RelayStatus (publish/fetch outcome + error text) and a SyncSummary (counts, resurrected titles, relays), persisted under the `last_sync` setting. Both UIs keep the one-line summary, show `Last synced` time and `N notes pending`, and expose a `Sync details` sheet/dialog with per-relay status icon/outcome/errors and Retry; a Retry action also appears in the failure status. Retry re-runs sync (republishing unchanged pending wraps per spec §6).
- Fetch subscribes to {"kinds":[1059],"#p":[identity_pub]} on every relay, collects until EOSE/timeout, dedupes by event id, verifies id/signature, decrypts wrap then seal, validates the op, appends to the ops log, and recomputes the note projection.
- Conflict rule: per note id, the op with the greatest (ts, rank, device, op_id) wins; rank delete=1 > put=0; ts is updated_at or deleted_at in ms. Order-independent, idempotent, deterministic. Tombstones are retained forever.
- Relay roles + NIP-65: `RelayEntry {url, read, write}` (plain URL = both; `URL read` / `URL write`); pending wraps and signed kind-10002 relay-list metadata publish to write/outbox relays, wraps and kind-10002 fetch from all configured entries. Newest valid remote kind-10002 is adopted unless a newer local dirty list wins; local changes publish with monotonic `created_at`, pending signed metadata retries until acknowledged, and adoption clears dirty. Persisted settings: `relay_entries`, `relay_list_dirty`, `relay_list_updated_at`, `relay_list_pending_event`, `relay_list_last_published_at`, `relay_list_last_seen_at`, `relay_list_last_seen_id`, `relay_health`, `relay_discovery_last_at`.
- NIP-66 discovery + health hysteresis: failures count only when a healthy quorum exists (n<=2: >=1 healthy; n=3: >=2; n>3: max(3, ceil(2n/3))); a relay is eligible after >=3 counted failures spanning >=1h; discovery queries healthy peers for kind-30166 (`#N=59`), requires valid signature/freshness <=7d/public clearnet `wss://`/`N` tags 59+1/no positive `R` restriction/>=2 distinct monitors/non-existing, ranks by monitors/rtt/freshness/url, live-probes old relay then candidate, replaces at most 1 per sync preserving roles, keeps old list if no verified candidate, and persists a 1h cooldown. Replacements mark the NIP-65 list dirty and are reported in CLI `replaced_relays` and UI status suffix.
- QR onboarding: `IdentityQR` encodes/parses `markdowncity://pair/v1?nsec=<percent-encoded>&relay=<percent-encoded spec>` (max 10 hints; also accepts raw nsec/hex, nostr: and query forms). Pairing sheets render QR locally with a secret-key warning; scanners use AVFoundation (macOS/iOS) and CameraX+ZXing core (Android); import-field paste is a camera-less fallback. QR import applies identity + relay hints (dirty list), shows the existing local-notes/pending warning when needed, and triggers sync.

## Milestones

1. Docs + vectors (SYNC_SPEC.md, PLAN.md, DECISIONS.md, vectors.json).
2. macOS core library: crypto (bech32, NIP-44, events, NIP-59), SQLite store, sync engine, relay client. Unit tests against shared vectors.
3. macOS SwiftUI app: list/search, editor with markdown preview, delete, sync, settings (relays, npub/nsec export/import). Build release, ad-hoc sign, bundle .app, launch + verify.
4. Android core + JVM unit tests against shared vectors; Compose UI; build release APK signed with generated keystore; install on emulator; verify UI + persistence.
5. Relay: local NIP-01 relay with raw capture; end-to-end across both apps; raw capture grep proof of ciphertext-only; public relay publish/fetch.
6. Cross-platform interop: shared identity, create/edit/delete on both sides, offline divergence convergence, no duplicates.
7. README.md, REPORT.md, final definition-of-done audit.
8. iOS M0: vendor libsecp256k1 0.6.0 C target; package platforms macOS 13 + iOS 17; shared vector/crypto tests green on macOS and iOS Simulator.
9. iOS M1: extract AppModel (injected clipboard) and MarkdownBlock parser/title/date helpers into shared core; add tests; macOS green.
10. iOS M2: hand-authored iOS Xcode project, Info.plists, asset catalog, build/test scripts; sandbox DB path; launches to empty list on simulator.
11. iOS M3: SwiftUI list/reader/editor/note-history/settings/sync-details with accessibility ids; screenshots of all flows.
12. iOS M4: local-relay E2E with macOS CLI (create/edit/delete both sides, tombstones, duplicate sync, reverse-order offline ingest, offline relaunch pending + retry), capture canary/decryption, XCUITest coverage and evidence under `evidence/ios/`.
13. iOS M5: README/DECISIONS/PLAN/REPORT/evidence docs, accurate port plan notes and honest caveats.
14. QR onboarding: identity QR payload encode/parse + QR image renderer + AVFoundation/CameraX scanners + Show/Scan pairing UI + paste fallback on macOS, iOS and Android; tests for payload roundtrip, QR decode (Apple CoreImage) and imported identity/relay hints; UI test for QR sheet/close, scanner permission/close and relay role validation/save/reset.
15. Dynamic relay discovery: NIP-65 relay roles/shared kind-10002 reconciliation and NIP-66 kind-30166 discovery/replacement with health hysteresis, live-probing, monitor agreement, cooldown and summary reporting across Swift/Kotlin cores, CLIs, UIs, tests and E2E capture analysis/decryption.

## Verification plan

- df -h before/after; symlink resolution check.
- swift test (core vectors, store, conflict, wrap roundtrip and plaintext-leak assertion).
- Kotlin JVM unit tests (same vectors, conflict, wrap roundtrip, plaintext-leak assertion) + instrumentation.
- Tap-through adb UI test on emulator (create/edit/preview/delete/search, force-stop, relaunch, data persists); APK installed with adb install -r.
- macOS app launched with open; drive UI (screenshots + verification through its own store), quit and relaunch to prove persistence.
- Relay capture: raw websocket frames from the local relay and relay query on public relays; grep for note title/body/tag strings must return nothing.
- End-to-end: sync Android note -> macOS, macOS edit -> Android, delete tombstone -> other side, offline edits on both sides -> converge identically.
- QR + dynamic relays: Swift 68/68, Android JVM 68/68, iOS package/app unit 68/68; new `IdentityQRTests`/`IdentityQRTest`, `RelayDiscoveryTests`/`RelayDiscoveryTest`, updated sync leak/capture tests; iOS QR/relay-role UI flow passes; local-relay E2E exercises host `pair-qr` -> QR payload paste import on simulator, NIP-65 kind-10002 publishing/adoption, fresh CLI `import-qr` device convergence, reverse-order kind-1059 ingest, and capture analysis/decryption that separates kind-1059 wraps from kind-10002 metadata (see `REPORT.md` §9 for exact results).
- iOS: `(cd macos && swift test)` 68/68; iOS Simulator package-scheme tests 68/68; app-project tests 68 unit/68 + 5 UI flows pass (local-relay E2E skipped unless relay up); `./scripts/build-ios-app.sh` produces `dist/ios/MarkdownCity.app`; `./scripts/e2e-ios-local-relay.sh` passes with 12 kind-1059 wraps and 4 kind-10002 metadata events (16 stored), QR payload paste onboarding on the simulator and a fresh CLI `import-qr` device converging on 12 ops, 12/12 Note Operations decrypting, zero plaintext canaries/UUIDs outside ciphertext, 2 tombstones, identical reverse-order ingest projection, and offline relaunch pending + retry; UI-test attachments/screenshots under `evidence/ios/`.
- iOS caveats: v1 artifact is an unsigned Debug Simulator build; physical-device/archive signing, CLI, background sync, Keychain migration and App Store packaging are out of scope; XCUITests ran on iPhone 17 simulator portrait only; Debug plist allows local networking for `ws://127.0.0.1` tests (Release plist has no ATS exception).
