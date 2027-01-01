#!/usr/bin/env python3
"""Markdown City notes bridge: read-only CLI + MCP stdio server.

Specification: docs/NOTES_BRIDGE_SPEC.md
"""

import datetime
import json
import os
import re
import sqlite3
import sys
import time
from pathlib import Path

BRIDGE_VERSION = "1.0.0"
SERVER_NAME = "markdown-city-notes"
DEFAULT_DB_PATH = "~/Library/Application Support/MarkdownCity/markdowncity.sqlite"
DEFAULT_LIMIT = 20
MAX_LIMIT = 100
MAX_OFFSET = 100000
MAX_QUERY_LEN = 512
MAX_TAG_LEN = 128
DEFAULT_MAX_BODY_CHARS = 200000
MIN_MAX_BODY_CHARS = 1000
MAX_MAX_BODY_CHARS = 5000000

UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
REQUIRED_NOTE_COLUMNS = {
    "id",
    "title",
    "body",
    "tags",
    "created_at",
    "updated_at",
    "deleted",
}
PROTOCOL_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"]
MAX_LINE_BYTES = 4 * 1024 * 1024

INSTRUCTIONS = (
    "Read-only access to the user's local Markdown City notes on this Mac. "
    "Call search_notes first to find notes by keyword or tag, then get_note for the full "
    "markdown body. Notes reflect the last local state/sync; do not write or sync."
)


class BridgeError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message

    def to_obj(self):
        return {"error": {"code": self.code, "message": self.message}}


class _Reader:
    """Read-only SQLite reader for one operation."""

    def __init__(self, path):
        self.path = path
        if not os.path.isfile(path):
            raise BridgeError("db_not_found", "database not found: %s" % path)
        try:
            uri = Path(path).as_uri() + "?mode=ro"
        except ValueError as exc:
            raise BridgeError("db_unavailable", "invalid database path: %s" % exc)
        try:
            self.conn = sqlite3.connect(uri, uri=True, timeout=2.0)
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot open database: %s" % exc)
        try:
            self.conn.execute("PRAGMA query_only=ON;")
            cols = {row[1] for row in self.conn.execute("PRAGMA table_info(notes)").fetchall()}
            if not cols or not REQUIRED_NOTE_COLUMNS.issubset(cols):
                raise BridgeError(
                    "db_schema_unsupported",
                    "notes table or required columns missing",
                )
        except BridgeError:
            self.conn.close()
            raise
        except sqlite3.Error as exc:
            self.conn.close()
            raise BridgeError("db_unavailable", "cannot read database: %s" % exc)

    def close(self):
        try:
            self.conn.close()
        except sqlite3.Error:
            pass

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.close()
        return False

    def live_notes(self):
        try:
            rows = self.conn.execute(
                "SELECT id,title,body,tags,created_at,updated_at FROM notes WHERE deleted=0"
            ).fetchall()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read notes: %s" % exc)
        return [_row_to_note(row) for row in rows]

    def get_live_note(self, note_id):
        try:
            row = self.conn.execute(
                "SELECT id,title,body,tags,created_at,updated_at FROM notes "
                "WHERE id=? AND deleted=0",
                (note_id,),
            ).fetchone()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read note: %s" % exc)
        if row is None:
            return None
        return _row_to_note(row)

    def schema_version(self):
        """Informational only; never converts a readable notes table into an error."""
        try:
            exists = self.conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='settings'"
            ).fetchone()
            if not exists:
                return None
            row = self.conn.execute(
                "SELECT value FROM settings WHERE key='schema_version'"
            ).fetchone()
            return row[0] if row else None
        except sqlite3.Error:
            return None


def _parse_tags(raw):
    try:
        parsed = json.loads(raw)
    except (ValueError, TypeError):
        return []
    if isinstance(parsed, list) and all(isinstance(tag, str) for tag in parsed):
        return list(parsed)
    return []


def _row_to_note(row):
    body = row[2] if isinstance(row[2], str) else (row[2] if row[2] is not None else "")
    title = row[1] if isinstance(row[1], str) else (row[1] if row[1] is not None else "")
    return {
        "id": row[0],
        "title": title,
        "body": body,
        "tags": _parse_tags(row[3]),
        "created_at": int(row[4] or 0),
        "updated_at": int(row[5] or 0),
    }


def resolve_db_path(db_arg):
    raw = db_arg if db_arg else (os.environ.get("MDC_DB_PATH") or DEFAULT_DB_PATH)
    return os.path.abspath(os.path.expanduser(raw))


def max_body_chars():
    raw = os.environ.get("MDC_MAX_BODY_CHARS")
    if raw:
        try:
            value = int(raw.strip())
            if MIN_MAX_BODY_CHARS <= value <= MAX_MAX_BODY_CHARS:
                return value
        except ValueError:
            pass
    return DEFAULT_MAX_BODY_CHARS


def iso_utc(ms):
    dt = datetime.datetime.fromtimestamp(ms / 1000.0, tz=datetime.timezone.utc)
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (dt.microsecond // 1000)


def flatten(text):
    return re.sub(r"\s+", " ", text).strip()


def _window(flat, start, end):
    prefix = "\u2026" if start > 0 else ""
    suffix = "\u2026" if end < len(flat) else ""
    return prefix + flat[start:end] + suffix


def snippet_search(body, needle, tag_needle):
    flat = flatten(body)
    if not flat:
        return ""
    match = re.search(re.escape(needle), flat, re.IGNORECASE)
    if match is None and needle.startswith("#") and tag_needle:
        match = re.search(re.escape(tag_needle), flat, re.IGNORECASE)
    if match is not None:
        start = max(0, match.start() - 80)
        end = min(len(flat), match.end() + 120)
        return _window(flat, start, end)
    end = min(len(flat), 200)
    return _window(flat, 0, end)


def snippet_prefix(body):
    flat = flatten(body)
    if not flat:
        return ""
    end = min(len(flat), 200)
    return _window(flat, 0, end)


def _check_keys(args, allowed):
    if not isinstance(args, dict):
        raise BridgeError("invalid_arguments", "arguments must be an object")
    for key in sorted(args.keys()):
        if key not in allowed:
            raise BridgeError("invalid_arguments", "unknown argument: %s" % key)


def _validate_limit_offset(args):
    limit = args.get("limit", DEFAULT_LIMIT)
    offset = args.get("offset", 0)
    if type(limit) is not int:
        raise BridgeError("invalid_arguments", "limit must be an integer")
    if limit < 1 or limit > MAX_LIMIT:
        raise BridgeError("invalid_arguments", "limit must be between 1 and 100")
    if type(offset) is not int:
        raise BridgeError("invalid_arguments", "offset must be an integer")
    if offset < 0 or offset > MAX_OFFSET:
        raise BridgeError("invalid_arguments", "offset must be between 0 and 100000")
    return limit, offset


def _normalize_tag_filter(value):
    if type(value) is not str:
        raise BridgeError("invalid_arguments", "tag must be a string")
    if len(value) > MAX_TAG_LEN:
        raise BridgeError("invalid_arguments", "tag must be at most 128 characters")
    tag = value.strip()
    if tag.startswith("#"):
        tag = tag[1:]
    tag = tag.lower()
    if not tag:
        raise BridgeError("invalid_arguments", "tag must be non-empty")
    if len(tag) > MAX_TAG_LEN:
        raise BridgeError("invalid_arguments", "tag must be at most 128 characters")
    return tag


def _validate_search_args(args):
    _check_keys(args, {"query", "tag", "limit", "offset"})
    if "query" not in args:
        raise BridgeError("invalid_arguments", "missing required argument: query")
    query = args["query"]
    if type(query) is not str:
        raise BridgeError("invalid_arguments", "query must be a string")
    if len(query) > MAX_QUERY_LEN:
        raise BridgeError("invalid_arguments", "query must be at most 512 characters")
    query = query.strip()
    if not query:
        raise BridgeError("invalid_arguments", "query must be non-empty")
    tag = _normalize_tag_filter(args["tag"]) if "tag" in args else None
    limit, offset = _validate_limit_offset(args)
    return query, tag, limit, offset


def _validate_recent_args(args):
    _check_keys(args, {"tag", "limit", "offset"})
    tag = _normalize_tag_filter(args["tag"]) if "tag" in args else None
    limit, offset = _validate_limit_offset(args)
    return tag, limit, offset


def _validate_no_args(args):
    _check_keys(args, set())


def validate_note_id(value):
    if type(value) is not str or not UUID_RE.match(value):
        raise BridgeError("invalid_arguments", "id must be a lowercase UUID")
    return value


def _sort_notes(notes):
    notes.sort(key=lambda n: (-n["updated_at"], n["id"]))


def _envelope(total, offset, limit, notes, snippet_fn):
    page = notes[offset: offset + limit]
    summaries = [
        {
            "id": n["id"],
            "title": n["title"],
            "tags": n["tags"],
            "updated_at": n["updated_at"],
            "updated_at_iso": iso_utc(n["updated_at"]),
            "snippet": snippet_fn(n),
        }
        for n in page
    ]
    return {
        "total": total,
        "offset": offset,
        "limit": limit,
        "returned": len(summaries),
        "truncated": (offset + len(summaries)) < total,
        "notes": summaries,
    }


def search_notes_impl(db_path, query, tag, limit, offset):
    needle = query.lower()
    tag_needle = needle[1:] if needle.startswith("#") else needle
    with _Reader(db_path) as reader:
        notes = reader.live_notes()
    matched = []
    for note in notes:
        if tag is not None and not any(t.lower() == tag for t in note["tags"]):
            continue
        title_l = note["title"].lower()
        body_l = note["body"].lower()
        if (
            needle in title_l
            or needle in body_l
            or (tag_needle and any(tag_needle in t.lower() for t in note["tags"]))
        ):
            matched.append(note)
    _sort_notes(matched)
    total = len(matched)

    def snippet_for(note):
        return snippet_search(note["body"], needle, tag_needle)

    return _envelope(total, offset, limit, matched, snippet_for)


def list_recent_impl(db_path, tag, limit, offset):
    with _Reader(db_path) as reader:
        notes = reader.live_notes()
    if tag is not None:
        notes = [n for n in notes if any(t.lower() == tag for t in n["tags"])]
    _sort_notes(notes)
    total = len(notes)
    return _envelope(total, offset, limit, notes, lambda n: snippet_prefix(n["body"]))


def list_tags_impl(db_path):
    with _Reader(db_path) as reader:
        notes = reader.live_notes()
    counts = {}
    for note in notes:
        for tag in note["tags"]:
            if tag == "":
                continue
            counts[tag] = counts.get(tag, 0) + 1
    ordered = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0].lower(), kv[0]))
    return {
        "total_tags": len(ordered),
        "tags": [{"tag": tag, "count": count} for tag, count in ordered],
    }


def get_note_impl(db_path, note_id):
    validate_note_id(note_id)
    with _Reader(db_path) as reader:
        note = reader.get_live_note(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    body = note["body"]
    total_chars = len(body)
    cap = max_body_chars()
    truncated = total_chars > cap
    if truncated:
        body = body[:cap]
    return {
        "note": {
            "id": note["id"],
            "title": note["title"],
            "body": body,
            "tags": note["tags"],
            "created_at": note["created_at"],
            "created_at_iso": iso_utc(note["created_at"]),
            "updated_at": note["updated_at"],
            "updated_at_iso": iso_utc(note["updated_at"]),
            "body_chars": total_chars,
            "body_truncated": truncated,
        }
    }


def status_impl(db_path):
    with _Reader(db_path) as reader:
        notes = reader.live_notes()
        schema_version = reader.schema_version()
    newest = max((n["updated_at"] for n in notes), default=None)
    now = int(time.time() * 1000)
    return {
        "bridge_version": BRIDGE_VERSION,
        "db_path": db_path,
        "read_only": True,
        "note_count": len(notes),
        "newest_updated_at": newest,
        "newest_updated_at_iso": iso_utc(newest) if newest is not None else None,
        "schema_version": schema_version,
        "generated_at": now,
        "generated_at_iso": iso_utc(now),
    }


ANNOTATIONS = {
    "readOnlyHint": True,
    "destructiveHint": False,
    "idempotentHint": True,
    "openWorldHint": False,
}

TOOLS = [
    {
        "name": "search_notes",
        "description": (
            "Search the user's local Markdown City notes (read-only). Returns compact "
            "summaries with snippets and ids; call get_note with an id for the full "
            "markdown. Matches title/body/tags case-insensitively; a query starting with "
            "'#' also matches tags by substring. Optional tag filter is an exact "
            "case-insensitive tag match."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 512,
                    "description": "Search text (leading # matches tags by substring).",
                },
                "tag": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 128,
                    "description": "Optional exact tag filter (case-insensitive, optional leading #).",
                },
                "limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 20},
                "offset": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 100000,
                    "default": 0,
                },
            },
            "required": ["query"],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    {
        "name": "get_note",
        "description": (
            "Fetch one live Markdown City note by id, including its full markdown body "
            "and metadata (read-only). Large bodies may be truncated with "
            "body_truncated=true."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {
                    "type": "string",
                    "minLength": 36,
                    "maxLength": 36,
                    "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
                    "description": "Note id from search_notes/list_recent.",
                }
            },
            "required": ["id"],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    {
        "name": "list_recent",
        "description": (
            "List the most recently updated live Markdown City notes as compact "
            "summaries, newest first (read-only). Use search_notes to find content by "
            "keyword."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "tag": {"type": "string", "minLength": 1, "maxLength": 128},
                "limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 20},
                "offset": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 100000,
                    "default": 0,
                },
            },
            "required": [],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    {
        "name": "list_tags",
        "description": (
            "List tags used by live Markdown City notes with note counts (read-only)."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {},
            "required": [],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    {
        "name": "notes_status",
        "description": (
            "Report the local Markdown City notes DB path, live note count, schema "
            "version, and newest note update time (read-only). Use to explain freshness "
            "given that cross-device sync is manual."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {},
            "required": [],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
]

TOOL_NAMES = {tool["name"] for tool in TOOLS}


def call_tool(db_path, name, args):
    if name == "search_notes":
        query, tag, limit, offset = _validate_search_args(args)
        return search_notes_impl(db_path, query, tag, limit, offset)
    if name == "get_note":
        _check_keys(args, {"id"})
        if "id" not in args:
            raise BridgeError("invalid_arguments", "missing required argument: id")
        note_id = validate_note_id(args["id"])
        return get_note_impl(db_path, note_id)
    if name == "list_recent":
        tag, limit, offset = _validate_recent_args(args)
        return list_recent_impl(db_path, tag, limit, offset)
    if name == "list_tags":
        _validate_no_args(args)
        return list_tags_impl(db_path)
    if name == "notes_status":
        _validate_no_args(args)
        return status_impl(db_path)
    raise BridgeError("invalid_arguments", "unknown tool: %s" % name)


# ---------- MCP stdio server ----------


def _json_compact(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def _mcp_write(obj):
    sys.stdout.write(_json_compact(obj) + "\n")
    sys.stdout.flush()


def _mcp_error(id_, code, message):
    return {"jsonrpc": "2.0", "id": id_, "error": {"code": code, "message": message}}


def _mcp_tool_error(err):
    return {
        "content": [{"type": "text", "text": _json_compact(err.to_obj())}],
        "isError": True,
    }


def _handle_message(db_path, msg):
    if isinstance(msg, list):
        _mcp_write(_mcp_error(None, -32600, "batch requests not supported"))
        return
    if not isinstance(msg, dict):
        _mcp_write(_mcp_error(None, -32600, "invalid request"))
        return
    if "id" not in msg:
        # Notifications (including notifications/initialized) never receive a response.
        return
    id_ = msg.get("id")
    if msg.get("jsonrpc") != "2.0" or not isinstance(msg.get("method"), str):
        _mcp_write(_mcp_error(id_, -32600, "invalid request"))
        return
    method = msg["method"]
    params = msg.get("params")
    if method == "initialize":
        requested = params.get("protocolVersion") if isinstance(params, dict) else None
        version = (
            requested
            if isinstance(requested, str) and requested in PROTOCOL_VERSIONS
            else PROTOCOL_VERSIONS[0]
        )
        result = {
            "protocolVersion": version,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": SERVER_NAME, "version": BRIDGE_VERSION},
            "instructions": INSTRUCTIONS,
        }
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": result})
    elif method == "ping":
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": {}})
    elif method == "tools/list":
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        if not isinstance(params, dict):
            _mcp_write(_mcp_error(id_, -32602, "invalid params"))
            return
        name = params.get("name")
        if not isinstance(name, str) or not name:
            _mcp_write(_mcp_error(id_, -32602, "invalid params: missing tool name"))
            return
        if name not in TOOL_NAMES:
            _mcp_write(_mcp_error(id_, -32602, "unknown tool: %s" % name))
            return
        arguments = params.get("arguments")
        if not isinstance(arguments, dict):
            result = _mcp_tool_error(
                BridgeError("invalid_arguments", "arguments must be an object")
            )
            _mcp_write({"jsonrpc": "2.0", "id": id_, "result": result})
            return
        try:
            envelope = call_tool(db_path, name, arguments)
            result = {
                "content": [{"type": "text", "text": _json_compact(envelope)}],
                "isError": False,
            }
        except BridgeError as exc:
            result = _mcp_tool_error(exc)
        except Exception as exc:  # pragma: no cover - defensive
            if os.environ.get("MDC_DEBUG") == "1":
                print("mdc: internal error in %s: %s" % (name, exc), file=sys.stderr)
            result = _mcp_tool_error(
                BridgeError("internal_error", "unexpected internal error")
            )
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": result})
    else:
        _mcp_write(_mcp_error(id_, -32601, "method not found: %s" % method))


def run_mcp(db_path):
    try:
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    except (AttributeError, ValueError):
        pass
    stdin = sys.stdin.buffer
    for raw in stdin:
        if len(raw) > MAX_LINE_BYTES:
            _mcp_write(_mcp_error(None, -32600, "message too large"))
            continue
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            _mcp_write(_mcp_error(None, -32700, "parse error"))
            continue
        text = text.strip()
        if not text:
            continue
        try:
            msg = json.loads(text)
        except ValueError:
            _mcp_write(_mcp_error(None, -32700, "parse error"))
            continue
        _handle_message(db_path, msg)
    return 0


# ---------- CLI ----------


def _print_json(obj, pretty):
    if pretty:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False, indent=2) + "\n")
    else:
        sys.stdout.write(_json_compact(obj) + "\n")
    sys.stdout.flush()


def _cli_error(err, exit_code):
    sys.stderr.write(_json_compact(err.to_obj()) + "\n")
    sys.stderr.flush()
    return exit_code


def _parse_command_flags(cmd, tokens, allowed):
    out = {}
    i = 0
    while i < len(tokens):
        token = tokens[i]
        if token not in allowed:
            raise BridgeError("invalid_arguments", "unknown argument for %s: %s" % (cmd, token))
        if i + 1 >= len(tokens):
            raise BridgeError("invalid_arguments", "missing value for %s" % token)
        out[token[2:]] = tokens[i + 1]
        i += 2
    return out


def _parse_int_flag(name, raw):
    if not re.fullmatch(r"[+-]?[0-9]+", raw.strip()):
        raise BridgeError("invalid_arguments", "%s must be an integer" % name)
    return int(raw, 10)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    db_arg = None
    pretty = False
    try:
        idx = 0
        while idx < len(argv) and argv[idx] in ("--db", "--pretty"):
            if argv[idx] == "--db":
                if idx + 1 >= len(argv):
                    raise BridgeError("invalid_arguments", "missing value for --db")
                db_arg = argv[idx + 1]
                idx += 2
            else:
                pretty = True
                idx += 1
        if idx >= len(argv):
            raise BridgeError(
                "invalid_arguments",
                "usage: mdc.py [--db PATH] [--pretty] <search|get|recent|tags|status|mcp> ...",
            )
        cmd = argv[idx]
        rest = argv[idx + 1:]
        db_path = resolve_db_path(db_arg)
        if cmd == "search":
            raw = _parse_command_flags(cmd, rest, {"--query", "--tag", "--limit", "--offset"})
            args = {}
            if "query" in raw:
                args["query"] = raw["query"]
            if "tag" in raw:
                args["tag"] = raw["tag"]
            if "limit" in raw:
                args["limit"] = _parse_int_flag("limit", raw["limit"])
            if "offset" in raw:
                args["offset"] = _parse_int_flag("offset", raw["offset"])
            query, tag, limit, offset = _validate_search_args(args)
            _print_json(search_notes_impl(db_path, query, tag, limit, offset), pretty)
            return 0
        if cmd == "get":
            raw = _parse_command_flags(cmd, rest, {"--id"})
            if "id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --id")
            note_id = validate_note_id(raw["id"])
            _print_json(get_note_impl(db_path, note_id), pretty)
            return 0
        if cmd == "recent":
            raw = _parse_command_flags(cmd, rest, {"--tag", "--limit", "--offset"})
            args = {}
            if "tag" in raw:
                args["tag"] = raw["tag"]
            if "limit" in raw:
                args["limit"] = _parse_int_flag("limit", raw["limit"])
            if "offset" in raw:
                args["offset"] = _parse_int_flag("offset", raw["offset"])
            tag, limit, offset = _validate_recent_args(args)
            _print_json(list_recent_impl(db_path, tag, limit, offset), pretty)
            return 0
        if cmd == "tags":
            if rest:
                raise BridgeError("invalid_arguments", "unknown argument for tags: %s" % rest[0])
            _print_json(list_tags_impl(db_path), pretty)
            return 0
        if cmd == "status":
            if rest:
                raise BridgeError("invalid_arguments", "unknown argument for status: %s" % rest[0])
            _print_json(status_impl(db_path), pretty)
            return 0
        if cmd == "mcp":
            if rest:
                raise BridgeError("invalid_arguments", "mcp takes no arguments")
            return run_mcp(db_path)
        raise BridgeError("invalid_arguments", "unknown command: %s" % cmd)
    except BridgeError as err:
        return _cli_error(err, 2 if err.code == "invalid_arguments" else 1)


if __name__ == "__main__":
    sys.exit(main())
