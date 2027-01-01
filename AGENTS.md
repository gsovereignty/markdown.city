# Agent notes workflow (Markdown City)

Markdown City exposes a local Markdown notes database to coding agents through a stdlib-only
Python bridge (`tools/notes-bridge/mdc.py`) and a Swift Writer (`MarkdownCity --cli agent-write --db <path>`).
The full contract is `docs/AGENT_TOOLING_SPEC.md`; read tooling basics are in `docs/NOTES_BRIDGE_SPEC.md`.

## Safety rules

- Read first. Use `get`, `recent`, `search`, or `history` and pass the returned `revision` as
  `--expected-op-id`. Every mutation is compare-and-swap on that revision.
- Never write raw SQLite. The Python bridge only reads the DB (`mode=ro` + `query_only=ON`);
  only the Swift Writer mutates it using the app's existing identity/crypto and sync outbox.
- Writes never sync automatically. The user's next explicit **Sync** in the app publishes queued
  outbox wraps (including the Agent Device Roster Record).
- Do not edit a note that is currently open with unsaved changes in the Markdown City app
  (draft CAS/refresh is phase 4 beyond v1).
- Keep undo tokens. Every accepted change returns an `undo_token`; `undo_change` / `undo`
  writes a new operation (never rewrites history).
- Preview before overwriting. Update and delete require the two-step
  `preview-update` → `apply-update` / `preview-delete` → `apply-delete` flow with the returned
  `change_token`; field changes invalidate the token.
- Descriptive names only in user/agent-facing text. Legacy wire ids (`mc1`, `mc2`, `mc3`)
  are protocol literals, not UI/documentation terminology.

## One-time setup

```bash
# Register an agent profile once per host (stable Agent Device ID).
python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py agent init --name mcode
python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py agent list
python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py agent show --name mcode

# Writer binary (rebuilt macOS app or `swift build` debug binary)
export MDC_WRITER_PATH=/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity
```

Harness MCP configuration registers two stdio entries: `markdown-city-notes` (read-only,
no write env) and `markdown-city-notes-write` (write env). For mcode the config lives at
`~/.minimax/mcp.json`; see §11.2 of the spec for the Claude Code, Codex, Cursor and other
harness equivalents.

## Shell workflow

```bash
export MDC="python3 /Volumes/SSD/git/markdown.city/tools/notes-bridge/mdc.py"
export MDC_WRITE_MODE=append   # or full for overwrite/delete/resurrect
export MDC_AGENT_PROFILE=mcode
export MDC_WRITER_PATH=/Volumes/SSD/git/markdown.city/dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity
# Optional scope allowlists:
# export MDC_WRITE_TAG=todo
# export MDC_WRITE_NOTE_IDS=<uuid>,<uuid>

# Read
$MDC status
$MDC recent --limit 5
$MDC search --query "project idea" --tag todo
$MDC get --id <note-uuid>          # use its "revision" as --expected-op-id
$MDC history --id <note-uuid> --limit 20

# Create (append mode)
$MDC create --title "Groceries" --body $'# List\n\n- milk' --tags todo

# Append (append mode) — append text verbatim after the separator
$MDC append --id <note-uuid> --expected-op-id <revision> --text "- eggs"

# Restore a prior put snapshot as a new edit (append mode)
$MDC restore --id <note-uuid> --version-op-id <put-op-id> --expected-op-id <revision>

# Undo any change using the returned undo_token (append mode)
$MDC undo --undo-token <mdu1-token>

# Overwrite (full mode): preview first, then apply the same fields + token
$MDC preview-update --id <note-uuid> --expected-op-id <revision> --title "New title" --body-file -
$MDC apply-update --change-token <mdt1-token> --id <note-uuid> --expected-op-id <revision> --title "New title" --body-file -

# Delete / resurrect (full mode)
$MDC preview-delete --id <note-uuid> --expected-op-id <revision>
$MDC apply-delete --change-token <mdt1-token> --id <note-uuid> --expected-op-id <revision>
$MDC resurrect --id <note-uuid> --version-op-id <put-op-id> --expected-op-id <delete-revision>
```

`--body-file -` / `--text-file -` read the entire body/text from stdin. Errors print
`{"error":{"code","message","details"?}}` to stderr. Exit codes: `0` success, `2` usage /
`invalid_arguments`, `3` `conflict` / `undo_conflict`, `1` other domain errors. MCP returns the
same errors as tool results (`isError:true`).

## MCP tools

- Read server (always read-only): `search_notes`, `get_note`, `list_recent`, `list_tags`,
  `notes_status`, `get_note_history`.
- Write server (`MDC_WRITE_MODE` = `off` default): `off` exposes no write tools; `append`
  adds `create_note`, `append_note`, `restore_note`, `undo_change`; `full` adds
  `preview_update`, `apply_update`, `preview_delete`, `apply_delete`, `resurrect_note`.
- Preview tools are read-only; `apply_update` and `apply_delete` are destructive hints.

## Attribution

Each agent profile writes with its own stable Agent Device ID and queues a Device Roster Record
with capabilities `["agent","agent-name-<slug>","agent-write-1","client-state-1","mc1","mc2"]`.
History in the macOS/iOS/Android apps resolves the actor to `<agent_name> (agent)`, shows action
badges, timestamps in local time, superseded/current markers, and a unified diff toggle.
Agent devices are excluded from the Note Summary Sidecar readiness gate and appear in the
Devices → Agents subsection with a Forget action (labels remain resolvable for history).

Local-only audit files live in `~/Library/Application Support/MarkdownCity/agent-tooling/`
(override with `MDC_TOOLING_DIR`): `agents.json` (profile → Agent Device ID) and
`writes.jsonl` (change metadata and content hashes only; never bodies, titles or tokens).

## Tests

```bash
python3 -m unittest discover -s tools/notes-bridge -p 'test_*.py'
cd macos && swift test
cd android && ./gradlew :app:testDebugUnitTest
```
