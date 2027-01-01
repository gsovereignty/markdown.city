# Markdown City Agent Tooling Specification (CLI + MCP)

Status: implementation-ready · Date: 2027-01-01
Applies to: Markdown City for macOS (shared Swift core) and the local notes-bridge tooling.
Extends and supersedes the read-only scope of `docs/NOTES_BRIDGE_SPEC.md`.

This document specifies the complete read and write tooling that exposes a local Markdown
City notes database to coding-agent harnesses (MiniMax Code/mcode, Claude Code, Codex, Cursor
and shell-only harnesses): read tools, safe and reversible editing, per-agent attribution
using an Agent Device ID, the CLI and MCP surfaces, the Swift writer protocol, local audit
journaling, UI requirements in the Markdown City apps, and the conformance test plan.

All human-facing prose in this document uses descriptive names. The legacy wire identifiers
(`mc1`, `mc2`, `mc3`) are protocol constants retained for compatibility and appear only in
§2.1 and exact wire/capability literals; never in UI, agent-facing documentation, or tool
responses.

## 1. Purpose, scope, and principles

### 1.1 Goals

- Let a harness read notes on demand through compact, read-only MCP tools and CLI commands.
- Let a harness edit notes **safely**: optimistic concurrency (compare-and-swap on the note
  revision), no raw SQL writes, no silent overwrites, preview/diff for overwriting edits,
  and every accepted change persisted through the existing Swift core and sync pipeline.
- Make every change **reversible**: all edits become append-only Note Operations; undo tokens
  and version restore write new operations (never rewrite history); deletes can be undone by
  resurrecting content retained in the operation log.
- Make every change **attributable in the apps**: each agent profile writes with its own
  stable Agent Device ID and publishes a Device Roster Record that labels it; History shows
  which agent made each edit, when, and exactly what changed (diff), on every updated app.
- Keep the protocol unchanged: no new wire schema, no new payload fields, no database schema
  version bump, no relay behavior change. Existing apps continue to sync normally.

### 1.2 Non-goals (v1)

- No new synced provenance schema (no model, conversation id, or action enum on the wire).
  Those optional details live only in the local write journal. A future richer schema must be
  a new record type with a descriptive version tag (e.g. `edit-attribution`), never a change
  to Note Operations.
- No automatic sync or network access from write tools. Writes queue encrypted wraps in the
  outbox; the user's next explicit Sync publishes them. No identity/secret export.
- No remote/multi-machine access to a notes DB, no HTTP server, no daemon, no Android/iOS
  writer tooling in v1 (the mobile apps are consumers of attribution UI).
- No batch/multi-note transactions: each accepted tool call is exactly one Note Operation.
- No cryptographic attestation of agent names beyond the shared identity signature; agent
  labels are self-declared by trusted local configuration (see §4.5).

### 1.3 Design principles

1. **Read-only by default.** The read server never exposes write tools. Writes require a
   separate, explicitly configured write MCP server entry and `MDC_WRITE_MODE`.
2. **One mutation = one Note Operation.** Every change is an existing `put` or `delete`
   operation; local projection, history, conflict resolution, encryption, and sync are
   reused unchanged.
3. **Compare-and-swap, never blind overwrite.** Mutations that change an existing note
   require the caller's `expected_op_id` (the revision read from `get_note`). The Swift
   writer checks and applies atomically.
4. **Reversible by construction.** History is append-only; undo/restore create new
   operations; undo never clobbers a newer edit; deletes retain content in the operation log
   and are undoable by resurrection.
5. **Attribution is ordinary device attribution.** An agent profile acts as its own device
   sharing the user's identity; the operation's `device` field carries the Agent Device ID
   and the app resolves it to a human-readable agent label through the Device Roster Record.
6. **No secrets in the bridge.** The Python bridge never reads the identity key, never
   encrypts/signs, and never logs note bodies beyond tool responses/diffs. The Swift writer
   uses the existing core.

## 2. Terminology

| Term | Meaning |
|---|---|
| **Note Operation** | The core sync record for one note edit: a `put` (full title/body/tags snapshot) or `delete` tombstone. Defined by the existing sync specification. Stored in `ops`, projected into `notes`. |
| **Note Summary Sidecar** | Optional encrypted per-note summary/keywords attached to a content hash; derived data only, never changes note state. Stored in `note_meta`. Not used by write tooling in v1. |
| **Device Roster Record** | Encrypted per-device record (platform, build metadata, capabilities, sequence, last sync, operation frontier). Stored in `client_states`; powers the Devices roster, readiness/caught-up gate, and label resolution. |
| **Agent Profile** | A named local configuration representing one agent/harness instance on this Mac (`mcode`, `claude-code`, `codex`, …). Has a stable profile name and an Agent Device ID. |
| **Agent Device ID** | A stable UUID v4 assigned to an Agent Profile. Used as the `device` field on every Note Operation written by that agent, and as the device id of its Device Roster Record. |
| **Agent Name** | Lowercase slug (e.g. `mcode`) identifying the agent profile in the registry and in the capability token `agent-name-<slug>`. |
| **Host Device** | The Markdown City app installation whose database is being used; its own device id is the `device_id` setting and must differ from every Agent Device ID. |
| **Revision** | The `op_id` of the currently winning Note Operation for a note (`notes.win_op_id`). Returned by `get_note` and used as `expected_op_id` for compare-and-swap. |
| **Change** | One accepted write call: one Note Operation + one encrypted outbox wrap (+ journal entry). Identified by `change_id`. |
| **Undo Token** | Opaque token describing a reversible change (`before_op_id`, `after_op_id`, action, change id). See §7.3. |
| **Change Token** | Preview token for `update`/`delete` two-step flows; binds the exact proposed content to the base revision. See §7.4. |
| **Writer** | The Swift executable path (`MarkdownCity --cli agent-write --db <path>`) that performs mutations using the existing core/crypto. |
| **Write Journal** | Local-only append-only JSONL audit file recording each change's metadata and content hashes (no bodies). Not synced. |
| **Historical names** | `mc1` = Note Operation; `mc2` = Note Summary Sidecar; `mc3` = Device Roster Record. See §2.1. |

### 2.1 Legacy wire identifiers (compatibility only)

The wire protocol keeps its existing constants so already-shipped builds interoperate:

| Descriptive name | Legacy wire id (rumor `v` tag) | Payload `v` | Rumor `d` tag | Store table |
|---|---|---|---|---|
| Note Operation | `mc1` | `1` | `note:<note-id>` | `ops` / `notes` |
| Note Summary Sidecar | `mc2` | `2` | `meta:<note-id>` | `note_meta` |
| Device Roster Record | `mc3` | `1` | `client:<device-id>` | `client_states` |

- Specs, docs, code comments, CLI help, MCP descriptions, UI, and commit messages use the
  descriptive names. Cross-references to the normative wire specs keep their existing file
  names (`docs/SYNC_SPEC.md`, `docs/CLIENT_STATE_SPEC.md`, `docs/MC2_SIDECAR_SPEC.md`).
- Literal capability tokens in a Device Roster Record remain the legacy protocol constants:
  `mc1` means "supports Note Operations", `mc2` means "supports Note Summary Sidecars",
  `client-state-1` means "supports Device Roster Records". New agent tokens are descriptive
  (`agent`, `agent-name-<slug>`, `agent-write-1`).
- This spec introduces **no new wire schema id**. Agent attribution uses existing Note
  Operation and Device Roster Record formats only.

## 3. Architecture

```
                 read tools (MCP/CLI)
Harness ───────────────────────────────► mdc.py (Python stdlib)
   │                                        │  read-only SQLite (mode=ro, query_only)
   │                                        ▼
   │                              markdowncity.sqlite (WAL)
   │
   │            write tools (MCP/CLI)
   └──────────────────────────────────► mdc.py (write-enabled server)
                                            │ 1. read-only load base revision/content
                                            │ 2. validate, resolve target content, diff
                                            │ 3. spawn Writer (JSON stdin/stdout)
                                            ▼
                              MarkdownCity --cli agent-write --db <db>
                                            │ one BEGIN IMMEDIATE transaction:
                                            │   CAS check → build Note Operation
                                            │   → encrypt/wrap → store op+outbox
                                            │   → queue Agent Device Roster Record
                                            ▼
                              markdowncity.sqlite (ops, notes, outbox,
                              client_states, processed_events)
                                            │ 4. append local write journal
                                            ▼
                     app's next explicit Sync publishes outbox wraps
```

### 3.1 Components

| Component | Path | Role |
|---|---|---|
| Notes bridge | `tools/notes-bridge/mdc.py` | Single Python 3.9+ stdlib file: read CLI/MCP, write CLI/MCP, agent registry commands, journal, diff, token handling. |
| Tests | `tools/notes-bridge/test_mdc.py` (read) + `tools/notes-bridge/test_agent_write.py` (new) | Unit/integration tests per §12. |
| Swift Writer | existing `MarkdownCity` executable (`--cli agent-write --db <path>`) | Atomic mutation, wrapping, outbox, Device Roster Record queueing. New command added to `CLI.swift` and core methods to `SyncEngine.swift` / `SQLiteStore.swift`. |
| Agent registry | `<tooling-dir>/agents.json` | Local-only profile → Agent Device ID mapping. |
| Write journal | `<tooling-dir>/writes.jsonl` (+ `writes.lock`) | Local-only audit trail (metadata + hashes only). |
| Read tools | MCP server entry `markdown-city-notes`, CLI read commands | Existing five tools plus history/revision additions. |
| Write tools | MCP server entry `markdown-city-notes-write`, CLI write commands | Enabled only with explicit write mode and agent profile. |

`<tooling-dir>` defaults to `~/Library/Application Support/MarkdownCity/agent-tooling`
(directory mode `0700`; files `0600`) and can be overridden with `MDC_TOOLING_DIR` (tests, CI).

### 3.2 Database access

- Read operations open a fresh SQLite connection per call using
  `file:<percent-encoded-abs-path>?mode=ro` (`pathlib.Path.as_uri()`), `PRAGMA query_only=ON;`,
  `timeout=2.0`. Never create the DB, never run migrations, never write/checkpoint `-wal`.
- Writes are **only** performed by the Swift Writer inside the app's core; the Python bridge
  never opens the DB read-write. The Writer opens the same path with the existing
  `SQLiteStore` (WAL, `busy_timeout=5000`, `BEGIN IMMEDIATE`) and uses the existing identity.
- DB path precedence (both bridge and Writer): `--db PATH` > `MDC_DB_PATH` >
  `~/Library/Application Support/MarkdownCity/markdowncity.sqlite`. Expand `~`; resolve to
  absolute.
- Required read schema: `notes` table with `id,title,body,tags,created_at,updated_at,deleted`;
  history reads `ops(note_id,op_id,op_json,ts,rank,device)`; label resolution reads
  `client_states(device_id,platform,version_name,version_code,git_commit,build_type,capabilities_json)`.
  `settings` is optional for read status. Missing tables/columns: `db_schema_unsupported`.

### 3.3 Writer resolution and startup validation

- `MDC_WRITER_PATH` must point to an executable Markdown City binary that supports
  `--cli agent-write`. Recommended default for local use:
  `/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity`
  (or the freshly built `macos/.build/arm64-apple-macosx/debug/MarkdownCity` during development).
  The write server requires the env var (or a global `--writer PATH` CLI option) — no implicit
  PATH lookup, to avoid executing an unrelated `MarkdownCity` binary.
- At write-server startup (before announcing write tools), the server verifies: profile
  exists in the registry; profile's Agent Device ID is a valid lowercase UUID v4; writer
  path exists/executable; writer responds to a version/capability probe (`{"v":1,"action":"probe"}`
  → `{"ok":true,"result":{"protocol":1,"build":{...}}}`); Agent Device ID differs from the
  host device id in the DB `settings` table (if DB open). Failure: server still starts but
  write tools return `writer_unavailable` / `agent_invalid` / `agent_not_registered`, and
  `tools/list` omits write tools only when `MDC_WRITE_MODE=off`; for misconfiguration it keeps
  tools visible and tools/call returns the error (so harnesses surface the problem).
- Timeout for a writer call: `MDC_WRITER_TIMEOUT_MS` (default 15000, range 1000..120000);
  timeout → `writer_timeout`, nonzero exit/bad JSON → `writer_failed`.
- CLI write commands perform the same validation before mutating.

## 4. Agent identity and attribution

### 4.1 Agent Profile registry

`<tooling-dir>/agents.json` (mode 0600, atomic replace via temp file + rename):

```json
{"v":1,"agents":[{"profile":"mcode","display_name":"mcode","device_id":"8b0f2c1e-4a5b-4c6d-8e7f-9a0b1c2d3e4f","created_at":1767225600000,"updated_at":1767225600000}]}
```

- `profile` = agent profile key and default Agent Name slug: regex `^[a-z0-9][a-z0-9._-]{0,31}$`.
  Unique in the registry; immutable in v1.
- `display_name`: optional human label; default = `profile`; used on this host only; max 64 chars.
- `device_id`: lowercase UUID v4 generated on `agent init`; unique across profiles. Must
  differ from the host app's `device_id`. Never regenerated automatically; deleting a
  profile leaves its historical operations attributed to the orphaned device id.
- `created_at`/`updated_at`: ms epoch local timestamps.
- Registry is local-only (not synced). Other devices learn labels from the Device Roster
  Record capability token `agent-name-<slug>` (plus build metadata).

CLI management commands:

| Command | Behavior |
|---|---|
| `mdc.py agent init --name <slug> [--display-name <label>]` | Validate slug; if profile exists return it unchanged (idempotent); else create with new UUID v4; write registry atomically; if writer+DB available, call `ensure_agent_state` (best effort, report `state_queued`). Output registry + state result JSON. |
| `mdc.py agent list` | List profiles with device id, display name, created/updated. |
| `mdc.py agent show --name <slug>` | One profile + whether its Device Roster Record exists locally (`client_states` row) and outbox pending count. |

Profiles are created only via explicit `agent init`, never implicitly by a write call. The
write server selects the profile from `MDC_AGENT_PROFILE` (or global `--agent-profile`).

### 4.2 Using the Agent Device ID on Note Operations

- The Swift Writer receives `agent_device_id` and validates:
  - lowercase UUID v4 regex
    `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`;
  - it is not equal to the host installation's `device_id` setting → otherwise
    `agent_invalid` ("agent device id must differ from host device id").
- Every Note Operation produced by the tooling gets `device = agent_device_id`. No other
  field changes: `v`, `op`, `id`, `title`, `body`, `tags`, `created_at`, `updated_at` /
  `deleted_at`, `op_id` follow the existing canonical operation format exactly.
- Timestamp rule for local edits: `ts = max(current_time_ms, current_winner_ts + 1)` where
  `current_winner_ts = max(notes.win_ts, max(ops.ts for note))`. For updates/appends/restores,
  `created_at` is preserved from the existing note; for creates it equals `ts`; for delete,
  `deleted_at = ts`; for resurrect, `created_at` is taken from the historical `put` snapshot.
  This guarantees the local projection changes immediately and deterministic convergence uses
  the existing total order `(ts, rank, device, op_id)`.
- `op_id` is a new random 128-bit lowercase hex id per operation. Conflict tie-breaking uses
  the agent device id's UTF-8 bytes like any other device; losing operations remain in `ops`
  and are visible in History with a superseded marker.
- Persistence is atomic with the existing local operation transaction: insert op, recompute
  (`notes`) projection, add encrypted wrap to `outbox`, mark wrap processed — all in one
  `BEGIN IMMEDIATE` transaction. Any failure rolls back everything (no partial ops/outbox).

### 4.3 Device Roster Record for Agent Devices

For each Agent Device ID, the system maintains a Device Roster Record in the shared
`client_states` table and queues its encrypted wrap in `outbox`, so other devices can resolve
the agent label and the user can see agents in the roster.

- **Fields**: exactly the existing Device Roster Record payload (canonical JSON, same field
  order/validation): `v:1`, `device` = Agent Device ID, `platform:"macos"`, `build` from the
  CLI/writer build metadata (`version_name`, `version_code`, `git_commit`, `build_type`),
  sorted unique `capabilities`, `seq` (per-device, starts at 1, increments on each changed
  record), `updated_at` = generation time, `last_synced_at` = generation time (agent exception,
  see below), `frontier` = current local operation frontier from `ops`.
- **Capabilities** (sorted, unique; exact literal tokens):
  `["agent","agent-name-<slug>","agent-write-1","client-state-1","mc1","mc2"]`
  - `agent`: marks a companion agent device (gate exclusion + UI badge).
  - `agent-name-<slug>`: cross-device label token; `<slug>` matches the profile regex. Exactly
    one `agent-name-` token per record.
  - `agent-write-1`: this device's tooling can write attributed changes (informational).
  - Remaining tokens are the existing protocol baseline capability tokens (Device Roster
    support, Note Operation support, Note Summary Sidecar ingestion support).
- **Generation and publishing**: the Writer's `ensure_agent_state` runs at write-server
  startup and inside the first write (same DB transaction or immediately prior) if no record
  exists, if build/capabilities changed, or when forced. It upserts the local
  `client_states` row and inserts the encrypted wrap into `outbox` (dedupe by rumored
  event id). The record is published by the user's next explicit Sync along with all pending
  outbox wraps; the tooling never performs network sync itself. Agent records use
  `last_synced_at = updated_at = generated_at` at queue time because they are generated
  locally rather than after a device sync; the `agent` capability and gate exemption in §4.4
  make this explicit and safe.
- **Per-device sequence keys**: replace the single `client_state_seq` setting with
  `client_state_seq:<device-id>` keys. Migration: on first open, if legacy
  `client_state_seq` exists and `client_state_seq:<host-device-id>` is absent, copy it to the
  host key. Each device (host app, each agent) increments only its own key.
- **Label resolution** (used by History/roster/tool responses): given operation device `d`:
  1. If `d` equals this installation's `device_id` → `device_type: "this-device"`, label
     `"This device"`.
  2. Else if `client_states[d]` exists and its capabilities contain the token `agent` →
     `device_type: "agent"`; `agent_name` = text after `agent-name-` from that record (fallback:
     `"agent"` if no name token); label `"<agent_name> (agent)"`.
  3. Else if `client_states[d]` exists → `device_type: "device"`; label from platform/build and
     short device id (existing roster label behavior).
  4. Else → `device_type: "unknown"`; label = first 8 chars of `d`.
  Forgotten devices are excluded from the readiness gate/roster but their `client_states` row
  is retained so historical attribution still resolves. A local registry match on the host
  may add `display_name` as a subtitle in details; the canonical synced label remains
  `<agent_name> (agent)` so every device renders the same name.

### 4.4 Device Roster and readiness-gate changes

- Devices advertising the `agent` capability are **excluded from the Note Summary Sidecar
  readiness/caught-up gate**: they are companion writer identities, not long-lived sync
  peers, and must never block turning on summary sharing or appear as blockers. Blockers and
  the "every known non-forgotten device" rule consider only non-agent devices.
- In Settings → Devices (macOS/iOS/Android and e-ink), agent records render in an **Agents**
  subsection (or clearly badged rows) with label `<agent_name> (agent)`, platform, build
  version + short git hash, capabilities, device id (short), and a **Forget device** action
  that excludes them from the roster/gate locally without deleting their `client_states` row
  or history labels. Own host device stays non-forgettable as today.
- `mc3`-only validators do not need schema changes: agent records are valid Device Roster
  Records; older clients simply show them in the Devices list with raw capabilities text.

### 4.5 What is and is not attributable

- **Synced and visible on all devices**: which Agent Device ID (resolved to agent name) wrote
  each Note Operation, the operation timestamp (`updated_at`/`deleted_at`, shown in local
  time), the agent's CLI build version/git commit (from its Device Roster Record), the exact
  content of every version, and diffs between versions. User/app edits have no agent marker
  and keep the existing device attribution.
- **Local-only (journal)**: harness entry label, optional model/conversation labels supplied
  by the caller/env, change/undo chain ids, before/after content hashes, tool name. Not
  synced and not displayed on other devices.
- **Trust boundary**: the identity key authenticates that a record came from the user's
  account (relays/third parties cannot forge it). The Agent Name/Device ID are self-declared
  by local configuration; agent session/model labels are self-reported. A local process with
  write access to the DB can forge data, same as today. Clocks are device-supplied like
  existing `updated_at`; UI displays timezone explicitly. No server-side timestamp exists.

## 5. Read tooling additions

All existing read tools/CLI commands from `docs/NOTES_BRIDGE_SPEC.md` remain unchanged in
semantics, limits, snippet rules, error codes, and MCP transport. This spec adds
a `revision` field and a history tool.

### 5.1 Revision field

- `get_note` note object becomes (keys in this order):
  `id, revision, title, body, tags, created_at, created_at_iso, updated_at, updated_at_iso, body_chars, body_truncated`.
  `revision` = `notes.win_op_id` (the winning Note Operation id).
- Each summary in `search_notes` / `list_recent` becomes:
  `id, revision, title, tags, updated_at, updated_at_iso, snippet`.
- `revision` is the value callers pass as `expected_op_id` to write tools.

### 5.2 `get_note_history` (MCP tool + CLI `history`)

Available in both read and write servers (read-only; works for live and deleted notes because
it reads the operation log, not the projection).

Input schema: `{"type":"object","properties":{"id":{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},"limit":{"type":"integer","minimum":1,"maximum":100,"default":20},"offset":{"type":"integer","minimum":0,"maximum":100000,"default":0},"include_body":{"type":"boolean","default":false}},"required":["id"],"additionalProperties":false}`
CLI: `history --id <uuid> [--limit N] [--offset N] [--include-body]`.

Behavior:
- Read all `ops` rows for `id` (any device, puts and deletes, including superseded ops),
  parse `op_json`, compute total-order key `(ts, rank, device, op_id)` descending = newest
  first. Current projection row (`notes`, including `deleted`) supplies `deleted` and
  `is_current`.
- Action per operation: the chronologically first `put` (lowest total-order key) is
  `created`; later `put`s are `edited`; `delete` is `deleted`.
- `actor` for each op: `{"device_id":"<op.device>","device_type":"this-device|agent|device|unknown","device_label":"mcode (agent)","agent_name":"mcode"|"null","agent_device_id":"<op.device>"}` per §4.3 label resolution (registry/roster read from local DB; if DB has no roster entry for an agent, fallback `unknown`/short id).
- Response envelope keys in order:

```json
{"note_id":"0b6f...","deleted":false,"total":3,"offset":0,"limit":20,"returned":3,"truncated":false,"revisions":[{"op_id":"9f2c...","op_kind":"put","revision":true,"timestamp":1767225600000,"timestamp_iso":"2027-01-01T00:00:00.000Z","action":"edited","is_current":true,"superseded":false,"actor":{"device_id":"8b0f...","device_type":"agent","device_label":"mcode (agent)","agent_name":"mcode","agent_device_id":"8b0f..."},"title":"Note","tags":["todo"],"body_preview":"...","body_chars":123}]}
```

- `revision` in each entry is a boolean (`is_current` mirror) — include both keys for clarity;
  `superseded = !is_current` (a delete op can be current while a later/resurrect op was
  superseded; winner is always exactly one).
- `put` entries include `title`, `tags`, `body_preview` (flattened prefix ≤200 chars + `…` per
  existing snippet-prefix rule), `body_chars`. `delete` entries have `title:null`, `tags:[]`,
  `body_preview:""`, `body_chars:0`. When `include_body:true`, put entries add `body` and
  `body_truncated` using the read body cap (`MDC_MAX_BODY_CHARS`, default 200000).
- Missing note id with no ops → `note_not_found`; malformed id → `invalid_arguments`.

## 6. Write modes, throttles, and scope controls

### 6.1 Modes (`MDC_WRITE_MODE`)

| Mode | Tools exposed (beyond read tools + history) | Use case |
|---|---|---|
| `off` (default) | none; `tools/list` contains only read tools | Read-only server and default config |
| `append` | `create_note`, `append_note`, `restore_note`, `undo_change` | Safe additive/agent capture workflows |
| `full` | all append-mode tools plus `preview_update`, `apply_update`, `preview_delete`, `apply_delete`, `resurrect_note` | Explicit opt-in full editing incl. delete/resurrect |

- Invalid `MDC_WRITE_MODE` → server refuses write tools (`invalid_arguments`/`write_disabled`).
  Write tools are only listed when mode ≠ `off` AND required env is present; if config is
  broken (missing profile/writer), tools are still listed but calls return the relevant error
  (`agent_not_registered`, `writer_unavailable`) so the harness can report it.
- The read-only MCP entry has no `MDC_WRITE_MODE`/write env and therefore exposes no write
  tools. Recommended harness setup registers two entries (read + write) as in §11.

### 6.2 Scope allowlists

- `MDC_WRITE_TAG=<tag>`: if set, every target note must currently contain that exact tag
  (case-sensitive match against stored tag strings) for `append`, `update`, `restore`,
  `delete`, `resurrect`, and `undo` (the check applies to the operation target; undo of
  delete/resurrect checks the historical note's tags for resurrect and current note for
  delete). `create_note` must include the tag in `tags`. Otherwise `write_scope_denied`.
- `MDC_WRITE_NOTE_IDS=<uuid>,<uuid>,…`: if set, only listed notes may be targeted; create is
  rejected with `write_scope_denied`. `undo_change` is allowed only if the token's note id is
  listed. `resurrect_note`/`restore_note` must target listed ids.
- Both may be combined (AND). These are host configuration, not tool arguments; tool args
  cannot change scope or DB path.

### 6.3 Size and validation limits

- `title`: string, ≤ 4096 Unicode code points (empty allowed).
- `body`: string, UTF-8 byte length ≤ `MDC_MAX_WRITE_BODY_BYTES` (default `1048576` = 1 MiB,
  range 1024..4194304).
- `tags`: array of strings, ≤ 64 entries, each non-empty, ≤ 128 code points, no exact
  duplicates (order preserved).
- `append_note.text`: non-empty string; appended result must satisfy body limit.
- All ids: lowercase UUID regex for notes; `expected_op_id`/`version_op_id` match
  `^[0-9a-f]{16,64}$`. Every object rejects unknown keys (`invalid_arguments`).
- No-op detection: update/append/restore that produce title+body+tags identical to the
  current live note → `no_change` (no op, no outbox entry).

## 7. Safe write semantics

### 7.1 Revision and compare-and-swap

- Mutations that edit an existing note require `expected_op_id` = the current revision from
  `get_note`/summary/history. The Writer verifies inside the mutation transaction that the
  note exists and is live (`deleted=0`) and `notes.win_op_id == expected_op_id`. If not:
  `conflict` with `details:{"current_revision":"<op_id>","deleted":false,"updated_at":<ms>}`
  (or `note_not_found` if no row at all). No automatic retry, no overwrite.
- `create_note` requires no expected revision (new UUID note id generated by the Writer).
- `delete`/`resurrect` use the same CAS against `win_op_id` (for delete: live note winner;
  for resurrect: deleted projection winner, i.e. the delete op id).
- If the note changed between any read/preview and apply, CAS fails with `conflict`; the
  caller must re-read and re-preview.

### 7.2 Target content resolution (bridge prepares, Writer validates/applies)

The Python bridge reads the current note via read-only SQLite, validates arguments, computes
complete resulting fields, and sends them to the Writer. The Writer never merges fields; it
applies the supplied content only after CAS proves the base revision still matches.

- `append`: resulting body = existing body + separator + text, where separator is `""` if
  existing body is empty; `"\n"` if existing body ends with `"\n"`; `"\n\n"` if existing body
  ends with `"\n\n"` (same as ends with `"\n"`? use explicit rule: if existing body ends with
  `"\n\n"` → `""`; else if ends with `"\n"` → `"\n"`; else → `"\n\n"`); appended text is
  concatenated verbatim after the separator. Title/tags unchanged. Resulting body must pass
  size limits.
- `update`: omitted fields (`title`, `body`, `tags`) retain current values; supplied fields
  replace wholesale. At least one field present.
- `restore`: snapshot title/body/tags from the historical `put` op `version_op_id`; resulting
  content must differ from current (`no_change` otherwise); note must be live (`note_deleted`
  if deleted; use `resurrect_note` instead).
- `resurrect`: target must be deleted (`not_deleted` if live); `version_op_id` must be a
  `put` op in `ops` for this note; expected_op_id must equal the deleted projection's
  `win_op_id` (the delete op). Writer verifies the source op exists and its title/body/tags
  hash-match the supplied content, then writes a new `put` with `created_at` from the source
  op and `updated_at = ts`.
- `delete`: write `delete` op with `deleted_at = ts`.

### 7.3 Undo tokens and reversal rules

Undo token format: `mdu1.` + base64url (no padding, UTF-8) of compact JSON in fixed field
order:

```json
{"v":1,"note_id":"<uuid>","change_id":"<uuid>","action":"create|append|update|restore|delete|resurrect","before_op_id":"<op-id>|null","after_op_id":"<op-id>","source_op_id":"<op-id>|null"}
```

- `after_op_id` = the op id created by the change (current revision after the change).
- `before_op_id` = the previous winning `put` op id (for create: `null`; for delete: the last
  live put op id; for resurrect: the delete op id being reversed; for undo-generated changes:
  see below). `source_op_id` = historical version used for restore/resurrect (`null`
  otherwise). Token max length 2048; parse failures/malformed fields/unknown action →
  `undo_invalid`.
- `undo_change(undo_token)` re-reads current state and requires the token target state to
  still be current, otherwise `undo_conflict` with current revision info:

| Token `action` | Required current state | Undo action (new op by acting agent) | New token returned |
|---|---|---|---|
| `create` | live, `win_op_id == after_op_id` | `delete` tombstone of this note (CAS expected=after_op_id) | action `delete`, before=after_op_id (created put), after=new delete op id, source=null |
| `append` / `update` | live, `win_op_id == after_op_id` | `put` restoring snapshot from `before_op_id` (CAS expected=after_op_id) | action `restore`, before=after_op_id, after=new put op id, source=before_op_id |
| `restore` | live, `win_op_id == after_op_id` | `put` restoring snapshot from `before_op_id` (the content before that restore) | action `restore`, before=after_op_id, after=new put op id, source=before_op_id |
| `delete` | deleted=1, `win_op_id == after_op_id` | `put` resurrecting snapshot from `before_op_id` (CAS expected=after_op_id) | action `resurrect`, before=after_op_id (delete op), after=new put op id, source=before_op_id |
| `resurrect` | live, `win_op_id == after_op_id` | `delete` tombstone (CAS expected=after_op_id) | action `delete`, before=after_op_id, after=new delete op id, source=null |

- Undo-generated changes are ordinary operations attributed to the **acting agent's**
  Agent Device ID; they are appended to history and sync normally. They are reversible again
  using the returned token (e.g. undo a restore restores the restored-to content back).
- `before_op_id`/`source_op_id` must exist in `ops` for the same note as `put` ops (except
  `resurrect` token's before_op_id is the delete op id); otherwise `undo_invalid`.
- The undo token is a bearer handle, not a secret; the local DB already holds all content.
  Journal/tool logs may store change_ids but not necessarily full tokens.

### 7.4 Preview tokens and diff

For overwriting edits (`update`, `delete`), a two-step flow is mandatory:

1. `preview_update` / `preview_delete` reads current note, validates `expected_op_id`
   (returns `conflict` if already stale), computes complete resulting content and diff, and
   returns `change_token`. No DB write occurs.
2. `apply_update` / `apply_delete` requires `change_token`, same `id`/`expected_op_id`, and
   the same field arguments as preview. Bridge recomputes the canonical token from the
   supplied fields + base state and compares; mismatch → `change_token_mismatch`. Then the
   Writer performs CAS and writes. If the note changed in between, CAS returns `conflict`
   even if token matches.

Change token algorithm: `mdt1.` + lowercase hex SHA-256 of compact UTF-8 JSON:

- update: `{"v":1,"kind":"update","note_id":"<uuid>","expected_op_id":"<op-id>","title":"<resulting full title>","body":"<resulting full body>","tags":["<resulting full tags>"]}`
- delete: `{"v":1,"kind":"delete","note_id":"<uuid>","expected_op_id":"<op-id>"}`

Diff object (returned by preview and success responses; deterministic):

```json
{"title":{"before":"Old","after":"New"},"tags":{"before":["a"],"after":["a","todo"]},"body":{"unified":"--- before\n+++ after\n@@ -1,2 +1,3 @@\n...","truncated":false,"added_lines":1,"removed_lines":0,"before_chars":120,"after_chars":150}}
```

- Body diff: line-based unified diff (`difflib.unified_diff` with 3 context lines, `lineterm=""`,
  lineterminator joined with `\n`), capped at 64 KiB UTF-8 (`truncated:true` if capped;
  counts reflect full diff line counts). Title/tags shown as before/after values; unchanged
  fields have identical before/after and empty unified if body unchanged.
- For create, before fields are `""`, `[]`, `""`; for delete, after fields are `""`, `[]`,
  `""` (and `unified` shows removal).

### 7.5 Atomic write and failure behavior

- The Writer validates request, performs all of the following in one `BEGIN IMMEDIATE`
  SQLite transaction: CAS/predicate check; compute new op; build rumor/seal/wrap with the
  existing identity; insert op + recompute note projection (existing
  `storeLocalOperation`-equivalent); insert outbox wrap; mark wrap processed; and on first
  write or stale agent record, upsert+queue the Agent Device Roster Record.
- Any failure rolls back the entire transaction; no op, no projection change, no outbox, no
  agent record. The bridge journals only after a successful response.
- Bridge journal append happens after the DB commit; if journaling fails, the change is
  still committed and the response sets `"journaled":false` plus a one-line warning to
  stderr (never roll back a committed note edit). `journal_unavailable` is returned only by
  commands that require the journal (none in v1; tokens are self-contained).
- No network/sync runs during writes. The app's explicit Sync later publishes pending wraps
  (both Note Operation and Device Roster Record wraps). Offline works identically.

## 8. MCP tool catalog

Transport/handshake/JSON-RPC behavior matches `docs/NOTES_BRIDGE_SPEC.md` §7: newline-delimited
UTF-8 JSON-RPC 2.0 over stdio, server name `markdown-city-notes`, version `1.0.0`, protocol
versions `["2025-06-18","2025-03-26","2024-11-05"]`, tools/call content text = compact
JSON envelope, tool/domain errors as `isError:true` with `{"error":{"code","message","details"?}}`,
unknown tool → JSON-RPC `-32602`, read tools annotated read-only. Write tools annotations:
`readOnlyHint:false`, `openWorldHint:false`, `idempotentHint:false`; `destructiveHint:true`
for `preview_delete`? preview is read-only — set `readOnlyHint:true`, `destructiveHint:false`;
`apply_delete`/`preview_delete` naming: `preview_delete` is read-only and annotates
readOnlyHint true; `apply_delete` destructiveHint true; `apply_update` destructiveHint true;
`create_note`/`append_note`/`restore_note`/`resurrect_note`/`undo_change` destructiveHint false
(they modify but do not erase; undo/restore are reversible) — all write tools readOnlyHint
false.

Input schemas: all `type:"object"`, `additionalProperties:false`. Field validation per §6.3;
common id patterns as in read spec (`^[0-9a-f]{8}-...` lowercase UUID; op id
`^[0-9a-f]{16,64}$`).

### 8.1 Read tools (always present)

- `search_notes`, `get_note`, `list_recent`, `list_tags`, `notes_status` — existing schemas and
  semantics, with `revision` added per §5.1.
- `get_note_history` — schema per §5.2.

### 8.2 Write tools — append mode

| Tool | Input schema (properties; required) | Result (JSON text; success) |
|---|---|---|
| `create_note` | `title` string ≤4096 (optional, default ""), `body` string ≤ write max (optional, default ""), `tags` string[] (optional, default []) — required: [] | `ChangeResponse` with `note` (get_note shape), `action:"create"` |
| `append_note` | `id` uuid, `expected_op_id` op-id, `text` string non-empty — required: all | `ChangeResponse` with `action:"append"`, `diff` |
| `restore_note` | `id` uuid, `version_op_id` op-id, `expected_op_id` op-id — required: all | `ChangeResponse` with `action:"restore"`, `diff` |
| `undo_change` | `undo_token` string ≤2048 — required: all | `ChangeResponse` (`note` or `deleted` form) with `action:"undo"`, `undo_of_change_id` |

### 8.3 Write tools — full mode adds

| Tool | Input schema | Result |
|---|---|---|
| `preview_update` | `id` uuid, `expected_op_id` op-id, optional `title` string ≤4096, optional `body` string ≤ write max, optional `tags` string[]; at least one of title/body/tags — required: `id`,`expected_op_id` | `PreviewResponse` (§8.4), read-only |
| `apply_update` | `change_token` string ≤128, `id` uuid, `expected_op_id` op-id, optional `title`/`body`/`tags` (same constraints; same fields as preview) — required: `change_token`,`id`,`expected_op_id` | `ChangeResponse` with `action:"update"`, `diff` |
| `preview_delete` | `id` uuid, `expected_op_id` op-id — required: both | `DeletePreviewResponse` (§8.4), read-only |
| `apply_delete` | `change_token` string ≤128, `id` uuid, `expected_op_id` op-id — required: all | `ChangeResponse` delete form, `action:"delete"` |
| `resurrect_note` | `id` uuid, `version_op_id` op-id, `expected_op_id` op-id (deleted revision / delete op id) — required: all | `ChangeResponse` with `action:"resurrect"`, `diff` |

### 8.4 Response envelopes (key order exact)

`ChangeResponse` (put-producing actions: create, append, update, restore, resurrect,
undo-of-put):

```json
{"change_id":"<uuid>","action":"create|append|update|restore|resurrect|undo","kind":"put","revision":"<new op id>","previous_revision":"<op id|null>","note":{"id":"...","revision":"...","title":"...","body":"...","tags":[],"created_at":0,"created_at_iso":"...","updated_at":0,"updated_at_iso":"...","body_chars":0,"body_truncated":false},"diff":{...},"undo_token":"mdu1...","undo_of_change_id":null,"journaled":true}
```

`ChangeResponse` (delete-producing: apply_delete, undo-of-create, undo-of-resurrect):

```json
{"change_id":"<uuid>","action":"delete|undo","kind":"delete","deleted":true,"id":"<note uuid>","revision":"<delete op id>","previous_revision":"<prior op id>","diff":{...},"undo_token":"mdu1...","undo_of_change_id":null,"journaled":true}
```

- `previous_revision` = op id that was the winner before this change (null for create).
- `undo_of_change_id` set for `undo_change` responses only (the change id from the token);
  otherwise `null` always present.
- `diff` always present (may show no title/tags/body changes for delete? For delete diff
  after=empty; for create before=empty).

`PreviewResponse` (preview_update):

```json
{"change_token":"mdt1...","id":"<uuid>","base_revision":"<op id>","expected_op_id":"<same>","title":{"before":"...","after":"..."},"tags":{"before":[],"after":[]},"body":{"unified":"...","truncated":false,"added_lines":0,"removed_lines":0,"before_chars":0,"after_chars":0},"before_hash":"sha256:...","after_hash":"sha256:..."}
```

`DeletePreviewResponse`: `{"change_token":"mdt1...","id":"<uuid>","base_revision":"<op id>","expected_op_id":"<same>","before":{"title":"...","tags":[],"body_chars":0,"body_preview":"..."}}`.

`before_hash`/`after_hash` = `sha256:` + hex of compact JSON array `[title,body,tags]` UTF-8.

## 9. CLI surface

Global options before subcommand: `--db PATH`, `--pretty`, `--tooling-dir PATH` (default env
`MDC_TOOLING_DIR`/standard path), `--writer PATH` (write commands only; default
`MDC_WRITER_PATH`), `--agent-profile NAME` (default `MDC_AGENT_PROFILE`). All commands emit one
compact JSON document + newline to stdout on success; `--pretty` indents 2 spaces; errors emit
one `{"error":{"code","message","details"?}}` to stderr. Exit codes: `0` success, `2`
usage/`invalid_arguments` (CLI argument shape/validation), `3` concurrency conflicts
(`conflict`, `undo_conflict`, `change_token_mismatch`? `change_token_mismatch` is 1; define:
3 only for `conflict` and `undo_conflict`), `1` all other domain errors (including
`write_disabled`, `no_change`, `note_not_found`, `note_deleted`, `not_deleted`, `undo_invalid`,
`agent_not_registered`, `write_scope_denied`, `writer_unavailable`, `writer_failed`,
`writer_timeout`, `db_*`, `journal_unavailable`). MCP always returns tool errors
(`isError:true`) with the same error JSON; MCP never uses process exit codes for domain errors.

Read/agent commands:

- `search --query Q [--tag T] [--limit N] [--offset N]`
- `get --id ID`
- `recent [--tag T] [--limit N] [--offset N]`
- `tags`, `status`
- `history --id ID [--limit N] [--offset N] [--include-body]`
- `agent init --name SLUG [--display-name LABEL]`
- `agent list`, `agent show --name SLUG`

Write commands (all require write mode/profile/writer validation):

| Command | Flags (in addition to global write context) | Notes |
|---|---|---|
| `create` | `[--title TEXT] [--body TEXT | --body-file PATH] [--tags a,b | --tags-json JSON]` | `--body-file -` reads stdin options JSON? Simpler: `--body-file PATH`; `-` reads entire stdin as body. |
| `append` | `--id ID --expected-op-id OPID (--text TEXT | --text-file PATH)` | `--text-file -` reads stdin. |
| `preview-update` | `--id ID --expected-op-id OPID [--title TEXT] [--body TEXT|--body-file P] [--tags a,b|--tags-json JSON]` | prints PreviewResponse |
| `apply-update` | `--change-token TOKEN --id ID --expected-op-id OPID` + same field flags as preview | must match preview fields |
| `restore` | `--id ID --version-op-id OPID --expected-op-id OPID` | |
| `undo` | `--undo-token TOKEN` | |
| `preview-delete` | `--id ID --expected-op-id OPID` | full mode |
| `apply-delete` | `--change-token TOKEN --id ID --expected-op-id OPID` | full mode |
| `resurrect` | `--id ID --version-op-id OPID --expected-op-id OPID` | full mode |
| `mcp` | no extra flags | read tools per env; write tools when `MDC_WRITE_MODE` ≠ off |

CLI write commands enforce the same `MDC_WRITE_MODE` (default off; `append` commands require
append or full; update/delete/resurrect require full), scope allowlists, agent profile,
writer validation, limits, CAS, undo semantics, and journal as MCP tools; identical JSON
response envelopes (without MCP text wrapper). `--tags` splits on commas and trims (comma
inside tag requires `--tags-json`); `--tags-json` must be a JSON array of strings.

## 10. Swift Writer protocol

Invocation: argv `[writer_path, "--cli", "agent-write", "--db", db_path]` (no shell); the
bridge writes exactly one compact JSON request line to stdin, closes stdin, reads one compact
JSON response line from stdout (ignore stderr unless debugging). Writer exits 0 whenever it
emitted a response (including error responses); nonzero/no response → `writer_failed`.

### 10.1 Request

Common keys (fixed order): `v` (`1`), `request_id` (uuid), `action`, `agent_device_id`
(uuid v4), `agent_name` (slug), `change_id` (uuid), `note_id` (uuid or null for create),
`expected_op_id` (op-id or null), `source_op_id` (op-id or null), `content`
(`{"title","body","tags"}` or null).

| `action` | Required fields | Behavior |
|---|---|---|
| `create` | `content`; `note_id`/`expected_op_id` null | Generates new note UUID; writes `put`; `created_at=updated_at=ts`. |
| `append` / `update` / `restore` | `note_id`, `expected_op_id`, `content` | CAS live note (winner == expected, deleted=0), preserves existing `created_at`, writes `put`; `source_op_id` informational/journal mapping only (bridge ensures content source). |
| `delete` | `note_id`, `expected_op_id`; `content` null | CAS live note, writes `delete` with `deleted_at=ts`. |
| `resurrect` | `note_id`, `expected_op_id`, `source_op_id`, `content` | Requires projection `deleted=1` and `win_op_id==expected_op_id`; source op must exist in `ops` for note as `put` with matching title/body/tags hash; writes `put` with `created_at` from source op, `updated_at=ts`. |
| `ensure_agent_state` | `agent_device_id`, `agent_name`; optional `force` boolean in content? use `source_op_id` null, `note_id` null, `content` null; add `force` top-level? Add common optional key `force` (bool, default false) for this action. | Upserts/queues Device Roster Record for the Agent Device ID (§4.3). |
| `probe` | none of the above besides `v`,`request_id`,`agent_device_id` optional | Returns protocol version + build metadata; no DB write. |

The Writer re-validates `agent_device_id` and slug rules, content limits, UUID/op-id formats,
and canonical JSON; invalid → `invalid_arguments`.

### 10.2 Response

Success: `{"ok":true,"request_id":"...","result":{...}}` where result keys vary:
- mutation (`create/append/update/restore/delete/resurrect`):
  `{"note_id":"uuid","op_id":"hex","op_kind":"put|delete","previous_revision":"opid|null","created_at":ms,"updated_at":ms,"deleted":bool,"note":{...projection note or null for delete},”agent_record_queued":bool}`
  `note` has the get_note shape (`revision` = new op_id; delete → `note` is null and `deleted:true`).
- `ensure_agent_state`: `{"agent_device_id":"uuid","seq":n,"queued":bool}`.
- `probe`: `{"protocol":1,"build":{"version_name":"...","version_code":n,"git_commit":"...","build_type":"release|debug"}}`.

Error: `{"ok":false,"request_id":"...","error":{"code":"...","message":"...","details":{...}?}}`
with codes `conflict` (details `{"current_revision","deleted","updated_at"}`),
`note_not_found`, `note_deleted`, `not_deleted`, `version_not_found`, `write_scope_denied`
(bridge normally checks scope), `invalid_arguments`, `agent_invalid`, `internal_error`.

### 10.3 Required core changes (Swift)

- `CLI.swift`: add `agent-write` command reading request JSON from stdin, invoking new
  `SyncEngine`/`SQLiteStore` methods, printing one JSON response; no other stdout output. Add
  build/probe metadata.
- `SQLiteStore.swift`: add `storeLocalOperationChecked(expectedOpId, ...)` performing CAS
  check + existing op/outbox/processed insert in one `BEGIN IMMEDIATE` transaction; add
  per-device setting helpers/`client_state_seq:<device-id>` migration; add atomic agent
  roster upsert + outbox insert helper; expose `frontierOps` for agent record.
- `SyncEngine.swift`: add `init(..., deviceIdOverride:)` or per-call writer methods that use
  explicit Agent Device ID without mutating the host `device_id` setting; add checked
  create/update/delete/resurrect methods, `ensureAgentState(deviceId:slug:force:)`, and
  `resurrectNote` (newer `put` over delete winner, preserving historical `created_at`).
- Keep all existing public app methods/identity/sync behavior unchanged; identity key loading
  reused; no new crypto.

## 11. Harness configuration

### 11.1 Setup steps

1. Register each agent profile once on the host:
   `python3 tools/notes-bridge/mdc.py agent init --name mcode`
   (repeat with distinct `--name` for `claude-code`, `codex`, …). Verify `agent list`.
2. Ensure a Writer binary with the `agent-write` command is built (after Swift changes,
   rebuild via `scripts/build-macos-app.sh` or `swift build`); set `MDC_WRITER_PATH`.
3. Register the read MCP server as today (`markdown-city-notes`). Register a separate write
   MCP server entry with write env; choose `append` for least privilege or `full` for
   overwrite/delete.
4. Sync in the app once after the first agent write so outbox (including the Agent Device
   Roster Record) publishes; other devices then resolve the agent label.

### 11.2 MiniMax Code (mcode) `~/.minimax/mcp.json` example

```json
{
  "mcpServers": {
    "markdown-city-notes": {
      "type": "stdio",
      "command": "python3",
      "args": ["/Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py", "mcp"],
      "enabled": true,
      "description": "Read-only access to local Markdown City notes (search, get, history, tags, status)."
    },
    "markdown-city-notes-write": {
      "type": "stdio",
      "command": "python3",
      "args": ["/Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py", "mcp"],
      "env": {
        "MDC_WRITE_MODE": "append",
        "MDC_AGENT_PROFILE": "mcode",
        "MDC_WRITER_PATH": "/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity"
      },
      "enabled": true,
      "description": "Safe, reversible agent edits to local Markdown City notes, attributed to mcode."
    }
  }
}
```

No credentials are stored in MCP config. The write server reads the identity only inside the
Swift Writer.

### 11.3 Other harnesses

- Claude Code: `claude mcp add --scope user markdown-city-notes-write -e MDC_WRITE_MODE=append -e MDC_AGENT_PROFILE=mcode -e MDC_WRITER_PATH=<writer> -- python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py mcp` (read server as today).
- Codex `~/.codex/config.toml`: `[mcp_servers.markdown-city-notes-write]` with command/args
  and `[mcp_servers.markdown-city-notes-write.env]` entries equivalent to the JSON above.
- Cursor/Windsurf/Zed: add `mcpServers` entries with `command`, `args`, `env`.
- Shell-only harness: set `MDC_WRITE_MODE`, `MDC_AGENT_PROFILE`, `MDC_WRITER_PATH` in the
  environment and invoke CLI subcommands; document the workflow in `AGENTS.md`:
  read `get`/`history` first, pass `revision` as `--expected-op-id`, preview overwrites,
  keep undo tokens, never edit while the user is editing the same note.

## 12. App UX and UI requirements

These apply to macOS (SwiftUI), iOS, Android standard, and Android e-ink screens; test tags
follow existing conventions (`history-version-<opId>`, new `history-actor-<opId>`,
`history-diff-toggle`, `history-deleted-toggle`; Android `testTag` equivalents).

### 12.1 History

- History includes **all Note Operations** for the note (puts and deletes, including
  superseded/losing versions), newest-first by total order, with current/superseded marker.
  Extend the current history model (which only lists `put` ops) to include delete ops and to
  be reachable for deleted notes (e.g. a Trash/Deleted notes view or `history --id` from CLI).
- Each row displays: resolved actor (`This device`, `<agent_name> (agent)`, roster device
  label, or short id), action badge (`Created` / `Edited` / `Deleted`), and timestamp in
  local timezone (date for older, time for today, with timezone/offset in details). Agent
  rows also show agent build version/short git hash in details from its Device Roster Record.
- Selecting a revision previews its content; a **Diff** toggle compares it with the
  immediately preceding revision (by total order): title/tags before/after and unified
  markdown body diff (same algorithm/cap as tool diff; truncate at 64 KiB with indicator).
- Restore button remains available for puts on live notes; labels restored result as a new
  edit. Deleted notes expose Restore/Resurrect when the new core method is available.
- E-ink: one-line compact rows (`<actor> · <action> · <time>`), paginated details/diff as
  existing e-ink history pattern.

### 12.2 Devices / Agents roster and gate

- Agent Device Roster Records appear in an Agents subsection/section with label
  `<agent_name> (agent)`, build info, capabilities, short device id, and Forget/Disable
  action; excluded from the Note Summary Sidecar readiness gate (§4.4).
- Human devices keep existing display and gate behavior.

### 12.3 Concurrency with the open GUI

- CAS protects against committed changes only. v1 requirement: document that agents should
  not edit a note currently open with unsaved changes in the GUI; the GUI draft save should
  in Phase 4 adopt the same checked-put API (remember base revision, show conflict/reload/diff
  on mismatch) and refresh when the DB changes; optional advisory edit lock while dirty.

## 13. Local journal and files

- `<tooling-dir>/writes.jsonl` lines (compact JSON, fixed keys):
  `{"v":1,"change_id":"uuid","timestamp":ms,"profile":"mcode","agent_device_id":"uuid","harness":"<env MDC_HARNESS or profile>","tool":"append_note","action":"create|append|update|restore|undo|delete|resurrect","note_id":"uuid","before_op_id":"...|null","after_op_id":"...","before_hash":"sha256:...|null","after_hash":"sha256:...|null","undo_of_change_id":"uuid|null","source_op_id":"opid|null"}`
- Append under exclusive `flock` on `<tooling-dir>/writes.lock`, `fsync`; rotate at 5 MiB
  keeping `writes.jsonl.1`..`writes.jsonl.5`; dir 0700, files 0600. No note bodies/titles or
  tokens stored; only ids and content hashes. Journal is best-effort after commit
  (`"journaled":false` on append failure).
- Optional env `MDC_HARNESS` and `MDC_AGENT_MODEL` are recorded only in the journal (harness
  field; model may be added as journal-only optional field `"model"` if set) — never synced.
- Agent registry atomic writes use temp file in same dir + `os.replace`, fsync file.

## 14. Compatibility, migration, and rollout

- **No wire changes**: Note Operations and Device Roster Records are existing formats; no new
  payload schema id, no new table, no SQLite schema version bump. Reads/writes work with
  existing peers; older app builds show the agent device's 8-char id and time in History and
  list it as a device.
- **Core additions**: checked local operation transaction, explicit device id in Writer,
  resurrect method, per-device client-state sequence key + migration from legacy
  `client_state_seq` (host device id), agent roster upsert/queue helper, gate exclusion for
  `agent` capability (all clients: Swift + Kotlin), UI labels/diff/history delete entries.
- **Read bridge compatibility**: existing v1 read server continues to work; adding `revision`
  fields is additive in JSON objects; existing tests updated. Write tools only appear with
  `MDC_WRITE_MODE`.
- **Rollout order**: (1) Swift core Writer + tests; (2) bridge registry/journal/write tools
  in append mode + read additions; (3) mcode write server registration; (4) app UI History
  attribution/diff, Agents roster, gate exclusion across macOS/iOS/Android; (5) full mode
  delete/resurrect opt-in; (6) GUI draft CAS/refresh.

## 15. Error codes

| Code | HTTP-like class / exit | Meaning |
|---|---|---|
| `invalid_arguments` | usage / CLI exit 2 | Missing/unknown/wrong-typed/out-of-range args; malformed id/token. |
| `db_not_found` | 1 | Configured DB file missing. |
| `db_unavailable` | 1 | Open/read/write lock/permission/corrupt error. |
| `db_schema_unsupported` | 1 | Required tables/columns missing. |
| `note_not_found` | 1 | No note/ops for id. |
| `note_deleted` | 1 | Target note is deleted; use resurrect_note. |
| `not_deleted` | 1 | Resurrect target is live. |
| `conflict` | CLI exit 3 | expected_op_id is stale (details current_revision, deleted, updated_at). |
| `undo_conflict` | CLI exit 3 | Undo token no longer matches current state. |
| `undo_invalid` | 1 | Token malformed/unknown action/referenced op missing. |
| `no_change` | 1 | Proposed content equals current live content. |
| `version_not_found` | 1 | `version_op_id` not found or not a restorable `put` for the note. |
| `change_token_mismatch` | 1 | Preview token does not match supplied fields/base. |
| `write_disabled` | 1 | Write mode off or tool not available in current mode. |
| `agent_not_registered` | 1 | Missing/unknown `MDC_AGENT_PROFILE`. |
| `agent_invalid` | 1 | Invalid Agent Device ID/name, or equals host device id. |
| `write_scope_denied` | 1 | Allowlist tag/note id restriction failed. |
| `body_too_large` | 1 | Content exceeds write size limit. |
| `writer_unavailable` | 1 | Writer path missing/unexecutable/no protocol. |
| `writer_failed` | 1 | Writer crashed/nonzero/invalid response. |
| `writer_timeout` | 1 | Writer exceeded timeout. |
| `journal_unavailable` | 1 | Journal required operation failed (not used for normal writes). |
| `internal_error` | 1 | Unexpected failure. |

MCP maps all of these to tool error results (`isError:true`, text = compact
`{"error":{"code","message","details"?}}`); unknown tool/params shape remain JSON-RPC
`-32602`. CLI exit mapping in §9.

## 16. Test plan

All tests use temporary DBs/fixtures/tooling dirs; none touch the live DB except a manual
smoke test. Use the fixture schema from `test_mdc.py` plus a built Writer binary for
integration tests; skip gracefully when the Writer binary is absent in unit-only runs.

### 16.1 Registry/identity

- `agent init` creates stable UUID v4, idempotent repeat returns same; slug validation;
  display name default; atomic registry write; permissions 0600/dir 0700; agent list/show.
- Writer rejects Agent Device ID equal to host device_id, invalid UUIDv4, invalid slug.
- Ensure Agent Device Roster Record: capabilities exactly sorted
  `["agent","agent-name-<slug>","agent-write-1","client-state-1","mc1","mc2"]`;
  canonical JSON validates against existing Device Roster vectors/rules; outbox wrap
  decrypts to valid record; per-device `client_state_seq:<device-id>` increments without
  touching host seq; legacy `client_state_seq` migration; repeated ensure is idempotent
  (no duplicate record/wrap unless build/caps changed/force).
- Gate computation excludes agent-capability devices; forgetting an agent removes roster
  row from gate but history label still resolves.

### 16.2 Read additions

- `revision` present/correct in get_note/summaries; history for live/deleted/superseded
  notes: ordering, actions, actor resolution for self/agent/device/unknown, preview lengths,
  include_body truncation, deleted envelope, missing note error, input validation.
- Existing read tests continue passing after added fields/key order updates.

### 16.3 Write semantics (Python + Writer integration)

- Append mode tools expose create/append/restore/undo only; full adds preview/apply update,
  preview/apply delete, resurrect; off exposes none; read server never exposes write tools.
- create: defaults, tag scope requirement, returned revision/undo token, op device = agent
  device id, created_at=updated_at; outbox wrap decrypts/ingests as valid Note Operation.
- append: separator rules for empty/one-newline/two-newline bodies; CAS conflict; body limit
  exceeded; `no_change` if impossible? (append non-empty always changes); scope denial.
- update: preview diff correctness (title/body/tags; body add/remove lines; 64 KiB cap);
  change token binding (field change/resend mismatch → `change_token_mismatch`); stale
  expected revision → preview `conflict`; apply race conflict; omitted fields preserved;
  no_change; tags/body/title limits; duplicate/empty tags rejected.
- restore: restore any prior put snapshot including superseded/losing version; deleted note →
  `note_deleted`; version not found/delete version → `version_not_found`; restore equals
  current → `no_change`; CAS conflict.
- delete(resurrect): preview token; apply writes delete projection; content still in ops;
  history shows deleted entry with actor/time; resurrect requires expected delete op id;
  wrong expected → conflict; live target → `not_deleted`; source hash mismatch rejected;
  resurrect writes live projection updated_at > delete ts; sync summary reports resurrected
  title on existing clients.
- undo matrix per §7.3 table for each action: stale token → `undo_conflict`; malformed/forged
  → `undo_invalid`; undo of create deletes; undo of update/append/restore restores previous
  content; undo of delete resurrects; undo of resurrect deletes; re-undo using returned
  token cycles deterministically; intervening edit makes token stale; every undo op is
  attributed to acting agent and appears in history/diff.
- Atomicity: simulated failure after op insert before outbox (transaction rollback leaves no
  op/outbox/projection change); writer error response has no change; journal failure after
  commit returns `journaled:false` but change persists; two concurrent writers on same note
  with same expected revision: exactly one succeeds, other `conflict`.
- MCP protocol tests: tool list per mode, annotations, error envelopes (`isError:true`),
  missing/unknown args, stdout purity, EOF; CLI flags/exit codes/pretty; env precedence.
- Scope/journal: `MDC_WRITE_TAG`, `MDC_WRITE_NOTE_IDS` enforcement across tools/undo;
  journal line schema, lock contention, rotation, no bodies stored, perms.

### 16.4 App/sync/UI

- Swift core unit tests for checked put/delete/resurrect, per-device seq migration, agent
  record canonical validation, frontier/gate exclusion, agent device id override not
  mutating host device id.
- Kotlin Android shared tests for the same wire records and gate exclusion; existing mc1
  operation vectors and Device Roster vectors unchanged.
- End-to-end local relay test: Writer creates/updates/deletes/resurrects with agent device
  ids for two agents; app Sync publishes outbox; macOS/iOS/Android ingest; projections
  converge; history on each platform resolves labels `mcode (agent)`/`claude-code (agent)`
  and timestamps; diff counts match; deleted note history reachable; gate remains open for
  summary sharing with agent devices present.
- UI tests (XCUITest / Compose instrumentation / e-ink): history rows show actor/action/time,
  diff toggle renders expected unified diff, superseded marker, Agents roster subsection,
  Forget agent label retention, accessibility ids/testTags.
- Live smoke: use a disposable test note or a temporary DB; verify undo restores bytes
  exactly (title/body/tags), DB files untouched by read tools, journal updated.

## 17. Acceptance criteria

1. Read server matches existing spec plus `revision` and `get_note_history`; all existing
   read tests pass.
2. Write server exposes only mode-appropriate tools; `off`/read-only exposes none; default
   config is read-only; write commands fail with structured errors when unconfigured.
3. Every accepted mutation is exactly one Note Operation with `device` = Agent Device ID,
   atomically stored with encrypted outbox wrap; CAS prevents stale overwrites; Writer
   verified as the only writer path; no raw SQL writes.
4. Update/delete require preview + change token; append/create/restore/undo use CAS; undo
   tokens implement the full reversal table; resurrect undoes deletes; no-op writes add no
   op; all limits/scope controls enforced.
5. Agent Device Roster Records are generated/queued with the agent capability convention,
   validated against existing Device Roster rules, excluded from the summary readiness gate,
   and resolved to `<agent_name> (agent)` labels; history shows agent name, action,
   timestamp (local timezone), superseded/current state, and exact diffs for every version
   including deletes and undo/restore edits.
6. Local journal records each change's metadata/hashes without bodies; registry/journal are
   local-only, mode 0600; write tooling never accesses the identity key outside the Writer
   and never syncs automatically.
7. Automated test suites (Python bridge/Writer integration, Swift, Kotlin, UI, local-relay
   E2E) pass; live smoke shows attribution and reversibility on a disposable note.
8. No wire-format changes to Note Operations or Device Roster Records; no DB schema
   version bump; older clients still sync and show raw device-id attribution.

## 18. Out of scope / future

- Synced richer provenance (model, conversation/session id, explicit undo/restore action
  labels) via a future separately versioned record type with a descriptive wire tag (e.g.
  `edit-attribution`), never by altering Note Operations.
- Global agent activity timeline across notes, batch multi-note transactions, per-agent
  signing keys/attestation, mobile/remote writers, auto-sync, and GUI edit-lock/refresh
  (phase 4 beyond the v1 tooling scope).

## Appendix A — Canonical operation examples (unchanged wire format)

Put operation written by agent device `8b0f2c1e-4a5b-4c6d-8e7f-9a0b1c2d3e4f`:

```json
{"v":1,"op":"put","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","title":"Groceries","body":"# List\n\n- milk","tags":["todo"],"created_at":1767225600000,"updated_at":1767225700000,"device":"8b0f2c1e-4a5b-4c6d-8e7f-9a0b1c2d3e4f","op_id":"9f2c1d3e4b5a69788796a5b4c3d2e1f0"}
```

Delete operation:

```json
{"v":1,"op":"delete","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","deleted_at":1767225800000,"device":"8b0f2c1e-4a5b-4c6d-8e7f-9a0b1c2d3e4f","op_id":"11223344556677889900aabbccddeeff"}
```

Operation field order/appendix values must match the normative sync spec; canonical rumor
wrapping/encryption is unchanged.
