# Web Interface Proposal — Markdown City Web

**Status:** Proposal for review · **Date:** 2026-12-29
**Worktree / branch:** `/Volumes/SSD/git/markdown.city-worktrees/web-interface` (`feature/web-interface`), based on `main` @ `84b0a05`
**Hard constraint:** no backend and no server-side components built or operated by this project. Per the scoping answer, the only network servers the web app may use are existing Nostr relays.

## 1. Recommendation

Build **Markdown City Web** as a static, installable **Progressive Web App (PWA)** under a new top-level `web/` directory:

- **Delivery:** a folder of static HTML, CSS, JS, icons, and a service worker on any HTTPS static host or CDN. No SSR, API, serverless function, database server, auth service, relay, or proxy.
- **Stack:** TypeScript + React + Vite, built as a client-side single-page app. Routing is hash-based so hosting needs no rewrite rules and works from a subpath.
- **Browser storage:** IndexedDB, owned by a dedicated Web Worker, with object stores that mirror the existing local schema in [SYNC_SPEC.md](SYNC_SPEC.md) §8.
- **Crypto and wire format:** `nostr-tools` (pinned to the reference version, currently 2.27.0) or its underlying `@noble/*` primitives. The web client implements the existing Note Operation protocol and Note Summary Sidecar dispatch unchanged (wire ids `mc1` / `mc2`). [shared/vectors/vectors.json](../shared/vectors/vectors.json) is the conformance gate.
- **Sync:** explicit, user-triggered, browser WebSocket (`wss://`) connections directly from the Worker to the user's configured public relays — the same relays and protocol the Android, macOS, and iOS apps already use. There is no automatic or background sync.
- **Key handling:** the identity key lives in IndexedDB (owned by the Worker), never in `localStorage`, cookies, URLs, or logs. Only the Worker performs signing and encryption. Strict CSP, no third-party runtime scripts, and raw HTML disabled in markdown are the primary defenses.
- **UI:** responsive, reader-first notes app mirroring the native clients: notes list + search, Markdown editor / Reading mode, note history with restore, identity and relay settings, QR pairing, sync details, and metadata sidecar display.

The first usable release (local notes + relay sync) is **M2**; full parity (NIP-66 discovery, QR scanning, Note Summary Sidecars, backups) is **M3**. Section 12 gives milestones and estimates, Section 11 the acceptance gate.

### 1.1 What "no backend" means in this proposal

| Allowed in production | Not allowed in production |
|---|---|
| Static file hosting / CDN serving the built `web/dist/` files over HTTPS | Any first-party API, serverless/edge function, SSR/ISR server, or Node process |
| A service worker in the browser caching static app assets | Database, object storage, auth/session service, or file-upload service |
| Direct browser-to-relay `wss://` NIP-01 connections to user-configured Nostr relays | First-party relay hosting, WebRTC signaling service, push notification service |
| Browser storage (IndexedDB, Cache Storage) and Web Crypto / pure-JS crypto | Server-side search, AI, rendering, OG image generation, analytics, or telemetry |
| Text-only relay hints learned via NIP-66 (metadata only) | Any proxy or relay bridge that would hide or forward traffic on the app's behalf |

The static host and public relays are third-party infrastructure, not components of this project. Relays already see exactly what they see from the native apps: outer `kind 1059` wraps, the user's pubkey in the `p` tag, randomized timestamps, ciphertext size, and connection metadata ([SYNC_SPEC.md](SYNC_SPEC.md) §6.1). The web app introduces no new data collection.

**Rejected alternatives:** Next.js/Remix/SvelteKit server modes (violate the constraint), SQLite WASM/OPFS persistence (extra runtime and cross-browser worker quirks for little benefit at this data size), NIP-07/NIP-46 signers in v1 (adds another external dependency and does not fit the self-encrypted gift-wrap flow cleanly), and "sync through a tiny proxy" (explicitly disallowed).

## 2. Scope and parity targets

Reference behavior comes from [README.md](../README.md), [SYNC_SPEC.md](SYNC_SPEC.md), [MC2_SIDECAR_SPEC.md](MC2_SIDECAR_SPEC.md), and the shared Swift AppModel used by macOS and iOS.

| Capability | Phase | Notes for the web client |
|---|---|---|
| Local create / read / edit / delete, tags, derived title | M1 | Same operation schema and LWW result as native |
| Search over title/body/tags | M1 | Unicode case-insensitive substring, leading `#` tag semantics per SYNC_SPEC §8 |
| Reading mode (headings, lists, code fences, quotes, rules, GFM tables, bold/italic/code/strikethrough) | M1 | `markdown-it` with `html: false`; no remote content fetched |
| Per-note history viewer and restore-as-new-edit | M1 | Derived from the append-only `ops` store |
| Identity: generate on first run, npub copy, nsec reveal/copy, nsec/hex/`nostr:nsec…` import, pairing payload paste | M1 | Same validation and replacement warnings as SYNC_SPEC §7 |
| Relay list editor with `read`/`write` role tokens, validation, reset to the 10 defaults | M1 | Validation identical to SYNC_SPEC §8 |
| Explicit sync: publish outbox, fetch wraps, decrypt/validate/apply, per-relay status, sync details, pending count, resurrected-note reporting | M2 | Same timeouts and retry semantics as SYNC_SPEC §6 |
| NIP-65 shared relay-list metadata (kind 10002) merge, dirty flag, pending republish | M2 | Same settings keys and merge rules as SYNC_SPEC §6.2 |
| QR pairing: show QR, scan via camera or paste payload | M3 | `markdowncity://pair/v1` encode/parse identical; warnings about the secret key |
| NIP-66 relay discovery and health hysteresis | M3 | Same eligibility, candidate checks, replacement safeguards, and cooldown |
| Note Summary Sidecars: dispatch by v-tag, validate, store, display current revision's summary/keywords, Settings toggle | M1 store / M3 display | Sidecars are labelled machine-generated; nothing is silently generated or published |
| Encrypted local backup export/import, storage-persistence UX | M3 | Protects unpublished notes and identity against browser storage eviction |
| Installable PWA, offline shell, update prompt | M1 / polish M3 | Service worker handles static assets only |
| E-ink reading palette, optional passphrase vault lock | M3 / optional | Nice-to-have after core parity |
| Server-side anything, accounts, background sync, push notifications, note sharing between users, collaborative editing | Never | Product is one person, multiple devices, explicit sync |

**Out of scope for v1:** generating Note Summary Sidecar summaries inside the browser (there is no server or model endpoint; display and sync only), changes to the Note Operation / Note Summary Sidecar wire formats, and importing SQLite database files from native apps (identity import + relay sync is the supported path; backup is web-format only).

**Browser baseline (verified in M0):** current and previous stable Chrome/Edge/Firefox on desktop, Safari on macOS, and Safari on iOS/iPadOS 17+. All production features require a secure context (HTTPS or `localhost`). Features that vary by engine — persistent storage grants, `BarcodeDetector`, install prompts — are feature-detected with the fallbacks described below.

## 3. Architecture

```
┌──────────────────────────── Browser tab (same origin) ────────────────────────────┐
│  React UI (main thread)                                                            │
│  Notes list · Reader/Editor · History · Settings · Sync details · Pairing · Setup │
│        │  typed RPC (postMessage / structured clone)      ▲ snapshots + events      │
│        ▼                                                  │                        │
│  Dedicated Web Worker — "core worker"                                              │
│    AppService (commands, validation)                                               │
│    SyncEngine · RelayClient (WebSocket) · NIP-65 · NIP-66 · Health hysteresis      │
│    Codecs: Note Operations, Note Summary Sidecars, gift wrap, NIP-44 v2, NIP-01 events              │
│    Identity: secp256k1 keys, bech32, pairing-payload parser                        │
│    IndexedDB (notes, ops, outbox, processed_events, note_meta, settings, secrets)  │
│        │                                                                           │
└────────┼───────────────────────────────────────────────────────────────────────────┘
         │  wss:// (WebSocket, direct)
         ▼
   User-configured public Nostr relays (unchanged third-party servers)

Service Worker: precache + serve static app assets only — never relay data, never API logic
Static host/CDN: serves web/dist/ files only
```

### 3.1 Why a Worker owns the core

- **Key isolation from the DOM:** the main thread never holds the identity key or performs signing; a reveal or export is an explicit, narrowly scoped RPC. This is defense in depth, not a boundary against same-origin XSS (Section 9).
- **Responsiveness:** WebSocket sync, signature verification, decryption, and large IndexedDB writes stay off the UI thread. Sync never blocks editing, matching the native apps' rule.
- **Single DB writer:** one owner for transactions avoids cross-thread ordering bugs; testable pure TypeScript core can run in Vitest under Node and in the browser unchanged.
- **Clean CSP/test story:** the Worker and main thread are same-origin static modules; Playwright can audit all network egress at the page/worker level.

The Worker is stateless across reloads except for IndexedDB. RPC protocol is versioned internally and covered by tests; the UI has no direct access to `WebSocket`, `indexedDB`, or crypto primitives.

### 3.2 Key flows

**Create / edit / delete (local-first):**
1. UI sends `saveNote` / `deleteNote` with the user's explicit action.
2. Worker builds the operation JSON exactly per SYNC_SPEC §4 (`updated_at` or `deleted_at` = now in ms), computes the LWW key, builds rumor → seal → wrap (gift wrap), signs, and commits **one IndexedDB transaction** that appends the op, updates the note projection, inserts the signed wrap into `outbox`, and records local outbox event ids as processed so echoed copies are ignored.
3. UI receives a new snapshot; the note is saved locally and marked queued for sync. No network is involved.

**Sync (explicit):**
1. UI sends `syncNow`. Worker acquires the cross-tab sync lock (Web Locks API), publishes pending outbox wraps to write relays, merges NIP-65 relay-list metadata, fetches wraps from all configured relays, verifies/decrypts/applies operations, updates health and discovery state, persists `last_sync`, and returns the summary.
2. Local reads and edits remain available throughout; all mutations are transactional.

**Draft safety:** editing happens on a UI-local draft until Save. If a remote operation changes or deletes the open note while the draft is dirty, the UI must not silently discard or overwrite the draft: show a banner ("changed on another device") and offer Save (creating a newer operation) or Discard/Reload. Same model as the native dirty guard.

### 3.3 Multiple tabs and windows

- Every tab shares one IndexedDB database and the same `device_id`.
- **Web Locks** (`markdown-city:sync`) elects one tab to run relay sync at a time; other tabs wait or observe. If Web Locks is unavailable, sync still converges because ingest is idempotent and deduped by `processed_events` and outbox wrap ids.
- **BroadcastChannel** (`markdown-city`) announces commits, identity changes, relay changes, and sync completion so other tabs reload their snapshot.
- Local saves use fresh op ids and per-command transactions, so concurrent tabs cannot corrupt state; LWW resolves ordering deterministically.

## 4. Storage model (IndexedDB)

Database `markdown-city`, versioned with explicit upgrade migrations. Object stores mirror the SQLite tables of SYNC_SPEC §8 and the Note Summary Sidecar schema in MC2_SIDECAR_SPEC §6.1 so wire and merge behavior can be shared line-for-line with the native cores.

| Store | Key | Indexes | Content |
|---|---|---|---|
| `notes` | `id` | `[deleted, updated_at]` | Projection columns: `title, body, tags, created_at, updated_at, deleted, win_ts, win_rank, win_device, win_op_id` |
| `ops` | `[note_id, op_id]` | unique `rumor_id` | `op_json, ts, rank, device`, plus parsed operation payload for history |
| `outbox` | auto-increment `seq` | unique `wrap_event_id`, `published` | `note_id, op_id, wrap_event_id, wrap_json, published, created_at, kind` (note wrap or sidecar wrap) |
| `processed_events` | `event_id` | — | `received_at` (outer wrap dedupe; shared by Note Operation and Note Summary Sidecar wraps) |
| `note_meta` | `[note_id, op_id]` | unique `rumor_id`, `[note_id, content_hash]` | Note Summary Sidecar fields: `content_hash, sidecar_json, generated_at, device` |
| `settings` | `key` | — | Same string keys as SYNC_SPEC §8: `relays`, `relay_entries`, `relay_list_dirty`, `relay_list_updated_at`, `relay_list_pending_event`, `relay_list_last_published_at`, `relay_list_last_seen_at`, `relay_list_last_seen_id`, `relay_health`, `relay_discovery_last_at`, `last_sync`, `meta_sharing_enabled`, `device_id`, web-only keys such as `schema_version` / UI preferences |
| `secrets` | `key` | — | Identity record only (`identity_nsec`, optionally passphrase-wrapped). Never synced, never in `settings`, never exported unless the user explicitly chooses a backup option that includes the key |

**Design notes**

- **Faithful LWW:** store every operation; projection winner is greatest `(ts, rank, device, op_id)` per SYNC_SPEC §5. Tombstones stay forever. An incoming put that beats a known tombstone is reported as a resurrection in the sync summary, exactly like native. History is the note's put operations ordered newest-first; restore emits a new put with a fresh `op_id` and current timestamp.
- **Transactions:** crypto and wrap construction happen before opening the readwrite transaction, because IndexedDB transactions auto-commit across non-IDB awaits. A save transaction touches `ops`, `notes`, `outbox`, and `processed_events` atomically; a sync ingest transaction stores the op, updates the projection, and records `processed_events`.
- **Search:** list non-deleted notes via the `[deleted, updated_at]` index; filter in memory using Unicode case-insensitive substring matching over title, body, and tags, with leading-`#` tag matching and bare-`#` literal behavior per SYNC_SPEC §8. IndexedDB has no SQL `LIKE`, so this is intentionally the in-memory branch the spec already defines for non-ASCII queries. Test parity cases for ASCII and non-ASCII. A normalized search field can be added later if note counts justify it.
- **Title:** the stored `title` is derived from the markdown at save time (first heading, else first non-empty line, else keep the existing title / "Untitled"); list display prefers a heading derived from the body, then the stored title, then "(Untitled)", matching `MarkdownNoteTitle`. The user does not edit title separately.
- **Note Summary Sidecar dispatch:** a rumor's `v` tag selects the schema. Note Operations validate as before; Note Summary Sidecars validate per their spec and land in `note_meta` (never in `ops` or `notes`). Unknown/mismatched v-tags or d-tag namespaces reject only that event. The winning sidecar for the current note content hash is shown as plain text labelled machine-generated.
- **Why IndexedDB:** built into every target browser, transactional, available in Workers, durable enough with persistent-storage grants, and small in code (wrapped with `idb`). SQLite-WASM/OPFS adds a WASM runtime and engine-specific worker quirks without buying SQL compatibility we do not need. `localStorage` is rejected: synchronous, string-only, small quota, and wrong for note content or keys.
- **Durability and eviction:** call `navigator.storage.persist()` during onboarding/Settings and show `navigator.storage.estimate()`; treat granted persistence as best-effort. The onboarding and Settings UI must state clearly that clearing site data erases local notes, that only published encrypted wraps can be recovered from relays with the same nsec, and that unpublished pending notes need an export backup. Importing identity pulls shared notes on the next sync.

## 5. Identity, keys, and cryptography

- **First run:** generate 32 random bytes from `crypto.getRandomValues`, validate range `[1, n-1]`, derive the x-only secp256k1 pubkey, encode `npub`/`nsec` bech32, create a UUIDv4 `device_id`, and prefill the 10 default relays. Onboarding offers "Create new identity" or "Import identity / pairing payload".
- **Key storage:** identity record in IndexedDB `secrets`. Never `localStorage`, `sessionStorage`, cookies, IndexedDB `settings`, URLs/fragments, console logs, error messages, or service-worker caches. The nsec is returned to the UI only on an explicit reveal/copy/QR request; default display stays masked.
- **Optional passphrase lock (M3):** encrypt the stored nsec with AES-GCM-256 using a key derived from the user's passphrase (Argon2id WASM if bundle/support check passes, otherwise PBKDF2-SHA-256 with high iterations). Unlock is required at the start of each browser session; a forgotten passphrase means the stored key is unrecoverable and recovery is only via an exported nsec/backup. Off by default to match the native threat model, prominently offered during onboarding.
- **Brute-force resistance on import:** validate nsec/hex/`nostr:nsec…` and pairing payloads with the same parser rules as native; reject without changing identity; never log payloads.
- **Import semantics (identical to SYNC_SPEC §7):** importing replaces the identity, keeps local notes, and triggers a sync to pull notes for the new identity. If local notes or pending outbox entries exist, show the confirmation explaining that local notes stay on the device, queued wraps remain addressed to the previous identity and are not published under the new identity, and pre-import notes are not republished under the new identity until edited and saved. Pending outbox wraps stay addressed to the previous identity and are retried unchanged, never re-wrapped for the new identity; the UI should label them "pending for previous identity" rather than silently failing.
- **Pairing QR:** encode/decode `markdowncity://pair/v1?nsec=…&relay=…` (up to 10 relay hints; plain, `read`, or `write`). Always warn that the QR contains the secret key. Scanning uses `BarcodeDetector` when present, otherwise a lazily loaded, self-hosted WASM/JS QR decoder; the paste field is always available and handles raw nsec/hex, `nostr:nsec…`, bare `nsec=…&relay=…` queries, and embedded nsec tokens. Camera frames never leave the device and are never logged or recorded.
- **Crypto implementation:** use `nostr-tools` pinned to the version that generated `shared/vectors/vectors.json` (2.27.0 today), using its NIP-44 v2, event id/signing, and NIP-59 helpers where they produce spec-exact output, with `@noble/curves`/`@noble/hashes`/`@noble/ciphers`/`@scure/base` underneath as needed. No custom crypto primitives. Follow SYNC_SPEC §2 exactly: NIP-44 v2 self-encryption, zero-auxiliary deterministic BIP-340 Schnorr signing for reproducible vectors, fresh CSPRNG ephemeral wrap keys and nonces, randomized wrap/seal `created_at` in `[now-172800, now-60]` seconds, canonical nested JSON field order.
- **Testability without weakening production:** the core takes an injectable randomness/signing hook used only by tests to reproduce `wrap_reference`. Production code hard-wires `crypto.getRandomValues`; a unit test asserts the production factory ignores test hooks.
- **Honest limitation:** the nsec is necessarily present in Worker memory while unlocked, and pure-JS secp256k1 cannot use non-extractable WebCrypto keys for signing/ECDH. A same-origin XSS or malicious bundled dependency could invoke Worker RPCs. The main defenses are therefore supply-chain discipline and CSP (Section 9), not the Worker boundary alone.

## 6. Relay sync design

The web client is a wire-compatible peer of the native apps: same event shapes, tags, ciphertext, validation, ordering, timeouts, and outbox behavior. It must not invent new event kinds or alter the spec.

### 6.1 Relay configuration

- Defaults are the 10 relays in SYNC_SPEC §8; editable as one entry per line with optional trailing `read`/`write` (plain = both). Validation and dedupe/normalization preserve order; invalid lines reject the whole save with an error naming the entry; empty lists or lists with no write relay are rejected; "Reset to defaults" writes and marks the list dirty so NIP-65 propagates it.
- In production over HTTPS, browsers block insecure `ws://` except loopback; the parser still accepts `ws://` for local testing/parity, but production UI rejects or clearly warns about non-loopback `ws://` entries. All default relays are `wss://`.
- No relay credentials or auth (NIP-42) are stored. Unknown `AUTH` challenges are ignored; if a relay closes or rejects an event with a policy message, that message is surfaced per relay.

### 6.2 Relay client (inside the Worker)

- One WebSocket per relay per sync, opened in parallel; close each after the sync completes. Browser WebSocket does not expose connect-timeout controls, so the client uses a timer and abandons/closes a socket that has not reached `OPEN` within the connect timeout.
- Timeouts follow SYNC_SPEC §6: connect 10 s, publish `OK` ack 10 s, overall fetch 20 s until `EOSE`. A sync succeeds for a phase if at least one relay responded; every relay gets its own status row and error text.
- Frames are standard NIP-01 JSON arrays: `["EVENT", wrap]` with `["OK", id, ok, message]` acks, `["REQ", subId, {"kinds":[1059],"#p":[identity_pub],"limit":5000}]`, collection until `["EOSE", subId]`, then `["CLOSE", subId]`. One subscription per fetch phase; random subscription ids.
- Publish accepts `ok == true` and treats `ok == false` with a `duplicate:` message as success, exactly as the spec says. Each pending wrap is attempted once per write relay per sync; a wrap leaves pending state at the first accepted ack; later failures/acks do not flip it back. Unacknowledged wraps stay pending and are republished as the same signed JSON next sync — no timed in-sync retries and no new wrap.
- Local outbox wrap event ids are recorded in `processed_events` at creation so echoed wraps are skipped.

### 6.3 Sync algorithm

Mirrors [SYNC_SPEC.md](SYNC_SPEC.md) §6 and §6.2:

1. Acquire the sync lock, load settings/relay entries/health/pending outbox/sidecar outbox.
2. **Publish pending wraps** (notes and sidecars) to write relays, collecting per-relay publish outcomes and marking published wraps.
3. **NIP-65 relay-list metadata:** publish a pending signed kind-10002 event unchanged to write relays until at least one ack; fetch kind 10002 from all entries, verify kind/author/signature, parse entries (non-empty, at least one write relay), and adopt the newest valid event by `created_at` with ties broken by lexicographically smaller event id. A dirty local list with `updated_at/1000 >= remote.created_at` wins and is (re)signed with `created_at > max(now, last_seen_at, last_published_at)`, stored pending, and republished until acked. Adopting a remote list clears dirty state and prunes health for removed relays. Local edits, QR hints, resets, and discovery replacements mark the list dirty.
4. **Fetch wraps** from every configured entry (read and write), dedupe by outer event id against the batch and `processed_events`, and ingest each independently.
5. **Ingest validation order:** event id and Schnorr signature against wrap pubkey → wrap tags exactly `[["p", identity_pub]]` → decrypt with conversation key (identity_priv, wrap_pubkey) → parse seal → verify seal id/signature, kind 13, empty tags, `seal.pubkey == identity_pub` → decrypt seal with (identity_priv, identity_pub) → parse rumor → `rumor.pubkey == identity_pub` → dispatch on v-tag and validate Note Operation / Note Summary Sidecar rules → compute rumor id → insert if new → recompute LWW projection or sidecar winner → record wrap event processed. Any failure rejects only that event with a diagnostic count (no content or keys in logs); other events proceed.
6. **NIP-66 discovery and relay health (M3):** reuse the exact hysteresis and candidate rules from SYNC_SPEC §6.2: health updates only when a healthy quorum exists; eligibility after at least 3 counted consecutive failures spanning at least 1 hour; query kind 30166 with `#N=["59"]` and limit 500 on healthy peers; candidate must be fresh (`<= 7` days old, not > 5 minutes in the future), verified, public clearnet `wss://`, `N` tags include 59 and 1, no positive `R` restriction, agreed by at least 2 distinct monitors, not already configured; rank by fresh monitor count, min `rtt-open`, latest monitor `created_at`, URL; live-probe by wrap fetch; replace at most one relay per sync preserving roles; re-probe the old relay first; 1-hour cooldown.
7. Persist `last_sync` summary (counts, per-relay statuses, pending remaining, resurrected note titles, replaced relays) and return it to the UI.

Ingest code should be a pure, synchronous core function (given parsed event, identity, current state) with deterministic tests; the network and IndexedDB layers stay thin.

### 6.4 Browser-specific constraints and mitigations

- **Mixed content:** production requires HTTPS, so only `wss://` relays work; local relay E2E runs the dev server on `localhost` and may use `ws://127.0.0.1`. There is no proxy fallback, because a proxy would be a backend.
- **Origin checks:** browsers send an `Origin` header on WebSocket handshakes and cannot spoof it. Some public relays may reject browser origins or rate-limit them. **M0 probes all 10 defaults from Chromium, Firefox, and WebKit before UI work is committed.** If too few accept browsers, the honest options are changing the default relay set (product decision, shared with native via NIP-65) or accepting reduced relay coverage — not adding a backend. All existing relays are user-editable regardless.
- **CSP vs user-configurable relays:** `connect-src 'self' wss:` allows arbitrary secure relay URLs because the list is user-editable. It still forbids HTTP/XHR/analytics endpoints. Dev CSP additionally permits `ws://localhost:*` / `ws://127.0.0.1:*`.
- **No background behavior:** `online`/`offline` events only update an informational badge; they never trigger sync. No Background Sync, Push, or periodic timer. Pending count is visible so users know to press Sync.
- **Relay limits:** relays may cap event size or reject large wraps; per-relay error text is shown and the wrap stays pending. No client-side chunking is added in v1 (would require a spec change across all clients).

## 7. User interface and experience

### 7.1 Layout

- **Desktop/tablet (≥ 900 px):** two-pane layout — left sidebar with search, "New note", pending-sync badge, Sync button, Settings; right pane with Reader/Editor for the selected note. Dialogs/sheets for Settings, Sync details, History, and QR pairing.
- **Phone (< 900 px):** one pane at a time — Notes list screen, then Note screen; Reader-first for existing notes, Editor for new notes (matching the iOS behavior); sticky top bar with back, Markdown/Reading toggle, Save, overflow actions (History, Delete); safe-area insets for installed PWA.
- **Themes:** light, dark, and system via CSS custom properties. Optional monochrome high-contrast/e-ink token set in M3, consistent with the existing e-ink UX rules.
- **Routing:** hash routes such as `#/notes/<id>`, `#/settings`, so static hosting needs no fallback configuration.

### 7.2 Screens and flows

- **Onboarding / first run:** short value statement; "Create new identity" or "Import identity or pairing payload"; show npub; strongly prompt to export/backup nsec; request persistent storage; all local, no account or server step.
- **Notes list:** title (derived heading → stored title → "(Untitled)"), snippet (body minus title line), tags, relative updated time; search box; sync status strip (last sync, pending count, offline hint); empty state with "New note".
- **Reader / Editor:**
  - Reading mode renders headings, lists, code fences, blockquotes, horizontal rules, GFM tables, bold, italic, inline code, strikethrough. Raw HTML is never interpreted. Image tokens and other remote-embed syntax render as inert text/link affordances — no automatic network fetch.
  - Editor: markdown body textarea, comma-separated tags field, Save button with dirty indicator. Save derives the title from the body per Section 4. New note mirrors native: creates an "Untitled" local note queued for sync, opens editor.
  - Unsaved changes guard on note switch, new note, delete, reload/close (`beforeunload` plus in-app confirm). Remote changes while dirty show the banner from Section 3.2.
  - Delete asks for confirmation and queues a tombstone op; no undo in v1 (restoring requires a new note or history restore if a put version exists).
  - If a current sidecar exists, show a clearly labelled "AI summary / AI keywords" card in plain text only.
- **History sheet:** versions newest-first from `ops`; preview rendered in Reading mode; "Restore" creates a new edit/op with a fresh `op_id` and current timestamp; never mutates old operations.
- **Sync button and Sync details:** explicit button with spinner and progress ("Syncing…"); result summary mirrors native counts ("Synced: published N, fetched N, applied N, relays k/n, pending N") plus resurrected note titles and replaced-relay notices; details sheet lists each relay with role, publish/fetch outcome, and error; pending count; "Rescan relay history" action (clears processed-event dedupe for re-ingest without deleting notes, matching native) behind a confirmation; no background work.
- **Settings:**
  - Identity: npub copy; masked nsec with Reveal/Copy (explicit action, auto-hide); Import nsec/hex/pairing payload with the spec warning when local notes or pending outbox exist; Show pairing QR (secret warning); Scan pairing QR (camera or paste).
  - Relays: editor textarea with one entry per line, role hints, validation errors, Save, Reset to defaults.
  - Note Summary Sidecar metadata sharing toggle (`mc2`) only if display support is enabled; default off.
  - Storage & backup: persistence state, usage estimate, export encrypted backup, import backup, clear local data (typed confirmation; explains what is permanently lost).
  - Passphrase lock toggle (M3).
- **Errors and edge cases:** empty/loading store, quota or storage errors with actionable text, relay offline, no relays accepted, identity imported over pending outbox rows, unsupported event v-tags (silently skipped per-event, summarized as rejected count), camera permission denied (paste fallback). Status regions use `aria-live="polite"`; secrets and note bodies never appear in toasts or logs.

### 7.3 Accessibility and input

- Target WCAG 2.2 AA fundamentals: semantic landmarks and labels, visible focus, full keyboard operation, focus-trapped dialogs, ESC/close behavior, 44×44 px touch targets, text scaling without clipping, `prefers-reduced-motion`, sufficient contrast in all themes.
- Shortcuts: `/` focuses search, `Ctrl/Cmd+S` saves the draft, `Ctrl/Cmd+Enter` toggles Reading/Edit. Shortcuts are discoverable in a small help popover and inactive while typing in fields where they would conflict.

## 8. PWA, hosting, and deployment

- **Build output:** `cd web && npm ci && npm run build` produces `web/dist/` containing only static files. Build-time constants are not secrets. Vite `base` is configurable (default relative/`./`) for subpath hosting.
- **Manifest:** name "Markdown City", short name "Markdown City", `display: standalone`, `start_url`/`scope` relative, theme/background colors, 192/512 PNG icons plus maskable and Apple touch icon. Reuse existing launcher artwork under [android/app/src/main/res](../android/app/src/main/res) (the large untracked logo files in the main checkout are not part of this branch).
- **Service worker:** precache hashed static assets (app shell, lazy chunks, icons, self-hosted fonts/WASM) and serve navigation fallback to `index.html`. Update strategy: detect a new SW version, show a "New version available — Reload" prompt, then activate and clean old caches. Never cache or intercept relay traffic; no Background Sync, Push, or runtime third-party caching. The service worker is static-file infrastructure inside the browser, not a server component.
- **Static hosts:** works on any HTTPS static host (GitHub Pages, Cloudflare Pages, Netlify static, object storage + CDN, nginx serving files). No rewrites required thanks to hash routing. Deployment is an upload of `web/dist/`; there is nothing to run.
- **Recommended response headers** (on hosts that support custom headers):

  ```
  Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self' wss:; worker-src 'self'; manifest-src 'self'; media-src 'self' blob:; object-src 'none'; base-uri 'self'; form-action 'none'; frame-ancestors 'none'
  Referrer-Policy: no-referrer
  X-Content-Type-Options: nosniff
  Permissions-Policy: camera=(self), microphone=(), geolocation=()
  Cross-Origin-Opener-Policy: same-origin
  ```

  Where hosting cannot set headers (for example GitHub Pages), add a `<meta http-equiv="Content-Security-Policy">` covering the directives meta supports (not `frame-ancestors`). The app is built with no inline scripts, no inline style attributes, no `eval`, and no third-party runtime URLs so the same policy works both ways. `connect-src` permits `wss:` because relays are user-configurable; production excludes `ws:`.
- **Platform fallbacks:** if `navigator.storage.persist` is unavailable or denied, keep note data in IndexedDB and show backup guidance; if `BarcodeDetector` is missing, lazy-load the bundled decoder; if Web Locks is missing, rely on idempotent ingest and BroadcastChannel refresh; installation UX differs by browser (show an "Install" hint only when `beforeinstallprompt` fires, otherwise a short platform-specific note for iOS Safari "Add to Home Screen").
- **iOS/iPadOS notes:** installed home-screen web apps have storage separate from Safari tabs, so pick one and stay in it; storage can be evicted under pressure or after long inactivity, so persistent-storage request + backup + relay sync matter. Verify camera-in-standalone-PWA and quota behavior on a real device in M0/M3.

## 9. Security and privacy

- **Wire and relay privacy:** unchanged from native (SYNC_SPEC §6.1). Only kind-1059 wraps addressed to the identity pubkey and public kind-10002 relay lists are published; no plaintext note content, tags, ids, titles, or device ids leave the browser. NIP-66 queries fetch public relay metadata only.
- **Primary web-specific risk — XSS / supply chain:** any script running in the app origin can call Worker RPCs and exfiltrate the key or notes. Controls, in priority order:
  1. No third-party runtime scripts, CDNs, analytics, tag managers, fonts, or remote images. Everything is bundled at build time and self-hosted.
  2. Strict CSP as in Section 8, with no inline script/style and Trusted Types enforcement where supported; no `eval`/`new Function`/dynamic `import()` of remote code.
  3. Markdown rendered with raw HTML disabled (`html: false`); no `dangerouslySetInnerHTML`; URL scheme allowlist (`https`, `http`, `mailto` only) and external links opened with `rel="noopener noreferrer"`; image tokens never auto-fetched.
  4. Minimal dependency tree, lockfile committed, exact versions, review before adding packages, automated `npm audit`/Dependabot, and no postinstall scripts where avoidable.
  5. Worker RPC exposes only the operations the UI needs (no generic "sign this" or "export key" call that the UI does not explicitly use); key reveal/copy/QR are explicit user actions.
  6. Optional passphrase vault for at-rest protection; remember that XSS while unlocked can still reach the key in Worker memory.
- **No network egress beyond static assets and relays:** reading notes with remote images/embeds would leak IP/reading behavior and violate expectations; the renderer strips/neutralizes them in v1. Playwright tests assert no non-self HTTP(S) requests occur during normal flows.
- **Secrets hygiene:** never place nsec or decrypted notes in URLs, logs, error messages, telemetry, toasts, clipboard unless explicitly copied, or service-worker caches. Disable React dev tools/production source maps if they would embed test fixtures; source maps optional for debugging, not shipped with secrets.
- **Backups:** encrypted export uses a user passphrase (AES-GCM-256, Argon2id or PBKDF2-SHA-256 derivation, random salt/nonce, authenticated header). Include a clear warning that anyone with the file and passphrase can read all notes, and that including the identity key in the backup is optional and riskier.
- **Third-party visibility:** the static host sees normal web request metadata (IP, user agent, asset URLs); there is no account or tracking layer. Self-hosting the static files is always possible.

## 10. Repository layout and stack

New code lives entirely under `web/` in this worktree; no existing platform code or wire spec is modified.

```
web/
  package.json, package-lock.json, vite.config.ts, tsconfig.json, index.html
  public/            manifest.webmanifest, icons, sw registration assets
  src/
    main.tsx
    ui/              app shell, notes list, reader, editor, history, settings, sync, pairing, onboarding, components
    worker/          worker entry, typed RPC, snapshot/events, app service
    core/            pure TypeScript, no DOM/React imports
      identity/      secp256k1 wrapper, bech32, identity parsing, pairing payloads
      wire/          nip01 event, nip44 adapter, gift wrap, Note Operation, Note Summary Sidecar, nip65, nip66
      sync/          relay client transport, sync engine, health, discovery
      model/         lww ordering, title derivation, markdown blocks, search, relay spec validation
      store/         IndexedDB repositories and transactions (injectable for fake-indexeddb tests)
      backup/        encrypted export/import format
    styles/          tokens, themes, layout
  tests/             Vitest unit/conformance/state-machine tests
  e2e/               Playwright specs + test-only local-relay harness
  README.md          run, test, build, deploy notes
```

| Dependency | Purpose / rationale |
|---|---|
| `react`, `react-dom` | Mature component model and accessibility tooling; function components only; no SSR framework |
| `typescript`, `vite`, `@vitejs/plugin-react` | Strict typing and a purely static production build |
| `nostr-tools` (pinned 2.27.0) / `@noble/curves`, `@noble/hashes`, `@noble/ciphers`, `@scure/base` | Spec-exact NIP-44 v2, secp256k1/Schnorr, event ids, bech32; same reference implementation family as the shared vectors |
| `idb` | Tiny promise wrapper over IndexedDB; keeps transactions explicit |
| `markdown-it` | Mature markdown parser with `html: false`, tables, strikethrough; customized renderer strips image fetches |
| `qrcode` | Local QR generation for pairing payload and identity QR |
| QR decoder (chosen in M0: `BarcodeDetector` + self-hosted fallback such as `zxing-wasm` or `jsqr`) | Camera scanning only; lazily loaded; paste field always works |
| `vite-plugin-pwa` (Workbox) | Static precache manifest and service-worker update flow; no runtime API caching |
| `vitest`, `fake-indexeddb`, `@playwright/test` | Unit/vector/store tests, browser E2E across Chromium/Firefox/WebKit |

State management is React context + `useSyncExternalStore` over a typed Worker client snapshot; no Redux/MobX/router framework is needed. Styling uses plain CSS with custom-property tokens (no runtime CSS-in-JS, no inline styles) to keep CSP strict.

**CI/release:** extend the existing `.github/workflows/ci.yml` with a `web` job (or add a separate workflow) that runs install, typecheck, lint, Vitest, Playwright (serving `web/dist/` with a test-only static server and using the repo's existing [relay/relay.js](../relay/relay.js) local relay for E2E), build, bundle-size check, and a network-egress audit. The local relay and static test server exist only in tests/CI and are never deployed or shipped as part of the web app. Publishing is uploading `web/dist/` to the selected static host.

## 11. Testing and acceptance

### 11.1 Conformance and unit tests (Vitest, Node + fake-indexeddb)

- **Shared vectors:** import [shared/vectors/vectors.json](../shared/vectors/vectors.json) and test every section the core uses: keys, NIP-44 conversation/message keys, padding table, encryption, event ids, Schnorr, op ordering, complete `wrap_reference` reproduction (via the test-only deterministic RNG/signer hook), and the Note Summary Sidecar vectors. Any drift blocks the build.
- **Core model:** LWW total-order cases (ts, rank, device, op_id ties), out-of-order application convergence, permanent tombstones and resurrection reporting, history restore semantics, title derivation, snippet generation, Unicode search and `#tag` rules, relay-spec validation/dedupe/roles, NIP-65 merge/dirty/tie rules, health hysteresis thresholds and quorum math, discovery candidate eligibility/ranking, pairing payload parse/encode, Note Summary Sidecar validation/winner selection, backup encrypt/decrypt round-trips.
- **Store semantics:** transactions for save/delete/ingest, outbox pending vs published transitions, duplicate ack handling, processed-event dedupe, rollback on failure injection, schema upgrade from each prior IndexedDB version.

### 11.2 Cross-client and wire-level E2E (test-only local relay)

- Run the existing local relay (with capture) and the macOS CLI in a scripted harness, plus the web app in Playwright as two isolated browser contexts (separate storage, same imported nsec) — or web + CLI — and verify:
  - create/edit/delete in either direction converges to identical note state; history and tombstones behave correctly; resurrection is reported;
  - relay capture contains no plaintext title/body/tag/note-id canaries and decrypts to the same operations using the existing capture analysis scripts;
  - pending outbox wraps are byte-identical across retries and published after an initially unreachable relay recovers;
  - NIP-65 edits propagate between web and native, and Note Summary Sidecars generated/published by native are decrypted, stored, and displayed by web (and vice versa where web publishes a provided sidecar);
  - identity import warning/lockout behavior and QR payload cross-compatibility (native QR payload imported into web; web-generated payload imported by native).
- **Real relay smoke:** M0 runs explicit sync against the 10 default relays from Chromium, Firefox, and WebKit, recording reachability and Origin-policy failures. Optionally repeat as a non-blocking nightly/manual check; never hard-depend on public relays in CI.

### 11.3 Browser/product E2E (Playwright: Chromium, Firefox, WebKit)

- Onboarding, CRUD, live markdown preview, Reading mode elements, unsaved guard, reload persistence, history restore, search, settings validation, QR paste, backup export/import, responsive phone/desktop layouts, offline reload via service worker, installed/standalone metadata, update prompt.
- **No-backend audit:** inspect `web/dist/` for absence of server artifacts/entry points; record all requests in core flows; fail if any request is not same-origin static HTTPS or a test-relay `ws://127.0.0.1` connection; assert production CSP contains no `unsafe-inline`, `unsafe-eval`, or third-party origins; verify zero CSP violations in console during flows.
- **Security tests:** markdown XSS payloads (`<script>`, `<img onerror>`, `javascript:` links, HTML in sidecar summaries) render inert or plain text; secrets are absent from `localStorage`, URLs, console output, and non-secret stores; clearing local data removes everything including the key.

### 11.4 Acceptance gate for the first usable release (M2)

1. A user can create, edit, search, read, delete, and view history entirely offline; data survives reload.
2. Importing the same nsec on web and a native app, then running explicit Sync, yields the same notes; subsequent edits and deletes converge; relay capture shows ciphertext-only metadata as before.
3. Pending wraps republish unchanged until acked; per-relay failures are visible and do not lose data.
4. Production build is static files only; automated network audit passes; the app still works with relays blocked/unreachable.
5. nsec is never written to unsafe storage/logs/URLs and is only revealed/copied on explicit user action.
6. Core flows pass on Chromium, Firefox, and WebKit; desktop and phone viewports are usable with keyboard and screen-reader labels.
7. Service worker serves the app offline and update flow works without caching relay traffic.

## 12. Milestones and rough effort

Estimates are elapsed developer-days for one engineer familiar with TypeScript and the spec; they are planning ranges, not commitments.

| Milestone | Scope | Estimate | Exit criteria |
|---|---|---|---|
| **M0 — Feasibility spike** | Probe the 10 default relays from Chromium/Firefox/WebKit and inspect Origin/policy behavior; verify `nostr-tools` NIP-44/event flow in browsers and bundle cost; IndexedDB + persistent storage + camera on iOS Safari/PWA; local-relay Playwright harness; choose QR fallback | 1–2 days | Documented relay/browser matrix, dependency and size decision, go/no-go on relay coverage; if browser-origin rejection makes relay sync unusable, report back before building UI (no proxy workaround) |
| **M1 — Local-first PWA** | Scaffold `web/`; pure core with vectors; IndexedDB worker and RPC; notes CRUD, search, Reader/Editor, history; identity generate/import/export/paste; relay editor validation; onboarding; PWA shell/offline; unit tests | 5–8 days | Fully usable offline; vector and model tests pass; Lighthouse-style installability/offline smoke; nsec storage hygiene tests pass |
| **M2 — Relay sync + NIP-65** | WebSocket relay client, gift-wrap publish/fetch/ingest, outbox, per-relay status, Sync details, NIP-65 merge/dirty handling, cross-client E2E with local relay + macOS CLI, leak canary, network-egress audit | 5–8 days | Acceptance gate in §11.4 passes; M2 is the first release candidate |
| **M3 — Parity and safety** | NIP-66 discovery + health hysteresis; QR show/scan; Note Summary Sidecar display/settings; encrypted backup export/import; storage persistence/install UX; optional passphrase lock; accessibility and responsive polish; page CSS polish; optional e-ink palette | 4–7 days | Parity table through M3 verified; real-device iOS check; a11y/keyboard audit; backup round-trip |
| **M4 — Hardening and release** | Header/CSP deployment profiles, full browser matrix run, public relay soak, documentation (user backup/install guide, maintainer README), deployment to chosen static host, final security/dependency audit | 2–4 days | Production URL served from static hosting only; release checklist signed off |

**First usable release (M0–M2): ~11–18 developer-days. Full proposal through M4: ~17–29 developer-days.** M0 is deliberately small and can invalidate relay assumptions cheaply before any UI investment.

## 13. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Public relays reject browser `Origin` or rate-limit browser clients | Sync unavailable in some/all browsers | M0 probes all 10 defaults across engines before UI work; per-relay errors and user-editable relay list; adjust shared defaults via spec/product decision; never add a backend proxy |
| Browser evicts IndexedDB or user clears site data | Unpublished notes and possibly identity lost | Request persistent storage, show storage status, prompt nsec backup, encrypted local backup export/import, recovery of published notes from relays; clear user communication |
| XSS or malicious dependency exfiltrates nsec/notes | Full compromise of identity and notes | Static self-hosted assets only, strict CSP, no raw HTML, inert remote embeds, minimal pinned dependencies, Worker RPC minimization, optional passphrase lock; document residual risk |
| Crypto/wire drift from Kotlin/Swift core | Notes fail to sync or decrypt; possible data loss | Reuse spec vectors as mandatory gate, exhaustive ingest/outbox parity tests, local-relay E2E with native CLI, no wire changes without spec update |
| Browser storage/worker quirks (Safari/iOS) | Broken offline/PWA or duplicate sync | Feature detection and fallbacks, Web Locks/BroadcastChannel design, Playwright WebKit + real-device checks, M0 spike |
| Multi-tab races or duplicate publishes | Duplicate wraps, confusing status | Web Locks single sync leader, idempotent outbox by wrap event id, unique `processed_events`, BroadcastChannel refresh |
| Large notes exceed relay size limits | Publish fails per relay, stays pending | Surface relay error text honestly, keep local data intact; note in docs; no incompatible chunking in v1 |
| Scope creep from parity extras (NIP-66, QR, backups, e-ink) | Delays usable release | Milestones keep M2 usable without M3; defer optional items explicitly |
| Bundle size / slow startup | Poor mobile web experience | Pure-JS crypto + React size budget checked in CI; lazy-load QR scanner, history, settings, backup; worker keeps main thread responsive |
| No background sync surprises users | Pending edits not published until Sync pressed | Persistent pending badge, clear sync status, onboarding explanation; consistent with native explicit-sync decision |

## 14. Open choices (do not block M0/M1)

- **Production host/URL** — any HTTPS static host works; choose before M4 (custom headers preferred for CSP).
- **Default relay set if browser Origin checks reduce coverage** — requires a product/spec decision shared with native, not a web-only workaround.
- **Passphrase-lock default and KDF** — opt-in in M3; Argon2id WASM if M0 size/support check passes, otherwise PBKDF2-SHA-256.
- **QR decoder fallback library** — decide after M0 bundle and WebKit/iOS camera checks.
- **E-ink palette and install-prompt copy** — polish items for M3.
- **Whether NIP-66 discovery ships with the first public release** — default plan keeps it in M3; relay health tracking and per-relay status can land in M2 without full discovery.

## 15. Immediate next step after approval

Run M0 in this worktree: a throwaway static page plus scripted probe that opens WebSockets to the 10 default relays from Chromium, Firefox, and WebKit, runs a publish/fetch/decrypt round trip for a test wrap, and records the browser matrix; alongside a minimal Vite build importing `nostr-tools` to measure bundle size and a Playwright run on iOS/WebKit checking IndexedDB persistence. The M0 findings decide whether the relay defaults and dependencies stand as proposed before M1 begins.
