# Markdown City Note Summary Sidecar Specification (DRAFT)

Wire id: `mc2` (legacy filename `MC2_SIDECAR_SPEC.md`; terminology in `docs/AGENT_TOOLING_SPEC.md` §2.1).

Status: **draft proposal, non-normative.** Extends `SYNC_SPEC.md` (Note Operations, wire id `mc1`)
without changing any Note Operation, relay behavior, or note conflict rule. Paths and symbols in
this draft refer to the current tree as of 2026-12-29.

## 1. Purpose and scope

A **Note Summary Sidecar** is an optional, immutable, end-to-end-encrypted sidecar record attached to a
note id. It carries a short machine-generated **summary** and **keywords** for one exact content
revision of a note, so that all paired devices can show and search the same metadata regardless of
which device generated it or which embedding model it has locally.

- The payload is text only (model-agnostic, small); **no vectors, embeddings, chunks, or indexes**
  are synced. Embeddings remain local and rebuildable from the synced notes.
- Sidecars are **advisory derived data**: they never modify note content, user tags, titles,
  bodies, tombstones, the `ops` log, or the Note Operation conflict outcome.
- Transport is the existing NIP-59 gift-wrap pipeline: one outer `kind 1059` event per sidecar,
  encrypted to the user's own identity key with NIP-44 v2, so every device holding the shared
  `nsec` can decrypt it. Relays learn nothing new in plaintext (§8).
- Wire version id: **`mc2`** (Note Summary Sidecar). Rumor v-tag: `["v","mc2"]`. Inner schema version: `v: 2`.
  Rumor d-tag namespace: `meta:<note-id>` (Note Operations keep `note:<note-id>`).

## 2. Wire format

### 2.1 Rumor (innermost, unsigned)

- kind: 30078 (same NIP-78 shape as Note Operations, distinct d-tag namespace).
- pubkey: identity pubkey (hex).
- created_at: `floor(generated_at / 1000)`.
- tags: exactly `[["d","meta:<note-id>"],["v","mc2"]]`.
- content: compact UTF-8 JSON string of the sidecar object (§3).
- id: SHA-256 of the canonical NIP-01 serialization of the rumor (same rules as Note Operation §3.1).
  Not signed; integrity comes from the seal/wrap.

### 2.2 Seal and gift wrap

Unchanged from Note Operation §3.2–3.3:

- Seal: kind 13, pubkey = identity pubkey, signed by the identity key, tags `[]`, created_at
  randomized in `[now-172800, now-60]` seconds, content = NIP-44 v2(rumor JSON, conversation
  key(identity_priv, identity_pub)).
- Wrap (only published event): kind 1059, fresh ephemeral pubkey, independent randomized
  created_at, tags `[["p", identity_pub]]`, content = NIP-44 v2(seal JSON, conversation
  key(wrap_priv, identity_pub)), signed by the wrap key.

### 2.3 Version dispatch

The rumor `v` tag selects the inner schema. A rumor whose v-tag is `mc1` (Note Operation) is
handled per `SYNC_SPEC.md` §3–5; a rumor whose v-tag is `mc2` (Note Summary Sidecar) is handled
per this document. A rumor with any other/missing v-tag, or whose d-tag does not match the
selected schema's namespace (`note:`+id for Note Operations, `meta:`+id for Note Summary
Sidecars), is rejected as one event (§6).

## 3. Sidecar object (schema v2)

Compact JSON object (no whitespace), fields emitted in this fixed order:

`v, op, id, content_hash, summary, keywords, model, generated_at, device, op_id`

Strings use the same JSON escaping rules as Note Operation §4 (quote, backslash, `\b \f \n \r \t`,
`\u00xx` for other control characters; other Unicode emitted as UTF-8; no escaping of `/`).

| field | type | constraints / meaning |
|---|---|---|
| v | integer | schema version, always 2 |
| op | string | always `"meta"` |
| id | string | note id, lowercase UUID v4 (same regex as Note Operation §4) |
| content_hash | string | 64 lowercase hex chars; SHA-256 of the exact note revision this sidecar describes (§3.1) |
| summary | string | non-empty plain-text summary, 1..1024 UTF-8 bytes; no control characters U+0000–U+001F except `\n` and `\t`, and none U+007F. Clients render as plain text only (never parse it as markdown/HTML/images/links). |
| keywords | array of string | 0..12 entries. Each entry 1..48 UTF-8 bytes, no leading/trailing whitespace, no control characters, and byte-exact unique within the array. |
| model | string | generator identifier, 1..128 UTF-8 bytes, printable characters only (no control characters), e.g. `apple-foundation-models#1`, `ollama:llama3.2:3b`, `openai:gpt-4o-mini`. Free-form; not compared for ordering. |
| generated_at | integer | positive Unix ms when the sidecar was generated (used only as the merge timestamp, §4.3) |
| device | string | stable per-installation device id, 1..64 chars (same value as Note Operations) |
| op_id | string | random 128-bit lowercase hex id of this sidecar, `^[0-9a-f]{16,64}$`; unique per generated sidecar |

There is no `delete` sidecar op and no tombstone for sidecars. A sidecar is immutable: editing,
retitling, or regenerating means publishing a new sidecar with a fresh `op_id` and
`generated_at`.

### 3.1 content_hash

```
content_hash = lowercase_hex( SHA-256( UTF-8( compact_json( [title, body, tags] ) ) ) )
```

- `title`, `body`, `tags` are the raw fields of the **winning Note Operation put op** for `id`
  (`SYNC_SPEC.md` §4), in their stored form: `title` and `body` as stored in the note
  projection, `tags` in stored array order. Do not use any UI-derived/display title.
- `compact_json` is the standard JSON array serialization with Note Operation escaping, e.g.
  `["Groceries","# List\n\n- milk",["todo"]]`.
- Receivers always compute the note's content_hash locally from the note projection and compare
  strings; a sidecar's `content_hash` field is never modified and never trusted as proof of the
  note content.
- Example: the note `title="Groceries"`, `body="# List\n\n- milk"`, `tags=["todo"]`
  serializes as above and hashes to
  `577a22766f0c1131556afa6fe4645b6f21675aebe36692c26d0dfebb3d7bd32d`.

### 3.2 Example sidecar JSON

```json
{"v":2,"op":"meta","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","content_hash":"577a22766f0c1131556afa6fe4645b6f21675aebe36692c26d0dfebb3d7bd32d","summary":"Grocery list with a single item: milk.","keywords":["groceries","milk","shopping","todo"],"model":"apple-foundation-models#1","generated_at":1766700300000,"device":"a1b2c3d4-0000-4000-8000-000000000001","op_id":"aabbccddeeff00112233445566778899"}
```

### 3.3 Validation rules on receive

A rumor is accepted as a Note Summary Sidecar only if all of the following hold; otherwise the wrap is rejected as one
event and nothing is stored:

- rumor kind == 30078; rumor tags contain exactly the two pairs `["d","meta:<id>"]` and
  `["v","mc2"]` (no extra tags); rumor pubkey == identity pubkey; rumor id matches its NIP-01
  serialization; seal/wrap layer checks pass per Note Operation §6.
- content parses as a JSON object with **exactly** the fields of §3 (missing or extra fields are
  rejected), v == 2, op == "meta", id valid UUID v4, content_hash matches `^[0-9a-f]{64}$`,
  summary/keywords/model satisfy §3 bounds, generated_at is a positive integer, device is
  1..64 chars, op_id matches `^[0-9a-f]{16,64}$`.
- Generators MUST normalize before publishing (trim keywords, drop empties/duplicates, truncate
  summary to the byte cap via Unicode-safe truncation, cap keyword count); receivers reject rather
  than normalize, mirroring the Note Operation strictness.

## 4. Merge rules

### 4.1 Storage and idempotence

- Sidecars are appended to a separate local `note_meta` log (§5), never to `ops`. Applying the
  same sidecar twice is a no-op: dedupe by rumor id and by `(note_id, op_id)`.
- All sidecars are retained permanently (same append-only philosophy as ops). Applying sidecars in
  any order yields the same stored set and the same displayed metadata on every device.
- A sidecar never changes the winning Note Operation for its note id, never creates or removes a
  note, never touches `notes`, `ops`, tombstone state, user tags, or the outbox semantics.
  Note Operation §5 remains the sole authority for note state.

### 4.2 Which sidecar applies to a note

For note id `id`:

1. Resolve the winning Note Operation op per §5. If there is no op or the winner is `delete`, **no metadata
   is displayed** (the note is absent/tombstoned).
2. Otherwise the winner is a `put`; compute `H = content_hash(title, body, tags)` locally
   (§3.1).
3. **Candidates** = stored sidecars for `id` with `content_hash == H`.
4. If there are no candidates, no metadata is displayed. Sidecars whose `content_hash` differs
   from `H` are **stale for the current content**: they remain stored (and still count as seen)
   but are never displayed as the note's current summary/keywords.
5. If a note's content later returns to an earlier byte-identical revision (for example the user
   restores a version through History, or a newer put has the same title/body/tags), sidecars
   whose `content_hash` matches that revision become displayable again with no republish.

### 4.3 Winner among candidates (deterministic LWW)

When several sidecars match `H` (concurrent generation on two devices, a regenerated summary, a
different `model`), the displayed one is the candidate with the greatest total order key,
compared lexicographically:

```
key(sidecar) = (generated_at, device, op_id)
```

- `generated_at`: integer, larger wins.
- `device`: UTF-8 byte-wise unsigned comparison, larger wins.
- `op_id`: UTF-8 byte-wise unsigned comparison, larger wins (also makes exact ties impossible).

Outcome is identical on every device that has seen the same sidecars; order of receipt does not
matter. `model` is deliberately **not** part of the ordering (model names are free-form and not
comparable across devices); `model` exists for display/attribution and future local preferences.

### 4.4 Interaction with edits, deletes, and history

- **Note edited:** a new Note Operation put changes title/body/tags, hence `H`. The old sidecar becomes
  stale under §4.2 and stops displaying immediately after the edit applies (including after sync
  merges remote edits); it is not deleted. A new sidecar may be generated later. A stale sidecar
  arriving after the edit is stored but not displayed.
- **Note deleted:** winning `delete` hides all metadata regardless of sidecars; sidecars are not
  tombstoned or purged. If a newer `put` resurrects the note (Note Operation §5), metadata follows §4.2
  again.
- **Concurrent generation:** both sidecars are stored; §4.3 selects the winner deterministically.
  Neither device deletes the loser.
- **Clock skew:** `generated_at` is device-supplied like Note Operation `updated_at`; a device with a fast
  clock wins newer-sidecar ties until another later sidecar arrives. Same trust model as Note Operations.

### 4.5 Generation policy (non-normative SHOULD)

- Publishing a sidecar is an explicit user action (or an explicitly enabled opt-in automation).
  Generating or editing a note MUST NOT silently publish sidecars.
- Clients SHOULD NOT auto-generate/publish a sidecar for the current content_hash when a matching
  candidate already exists locally; there is nothing to fill in, and LWW would overwrite a
  possibly better summary. User-triggered regeneration is allowed and creates a new sidecar that
  wins once its `generated_at` (or tiebreak) is greater.
- Display MUST label summary/keywords as machine-generated (e.g. "AI summary", "AI keywords") and
  keep them visually distinct from user tags. They are never written into note `tags`, `title`,
  or `body` without the user explicitly inserting them through the editor, which emits a normal
  Note Operation put.
- Optional client extension: search MAY also match the winning summary/keywords as an auxiliary
  field in addition to title/body/tags, still returning notes ordered by `updated_at DESC`.
  Matching metadata never creates or modifies notes.

## 5. Local store extension

Add one table (identical on Swift and Kotlin); `outbox`, `processed_events`, and `ops` keep
their Note Operation meaning:

```
note_meta(note_id TEXT NOT NULL, op_id TEXT NOT NULL, rumor_id TEXT NOT NULL UNIQUE,
          content_hash TEXT NOT NULL, sidecar_json TEXT NOT NULL,
          generated_at INTEGER NOT NULL, device TEXT NOT NULL,
          PRIMARY KEY(note_id, op_id))
```

- `sidecar_json` stores the validated compact sidecar object exactly as received.
- Optional index on `(note_id, content_hash)` for the §4.2/§4.3 lookup.
- Outbox rows for sidecars use the existing `outbox` table unchanged: `note_id` column holds
  the sidecar's `id`, `op_id` holds the sidecar's `op_id`, `wrap_json` holds the signed
  wrap, with the same published/pending and republish-unchanged rules as Note Operation §6.
- `processed_events` remains keyed by wrap event id and is shared by both versions.
- Display query (SQLite `BINARY`/byte-wise comparison is safe here because `device` and
  `op_id` are ASCII strings):

```sql
SELECT sidecar_json FROM note_meta
WHERE note_id = ? AND content_hash = ?
ORDER BY generated_at DESC, device DESC, op_id DESC
LIMIT 1;
```

## 6. Sync algorithm changes

### 6.1 Publish

- The wrap construction, outbox insertion, relay EVENT/OK handling, per-relay status, and
  outbox-republish-on-next-sync behavior are unchanged (Note Operation §6). The only addition is that a
  generated sidecar becomes one additional pending wrap in the outbox and is published on the
  next explicit sync like any Note Operation wrap.
- A sidecar is never published by the sync engine on its own; no model call happens inside sync.

### 6.2 Fetch and ingest

- Subscription is unchanged:
  `["REQ", <sub id>, {"kinds":[1059],"#p":[identity_pub]}]`.
  No new relay filter, event kind, tag, or relay-list change is required.
- Per received wrap, after existing id/signature checks, dedupe, wrap-tag check, wrap decrypt, seal
  verification (kind 13, tags `[]`, identity pubkey, valid sig), seal decrypt, and
  `rumor.pubkey == identity_pub`:
  - If rumor v-tag is `mc1` (Note Operation): existing Note Operation §4/§6 path (operation validation, `ops`, LWW).
  - If rumor v-tag is `mc2` (Note Summary Sidecar): run §3.3 validation; on success dedupe by rumor id and
    `(note_id, op_id)`, insert into `note_meta`, mark wrap processed, recompute displayed
    metadata; on failure reject only this event (do not insert, do not alter notes).
  - If rumor v-tag is `mc3` (Device Roster Record): per-device Device Roster Record (`docs/CLIENT_STATE_SPEC.md`),
    validated/applied into `client_states`; never affects notes or sidecars.
  - If rumor v-tag is missing/unknown: reject only this event and do **not** mark it processed
    (`.unsupported`), so a later client version can ingest it (see §7).
- Per-relay fetch status and note-sync success criteria are unchanged. Sidecar failures never
  fail note sync; sync summaries MAY report sidecar/metadata counts separately.

### 6.3 Identity import

Same caveat as Note Operation §7: importing a new `nsec` does not re-wrap or migrate sidecars queued under
the previous identity. Existing local sidecars stay local/displayable; metadata generated under
the old identity is not published under the new identity unless regenerated after the import.

## 7. Backward compatibility and rollout

- Relays, default relay list, and the outer event shape are unchanged; Note Operation–only clients continue
  to publish and fetch notes exactly as before.
- A Note Operation–only client that receives a Note Summary Sidecar wrap will decrypt it, fail its `v`/`d` tag checks,
  and reject the event without affecting any note ("any failure rejects only that event").
- **Rollout hazard (mitigated by §7.1):** older shipped builds marked every rejected wrap as
  processed. A Note Operation–only device that receives a Note Summary Sidecar before upgrading therefore poisons
  its own `processed_events` and would permanently skip that sidecar after upgrading, while still
  showing notes normally. Current clients implement the `.unsupported` split and one-time repair
  migration below.
### 7.1 Layered mitigation plan

1. **Forward-compat patch in Note Operation clients (ship first).** Split the single ingest `catch` that
   currently marks every rejected wrap processed into two outcomes after the seal is decrypted and
   authenticated:
   - **Known schema but invalid** (bad op JSON, wrong d-tag for its version, bad fields): keep
     existing behavior — mark wrap processed, count as invalid, store nothing.
   - **Decrypted, authenticated rumor with an unknown/unsupported v-tag** (or a future version
     beyond what this build knows): return a distinct `.unsupported` outcome. Do **not** insert
     into `processed_events`, do **not** report an error, and leave notes/sync success untouched.
     The next sync re-downloads and re-decrypts it; once the device upgrades to a Note Summary Sidecar–capable
     build, the same wrap is ingested normally. (Optional optimization: a separate non-poison
     `deferred_events(event_id)` cache scoped to the app build, cleared on upgrade, to skip
     repeat decryption while the build is unchanged.)
   Rule of thumb: poison only events that are impossible to interpret for *any* future version;
   never poison events that fail solely because the version is newer than this build.
2. **Computed publication gate (Device Roster Record).** Because relay content is encrypted, devices cannot
   negotiate capability over the wire. Sidecar publishing stays behind an explicit local setting
   (default off, persisted as `share_meta`, e.g. "Share AI summaries across devices"), but
   enabling it is **no longer a manual warning-only gate**: it requires the computed Device Roster
   Record readiness/caught-up gate defined in `docs/CLIENT_STATE_SPEC.md` §7 — a fresh successful sync
   after which every known non-forgotten device has a valid Device Roster Record advertising the `mc2`
   capability and is caught up to the account frontier. Blockers list device id/label, platform,
   build version + short git hash, last synced time, capabilities, and reason (missing record,
   old capability, not caught up, stale). Enabling is refused with those blockers while the gate
   is blocked; `publishSidecar` re-checks the gate immediately before generating a sidecar, and
   the sync phase-1 publish path re-checks it and skips queued Note Summary Sidecar wraps whenever sharing
   is off or the gate is blocked (for example when an old device record reappears). The Settings
   UI shows the gate status and Devices roster with a confirmed Forget action for stale/legacy
   devices (local exclusion only). Never publish Note Summary Sidecars while the gate is blocked.
3. **One-time repair migration for already-poisoned devices.** On the first launch of a
   Note Summary Sidecar–capable build, if setting `mc2_rescan_v1` (and the Device Roster Record companion `client_state_rescan_v1`)
   is unset, clear `processed_events` once and set the flag; the next Sync re-fetches all wraps (the fetch already returns all kind 1059
   events addressed to the identity) and re-ingests them. This is safe because Note Operation application is
   idempotent: `applyOperationLocked` uses `INSERT OR IGNORE INTO ops` and only recomputes the
   note projection, returns `inserted == true`, and reports resurrection when the row is new;
   duplicates return `.duplicate` and change nothing. `note_meta` dedupes by rumor id and
   `(note_id, op_id)`. The only cost is one sync's worth of extra signature checks/decryption
   (the bytes were downloaded anyway). Expose the same operation as a manual "Rescan relay
   history" action in Sync details for recovery without reinstalling. Do not try to clear
   `processed_events` selectively: only wrap event ids are stored, so the inner version of a
   poisoned event is unknown; clearing all is the correct, safe tool.
4. **Tolerate loss as a last resort.** Sidecars are advisory derived data. If a sidecar is ever
   missed, the upgraded device can regenerate it locally (new `op_id`/`generated_at`) or simply
   show no metadata for that note. Notes themselves are never affected.
5. **Do not** try to hide Note Summary Sidecar wraps from old clients by changing the outer kind or adding a
   visible tag: that breaks NIP-59 (`kind 1059`) and the strict wrap-tag rule (old clients would
   still reject and poison it), and forces a new relay filter. Compatibility stays in inner
   version dispatch.
6. **Conformance tests:** patched Note Operation client ingests an unknown-version wrap → not marked
   processed, no note/status change; simulated poisoned `processed_events` row + rescan migration
   → sidecar ingested and visible; rescan with mixed note ops and sidecars → notes byte-identical,
   no resurrection reports, sidecars added.

- New clients continue to read Note Operations and Note Summary Sidecars with no migration of existing data; no
  changes to the Note Operation vectors or existing note state.

## 8. Size, privacy, and metadata

- **Bounded size.** Sidecar JSON is at most about 2 KB: fixed keys/ids ≈ 250 bytes, summary ≤ 1024
  bytes, keywords ≤ 12 × 48 bytes (576 bytes). It fits inside one NIP-44 padded bucket (≈2048
  bytes plaintext before base64), so each sidecar wrap is small and one wrap is published per
  explicit generation, not per edit. Because every sync downloads every wrap addressed to the
  identity (no encrypted-content server-side filter is possible), this bound is a hard design
  requirement; do not embed vectors, chunks, raw note text, or files.
- **Visibility unchanged from Note Operation §6.1:** relays/observers see only outer kind 1059, ephemeral
  pubkey, randomized created_at, the `p` tag with the identity pubkey, ciphertext length
  buckets, event sizes/count/timing. Summary, keywords, model name, note id, d-tag, content_hash,
  device, op ids, and timestamps remain inside the ciphertext. Publishing a sidecar adds one more
  wrap event at that sync, which slightly changes observable event count/timing (as any note op
  does).
- **Privacy:** the sidecar is encrypted to the user's identity key with the same construction as
  notes, so paired devices can read it and relays cannot. The summary/keywords must not contain
  secrets beyond what the note already contains; the writer is the local AI feature, and whether
  note text may leave the device to generate the sidecar is governed by the app's AI settings,
  not by this wire spec.

## 9. Conformance vectors (to add to `shared/vectors/vectors.json`)

- `mc2.content_hash`: `[[title, body, tags], expected_hash]` pairs, including the Groceries
  example above and a Unicode/newline case.
- `mc2.sidecar_reference`: a complete deterministic sidecar wrap (fixed identity/ephemeral keys,
  nonces, generated_at) with exact rumor/seal/wrap JSON, ids, and signatures, so Swift and Kotlin
  produce byte-identical Note Summary Sidecar wraps and `nostr-tools` `nip59.unwrapEvent` accepts them.
- `mc2.merge_order`: arrays of candidate sidecar keys `[A, B]` and the expected winner
  ("A"/"B"), covering generated_at differences, generated_at ties broken by `device`, and
  `device` ties broken by `op_id`.
- `mc2.validation`: invalid cases rejected (wrong v-tag, wrong d-tag, unknown extra field,
  bad content_hash, empty/overlong summary, >12 keywords, duplicate keywords, control chars,
  bad generated_at/device/op_id), and a cross-version test asserting a Note Summary Sidecar wrap leaves Note Operation note
  state untouched and a Note Operation wrap is unaffected by stored sidecars.
- Capture leak check: summary and keyword canaries must not appear anywhere in relay JSONL
  captures.

## 10. Out of scope / deferred

- Syncing embedding vectors, chunk embeddings, or search indexes (explicitly excluded; those stay
  local, keyed by `(note_id, content_hash, model)`, and are rebuildable from Note Operation notes).
- Negotiating which model generated or is preferred across devices; `model` is informational
  only in v1 of this sidecar.
- Per-note "do not publish metadata" flags and user-facing preference of one model's summary over
  another; both are local product policies that do not need wire changes.
- Any change to Note Operations, note ids, tombstones, or the LWW key of notes.
