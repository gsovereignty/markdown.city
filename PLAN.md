# PLAN — Markdown City (Android + macOS, encrypted Nostr CRUD sync)

Status (2026-12-26): all milestones below are implemented and verified. Current verified behavior, artifacts and caveats are in `REPORT.md`; remaining open UX proposals are in `evidence/ux-audit/ux-improvements.md`.

## Architecture

Monorepo at /Users/gareth/git/markdown.city (symlink -> /Volumes/SSD/git/markdown.city).

- docs/SYNC_SPEC.md — single normative wire format shared by both apps (rumor kind 30078 inside NIP-59 seal kind 13 inside gift wrap kind 1059, NIP-44 v2 payloads, op schema v1, LWW total-order conflict rule, relay protocol).
- shared/vectors/vectors.json — deterministic test vectors generated from nostr-tools 2.27.0 by tools/gen-vectors.mjs; consumed by both the Kotlin and Swift test suites.
- android/ — Kotlin + Jetpack Compose app (minSdk 26, target/compile 36). Local store: SQLite via android.database.sqlite (satisfies "Room/SQLite"). Crypto: fr.acinq.secp256k1:secp256k1-kmp-jni-android (libsecp256k1 JNI: pubkey, Schnorr sign/verify, ECDH). Pure Kotlin NIP-44 (ChaCha20 + HMAC-SHA256 + HKDF + padding), pure Kotlin bech32. WebSocket: OkHttp. Tests: JVM unit tests against shared vectors, instrumentation tests on the emulator, plus adb-driven UI verification.
- macos/ — Swift + SwiftUI app packaged as MarkdownCity.app. SwiftPM package with library target MarkdownCityCore (unit-tested) and executable target MarkdownCity (SwiftUI app). Local store: SQLite via system libsqlite3. Crypto: system libsecp256k1 (Homebrew /opt/homebrew/lib/libsecp256k1, statically linked into the bundle), pure Swift ChaCha20, CryptoKit SHA-256/HMAC/HKDF, pure Swift NIP-44 + bech32. WebSocket: URLSessionWebSocketTask. Tests: swift test against shared vectors.
- relay/ — small local Nostr relay used for deterministic end-to-end and raw-traffic verification (NIP-01 EVENT/REQ/EOSE/OK, writes raw events to a JSONL capture file); 10 public relays are configured as defaults and exercised end-to-end (selection in `evidence/relays/SELECTION.md`).
- scripts/ — build, test, and cross-platform verification scripts.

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

## Milestones

1. Docs + vectors (SYNC_SPEC.md, PLAN.md, DECISIONS.md, vectors.json).
2. macOS core library: crypto (bech32, NIP-44, events, NIP-59), SQLite store, sync engine, relay client. Unit tests against shared vectors.
3. macOS SwiftUI app: list/search, editor with markdown preview, delete, sync, settings (relays, npub/nsec export/import). Build release, ad-hoc sign, bundle .app, launch + verify.
4. Android core + JVM unit tests against shared vectors; Compose UI; build release APK signed with generated keystore; install on emulator; verify UI + persistence.
5. Relay: local NIP-01 relay with raw capture; end-to-end across both apps; raw capture grep proof of ciphertext-only; public relay publish/fetch.
6. Cross-platform interop: shared identity, create/edit/delete on both sides, offline divergence convergence, no duplicates.
7. README.md, REPORT.md, final definition-of-done audit.

## Verification plan

- df -h before/after; symlink resolution check.
- swift test (core vectors, store, conflict, wrap roundtrip and plaintext-leak assertion).
- Kotlin JVM unit tests (same vectors, conflict, wrap roundtrip, plaintext-leak assertion) + instrumentation.
- Tap-through adb UI test on emulator (create/edit/preview/delete/search, force-stop, relaunch, data persists); APK installed with adb install -r.
- macOS app launched with open; drive UI (screenshots + verification through its own store), quit and relaunch to prove persistence.
- Relay capture: raw websocket frames from the local relay and relay query on public relays; grep for note title/body/tag strings must return nothing.
- End-to-end: sync Android note -> macOS, macOS edit -> Android, delete tombstone -> other side, offline edits on both sides -> converge identically.
