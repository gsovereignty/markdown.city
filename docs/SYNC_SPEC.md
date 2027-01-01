# Markdown City Sync Specification (Note Operations, wire id "mc1"; companions: Note Summary Sidecars wire id "mc2" and Device Roster Records wire id "mc3")

Status: normative for both the Android (Kotlin) and macOS (Swift) implementations.
The same NIP-59 carrier and inner rumor (kind 30078, v-tag schema dispatch) also carry companion
records: **Note Summary Sidecars** (wire id `mc2`, `docs/MC2_SIDECAR_SPEC.md`) and **Device Roster
Records** (wire id `mc3`, `docs/CLIENT_STATE_SPEC.md`). Human-facing terminology and the legacy
wire-id mapping are defined in `docs/AGENT_TOOLING_SPEC.md` §2.1.
Reference implementation used to generate vectors: nostr-tools 2.27.0 (@noble/curves, @noble/hashes, @noble/ciphers, @scure/base).

## 1. Goals

- Per-note CRUD semantics (create, update, delete/tombstone) across devices.
- All note content published to a relay is encrypted. Title, body, tags, note ids, timestamps and device ids never appear in plaintext. The only plaintext events published are NIP-65 relay-list metadata (kind 10002, §6.2), which contain only relay URLs and read/write roles.
- Deterministic convergence: any two devices that have seen the same set of operations end with byte-identical note state.
- Idempotent, deduplicated, multi-relay publish and fetch.

## 2. Cryptographic primitives

- Curve: secp256k1. Public keys are 32-byte x-only hex (lowercase, 64 chars) exactly as in Nostr.
- Event signatures: BIP-340 Schnorr over the 32-byte event id, 64-byte signature, lowercase hex (NIP-01). Signing uses a 32-byte all-zero auxiliary randomness value (deterministic BIP-340 nonce derivation) so signatures and the wrap_reference vector are reproducible. Randomness for keys, nonces and timestamps always comes from a CSPRNG.
- Event id: SHA-256 of the NIP-01 serialization [0,pubkey,created_at,kind,tags,content] with no whitespace, UTF-8, JSON string escaping per NIP-01 (standard JSON escaping of quotes, backslash and control characters).
- Payload encryption: NIP-44 v2 (mandatory, never NIP-04).
- Key encoding: bech32 (BIP-173, checksum constant "bech32") with HRP nsec for the 32-byte private key and npub for the 32-byte x-only public key.

### 2.1 NIP-44 v2 (normative summary)

1. Conversation key: sharedX = x-coordinate of (privA * lift_x(pubB)); conversation_key = HKDF-Extract(salt = UTF-8("nip44-v2"), ikm = sharedX) with SHA-256. Pubkeys are lifted as even-y (prefix 0x02).
2. Message keys: HKDF-Expand(prk = conversation_key, info = nonce (32 bytes), L = 76) with SHA-256 gives chacha_key = bytes[0..31], chacha_nonce = bytes[32..43], hmac_key = bytes[44..75].
3. Padding: padded_len(len): 32 if len <= 32; else nextPower = 2^ceil(log2(len)); chunk = 32 if nextPower <= 256 else nextPower / 8; padded = chunk * ceil(len / chunk). Plaintext prefix is 2-byte big-endian length (4-byte length with a leading 0x0000 when len >= 65536), followed by plaintext bytes, zero padded to padded_len. Minimum plaintext length 1, maximum 4_294_967_295.
4. Encryption: ciphertext = ChaCha20 (RFC 8439 / IETF, 32-byte key, 12-byte nonce, initial block counter 0, XOR keystream only) over padded plaintext.
5. MAC = HMAC-SHA256(hmac_key, nonce || ciphertext).
6. Payload = base64(standard alphabet, with padding) of byte 0x02 || nonce (32) || ciphertext || mac (32). Minimum payload string length 132.

## 3. Nostr event layers (NIP-59 style gift wrap)

Only the outer event is ever sent to a relay. Three nested events:

### 3.1 Rumor (innermost, never published or signed)

- kind: 30078 (NIP-78 app-specific data; we keep the NIP-78 shape for per-note d-tags even though the rumor is carried inside a gift wrap).
- pubkey: identity pubkey (hex).
- created_at: floor(op_ts / 1000) where op_ts is the winning timestamp (updated_at for put, deleted_at for delete).
- tags: [["d", "note:<note-id>"], ["v", "mc1"]]  (Note Operation wire id `mc1`; d-tag is per note; v tag carries the schema/wire version).
- content: compact UTF-8 JSON string of the operation object (section 4).
- id: SHA-256 of the canonical NIP-01 serialization of the rumor (including pubkey). Not signed; NIP-59 rumors are unsigned and integrity comes from the seal/wrap encryption and MACs.

### 3.2 Seal (kind 13)

- kind: 13.
- pubkey: identity pubkey (same as rumor pubkey, per NIP-59). The seal is signed by the identity key, so recipients can authenticate that the operation was authored by the identity holder; an ephemeral unauthenticated seal is rejected by the reference `nostr-tools` `nip59.unwrapEvent` and would let anyone knowing the npub forge operations.
- created_at: now - random integer in [60, 172800] seconds (randomized into the last 2 days per NIP-59).
- tags: [] (empty; no p tag, to avoid metadata).
- content: NIP-44 v2 encryption of the rumor JSON string, using conversation key (identity_priv, identity_pub) (self-addressed, since sender = recipient = identity).
- id/sig: normal NIP-01 id and Schnorr signature by the identity key.

### 3.3 Gift wrap (kind 1059, the published note event)

- kind: 1059.
- pubkey: fresh random ephemeral pubkey (wrap key), independent of the identity key.
- created_at: now - random integer in [60, 172800] seconds (independent randomization, NOT the op timestamp).
- tags: [["p", identity_pub]] - the only visible tag. No d, t, e, or title/body leaks. No other tags.
- content: NIP-44 v2 encryption of the seal JSON string, using conversation key (wrap_priv, identity_pub).
- id/sig: normal NIP-01 id and Schnorr signature by the wrap key.

The wrap is signed and encrypted to the user's own identity key, so both devices sharing the same nsec can read it. All random values come from a CSPRNG. The only other event clients publish is the public NIP-65 relay-list metadata described in §6.2 (kind 10002, signed by the identity key, empty content, `r` tags only); it never carries note content.

### 3.4 Inner version dispatch: Note Operations, Note Summary Sidecars, Device Roster Records

The rumor `v` tag selects the inner schema; all schemas share the same kind-30078 rumor, seal and gift wrap layers and strict payload validation (`d` tag = scope + id matching the payload):

- **Note Operation** (wire v-tag `mc1`): note operation (§4), tags `[["d","note:<note-id>"],["v","mc1"]]`.
- **Note Summary Sidecar** (wire v-tag `mc2`, `docs/MC2_SIDECAR_SPEC.md`): tags `[["d","meta:<note-id>"],["v","mc2"]]`, stored in `note_meta`.
- **Device Roster Record** (wire v-tag `mc3`, `docs/CLIENT_STATE_SPEC.md`): tags exactly `[["d","client:<device-id>"],["v","mc3"]]`, stored in `client_states` (never in notes/ops/note_meta).

Ingest split after full wrap/seal decryption and authentication: a known schema that is invalid (bad payload, wrong d-tag for its version) is rejected and its wrap is marked processed; a decrypted, authenticated rumor with an unknown/missing `v` tag returns `.unsupported`, is not inserted into `processed_events`, reports no error, leaves notes/roster/sync status untouched, and is retried on the next sync. Because older shipped builds marked unknown wraps processed, first launch of this build runs a one-time idempotent repair migration (`client_state_rescan_v1` flag) that clears `processed_events` once (alongside `mc2_rescan_v1`), so previously skipped Device Roster Record and Note Summary Sidecar wraps can be ingested; Note Operation / Note Summary Sidecar / Device Roster Record application remains idempotent.

The device's own Device Roster Record (wire v-tag `mc3`) is published only after a successful sync and per the cadence rules (first publish, build/capability change, own frontier advanced, or >24h heartbeat) defined in `docs/CLIENT_STATE_SPEC.md` §5. It is one more ordinary kind-1059 wrap in the outbox/publish path; its frontier counts applied operations only (Note Summary Sidecars are excluded). Note Summary Sidecar publication is gated by the computed Device Roster Record readiness/caught-up gate, and the publish path re-checks and skips pending Note Summary Sidecar wraps while blocked.

## 4. Operation object (inner schema v1)

Compact JSON object (no whitespace), fields emitted in this fixed order (put: v, op, id, title, body, tags, created_at, updated_at, device, op_id; delete: v, op, id, deleted_at, device, op_id). Strings use standard JSON escaping: quote, backslash, \b \f \n \r \t, and \u00xx for other control characters; all other Unicode is emitted as UTF-8 (no unnecessary escaping, no escaping of /). Fields:

| field | type | ops | meaning |
|---|---|---|---|
| v | integer | all | schema version, always 1 |
| op | string | all | "put" or "delete" |
| id | string | all | note id: lowercase UUID v4 |
| title | string | put | note title (may be empty) |
| body | string | put | markdown body (may be empty) |
| tags | array of string | put | user tags |
| created_at | integer | put | note creation time, Unix ms |
| updated_at | integer | put | last edit time, Unix ms |
| deleted_at | integer | delete | deletion time, Unix ms |
| device | string | all | stable per-installation device id (UUID v4, random on first run) |
| op_id | string | all | random 128-bit lowercase hex id of this operation |

Example put operation:

    {"v":1,"op":"put","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","title":"Groceries","body":"# List\n\n- milk","tags":["todo"],"created_at":1766700000000,"updated_at":1766700100000,"device":"a1b2c3d4-0000-4000-8000-000000000001","op_id":"9f2c1d3e4b5a69788796a5b4c3d2e1f0"}

Example delete operation:

    {"v":1,"op":"delete","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","deleted_at":1766700200000,"device":"a1b2c3d4-0000-4000-8000-000000000001","op_id":"11223344556677889900aabbccddeeff"}

Validation rules on receive: v == 1; op is put or delete; id matches ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$; device is a 1..64 char string; op_id matches ^[0-9a-f]{16,64}$; timestamps are positive integers in ms; put requires title/body/tags/created_at/updated_at; delete requires deleted_at; rumor d-tag MUST equal "note:" + id; rumor v-tag MUST equal "mc1"; rumor kind MUST be 30078. Invalid operations are dropped without affecting other events.

## 5. Conflict resolution (deterministic LWW with total-order tiebreak)

Every operation has a total order key, compared lexicographically (higher wins):

    key(op) = (ts, rank, device, op_id)

- ts: updated_at for put, deleted_at for delete (integer ms).
- rank: 0 for put, 1 for delete (a delete beats a put at the exact same millisecond).
- device: UTF-8 byte-wise unsigned comparison of the device id strings.
- op_id: UTF-8 byte-wise unsigned comparison of the op_id hex strings.

For each note id, the winning operation is the one with the greatest key among all known operations for that id. The resulting state is:

- winning op is put: the note exists with that put's title, body, tags, created_at, updated_at equal to its ts.
- winning op is delete: the note is tombstoned (not listed, not searchable). The tombstone is retained permanently; a put can only resurrect it if its key is greater (the UI never reuses an id, it always creates a new UUID). When an applied put wins over a locally known tombstone, clients detect this as a resurrection and report it to the user (for example, listing restored note titles in the sync summary); reporting does not change the LWW outcome.

All operations are retained (append-only op log). Applying the same op twice is a no-op (dedupe by Rumor id and by (note_id, op_id)). Operations from any device can be applied in any order; the result is identical.

## 6. Relay protocol and sync algorithm

Transport is NIP-01 over WebSocket (JSON arrays).

- Publish: ["EVENT", <wrap event>] to every configured write/outbox relay. Accept when a relay replies ["OK", <event id>, true, ""]. Treat ["OK", id, false, "duplicate: ..."] as success. Each pending wrap is attempted once per configured relay per sync; the same signed wrap (same wrap event id) is retried on the next sync for every relay that has not acknowledged it. A wrap is marked published once at least one relay acknowledged it; otherwise it stays pending in the outbox and is republished unchanged on the next sync. Clients report failed relays per relay in the sync status. This outbox-republish-on-next-sync behavior is the intended retry model: no timed in-sync retries are required (amended 2026-12-26 from the earlier 2-retry/1 s-backoff requirement).
- Fetch: subscribe with ["REQ", <sub id>, {"kinds":[1059],"#p":[identity_pub],"limit":5000}] on every configured relay (read/inbox entries plus the device's own write entries, §6.2). Collect events until ["EOSE", <sub id>] or a per-relay timeout, then send ["CLOSE", <sub id>]. No since filter is used because outer created_at is randomized; dedupe is done locally by outer event id. A relay may return a bounded number of events (relay policy); the fetch limit is configurable client-side only if needed and defaults to no limit.
- Local outbox events are recorded as already processed so echoed copies are ignored.
- For each received wrap: verify event id and Schnorr signature against its pubkey (reject bad); skip if event id already in processed_events; check wrap tags == [["p", identity_pub]]; decrypt content with conversation key (identity_priv, wrap_pubkey); parse seal JSON; verify seal id, signature, kind == 13, tags == [], and seal.pubkey == identity_pub (NIP-59 authentication); decrypt seal content with conversation key (identity_priv, identity_pub); parse rumor and require rumor.pubkey == identity_pub; dispatch on the rumor `v` tag (§3.4): validate and apply Note Operations (wire id `mc1`, §4-5), Note Summary Sidecars (wire id `mc2`, `docs/MC2_SIDECAR_SPEC.md`), or Device Roster Records (wire id `mc3`, `docs/CLIENT_STATE_SPEC.md`), then mark the wrap processed; known-invalid events are rejected and marked processed, while unknown/missing v-tags remain `.unsupported` and unprocessed. Any failure rejects only that event without affecting notes or other events.
- Relay failures are per-relay (connect timeout 10 s, publish ack timeout 10 s, overall fetch timeout 20 s). A sync succeeds for fetching when at least one relay completed the fetch phase (`fetchOk`); this fresh-successful-sync condition is required for Device Roster Record publication and for the readiness gate. Status reports per-relay errors. Local reads/edits never depend on the network.

### 6.1 Visible metadata

Visible to relays and network observers: outer kind 1059; outer ephemeral pubkey; outer created_at randomized within the last 48 hours; p tag containing the user's identity pubkey (required so relays can route and devices can subscribe); NIP-44 ciphertext length (bucketed by padding); event sizes; connection metadata (IP, timing). NOT visible: note ids, d-tags, titles, bodies, user tags, created/updated/deleted timestamps, device id, op ids, schema version, operation type, number of notes. Inner seal and rumor are encrypted and never published in plaintext.

### 6.2 Relay roles, NIP-65 shared relay list, NIP-66 discovery and health hysteresis

Each configured relay is a `RelayEntry { url, read, write }`. A plain URL in the relay editor is both inbox (read) and outbox (write); append `read` or `write` to restrict the role. At least one write (outbox) relay is required; invalid URLs, unknown role tokens and empty lists are rejected, duplicates are normalized/deduped preserving order, and `relays` remains the JSON URL array for backward compatibility while `relay_entries` stores the role specs. The same relay list is shared across devices through NIP-65 rather than being independent per-device configuration.

- Routing: pending note wraps and kind-10002 metadata are published to write relays; wraps and kind-10002 metadata are fetched from every configured relay entry (read relays for inbox, write relays for own outbox). Per-relay health and status are tracked as in §6.
- NIP-65 relay list metadata (kind 10002): signed by the identity key, `content == ""`, tags `[["r", url]]` for a both-roles entry, `[["r", url, "read"]]` or `[["r", url, "write"]]` for a restricted entry. Published to every write relay; fetched from every configured relay; events are verified (kind, author == identity pubkey, signature) and parsed into non-empty entries with at least one write relay.
- Merge rule: the newest valid kind-10002 event by `created_at` is adopted, with ties broken by the lexicographically smaller event id. A local user/discovery edit sets `relay_list_dirty=1` and `relay_list_updated_at` (ms); when dirty and `updated_at/1000 >= remote.created_at`, the local list wins and is published with `created_at > max(now, last_seen_at, last_published_at)`. A pending signed metadata event is reused unchanged across syncs until at least one write relay acknowledges it; on acknowledgement dirty/pending are cleared and last-seen/last-published are updated. Adopting a newer remote list clears local dirty state and prunes health records for removed relays. Fresh installs, legacy/default list resets, manual role edits, QR relay hints and discovery replacements mark the list dirty so it propagates to the other devices.
- NIP-66 discovery (kind 30166): only after a relay is confirmed unusable by the health hysteresis below does a sync query healthy peer relays with `{"kinds":[30166],"#N":["59"],"limit":500}`. Candidate selection requires a verified event no more than 7 days old (and not more than 5 minutes in the future), a public clearnet `wss://` `d`-tag URL (no localhost/private/LAN/onion/I2P targets), `n=clearnet` if an `n` tag is present, `N` tags containing both `59` and `1`, no positive `R` restriction (auth/payment/write/pow), agreement from at least 2 distinct monitors, and not already configured. Candidates are ranked by distinct fresh monitor count (descending), minimum reported `rtt-open` (ascending, missing last), latest monitor `created_at` (descending), then URL. Each candidate is live-probed with a wrap fetch before use.
- Replacement safeguards: the failed relay is re-probed live first and its health is reset if it answers now (transient failure, no replacement). At most one relay is replaced per sync. The old relay's read/write roles are preserved in place on the replacement entry; if no candidate passes discovery and the live probe, the list is left unchanged. A replaced relay seeds healthy state, marks the relay list dirty, and is reported as `replaced_relays: [{old, new}]` in the CLI sync JSON and as a `· relay replaced: old → new` status suffix in the apps. Discovery attempts are rate-limited by a persisted 1-hour cooldown (`relay_discovery_last_at`).
- Health hysteresis (protects against transient network failures): a reachable relay resets its failure streak. Unreachable relays only advance their consecutive-failure streak when a healthy quorum exists in that sync: with total configured relays `n <= 2` at least 1 must be reachable; `n == 3` at least 2; `n > 3` at least `max(3, ceil(2n/3))`. A relay becomes eligible for discovery/replacement only after at least 3 consecutive counted failures whose first failure is at least 1 hour old. Network-wide or partial outages therefore never count as individual relay failures.
- Settings keys added for this layer: `relay_entries`, `relay_list_dirty`, `relay_list_updated_at`, `relay_list_pending_event`, `relay_list_last_published_at`, `relay_list_last_seen_at`, `relay_list_last_seen_id`, `relay_health`, `relay_discovery_last_at`. All implementations (Swift macOS/iOS core and Kotlin Android core) persist and interpret the same keys and JSON shapes.

## 7. Key management

- On first run each app generates a random secp256k1 private key (CSPRNG) and derives the x-only pubkey.
- The user can view/copy npub and export nsec, and import an nsec (validated: 32 bytes, in [1, n-1]). Importing replaces the identity key and preserves local notes; subsequent syncs use the imported identity. Both clients expose Copy npub and Copy nsec controls in Settings. Notes or queued outbox entries created before an identity import keep wraps addressed to the previous identity and are not automatically re-wrapped/migrated. Before importing over existing local notes or pending outbox entries, clients must show a confirmation warning explaining that local notes stay on the device, queued changes remain addressed to the previous identity and are not published under the new identity, and pre-import notes are not re-published to the new identity until edited and saved.
- Pairing QR onboarding: a device can display a QR payload for its current identity and relay list. Format: `markdowncity://pair/v1?nsec=<percent-encoded nsec>&relay=<percent-encoded entry spec>[&relay=...]` with at most 10 relay hints (plain URL or `URL read` / `URL write`). The QR image is rendered locally with CoreImage on macOS/iOS and ZXing on Android, and the apps explicitly warn that the code contains the secret key. Scanning uses AVFoundation (`AVCaptureMetadataOutput`) on macOS/iOS and CameraX + ZXing on Android. The parser also accepts raw nsec/hex, `nostr:nsec1...`, bare query payloads `nsec=...&relay=...`, and embedded nsec tokens; when the camera is unavailable or permission is denied the apps report that state and accept a pasted pairing payload in the import field. Importing from QR sets the identity, applies valid relay hints (deduped, requires a write-capable entry, marks the relay list dirty so NIP-65 propagates it), shows the same local-notes/pending-changes replacement warning as bare nsec import, and triggers a sync to pull shared notes. QR contents and scanned payloads are never logged; import errors do not change the current identity.
- Key storage: Android private SharedPreferences (app sandbox, MODE_PRIVATE); macOS Application Support key file with mode 0600 (and Keychain not required for the local-first threat model). Keys are never logged, never sent to relays, never included in events.

## 8. Local store schema (identical on both platforms)

    notes(id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL,
          created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0,
          win_ts INTEGER NOT NULL, win_rank INTEGER NOT NULL, win_device TEXT NOT NULL, win_op_id TEXT NOT NULL)
    ops(note_id TEXT NOT NULL, op_id TEXT NOT NULL, rumor_id TEXT NOT NULL UNIQUE, op_json TEXT NOT NULL,
        ts INTEGER NOT NULL, rank INTEGER NOT NULL, device TEXT NOT NULL,
        PRIMARY KEY(note_id, op_id))
    outbox(seq INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL, op_id TEXT NOT NULL,
           wrap_event_id TEXT NOT NULL UNIQUE, wrap_json TEXT NOT NULL,
           published INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)
    processed_events(event_id TEXT PRIMARY KEY, received_at INTEGER NOT NULL)
    note_meta(note_id TEXT NOT NULL, op_id TEXT NOT NULL, rumor_id TEXT NOT NULL UNIQUE,
              content_hash TEXT NOT NULL, sidecar_json TEXT NOT NULL,
              generated_at INTEGER NOT NULL, device TEXT NOT NULL,
              PRIMARY KEY(note_id, op_id))
    client_states(device_id TEXT PRIMARY KEY, rumor_id TEXT NOT NULL UNIQUE, platform TEXT NOT NULL,
                  version_name TEXT NOT NULL, version_code INTEGER NOT NULL, git_commit TEXT NOT NULL,
                  build_type TEXT NOT NULL, capabilities_json TEXT NOT NULL, seq INTEGER NOT NULL,
                  updated_at INTEGER NOT NULL, last_synced_at INTEGER NOT NULL,
                  state_json TEXT NOT NULL, received_at INTEGER NOT NULL)
    settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)

SQLite schema version is `3` (`schema_version` setting; `note_meta` added in v2, `client_states` in v3).

Settings keys: device_id (UUID), identity_nsec (hex 32-byte private key; stored separately from settings on macOS key file is allowed, with the same semantic), relays (JSON array of relay URLs), relay_entries (JSON array of canonical role specs such as `wss://relay.example`, `wss://relay.example read`, `wss://relay.example write`), relay_list_dirty (`0`/`1`), relay_list_updated_at (ms), relay_list_pending_event (signed kind-10002 JSON), relay_list_last_published_at (s), relay_list_last_seen_at (s), relay_list_last_seen_id (hex), relay_health (JSON array of per-relay failure/success records), relay_discovery_last_at (ms cooldown marker), last_sync (persisted SyncSummary JSON), share_meta (`0`/`1`, default off), mc2_rescan_v1, client_state_rescan_v1, forgotten_devices (JSON array of device ids), client_state_seq (last published own record seq). Default relays: ["wss://nostr.middling.mydns.jp","wss://relay.ditto.pub","wss://relay.coinos.io","wss://nostr.data.haus","wss://relay.satlantis.io","wss://relay.ru.ac.th","wss://relay.carlismo.mx","wss://nostr.hifish.org","wss://relay.grunq.com","wss://relay.notoshi.win"]. See evidence/relays/SELECTION.md for the multi-round reliability test that selected them.

Relay list validation (both clients and CLI): each line/entry is trimmed; it must use the ws:// or wss:// scheme, contain no whitespace and have a non-empty host, optionally followed by the whitespace-separated role token `read` or `write` (a plain URL means both roles). Invalid entries or role tokens are rejected with an error naming them and the saved list is left unchanged; duplicates are normalized and merged preserving order; an empty list or a list with no write/outbox relay is rejected. On load, legacy persisted relay lists are sanitized (invalid entries dropped; defaults used and persisted if none remain). The local ws:// scheme is allowed for local relay testing.

Note: tags in the notes table are stored as compact JSON array text; search is case-insensitive substring over title, body and tags, ordered by updated_at DESC. A leading '#' on a query is accepted for tag matching (e.g. `#tagged-only` matches the tag `tagged-only`; a bare `#` is matched literally in title/body only). ASCII queries use parameterized SQLite LIKE with escaping over lower(title), lower(body) and lower(tags); queries containing any non-ASCII code point fall back to an in-memory Unicode lowercased substring filter over title, body and parsed tags in the same list order, because SQLite LIKE/lower() only case-folds ASCII.

## 9. Deletion

Deletion publishes a "delete" operation (a tombstone) through the same gift-wrap pipeline. Tombstones are never purged. A deleted note disappears from the list/search immediately after the operation is applied and remains deleted after sync merges with older put operations from other devices.

## 9b. Canonical JSON for nested events

- Rumor JSON (encrypted plaintext, and subject of the rumor id): fields in order kind, pubkey, created_at, tags, content, id; compact, no whitespace.
- Seal JSON (encrypted plaintext and published only inside the wrap): fields in order kind, pubkey, created_at, tags, content, id, sig.
- Wrap JSON (sent to relays): fields in order kind, pubkey, created_at, tags, content, id, sig.
- Event id hashing always uses the NIP-01 array serialization [0,pubkey,created_at,kind,tags,content] regardless of the JSON field order above.

## 10. Test vectors

`shared/vectors/client_state_vectors.json` contains the Device Roster Record canonical JSON, invalid
case list and merge-order vectors consumed by both Kotlin and Swift tests (see
`docs/CLIENT_STATE_SPEC.md` §9).

shared/vectors/vectors.json contains vectors generated by the reference implementation (nostr-tools 2.27.0):

- keys: private hex, x-only pubkey hex, nsec, npub.
- nip44.conversation_key: [privA, pubB, expected 32-byte hex].
- nip44.message_keys: [conversation_key, nonce, chacha_key, chacha_nonce, hmac_key].
- nip44.padding: [len, padded_len].
- nip44.encrypt: [plaintext, conversation_key, nonce, expected payload].
- event_id: [pubkey, created_at, kind, tags, content, expected id].
- schnorr: [private key, message hex, aux hex, expected sig] and verification pubkey.
- op_order: [op A, op B, expected winner id ("A" or "B")].
- wrap_reference: a complete gift wrap reference object (with fixed ephemeral keys, nonces and timestamps) showing exact rumor/seal/wrap JSON.
