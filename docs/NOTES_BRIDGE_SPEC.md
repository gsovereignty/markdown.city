# Markdown City Notes Bridge — Implementation Specification

Status: implementation-ready · Date: 2026-12-31 · Target tree: main worktree `/Volumes/SSD/git/markdown.city`

This document specifies a local, read-only bridge that exposes notes from the macOS Markdown
City app to coding-agent harnesses (MiniMax Code / mcode and any other MCP- or shell-capable
harness). The bridge reads the app's existing SQLite database directly, provides a compact
CLI, and runs as an MCP stdio server. It changes no app, sync, or database schema behavior.
The companion end-to-end read + safe reversible write tooling specification (per-agent
attribution, Writer protocol, preview/change tokens, undo tokens, harness setup) is
`docs/AGENT_TOOLING_SPEC.md`; this document is its read-only phase.

## 1. Goals and non-goals

### 1.1 Goals

- Let an agent search, list, and read the user's macOS notes on demand, with compact outputs
  that do not flood context with full note bodies.
- Work identically in any harness: MCP-stdio clients spawn the server; shell-only harnesses
  call the CLI.
- Always read fresh local state from the app's SQLite DB, including while the GUI is open
  (WAL mode), without writing, migrating, checkpointing, or locking out the app.
- Mirror the app's existing search and ordering semantics for the fields exposed.
- Zero third-party dependencies; single Python file using only the standard library.
- Keep note content local: no network calls, no telemetry, no access to identity or secrets,
  and no way for a tool argument to select an arbitrary database path.

### 1.2 Non-goals (v1)

- No writes: no create/update/delete/append, no sync trigger, no relay access, no `nsec`,
  settings, `ops` history, `outbox`, or client-state exposure.
- No HTTP server, daemon, socket, or background process.
- No iOS/Android support, no remote/network access, no multi-account selection.
- No FTS index, embeddings, Note Summary Sidecars, note history, or bulk markdown export.
- No automatic prompt/context injection; retrieval is on demand via tools or CLI.

Future work (see §11) may add sidecars/history, and separately gated writes.

## 2. Background facts (verified on 2026-12-31)

- Default DB path: `~/Library/Application Support/MarkdownCity/markdowncity.sqlite`
  (override in CLI only via `--db`). The macOS GUI and CLI use this path; the DB is WAL mode.
- Live DB: schema version `3`; tables `notes`, `ops`, `outbox`, `processed_events`, `settings`,
  `note_meta`, `client_states`. 113 live notes (`deleted=0`) among 128 rows, 159 ops,
  0 pending outbox, 0 sidecars.
- `notes` columns: `id TEXT PK, title TEXT, body TEXT, tags TEXT (JSON array string),
  created_at INTEGER, updated_at INTEGER, deleted INTEGER, win_ts INTEGER, win_rank INTEGER,
  win_device TEXT, win_op_id TEXT`. Timestamps are Unix ms.
- Existing CLI: `dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity --cli
  list|get|search ...` returns JSON, but `list`/`search` include full bodies: `list` is
  ~397 KB for the 113 notes (average body ~3.1 KB). Not suitable for agent context.
- The app can be open while the DB is read: a plain `sqlite3` read succeeded against the
  live WAL database with the GUI running.
- mcode supports local-process MCP servers (command/args/env) via its `mcp-manage` skill;
  most other harnesses support the same stdio MCP configuration.

## 3. Deliverables and file layout

| Path | Kind | Purpose |
|---|---|---|
| `tools/notes-bridge/mdc.py` | new executable (`#!/usr/bin/env python3`, chmod +x) | Single-file CLI + MCP stdio server. Python 3.9+ stdlib only (`sqlite3`, `json`, `sys`, `os`, `re`, `argparse`/manual args, `pathlib`, `urllib.parse`, `datetime`, `uuid`). |
| `tools/notes-bridge/test_mdc.py` | new | `unittest` suite (§9) runnable with `python3 -m unittest discover -s tools/notes-bridge -p 'test_*.py'`. |
| `docs/NOTES_BRIDGE_SPEC.md` | new | This specification. |
| `README.md` | edit (small) | Add a "Notes bridge" subsection under the CLI/macOS section: path, CLI examples, MCP command, link to this spec. |

Unchanged: all app targets (macOS/iOS/Android), `MarkdownCityCore`, sync code, DB schema,
existing `--cli` commands, `shared/vectors`. No new runtime dependencies, no SwiftPM
changes, no build-script changes.

## 4. Invocation and configuration

### 4.1 CLI form

    python3 tools/notes-bridge/mdc.py [--db PATH] [--pretty] <command> [options]
    python3 tools/notes-bridge/mdc.py [--db PATH] mcp

- `--db PATH` may appear before the subcommand only; expands `~`; must be absolute or relative
  to CWD. Precedence: `--db` > env `MDC_DB_PATH` > default DB path.
- `--pretty` pretty-prints JSON stdout (`indent=2`, `ensure_ascii=False`); default is compact
  JSON (`separators=(',', ':')`, UTF-8, `ensure_ascii=False`).
- On success every command prints exactly one JSON document to stdout plus a trailing `\n`,
  and exits `0`.
- Errors print exactly one JSON object `{"error":{"code":"...","message":"..."}}` to
  **stderr** and exit `1` for runtime/domain errors or `2` for CLI usage/argument errors.
  Nothing is printed to stdout on error.
- `mcp` never prints anything to stdout except protocol messages; diagnostics go to stderr
  only when `MDC_DEBUG=1` (metadata only, never note titles/bodies).

Subcommands and flags (flags are long-form, exact):

| Command | Flags | Maps to tool |
|---|---|---|
| `search` | `--query Q` (required), `--tag T`, `--limit N`, `--offset N` | `search_notes` |
| `get` | `--id ID` (required) | `get_note` |
| `recent` | `--tag T`, `--limit N`, `--offset N` | `list_recent` |
| `tags` | none | `list_tags` |
| `status` | none | `notes_status` |
| `mcp` | none (reads global `--db`) | MCP server (§7) |

CLI argument validation mirrors tool validation (§5.4): invalid values produce
`invalid_arguments` with exit `2`. Unknown command/flags are usage errors (exit `2`).

### 4.2 Environment variables

| Variable | Meaning |
|---|---|
| `MDC_DB_PATH` | Default DB override when `--db` absent. |
| `MDC_MAX_BODY_CHARS` | `get_note` body cap; integer in `[1000, 5000000]`; default `200000`. Invalid values fall back to default silently (or stderr note when `MDC_DEBUG=1`). |
| `MDC_DEBUG` | `1` enables stderr diagnostic lines (no note content). |

No other environment variables or config files are read.

## 5. Data access and semantics

### 5.1 Database resolution and read-only open

1. Resolve DB path per §4.1; store it once at process start. Tool arguments never include a
   DB path.
2. If the file does not exist, return `db_not_found` (never create it).
3. Open a fresh connection per operation (CLI command or MCP tool call):
   `sqlite3.connect("file:" + abs_path_uri_encoded + "?mode=ro", uri=True, timeout=2.0)`.
   Use `pathlib.Path(abs_path).as_uri() + "?mode=ro"` for correct percent-encoding of
   spaces, or equivalent `urllib.parse.quote` on an absolute path. Never open read-write;
   never fall back to read-write or `immutable=1`.
4. Immediately execute `PRAGMA query_only=ON;` (defense in depth). Do **not** set
   `journal_mode`, do not run migrations, do not checkpoint, do not `VACUUM`. Do not touch
   `-wal` or `-shm` files directly. `timeout=2.0` covers short WAL locks; SQLite returns
   `database is locked` after that.
5. Close the connection before responding. Connections do not persist across calls; this
   guarantees fresh reads of the app's edits and avoids holding locks.
6. Map failures:
   - missing file → `db_not_found`
   - `OperationalError` (locked, permission, unable to open, WAL/shm access, corrupt) →
     `db_unavailable` with a short reason
   - missing `notes` table or missing any required column (`id`, `title`, `body`, `tags`,
     `created_at`, `updated_at`, `deleted`) → `db_schema_unsupported`
   - everything else → `internal_error`

### 5.2 Note projection and parsing

- Query: `SELECT id, title, body, tags, created_at, updated_at FROM notes WHERE deleted = 0`.
  All filtering/searching/tie-ordering is done in Python over the returned rows so
  case-insensitive matching is fully Unicode-aware (SQLite `lower()` folds ASCII only).
- `tags` is parsed with `json.loads`; if parsing fails or the value is not a `list` or any
  element is not a `str`, treat tags as `[]` (mirrors the Swift fallback). Preserve original
  tag strings and order.
- `title`/`body` are returned verbatim except for snippet extraction and `get_note` body
  truncation (§5.6). Never rewrite markdown.
- Timestamps: `updated_at`/`created_at` integer ms plus RFC 3339 UTC strings formatted
  `YYYY-MM-DDTHH:MM:SS.mmmZ` (e.g. `2026-12-29T15:24:18.000Z`). Convert with
  `datetime.fromtimestamp(ms/1000, tz=timezone.utc)`. Timestamps `<= 0` still format
  deterministically from epoch (do not crash).
- Ordering for all list/search results: `updated_at DESC, id ASC` (UUID ASCII lexicographic).

### 5.3 Search and tag semantics

`search_notes(query, tag?, limit?, offset?)`:

1. Validate arguments (§5.4). `q = query.strip()`; `q` must be non-empty and ≤ 512 chars.
   `needle = q.lower()` using Python `str.lower()` (intent: match Swift `lowercased()`;
   locale-independent).
2. If `needle` starts with `#`, `tag_needle = needle[1:]`; else `tag_needle = needle`.
3. A note matches the query when:
   `title.lower().contains(needle)` OR `body.lower().contains(needle)` OR
   (`tag_needle != ""` AND any(`t.lower().contains(tag_needle)` for `t` in `tags`)).
   This mirrors `SQLiteStore.searchNotes`: a leading `#` matches tags by substring while
   title/body still match the full `#...` needle; without `#` the needle matches tags too.
4. Optional `tag` filter: strip whitespace, drop one leading `#` if present, lowercase;
   reject if empty or > 128 chars. Note matches when any stored tag equals it
   case-insensitively (exact equality, not substring). Combined with the query filter by AND.
5. `total` = number of matching live notes. Apply `[offset : offset + limit]` after sorting.

`list_recent(tag?, limit?, offset?)`: all live notes (optional exact tag filter per above),
ordered per §5.2, same envelope as search.

`list_tags()`: count exact stored tag strings across live notes, ignoring empty strings if any;
tags are not merged across case. Sort by `count DESC`, then `tag.lower() ASC`, then `tag ASC`
(UTF-8/code-point order). Return `total_tags` = number of distinct entries.

### 5.4 Limits and argument validation

- `limit`: integer, default `20`, min `1`, max `100`.
- `offset`: integer, default `0`, min `0`, max `100000`.
- Booleans are not accepted as integers (`true`/`false` are wrong JSON types). String
  numbers are rejected in MCP arguments. Repeated CLI flags: last value wins.
- MCP: unknown argument keys, missing required keys, wrong types, out-of-range values, and
  pattern failures return a tool error (`isError:true`, code `invalid_arguments`) whose
  message names the offending field without echoing the full value.
- CLI: the same violations map to `invalid_arguments` on stderr with exit `2`.
- `get_note.id`: required string matching
  `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`; otherwise
  `invalid_arguments`. A valid-but-missing or deleted note returns `note_not_found`.

### 5.5 Envelopes and summary shape

`search_notes` and `list_recent` both return:

    {"total":3,"offset":0,"limit":20,"returned":3,"truncated":false,"notes":[{"id":"<uuid>","title":"...","tags":["a"],"updated_at":1766700000000,"updated_at_iso":"2026-12-29T15:20:00.000Z","snippet":"..."}]}

- Keys in exactly this order, no extra keys.
- `total` = matching count before paging; `returned` = `len(notes)`;
  `truncated = (offset + returned) < total`.
- `snippet` per §5.6; bodies are never included in summaries.

`get_note(id)` returns:

    {"note":{"id":"<uuid>","title":"...","body":"...","tags":["a"],"created_at":1766700000000,"created_at_iso":"...","updated_at":1766700000000,"updated_at_iso":"...","body_chars":123,"body_truncated":false}}

- `body_chars` = original body length in Unicode code points; if the body exceeds
  `MDC_MAX_BODY_CHARS`, `body` is its first `MDC_MAX_BODY_CHARS` code points and
  `body_truncated` is `true`. No ellipsis is inserted into `body`.
- Missing or deleted note: `note_not_found` (the two cases are indistinguishable in output).

`list_tags()` returns:

    {"total_tags":2,"tags":[{"tag":"todo","count":4},{"tag":"ideas","count":1}]}

`notes_status()` returns:

    {"bridge_version":"1.0.0","db_path":"/Users/.../markdowncity.sqlite","read_only":true,"note_count":113,"newest_updated_at":1798690826135,"newest_updated_at_iso":"2026-12-29T...","schema_version":"3","generated_at":1798730000000,"generated_at_iso":"2026-12-31T..."}

- `newest_updated_at`/`_iso` are `null` when there are no live notes.
- `schema_version` is read with `SELECT value FROM settings WHERE key='schema_version'`
  (only if a `settings` table exists; otherwise `null`). It is informational only; the
  required check remains the `notes` column check (§5.1).
- `generated_at` = current time at response construction.

### 5.6 Snippet algorithm

`flatten(s) = re.sub(r"\\s+", " ", s).strip()` (collapses all whitespace runs to one space).

For `search_notes`:

1. `flat = flatten(body)`.
2. Find the first match of `needle` in `flat` using case-insensitive search
   (`re.search(re.escape(needle), flat, re.IGNORECASE)`); if `needle` starts with `#` and no
   match exists in the body, retry with `tag_needle`.
3. If matched at `[i, j)`: `start = max(0, i - 80)`, `end = min(len(flat), j + 120)`;
   `snippet = ("…" if start > 0 else "") + flat[start:end] + ("…" if end < len(flat) else "")`.
4. If no match (e.g. matched only on title/tags): `start = 0`, `end = min(len(flat), 200)`;
   same prefix/suffix ellipsis rule.
5. `…` is U+2026. Snippet length is bounded (~203 chars max plus ellipses). Empty body with
   blank flatten yields `""` for step 4 (not `"…"`).

For `list_recent`: step 4 only (prefix of up to 200 flattened chars, `"…"` if truncated).

### 5.7 Error codes

| Code | Meaning |
|---|---|
| `invalid_arguments` | Malformed/missing/out-of-range arguments. |
| `db_not_found` | Configured DB file does not exist. |
| `db_unavailable` | SQLite open/read failure (locked, permissions, WAL/shm, corrupt). |
| `db_schema_unsupported` | `notes` table or required column missing. |
| `note_not_found` | No live (non-deleted) note with that id. |
| `internal_error` | Unexpected failure. |

Messages are single-line, human-readable, and never include note content or secrets.

## 6. CLI behavior

- Command dispatch parses global flags, then subcommand and its flags. JSON on stdout is one
  envelope from §5.5. Exit codes: `0` success, `1` domain/runtime error, `2` usage/argument
  error. Errors go to stderr as one JSON object `{"error":{"code":...,"message":...}}`.
- `mcp` starts the stdio server (§7) and never returns until EOF.
- CLI and MCP share one implementation of validation, DB access, search/snippets, and
  envelopes; no duplicated query logic.

## 7. MCP stdio server

### 7.1 Transport and lifecycle

- Transport: MCP stdio. UTF-8 JSON-RPC 2.0, one message per line (`\n`-terminated), no
  `Content-Length` headers, no embedded newlines in a message. Read stdin line by line
  (`sys.stdin.buffer` decoded UTF-8 strictly), write compact JSON plus `\n` to stdout and
  flush after every message.
- Line size limit 4 MiB; larger line → `-32600` error (if parseable id is unavailable, id
  `null`). Blank lines ignored. Malformed JSON → error id `null`, code `-32700`, continue.
- Process requests sequentially; no threads needed. Tools are stateless. EOF on stdin → exit
  `0`. SIGTERM/SIGINT → exit `0`.
- Nothing except JSON-RPC messages may be written to stdout (no banners/logs). `MDC_DEBUG=1`
  logs to stderr only.
- The DB path comes only from `--db`/`MDC_DB_PATH`/default at startup; no MCP argument can
  change it.

### 7.2 JSON-RPC handling

- Server name `markdown-city-notes`, version `1.0.0` (`BRIDGE_VERSION`).
- Supported protocol versions: `["2025-06-18", "2025-03-26", "2024-11-05"]`. On `initialize`,
  echo the client's `protocolVersion` if in that list; otherwise reply `"2025-06-18"`.
- Result of `initialize` (fixed key order as shown):

      {"protocolVersion":"2025-06-18","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"markdown-city-notes","version":"1.0.0"},"instructions":"Read-only access to the user's local Markdown City notes on this Mac. Call search_notes first to find notes by keyword or tag, then get_note for the full markdown body. Notes reflect the last local state/sync; do not write or sync."}

- `notifications/initialized` (and any notification without `id`): accept silently, never
  reply. Unknown notifications: ignore.
- `ping` (request) → result `{}`.
- `tools/list` → `{"tools":[...]}` in fixed order: `search_notes`, `get_note`,
  `list_recent`, `list_tags`, `notes_status`.
- `tools/call` with params `{"name":"<tool>","arguments":{...}}`:
  - unknown tool name → JSON-RPC error `-32602` (`"unknown tool: <name>"`)
  - missing/non-object `arguments` → tool error `invalid_arguments`
  - argument validation/domain errors → **tool result** with `isError:true` and content text
    being the compact error object `{"error":{"code":...,"message":...}}`
  - success → tool result `{"content":[{"type":"text","text":"<compact JSON envelope from §5.5>"}],"isError":false}`
  - No `structuredContent` in v1.
- Unknown method (with `id`) → `-32601`; invalid JSON-RPC shape (not object, missing
  `method`/non-string method, missing `jsonrpc:"2.0"`) → `-32600`. JSON-RPC batch arrays are
  rejected with `-32600` (`"batch requests not supported"`). Error responses: `{"jsonrpc":"2.0","id":<id or null>,"error":{"code":<int>,"message":"<text>"}}`.
  Request `id` is echoed with its original JSON type (number or string).
- The server still answers `tools/list` and `tools/call` if a client skips `initialize`
  (lenient, useful for tests), and tolerates requests before `notifications/initialized`.

### 7.3 Tool catalog (exact names, descriptions, schemas)

All tools set `annotations`: `{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}`
and `additionalProperties:false` in `inputSchema`.

1. `search_notes` — description: "Search the user's local Markdown City notes (read-only).
   Returns compact summaries with snippets and ids; call get_note with an id for the full
   markdown. Matches title/body/tags case-insensitively; a query starting with '#' also
   matches tags by substring. Optional tag filter is an exact case-insensitive tag match."
   `inputSchema`:

       {"type":"object","properties":{"query":{"type":"string","minLength":1,"maxLength":512,"description":"Search text (leading # matches tags by substring)."},"tag":{"type":"string","minLength":1,"maxLength":128,"description":"Optional exact tag filter (case-insensitive, optional leading #)."},"limit":{"type":"integer","minimum":1,"maximum":100,"default":20},"offset":{"type":"integer","minimum":0,"maximum":100000,"default":0}},"required":["query"],"additionalProperties":false}

2. `get_note` — description: "Fetch one live Markdown City note by id, including its full
   markdown body and metadata (read-only). Large bodies may be truncated with
   body_truncated=true."
   `inputSchema`: `{"type":"object","properties":{"id":{"type":"string","minLength":36,"maxLength":36,"pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","description":"Note id from search_notes/list_recent."}},"required":["id"],"additionalProperties":false}`

3. `list_recent` — description: "List the most recently updated live Markdown City notes as
   compact summaries, newest first (read-only). Use search_notes to find content by keyword."
   `inputSchema`: `{"type":"object","properties":{"tag":{"type":"string","minLength":1,"maxLength":128},"limit":{"type":"integer","minimum":1,"maximum":100,"default":20},"offset":{"type":"integer","minimum":0,"maximum":100000,"default":0}},"required":[],"additionalProperties":false}`

4. `list_tags` — description: "List tags used by live Markdown City notes with note counts
   (read-only)."
   `inputSchema`: `{"type":"object","properties":{},"required":[],"additionalProperties":false}`

5. `notes_status` — description: "Report the local Markdown City notes DB path, live note
   count, schema version, and newest note update time (read-only). Use to explain freshness
   given that cross-device sync is manual."
   `inputSchema`: `{"type":"object","properties":{},"required":[],"additionalProperties":false}`

## 8. Harness integration

### 8.1 MiniMax Code (mcode)

- Register a local-process MCP server in the active profile via the `mcp-manage` skill after
  explicit approval (state name, transport, command, enabled state, no credentials):
  - name: `markdown-city-notes`
  - transport: stdio (local command)
  - command: `python3`
  - args: `["/Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py", "mcp"]`
  - env: none required (optionally `MDC_DB_PATH` if a non-default DB is desired)
  - enabled: true
- Verification: list the configured server back; start a tool call path (`tools/list`
  includes all five tools) and call `notes_status` in a session. A successful config write
  alone is not connectivity evidence.
- Optional: a user-scope skill `markdown-city-notes` instructing: call `search_notes` before
  `get_note`, treat notes as read-only, cite note titles/ids, and never attempt writes.
  (Can be deferred; `instructions` in §7.2 already covers the basics.)

### 8.2 Other harnesses

- Claude Code: `claude mcp add --scope user markdown-city-notes -- python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py mcp`
  (or project `.mcp.json` with the same command/args).
- Codex CLI: `~/.codex/config.toml`
  `[mcp_servers.markdown-city-notes]` with `command = "python3"` and
  `args = ["/Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py", "mcp"]`.
- Cursor / Windsurf / Zed: standard `mcpServers` entry with the same command/args.
- Shell-only harness: add to `AGENTS.md` or a prompt snippet:
  "Local Markdown City notes (read-only): `python3 tools/notes-bridge/mdc.py search --query "<terms>" [--tag T] --limit 20`, then `get --id <id>`. Output is JSON; run from repo root or use the absolute script path."
- Paths are passed as argv array entries, never shell-interpolated; the script path is stable
  because it lives in the repo (`/Volumes/SSD/git/markdown.city` == `/Users/gareth/git/markdown.city`).

## 9. Test plan

All tests use temporary directories/fixture DBs; they never touch the live DB.

### 9.1 Fixture

Create a temp SQLite DB with the schema-3 `notes` and `settings` tables (required columns of
`notes` exactly as §2; `settings(key,value)` with `schema_version=3`). Cover: ASCII + Unicode
notes (`Über`, `CAFÉ`, `straße`, emoji), a `#todo` tag note, a long multi-paragraph body with
newlines/multiple spaces, an empty body, a `tags='[]'` note, a malformed-tags note, a
`deleted=1` note, and two notes with equal `updated_at` to test `id ASC` tie-break, plus one
note whose body contains `%`, `_`, `\` to prove no LIKE wildcard behavior. Also create a WAL
variant: fixture switched to `PRAGMA journal_mode=WAL`, a writer connection held open with
pending writes, and reads through `mdc.py` must succeed.

### 9.2 Required cases

| Area | Cases |
|---|---|
| CLI/args | Every command maps to expected JSON; `--db` and `MDC_DB_PATH` precedence; `~` expansion; `--pretty`; unknown command/flag exit 2; missing required flag exit 2; `get` invalid UUID → `invalid_arguments` exit 2. |
| Output | stdout is exactly one JSON doc + newline; errors go to stderr only with `{"error":{"code":...,"message":...}}`; key order matches §5.5. |
| Search | case-insensitive ASCII + Unicode; `#tag` substring; explicit `tag` exact case-insensitive; `%`/`_`/`\` literal; deleted excluded; ordering `updated_at DESC, id ASC`; `total`/`returned`/`truncated` paging with limit/offset; non-empty query validation; tag+query AND. |
| Snippets | match window with 80/120 context and U+2026 ellipses; tag/title-only match falls back to 200-char prefix; whitespace collapsed; empty body → `""`. |
| get_note | full body returned verbatim; metadata and ISO timestamps; deleted/missing → `note_not_found`; body > `MDC_MAX_BODY_CHARS` truncated with correct `body_chars`/`body_truncated`. |
| tags | counts only live notes; exact tag strings not case-merged; sorted by count desc then tag; `total_tags`. |
| status | counts, schema_version, null `newest_updated_at` on empty DB, `read_only:true`. |
| Errors | `db_not_found` (no file created), `db_schema_unsupported` (empty DB / missing column), `db_unavailable` (unreadable/corrupt), never crash. |
| Read-only | DB bytes + WAL not modified by reads (app closed fixture: hash DB before/after all commands); server process never writes; DB opened via `mode=ro` and `query_only=ON`. |
| MCP | Spawn subprocess with pipes: `initialize` negotiation (supported + unsupported version fallback); `notifications/initialized` silent; `ping`; `tools/list` exact names/schemas/annotations; `tools/call` success envelope text parses as JSON matching CLI output; tool argument errors `isError:true`; unknown tool `-32602`; unknown method `-32601`; malformed JSON `-32700`; batch array `-32600`; id type echoed; notifications get no response; blank lines ignored; EOF exits 0; stdout contains only JSON-RPC lines. |
| Parity | When the existing built CLI binary is present (`dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity` or `macos/.build/arm64-apple-macosx/debug/MarkdownCity`), run `--cli search --query X` on the fixture (full schema from `SQLiteStore.migrate()`; CLI may create identity in the temp DB) and assert the returned id order equals `mdc.py search --query X` for ASCII, Unicode, and `#tag` queries. Skip the test cleanly if no binary exists. |
| Live (manual/smoke) | With the GUI open and live DB: `status` shows 113 notes, `search --query todo --limit 5` returns compact JSON (< ~5 KB), `get --id <id>` returns the body; `sqlite3` check confirms DB untouched by bridge; run from mcode `notes_status` and one `search_notes`. |

Run: `python3 -m unittest discover -s tools/notes-bridge -p 'test_*.py' -v`. All tests must
pass without network access.

## 10. Acceptance criteria

1. `tools/notes-bridge/mdc.py` exists, is executable, imports only Python stdlib, and runs on
   the machine's `python3` (3.9+ syntax).
2. `search`, `get`, `recent`, `tags`, `status` produce the envelopes in §5.5 with the exact
   error codes/exit codes in §5.7/§6.
3. MCP server completes `initialize` + `tools/list` + `tools/call` for all five tools over
   stdio and passes the §9.2 MCP cases; its stdout is pure JSON-RPC.
4. Read-only against a live WAL DB while the macOS app is open; no migration/write/checkpoint;
   deleted notes never appear; no identity/secret/outbox data is reachable.
5. Automated tests pass; live smoke shows compact search output and correct note content.
6. mcode config (and optionally one other harness) is registered and verified by an actual
   `notes_status`/`search_notes` call in a session; README documents the commands and MCP
   wiring.
7. No changes to app targets, core, sync, schema, or existing CLI behavior.

## 11. Future extensions (explicitly out of scope for v1)

- Sidecar summaries/keywords in `get_note`/summaries when `note_meta` has a matching content
  hash and sharing is enabled; note history via `ops` (read-only).
- Gated writes (`append_to_note`, `create_note`) implemented only through the Swift
  `SyncEngine`/existing CLI so `ops`, history, and `outbox` stay consistent and syncable;
  separate opt-in env/flag; never raw SQL from the bridge. The full write-tooling design
  (Writer protocol, preview/change tokens, undo tokens, per-agent attribution, journal) is
  specified in `docs/AGENT_TOOLING_SPEC.md`.
- Optional `export --out DIR` markdown snapshot for grep-based harnesses with a
  `generated_at` manifest; never the source of truth.
- FTS5 acceleration if live note count grows large (must preserve §5.3 semantics).
- A published mcode skill with retrieval guidance and citation format.
