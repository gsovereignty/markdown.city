#!/usr/bin/env python3
"""Markdown City notes bridge: read-only CLI + MCP stdio server.

Specification: docs/NOTES_BRIDGE_SPEC.md
"""

import base64
import datetime
import difflib
import fcntl
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
import uuid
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
AGENT_DEVICE_ID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
AGENT_SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,31}$")
OP_ID_RE = re.compile(r"^[0-9a-f]{16,64}$")
REQUIRED_NOTE_COLUMNS = {
    "id",
    "title",
    "body",
    "tags",
    "created_at",
    "updated_at",
    "deleted",
    "win_op_id",
}
REQUIRED_OPS_COLUMNS = {"note_id", "op_id", "op_json", "ts", "rank", "device"}
REQUIRED_CLIENT_STATE_COLUMNS = {
    "device_id",
    "platform",
    "version_name",
    "version_code",
    "git_commit",
    "build_type",
    "capabilities_json",
}
DEFAULT_TOOLING_DIR = "~/Library/Application Support/MarkdownCity/agent-tooling"
DEFAULT_WRITER_TIMEOUT_MS = 15000
DEFAULT_MAX_WRITE_BODY_BYTES = 1048576
MIN_MAX_WRITE_BODY_BYTES = 1024
MAX_MAX_WRITE_BODY_BYTES = 4194304
MAX_WRITE_TITLE_CHARS = 4096
MAX_WRITE_TAGS = 64
MAX_WRITE_TAG_CHARS = 128
MAX_UNDO_TOKEN_LEN = 2048
MAX_CHANGE_TOKEN_LEN = 128
JOURNAL_MAX_BYTES = 5 * 1024 * 1024
JOURNAL_KEEP = 5
APPEND_TOOLS = ["create_note", "append_note", "restore_note", "undo_change"]
FULL_ONLY_TOOLS = ["preview_update", "apply_update", "preview_delete", "apply_delete", "resurrect_note"]
ALL_WRITE_TOOLS = APPEND_TOOLS + FULL_ONLY_TOOLS
PROTOCOL_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"]
MAX_LINE_BYTES = 4 * 1024 * 1024

INSTRUCTIONS = (
    "Read-only access to the user's local Markdown City notes on this Mac. "
    "Call search_notes first to find notes by keyword or tag, then get_note for the full "
    "markdown body. Notes reflect the last local state/sync; do not write or sync."
)
WRITE_INSTRUCTIONS = (
    "Read and safely edit the user's local Markdown City notes on this Mac through the "
    "Swift writer. Call search_notes/get_note/get_note_history first, pass revision as "
    "expected_op_id, preview updates and deletes before applying, and keep undo tokens. "
    "Every write is an attributed, reversible Note Operation queued for the app's next "
    "explicit sync; this tooling never syncs automatically."
)


class BridgeError(Exception):
    def __init__(self, code, message, details=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details

    def to_obj(self):
        err = {"code": self.code, "message": self.message}
        if self.details is not None:
            err["details"] = self.details
        return {"error": err}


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

    def _columns(self, table):
        try:
            return {row[1] for row in self.conn.execute("PRAGMA table_info(%s)" % table).fetchall()}
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot inspect database: %s" % exc)

    def live_notes(self):
        try:
            rows = self.conn.execute(
                "SELECT id,title,body,tags,created_at,updated_at,win_op_id FROM notes WHERE deleted=0"
            ).fetchall()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read notes: %s" % exc)
        return [_row_to_note(row) for row in rows]

    def get_live_note(self, note_id):
        try:
            row = self.conn.execute(
                "SELECT id,title,body,tags,created_at,updated_at,win_op_id FROM notes "
                "WHERE id=? AND deleted=0",
                (note_id,),
            ).fetchone()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read note: %s" % exc)
        if row is None:
            return None
        return _row_to_note(row)

    def get_note_any(self, note_id):
        try:
            row = self.conn.execute(
                "SELECT id,title,body,tags,created_at,updated_at,win_op_id,deleted FROM notes WHERE id=?",
                (note_id,),
            ).fetchone()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read note: %s" % exc)
        if row is None:
            return None
        note = _row_to_note(row)
        note["deleted"] = bool(row[7])
        return note

    def setting(self, key):
        cols = self._columns("settings")
        if not cols or "key" not in cols or "value" not in cols:
            return None
        try:
            row = self.conn.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        except sqlite3.Error:
            return None
        return row[0] if row else None

    def list_ops(self, note_id):
        cols = self._columns("ops")
        if not cols or not REQUIRED_OPS_COLUMNS.issubset(cols):
            raise BridgeError("db_schema_unsupported", "ops table or required columns missing")
        try:
            rows = self.conn.execute(
                "SELECT op_json, ts, rank, device, op_id FROM ops WHERE note_id=?",
                (note_id,),
            ).fetchall()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read operations: %s" % exc)
        out = []
        for op_json, ts, rank, device, op_id in rows:
            try:
                op = json.loads(op_json)
            except (ValueError, TypeError):
                continue
            if not isinstance(op, dict):
                continue
            if not isinstance(op.get("op_id"), str):
                op["op_id"] = op_id
            if not isinstance(op.get("device"), str):
                op["device"] = device
            out.append({
                "op": op,
                "row_ts": int(ts or 0),
                "row_rank": int(rank or 0),
                "row_device": device,
                "row_op_id": op_id,
            })
        return out

    def client_records(self):
        cols = self._columns("client_states")
        if not cols or not REQUIRED_CLIENT_STATE_COLUMNS.issubset(cols):
            raise BridgeError("db_schema_unsupported", "client_states table or required columns missing")
        try:
            rows = self.conn.execute(
                "SELECT device_id,platform,version_name,version_code,git_commit,build_type,capabilities_json "
                "FROM client_states"
            ).fetchall()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read device roster: %s" % exc)
        records = {}
        for row in rows:
            caps = []
            try:
                parsed = json.loads(row[6])
                if isinstance(parsed, list) and all(isinstance(c, str) for c in parsed):
                    caps = list(parsed)
            except (ValueError, TypeError):
                caps = []
            records[row[0]] = {
                "device_id": row[0],
                "platform": row[1],
                "version_name": row[2],
                "version_code": row[3],
                "git_commit": row[4],
                "build_type": row[5],
                "capabilities": caps,
            }
        return records

    def has_client_state(self, device_id):
        cols = self._columns("client_states")
        if not cols or not REQUIRED_CLIENT_STATE_COLUMNS.issubset(cols):
            raise BridgeError("db_schema_unsupported", "client_states table or required columns missing")
        try:
            row = self.conn.execute(
                "SELECT 1 FROM client_states WHERE device_id=?", (device_id,)
            ).fetchone()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read device roster: %s" % exc)
        return row is not None

    def outbox_pending_for_device(self, device_id):
        for table, required in (
            ("outbox", {"note_id", "op_id", "published"}),
            ("ops", {"note_id", "op_id", "device"}),
        ):
            cols = self._columns(table)
            if not cols or not required.issubset(cols):
                raise BridgeError("db_schema_unsupported", "%s table or required columns missing" % table)
        try:
            row = self.conn.execute(
                "SELECT COUNT(*) FROM outbox o WHERE o.published=0 AND ("
                "o.note_id=? OR EXISTS(SELECT 1 FROM ops p WHERE p.note_id=o.note_id AND p.op_id=o.op_id AND p.device=?))",
                ("client:" + device_id, device_id),
            ).fetchone()
        except sqlite3.Error as exc:
            raise BridgeError("db_unavailable", "cannot read outbox: %s" % exc)
        return int(row[0] or 0) if row else 0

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
    revision = row[6] if len(row) > 6 and isinstance(row[6], str) else ""
    return {
        "id": row[0],
        "revision": revision,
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
            "revision": n.get("revision", ""),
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
            "revision": note["revision"],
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


def _history_sort_key(item):
    op = item["op"]
    kind = op.get("op")
    ts = op.get("updated_at") if kind == "put" else op.get("deleted_at")
    if type(ts) is not int:
        ts = item["row_ts"]
    rank = 1 if kind == "delete" else 0
    device = op.get("device") if isinstance(op.get("device"), str) else (item["row_device"] or "")
    op_id = op.get("op_id") if isinstance(op.get("op_id"), str) else (item["row_op_id"] or "")
    return (ts, rank, device, op_id)


def _resolve_actor(device_id, own_device_id, records):
    if own_device_id and device_id == own_device_id:
        return {
            "device_id": device_id,
            "device_type": "this-device",
            "device_label": "This device",
            "agent_name": None,
            "agent_device_id": device_id,
        }
    rec = records.get(device_id)
    if rec is not None:
        caps = rec.get("capabilities") or []
        if "agent" in caps:
            name = None
            for token in caps:
                if isinstance(token, str) and token.startswith("agent-name-"):
                    slug = token[len("agent-name-"):]
                    if slug:
                        name = slug
                        break
            if not name:
                name = "agent"
            return {
                "device_id": device_id,
                "device_type": "agent",
                "device_label": name + " (agent)",
                "agent_name": name,
                "agent_device_id": device_id,
            }
        return {
            "device_id": device_id,
            "device_type": "device",
            "device_label": device_id[:8],
            "agent_name": None,
            "agent_device_id": device_id,
        }
    return {
        "device_id": device_id,
        "device_type": "unknown",
        "device_label": device_id[:8],
        "agent_name": None,
        "agent_device_id": device_id,
    }


def _validate_history_args(args):
    _check_keys(args, {"id", "limit", "offset", "include_body"})
    if "id" not in args:
        raise BridgeError("invalid_arguments", "missing required argument: id")
    note_id = validate_note_id(args["id"])
    limit = args.get("limit", DEFAULT_LIMIT)
    offset = args.get("offset", 0)
    include_body = args.get("include_body", False)
    if type(limit) is not int or limit < 1 or limit > MAX_LIMIT:
        raise BridgeError("invalid_arguments", "limit must be between 1 and 100")
    if type(offset) is not int or offset < 0 or offset > MAX_OFFSET:
        raise BridgeError("invalid_arguments", "offset must be between 0 and 100000")
    if type(include_body) is not bool:
        raise BridgeError("invalid_arguments", "include_body must be a boolean")
    return note_id, limit, offset, include_body


def get_note_history_impl(db_path, note_id, limit=20, offset=0, include_body=False):
    validate_note_id(note_id)
    if type(limit) is not int or limit < 1 or limit > MAX_LIMIT:
        raise BridgeError("invalid_arguments", "limit must be between 1 and 100")
    if type(offset) is not int or offset < 0 or offset > MAX_OFFSET:
        raise BridgeError("invalid_arguments", "offset must be between 0 and 100000")
    if type(include_body) is not bool:
        raise BridgeError("invalid_arguments", "include_body must be a boolean")
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
        items = reader.list_ops(note_id)
        own_device = reader.setting("device_id")
        records = reader.client_records() if items else {}
    if not items:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    ascending = sorted(items, key=_history_sort_key)
    first_put_id = None
    for item in ascending:
        if item["op"].get("op") == "put":
            first_put_id = item["op"].get("op_id")
            break
    ordered = list(reversed(ascending))
    total = len(ordered)
    page = ordered[offset: offset + limit]
    current_op_id = note.get("revision") if note else None
    deleted_flag = bool(note.get("deleted")) if note else False
    cap = max_body_chars() if include_body else None
    revisions = []
    for item in page:
        op = item["op"]
        kind = op.get("op")
        op_id = op.get("op_id")
        ts = _history_sort_key(item)[0]
        device_id = op.get("device") if isinstance(op.get("device"), str) else ""
        is_current = bool(note is not None and op_id == current_op_id)
        if kind == "put":
            action = "created" if op_id == first_put_id else "edited"
        else:
            action = "deleted"
        actor = _resolve_actor(device_id, own_device, records)
        entry = {
            "op_id": op_id,
            "op_kind": kind,
            "revision": is_current,
            "timestamp": ts,
            "timestamp_iso": iso_utc(ts),
            "action": action,
            "is_current": is_current,
            "superseded": not is_current,
            "actor": actor,
        }
        if kind == "put":
            body = op.get("body") if isinstance(op.get("body"), str) else ""
            title = op.get("title") if isinstance(op.get("title"), str) else ""
            raw_tags = op.get("tags")
            tags = [t for t in raw_tags if isinstance(t, str)] if isinstance(raw_tags, list) else []
            entry["title"] = title
            entry["tags"] = tags
            entry["body_preview"] = snippet_prefix(body)
            entry["body_chars"] = len(body)
            if include_body:
                truncated = len(body) > cap
                entry["body"] = body[:cap] if truncated else body
                entry["body_truncated"] = truncated
        else:
            entry["title"] = None
            entry["tags"] = []
            entry["body_preview"] = ""
            entry["body_chars"] = 0
        revisions.append(entry)
    return {
        "note_id": note_id,
        "deleted": deleted_flag,
        "total": total,
        "offset": offset,
        "limit": limit,
        "returned": len(revisions),
        "truncated": (offset + len(revisions)) < total,
        "revisions": revisions,
    }


def max_write_body_bytes():
    raw = os.environ.get("MDC_MAX_WRITE_BODY_BYTES")
    if raw:
        try:
            value = int(raw.strip())
            if MIN_MAX_WRITE_BODY_BYTES <= value <= MAX_MAX_WRITE_BODY_BYTES:
                return value
        except ValueError:
            pass
    return DEFAULT_MAX_WRITE_BODY_BYTES


def writer_timeout_ms():
    raw = os.environ.get("MDC_WRITER_TIMEOUT_MS")
    if raw:
        try:
            value = int(raw.strip())
            if 1000 <= value <= 120000:
                return value
        except ValueError:
            pass
    return DEFAULT_WRITER_TIMEOUT_MS


def resolve_tooling_dir(config=None):
    if config and config.get("tooling_dir"):
        raw = config["tooling_dir"]
    else:
        raw = os.environ.get("MDC_TOOLING_DIR") or DEFAULT_TOOLING_DIR
    return os.path.abspath(os.path.expanduser(raw))


def _resolve_override(config, key, env_name):
    if config and config.get(key) is not None:
        return config[key]
    value = os.environ.get(env_name)
    if value is None or value == "":
        return None
    return value


def validate_title_arg(value):
    if type(value) is not str:
        raise BridgeError("invalid_arguments", "title must be a string")
    if len(value) > MAX_WRITE_TITLE_CHARS:
        raise BridgeError("invalid_arguments", "title exceeds 4096 code points")
    return value


def validate_tags_arg(value):
    if type(value) is not list:
        raise BridgeError("invalid_arguments", "tags must be an array of strings")
    if len(value) > MAX_WRITE_TAGS:
        raise BridgeError("invalid_arguments", "too many tags")
    seen = set()
    out = []
    for tag in value:
        if type(tag) is not str:
            raise BridgeError("invalid_arguments", "tags must be an array of strings")
        if len(tag) == 0 or len(tag) > MAX_WRITE_TAG_CHARS:
            raise BridgeError("invalid_arguments", "invalid tag")
        if tag in seen:
            raise BridgeError("invalid_arguments", "duplicate tag")
        seen.add(tag)
        out.append(tag)
    return out


def validate_body_arg(value):
    if type(value) is not str:
        raise BridgeError("invalid_arguments", "body must be a string")
    if len(value.encode("utf-8")) > max_write_body_bytes():
        raise BridgeError("body_too_large", "body exceeds write size limit")
    return value


def validate_write_content(title, body, tags):
    title = validate_title_arg(title)
    tags = validate_tags_arg(tags)
    body = validate_body_arg(body)
    return {"title": title, "body": body, "tags": tags}


def content_hash(content):
    raw = _json_compact([content.get("title", ""), content.get("body", ""), content.get("tags", [])]).encode("utf-8")
    return "sha256:" + hashlib.sha256(raw).hexdigest()


def make_change_token_update(note_id, expected_op_id, title, body, tags):
    obj = {
        "v": 1,
        "kind": "update",
        "note_id": note_id,
        "expected_op_id": expected_op_id,
        "title": title,
        "body": body,
        "tags": tags,
    }
    raw = _json_compact(obj).encode("utf-8")
    return "mdt1." + hashlib.sha256(raw).hexdigest()


def make_change_token_delete(note_id, expected_op_id):
    obj = {"v": 1, "kind": "delete", "note_id": note_id, "expected_op_id": expected_op_id}
    raw = _json_compact(obj).encode("utf-8")
    return "mdt1." + hashlib.sha256(raw).hexdigest()


def body_diff(before, after):
    diff_lines = list(difflib.unified_diff(
        before.splitlines(), after.splitlines(),
        fromfile="before", tofile="after", n=3, lineterm="",
    ))
    added = 0
    removed = 0
    content_lines = diff_lines[2:] if (
        len(diff_lines) >= 2 and diff_lines[0].startswith("--- ") and diff_lines[1].startswith("+++ ")
    ) else diff_lines
    for line in content_lines:
        if line.startswith("+"):
            added += 1
        elif line.startswith("-"):
            removed += 1
    full = "\n".join(diff_lines)
    full_bytes = full.encode("utf-8")
    truncated = len(full_bytes) > 65536
    if truncated:
        cut = full_bytes[:65536]
        while True:
            try:
                unified = cut.decode("utf-8")
                break
            except UnicodeDecodeError:
                cut = cut[:-1]
    else:
        unified = full
    return {
        "unified": unified,
        "truncated": truncated,
        "added_lines": added,
        "removed_lines": removed,
        "before_chars": len(before),
        "after_chars": len(after),
    }


def build_diff(before_content, after_content):
    return {
        "title": {
            "before": before_content.get("title", ""),
            "after": after_content.get("title", ""),
        },
        "tags": {
            "before": list(before_content.get("tags", [])),
            "after": list(after_content.get("tags", [])),
        },
        "body": body_diff(before_content.get("body", ""), after_content.get("body", "")),
    }


def encode_undo_token(note_id, change_id, action, before_op_id, after_op_id, source_op_id):
    obj = {
        "v": 1,
        "note_id": note_id,
        "change_id": change_id,
        "action": action,
        "before_op_id": before_op_id,
        "after_op_id": after_op_id,
        "source_op_id": source_op_id,
    }
    raw = _json_compact(obj).encode("utf-8")
    return "mdu1." + base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def decode_undo_token(token):
    if type(token) is not str or not token or len(token) > MAX_UNDO_TOKEN_LEN:
        raise BridgeError("undo_invalid", "undo token is invalid")
    if not token.startswith("mdu1."):
        raise BridgeError("undo_invalid", "undo token is invalid")
    payload = token[5:]
    if not payload:
        raise BridgeError("undo_invalid", "undo token is invalid")
    try:
        padded = payload + "=" * ((4 - len(payload) % 4) % 4)
        raw = base64.b64decode(padded.encode("ascii"), altchars=b"-_", validate=True)
        obj = json.loads(raw.decode("utf-8"))
    except Exception:
        raise BridgeError("undo_invalid", "undo token is invalid")
    if not isinstance(obj, dict):
        raise BridgeError("undo_invalid", "undo token is invalid")
    keys = {"v", "note_id", "change_id", "action", "before_op_id", "after_op_id", "source_op_id"}
    if set(obj.keys()) != keys:
        raise BridgeError("undo_invalid", "undo token fields are invalid")
    if type(obj.get("v")) is not int or obj["v"] != 1:
        raise BridgeError("undo_invalid", "undo token version is invalid")
    if type(obj.get("note_id")) is not str or not UUID_RE.match(obj["note_id"]):
        raise BridgeError("undo_invalid", "undo token note id is invalid")
    if type(obj.get("change_id")) is not str or not UUID_RE.match(obj["change_id"]):
        raise BridgeError("undo_invalid", "undo token change id is invalid")
    if obj.get("action") not in ("create", "append", "update", "restore", "delete", "resurrect"):
        raise BridgeError("undo_invalid", "undo token action is invalid")
    for key in ("before_op_id", "source_op_id"):
        value = obj.get(key)
        if value is not None and (type(value) is not str or not OP_ID_RE.match(value)):
            raise BridgeError("undo_invalid", "undo token %s is invalid" % key)
    after = obj.get("after_op_id")
    if type(after) is not str or not OP_ID_RE.match(after):
        raise BridgeError("undo_invalid", "undo token after_op_id is invalid")
    return obj


def _ensure_tooling_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass


def _registry_path(tooling_dir):
    return os.path.join(tooling_dir, "agents.json")


def load_registry(tooling_dir):
    path = _registry_path(tooling_dir)
    if not os.path.isfile(path):
        return {"v": 1, "agents": []}
    try:
        with open(path, "rb") as f:
            data = json.loads(f.read().decode("utf-8"))
    except Exception:
        raise BridgeError("internal_error", "cannot read agent registry")
    if not isinstance(data, dict) or data.get("v") != 1 or not isinstance(data.get("agents"), list):
        raise BridgeError("internal_error", "invalid agent registry")
    return data


def save_registry(tooling_dir, registry):
    tmp = None
    try:
        _ensure_tooling_dir(tooling_dir)
        path = _registry_path(tooling_dir)
        tmp = os.path.join(
            tooling_dir,
            ".agents.json.tmp-%d-%s" % (os.getpid(), uuid.uuid4().hex),
        )
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            os.write(fd, (_json_compact(registry) + "\n").encode("utf-8"))
            os.fsync(fd)
        finally:
            os.close(fd)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        tmp = None
        os.chmod(path, 0o600)
        try:
            dfd = os.open(tooling_dir, os.O_RDONLY)
            try:
                os.fsync(dfd)
            finally:
                os.close(dfd)
        except OSError:
            pass
    except OSError as exc:
        if tmp is not None:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        raise BridgeError("internal_error", "cannot write agent registry: %s" % exc)


def find_agent(registry, profile):
    for agent in registry.get("agents", []):
        if isinstance(agent, dict) and agent.get("profile") == profile:
            return agent
    return None


def current_write_mode():
    raw = os.environ.get("MDC_WRITE_MODE")
    if raw is None:
        return "off"
    mode = raw.strip().lower()
    if mode in ("off", "append", "full"):
        return mode
    return "invalid"


def _run_writer(writer_path, db_path, request, timeout_ms):
    data = (_json_compact(request) + "\n").encode("utf-8")
    try:
        proc = subprocess.run(
            [writer_path, "--cli", "agent-write", "--db", db_path],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout_ms / 1000.0,
        )
    except subprocess.TimeoutExpired:
        raise BridgeError("writer_timeout", "writer timed out")
    except OSError as exc:
        raise BridgeError("writer_unavailable", "writer could not be started: %s" % exc)
    if proc.returncode != 0:
        raise BridgeError("writer_failed", "writer exited with status %d" % proc.returncode)
    try:
        stdout = proc.stdout.decode("utf-8")
    except UnicodeDecodeError:
        raise BridgeError("writer_failed", "writer response is not valid UTF-8")
    lines = [line for line in stdout.splitlines() if line.strip()]
    if len(lines) != 1:
        raise BridgeError("writer_failed", "writer did not return exactly one JSON response line")
    try:
        response = json.loads(lines[0])
    except ValueError:
        raise BridgeError("writer_failed", "writer response is not valid JSON")
    if not isinstance(response, dict):
        raise BridgeError("writer_failed", "writer response is not a JSON object")
    request_id = request.get("request_id")
    if response.get("request_id") is not None and response.get("request_id") != request_id:
        raise BridgeError("writer_failed", "writer response request_id mismatch")
    ok = response.get("ok")
    if ok is True:
        result = response.get("result")
        if not isinstance(result, dict):
            raise BridgeError("writer_failed", "writer success response has no result object")
        return result
    if ok is False:
        err = response.get("error")
        if not isinstance(err, dict) or type(err.get("code")) is not str or type(err.get("message")) is not str:
            raise BridgeError("writer_failed", "writer error response is malformed")
        raise BridgeError(err["code"], err["message"], err.get("details"))
    raise BridgeError("writer_failed", "writer response is malformed")


_PROBE_OK = set()


def probe_writer(writer_path, db_path):
    path = os.path.abspath(os.path.expanduser(writer_path))
    if not os.path.isfile(path) or not os.access(path, os.X_OK):
        raise BridgeError("writer_unavailable", "writer is missing or not executable: %s" % path)
    if path in _PROBE_OK:
        return True
    request = {"v": 1, "request_id": str(uuid.uuid4()), "action": "probe"}
    result = _run_writer(path, db_path, request, writer_timeout_ms())
    if not isinstance(result.get("protocol"), int) or result.get("protocol") != 1:
        raise BridgeError("writer_unavailable", "writer does not support protocol 1")
    if not isinstance(result.get("build"), dict):
        raise BridgeError("writer_unavailable", "writer probe has no build metadata")
    _PROBE_OK.add(path)
    return True


def writer_ensure_agent_state(writer_path, db_path, agent_device_id, agent_name, force=False):
    request = {
        "v": 1,
        "request_id": str(uuid.uuid4()),
        "action": "ensure_agent_state",
        "agent_device_id": agent_device_id,
        "agent_name": agent_name,
        "change_id": str(uuid.uuid4()),
        "note_id": None,
        "expected_op_id": None,
        "source_op_id": None,
        "content": None,
        "force": bool(force),
    }
    result = _run_writer(os.path.abspath(os.path.expanduser(writer_path)), db_path, request, writer_timeout_ms())
    seq = result.get("seq")
    if type(seq) is not int:
        raise BridgeError("writer_failed", "writer ensure_agent_state response is malformed")
    return {
        "agent_device_id": result.get("agent_device_id", agent_device_id),
        "seq": seq,
        "queued": bool(result.get("queued", False)),
    }


def _writer_request(ctx, action, change_id, note_id=None, expected_op_id=None, source_op_id=None, content=None):
    request = {
        "v": 1,
        "request_id": str(uuid.uuid4()),
        "action": action,
        "agent_device_id": ctx["agent_device_id"],
        "agent_name": ctx["agent_name"],
        "change_id": change_id,
        "note_id": note_id,
        "expected_op_id": expected_op_id,
        "source_op_id": source_op_id,
        "content": None if content is None else {
            "title": content["title"],
            "body": content["body"],
            "tags": list(content["tags"]),
        },
    }
    return _run_writer(ctx["writer_path"], ctx["db_path"], request, writer_timeout_ms())


def _normalize_writer_result(result, action):
    if not isinstance(result, dict):
        raise BridgeError("writer_failed", "writer result is not an object")
    note_id = result.get("note_id")
    op_id = result.get("op_id")
    op_kind = result.get("op_kind")
    previous_revision = result.get("previous_revision")
    if type(note_id) is not str or not UUID_RE.match(note_id) or type(op_id) is not str or not OP_ID_RE.match(op_id):
        raise BridgeError("writer_failed", "writer result has invalid ids")
    if op_kind not in ("put", "delete"):
        raise BridgeError("writer_failed", "writer result has invalid op_kind")
    if previous_revision is not None and (type(previous_revision) is not str or not OP_ID_RE.match(previous_revision)):
        raise BridgeError("writer_failed", "writer result has invalid previous_revision")
    created_at = result.get("created_at")
    updated_at = result.get("updated_at")
    if type(created_at) is not int or type(updated_at) is not int:
        raise BridgeError("writer_failed", "writer result has invalid timestamps")
    deleted = result.get("deleted")
    if type(deleted) is not bool:
        deleted = op_kind == "delete"
    note = result.get("note")
    if note is not None and not isinstance(note, dict):
        raise BridgeError("writer_failed", "writer result note is malformed")
    queued = result.get("agent_record_queued", False)
    if type(queued) is not bool:
        queued = bool(queued)
    return {
        "note_id": note_id,
        "op_id": op_id,
        "op_kind": op_kind,
        "previous_revision": previous_revision,
        "created_at": created_at,
        "updated_at": updated_at,
        "deleted": deleted,
        "note": note,
        "agent_record_queued": queued,
    }


def _response_note(result, fallback_content, action):
    raw = result.get("note")
    if isinstance(raw, dict):
        note_id = raw.get("id") if isinstance(raw.get("id"), str) else result["note_id"]
        revision = raw.get("revision") if isinstance(raw.get("revision"), str) else result["op_id"]
        title = raw.get("title") if isinstance(raw.get("title"), str) else ""
        body = raw.get("body") if isinstance(raw.get("body"), str) else ""
        raw_tags = raw.get("tags")
        tags = [t for t in raw_tags if isinstance(t, str)] if isinstance(raw_tags, list) else []
        created_at = raw.get("created_at") if type(raw.get("created_at")) is int else result["created_at"]
        updated_at = raw.get("updated_at") if type(raw.get("updated_at")) is int else result["updated_at"]
        body_chars = raw.get("body_chars") if type(raw.get("body_chars")) is int else len(body)
        body_truncated = raw.get("body_truncated") if type(raw.get("body_truncated")) is bool else False
    else:
        content = fallback_content or {"title": "", "body": "", "tags": []}
        note_id = result["note_id"]
        revision = result["op_id"]
        title = content.get("title", "")
        body = content.get("body", "")
        tags = list(content.get("tags", []))
        created_at = result["created_at"]
        updated_at = result["updated_at"]
        total_chars = len(body)
        cap = max_body_chars()
        body_truncated = total_chars > cap
        if body_truncated:
            body = body[:cap]
        body_chars = total_chars
    return {
        "id": note_id,
        "revision": revision,
        "title": title,
        "body": body,
        "tags": tags,
        "created_at": created_at,
        "created_at_iso": iso_utc(created_at),
        "updated_at": updated_at,
        "updated_at_iso": iso_utc(updated_at),
        "body_chars": body_chars,
        "body_truncated": body_truncated,
    }


def built_put_response(change_id, action, result, diff_obj, undo_token, undo_of_change_id, journaled, fallback_content):
    return {
        "change_id": change_id,
        "action": action,
        "kind": "put",
        "revision": result["op_id"],
        "previous_revision": result["previous_revision"],
        "note": _response_note(result, fallback_content, action),
        "diff": diff_obj,
        "undo_token": undo_token,
        "undo_of_change_id": undo_of_change_id,
        "journaled": journaled,
    }


def built_delete_response(change_id, action, result, diff_obj, undo_token, undo_of_change_id, journaled):
    return {
        "change_id": change_id,
        "action": action,
        "kind": "delete",
        "deleted": True,
        "id": result["note_id"],
        "revision": result["op_id"],
        "previous_revision": result["previous_revision"],
        "diff": diff_obj,
        "undo_token": undo_token,
        "undo_of_change_id": undo_of_change_id,
        "journaled": journaled,
    }


def require_write_context(db_path, tool_name, config=None):
    mode = current_write_mode()
    if mode == "off":
        raise BridgeError("write_disabled", "write mode is off; set MDC_WRITE_MODE to append or full")
    if mode == "invalid":
        raise BridgeError("write_disabled", "MDC_WRITE_MODE must be off, append, or full")
    if tool_name in FULL_ONLY_TOOLS and mode != "full":
        raise BridgeError("write_disabled", "%s requires MDC_WRITE_MODE=full" % tool_name)
    if tool_name not in ALL_WRITE_TOOLS:
        raise BridgeError("write_disabled", "tool %s is not available" % tool_name)
    profile = _resolve_override(config, "agent_profile", "MDC_AGENT_PROFILE")
    if not profile:
        raise BridgeError("agent_not_registered", "MDC_AGENT_PROFILE is not set")
    if not AGENT_SLUG_RE.match(profile):
        raise BridgeError("agent_invalid", "agent profile name is invalid")
    tooling_dir = resolve_tooling_dir(config)
    registry = load_registry(tooling_dir)
    agent = find_agent(registry, profile)
    if agent is None:
        raise BridgeError("agent_not_registered", "agent profile is not registered: %s" % profile)
    device_id = agent.get("device_id")
    if type(device_id) is not str or not AGENT_DEVICE_ID_RE.match(device_id):
        raise BridgeError("agent_invalid", "agent profile has invalid Agent Device ID")
    if not os.path.isfile(db_path):
        raise BridgeError("db_not_found", "database not found: %s" % db_path)
    with _Reader(db_path) as reader:
        host_device = reader.setting("device_id")
    if host_device and host_device == device_id:
        raise BridgeError("agent_invalid", "agent device id must differ from host device id")
    writer_raw = _resolve_override(config, "writer_path", "MDC_WRITER_PATH")
    if not writer_raw:
        raise BridgeError("writer_unavailable", "MDC_WRITER_PATH is not configured")
    writer_path = os.path.abspath(os.path.expanduser(writer_raw))
    if not os.path.isfile(writer_path) or not os.access(writer_path, os.X_OK):
        raise BridgeError("writer_unavailable", "writer is missing or not executable: %s" % writer_path)
    probe_writer(writer_path, db_path)
    return {
        "mode": mode,
        "profile": profile,
        "agent_device_id": device_id,
        "agent_name": profile,
        "writer_path": writer_path,
        "db_path": db_path,
        "tooling_dir": tooling_dir,
        "tool_name": tool_name,
    }


def scope_tag():
    raw = os.environ.get("MDC_WRITE_TAG")
    if raw is None or raw == "":
        return None
    return raw


def scope_note_ids():
    raw = os.environ.get("MDC_WRITE_NOTE_IDS")
    if raw is None or raw.strip() == "":
        return None
    ids = set()
    for part in raw.split(","):
        token = part.strip()
        if not token:
            continue
        if not UUID_RE.match(token):
            raise BridgeError("invalid_arguments", "MDC_WRITE_NOTE_IDS must be comma-separated lowercase UUIDs")
        ids.add(token)
    return ids if ids else None


def check_scope(note_id, tags, is_create=False):
    allowed_ids = scope_note_ids()
    if allowed_ids is not None:
        if is_create:
            raise BridgeError("write_scope_denied", "create is disabled by MDC_WRITE_NOTE_IDS")
        if note_id not in allowed_ids:
            raise BridgeError("write_scope_denied", "note is outside MDC_WRITE_NOTE_IDS")
    required_tag = scope_tag()
    if required_tag is not None:
        if not any(isinstance(tag, str) and tag == required_tag for tag in (tags or [])):
            raise BridgeError("write_scope_denied", "note does not contain the required write-scope tag")


def _journal_line(change_id, profile, agent_device_id, tool, action, note_id, before_op_id, after_op_id, before_hash, after_hash, undo_of_change_id, source_op_id):
    harness = os.environ.get("MDC_HARNESS") or profile
    entry = {
        "v": 1,
        "change_id": change_id,
        "timestamp": int(time.time() * 1000),
        "profile": profile,
        "agent_device_id": agent_device_id,
        "harness": harness,
        "tool": tool,
        "action": action,
        "note_id": note_id,
        "before_op_id": before_op_id,
        "after_op_id": after_op_id,
        "before_hash": before_hash,
        "after_hash": after_hash,
        "undo_of_change_id": undo_of_change_id,
        "source_op_id": source_op_id,
    }
    model = os.environ.get("MDC_AGENT_MODEL")
    if model:
        entry["model"] = model
    return entry


def append_journal(tooling_dir, entry):
    try:
        _ensure_tooling_dir(tooling_dir)
        data = (_json_compact(entry) + "\n").encode("utf-8")
        lock_path = os.path.join(tooling_dir, "writes.lock")
        lock_fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT, 0o600)
        try:
            try:
                os.chmod(lock_path, 0o600)
            except OSError:
                pass
            fcntl.flock(lock_fd, fcntl.LOCK_EX)
            path = os.path.join(tooling_dir, "writes.jsonl")
            if os.path.isfile(path):
                try:
                    size = os.path.getsize(path)
                except OSError:
                    size = 0
                if size + len(data) > JOURNAL_MAX_BYTES:
                    for index in range(JOURNAL_KEEP, 1, -1):
                        src = path + "." + str(index - 1)
                        dst = path + "." + str(index)
                        if os.path.exists(src):
                            try:
                                os.replace(src, dst)
                            except OSError:
                                pass
                    try:
                        os.replace(path, path + ".1")
                    except OSError:
                        pass
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            try:
                try:
                    os.chmod(path, 0o600)
                except OSError:
                    pass
                os.write(fd, data)
                os.fsync(fd)
            finally:
                os.close(fd)
            return True
        finally:
            try:
                fcntl.flock(lock_fd, fcntl.LOCK_UN)
            except OSError:
                pass
            os.close(lock_fd)
    except OSError:
        return False


def journal_commit(tooling_dir, entry):
    ok = append_journal(tooling_dir, entry)
    if not ok:
        try:
            sys.stderr.write("mdc: journal append failed\n")
            sys.stderr.flush()
        except Exception:
            pass
    return ok


def _parse_change_id_result(result):
    return result


def _arg_required(args, keys):
    for key in keys:
        if key not in args:
            raise BridgeError("invalid_arguments", "missing required argument: %s" % key)


def _arg_note_id(value, label="id"):
    if type(value) is not str or not UUID_RE.match(value):
        raise BridgeError("invalid_arguments", "%s must be a lowercase UUID" % label)
    return value


def _arg_op_id(value, label):
    if type(value) is not str or not OP_ID_RE.match(value):
        raise BridgeError("invalid_arguments", "%s must be a lowercase op id" % label)
    return value


def _content_from_note(note):
    return {
        "title": note.get("title", "") if isinstance(note.get("title"), str) else "",
        "body": note.get("body", "") if isinstance(note.get("body"), str) else "",
        "tags": list(note.get("tags", [])) if isinstance(note.get("tags"), list) else [],
    }


def _op_content(op):
    if not isinstance(op, dict) or op.get("op") != "put":
        return None
    title = op.get("title") if isinstance(op.get("title"), str) else ""
    body = op.get("body") if isinstance(op.get("body"), str) else ""
    raw_tags = op.get("tags")
    tags = [t for t in raw_tags if isinstance(t, str)] if isinstance(raw_tags, list) else []
    return {"title": title, "body": body, "tags": tags}


def _conflict_details(note):
    revision = note.get("revision") if isinstance(note.get("revision"), str) and note.get("revision") else None
    return {
        "current_revision": revision,
        "deleted": bool(note.get("deleted")),
        "updated_at": int(note.get("updated_at") or 0),
    }


def _cas_check(note, expected_op_id):
    if note.get("revision") != expected_op_id:
        raise BridgeError("conflict", "note revision changed", _conflict_details(note))


def _extract_update_fields(args):
    fields = {}
    if "title" in args:
        fields["title"] = validate_title_arg(args["title"])
    if "body" in args:
        if type(args["body"]) is not str:
            raise BridgeError("invalid_arguments", "body must be a string")
        fields["body"] = args["body"]
    if "tags" in args:
        fields["tags"] = validate_tags_arg(args["tags"])
    if not fields:
        raise BridgeError("invalid_arguments", "at least one of title, body, tags is required")
    return fields


def _journal_for(ctx, change_id, action, note_id, before_op_id, after_op_id, before_hash, after_hash, undo_of_change_id, source_op_id):
    entry = _journal_line(
        change_id, ctx["profile"], ctx["agent_device_id"], ctx["tool_name"], action,
        note_id, before_op_id, after_op_id, before_hash, after_hash, undo_of_change_id, source_op_id,
    )
    return journal_commit(ctx["tooling_dir"], entry)


def create_note_impl(db_path, args, config=None):
    _check_keys(args, {"title", "body", "tags"})
    title = validate_title_arg(args.get("title", ""))
    body = validate_body_arg(args.get("body", ""))
    tags = validate_tags_arg(args.get("tags", []))
    content = {"title": title, "body": body, "tags": tags}
    ctx = require_write_context(db_path, "create_note", config)
    check_scope(None, tags, is_create=True)
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "create", change_id, content=content), "create"
    )
    diff_obj = build_diff({"title": "", "body": "", "tags": []}, content)
    undo = encode_undo_token(result["note_id"], change_id, "create", None, result["op_id"], None)
    journaled = _journal_for(
        ctx, change_id, "create", result["note_id"], None, result["op_id"],
        None, content_hash(content), None, None,
    )
    return built_put_response(change_id, "create", result, diff_obj, undo, None, journaled, content)


def append_note_impl(db_path, args, config=None):
    _check_keys(args, {"id", "expected_op_id", "text"})
    _arg_required(args, ["id", "expected_op_id", "text"])
    note_id = _arg_note_id(args["id"])
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    text = args["text"]
    if type(text) is not str:
        raise BridgeError("invalid_arguments", "text must be a string")
    if text == "":
        raise BridgeError("invalid_arguments", "text must be non-empty")
    ctx = require_write_context(db_path, "append_note", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    existing = current["body"]
    if existing == "":
        sep = ""
    elif existing.endswith("\n\n"):
        sep = ""
    elif existing.endswith("\n"):
        sep = "\n"
    else:
        sep = "\n\n"
    new_body = existing + sep + text
    new_content = validate_write_content(current["title"], new_body, current["tags"])
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "append", change_id, note_id=note_id, expected_op_id=expected, content=new_content), "append"
    )
    prev = result["previous_revision"] if result["previous_revision"] is not None else note["revision"]
    diff_obj = build_diff(current, new_content)
    undo = encode_undo_token(note_id, change_id, "append", prev, result["op_id"], None)
    journaled = _journal_for(
        ctx, change_id, "append", note_id, prev, result["op_id"],
        content_hash(current), content_hash(new_content), None, None,
    )
    return built_put_response(change_id, "append", result, diff_obj, undo, None, journaled, new_content)


def restore_note_impl(db_path, args, config=None):
    _check_keys(args, {"id", "version_op_id", "expected_op_id"})
    _arg_required(args, ["id", "version_op_id", "expected_op_id"])
    note_id = _arg_note_id(args["id"])
    version_op_id = _arg_op_id(args["version_op_id"], "version_op_id")
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    ctx = require_write_context(db_path, "restore_note", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
        ops = reader.list_ops(note_id) if note is not None else []
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    op = None
    for item in ops:
        if item["op"].get("op_id") == version_op_id:
            op = item["op"]
            break
    snapshot = _op_content(op)
    if snapshot is None:
        raise BridgeError("version_not_found", "version not found: %s" % version_op_id)
    snapshot = validate_write_content(snapshot["title"], snapshot["body"], snapshot["tags"])
    if snapshot == current:
        raise BridgeError("no_change", "resulting content is identical to the current note")
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "restore", change_id, note_id=note_id, expected_op_id=expected, source_op_id=version_op_id, content=snapshot), "restore"
    )
    prev = result["previous_revision"] if result["previous_revision"] is not None else note["revision"]
    diff_obj = build_diff(current, snapshot)
    undo = encode_undo_token(note_id, change_id, "restore", prev, result["op_id"], version_op_id)
    journaled = _journal_for(
        ctx, change_id, "restore", note_id, prev, result["op_id"],
        content_hash(current), content_hash(snapshot), None, version_op_id,
    )
    return built_put_response(change_id, "restore", result, diff_obj, undo, None, journaled, snapshot)


def preview_update_impl(db_path, args, config=None):
    _check_keys(args, {"id", "expected_op_id", "title", "body", "tags"})
    _arg_required(args, ["id", "expected_op_id"])
    note_id = _arg_note_id(args["id"])
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    fields = _extract_update_fields(args)
    ctx = require_write_context(db_path, "preview_update", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    resulting = {
        "title": fields.get("title", current["title"]),
        "body": fields.get("body", current["body"]),
        "tags": fields.get("tags", current["tags"]),
    }
    resulting = validate_write_content(resulting["title"], resulting["body"], resulting["tags"])
    if resulting == current:
        raise BridgeError("no_change", "resulting content is identical to the current note")
    token = make_change_token_update(note_id, expected, resulting["title"], resulting["body"], resulting["tags"])
    diff_obj = build_diff(current, resulting)
    return {
        "change_token": token,
        "id": note_id,
        "base_revision": note["revision"],
        "expected_op_id": expected,
        "title": diff_obj["title"],
        "tags": diff_obj["tags"],
        "body": diff_obj["body"],
        "before_hash": content_hash(current),
        "after_hash": content_hash(resulting),
    }


def apply_update_impl(db_path, args, config=None):
    _check_keys(args, {"change_token", "id", "expected_op_id", "title", "body", "tags"})
    _arg_required(args, ["change_token", "id", "expected_op_id"])
    change_token = args["change_token"]
    if type(change_token) is not str or not change_token or len(change_token) > MAX_CHANGE_TOKEN_LEN:
        raise BridgeError("invalid_arguments", "change_token must be a non-empty string")
    note_id = _arg_note_id(args["id"])
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    fields = _extract_update_fields(args)
    ctx = require_write_context(db_path, "apply_update", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    resulting = {
        "title": fields.get("title", current["title"]),
        "body": fields.get("body", current["body"]),
        "tags": fields.get("tags", current["tags"]),
    }
    resulting = validate_write_content(resulting["title"], resulting["body"], resulting["tags"])
    expected_token = make_change_token_update(note_id, expected, resulting["title"], resulting["body"], resulting["tags"])
    if change_token != expected_token:
        raise BridgeError("change_token_mismatch", "change token does not match supplied fields")
    if resulting == current:
        raise BridgeError("no_change", "resulting content is identical to the current note")
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "update", change_id, note_id=note_id, expected_op_id=expected, content=resulting), "update"
    )
    prev = result["previous_revision"] if result["previous_revision"] is not None else note["revision"]
    diff_obj = build_diff(current, resulting)
    undo = encode_undo_token(note_id, change_id, "update", prev, result["op_id"], None)
    journaled = _journal_for(
        ctx, change_id, "update", note_id, prev, result["op_id"],
        content_hash(current), content_hash(resulting), None, None,
    )
    return built_put_response(change_id, "update", result, diff_obj, undo, None, journaled, resulting)


def preview_delete_impl(db_path, args, config=None):
    _check_keys(args, {"id", "expected_op_id"})
    _arg_required(args, ["id", "expected_op_id"])
    note_id = _arg_note_id(args["id"])
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    ctx = require_write_context(db_path, "preview_delete", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    token = make_change_token_delete(note_id, expected)
    return {
        "change_token": token,
        "id": note_id,
        "base_revision": note["revision"],
        "expected_op_id": expected,
        "before": {
            "title": current["title"],
            "tags": current["tags"],
            "body_chars": len(current["body"]),
            "body_preview": snippet_prefix(current["body"]),
        },
    }


def apply_delete_impl(db_path, args, config=None):
    _check_keys(args, {"change_token", "id", "expected_op_id"})
    _arg_required(args, ["change_token", "id", "expected_op_id"])
    change_token = args["change_token"]
    if type(change_token) is not str or not change_token or len(change_token) > MAX_CHANGE_TOKEN_LEN:
        raise BridgeError("invalid_arguments", "change_token must be a non-empty string")
    note_id = _arg_note_id(args["id"])
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    ctx = require_write_context(db_path, "apply_delete", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if note.get("deleted"):
        raise BridgeError("note_deleted", "note is deleted: %s" % note_id)
    current = _content_from_note(note)
    check_scope(note_id, current["tags"], False)
    _cas_check(note, expected)
    expected_token = make_change_token_delete(note_id, expected)
    if change_token != expected_token:
        raise BridgeError("change_token_mismatch", "change token does not match supplied fields")
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "delete", change_id, note_id=note_id, expected_op_id=expected, content=None), "delete"
    )
    prev = result["previous_revision"] if result["previous_revision"] is not None else note["revision"]
    diff_obj = build_diff(current, {"title": "", "body": "", "tags": []})
    undo = encode_undo_token(note_id, change_id, "delete", prev, result["op_id"], None)
    journaled = _journal_for(
        ctx, change_id, "delete", note_id, prev, result["op_id"],
        content_hash(current), None, None, None,
    )
    return built_delete_response(change_id, "delete", result, diff_obj, undo, None, journaled)


def resurrect_note_impl(db_path, args, config=None):
    _check_keys(args, {"id", "version_op_id", "expected_op_id"})
    _arg_required(args, ["id", "version_op_id", "expected_op_id"])
    note_id = _arg_note_id(args["id"])
    version_op_id = _arg_op_id(args["version_op_id"], "version_op_id")
    expected = _arg_op_id(args["expected_op_id"], "expected_op_id")
    ctx = require_write_context(db_path, "resurrect_note", config)
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
        ops = reader.list_ops(note_id) if note is not None else []
    if note is None:
        raise BridgeError("note_not_found", "note not found: %s" % note_id)
    if not note.get("deleted"):
        raise BridgeError("not_deleted", "note is not deleted: %s" % note_id)
    _cas_check(note, expected)
    op = None
    for item in ops:
        if item["op"].get("op_id") == version_op_id:
            op = item["op"]
            break
    snapshot = _op_content(op)
    if snapshot is None:
        raise BridgeError("version_not_found", "version not found: %s" % version_op_id)
    snapshot = validate_write_content(snapshot["title"], snapshot["body"], snapshot["tags"])
    check_scope(note_id, snapshot["tags"], False)
    change_id = str(uuid.uuid4())
    result = _normalize_writer_result(
        _writer_request(ctx, "resurrect", change_id, note_id=note_id, expected_op_id=expected, source_op_id=version_op_id, content=snapshot), "resurrect"
    )
    prev = result["previous_revision"] if result["previous_revision"] is not None else expected
    diff_obj = build_diff({"title": "", "body": "", "tags": []}, snapshot)
    undo = encode_undo_token(note_id, change_id, "resurrect", expected, result["op_id"], version_op_id)
    journaled = _journal_for(
        ctx, change_id, "resurrect", note_id, prev, result["op_id"],
        None, content_hash(snapshot), None, version_op_id,
    )
    return built_put_response(change_id, "resurrect", result, diff_obj, undo, None, journaled, snapshot)


def undo_change_impl(db_path, args, config=None):
    _check_keys(args, {"undo_token"})
    _arg_required(args, ["undo_token"])
    token = args["undo_token"]
    if type(token) is not str:
        raise BridgeError("invalid_arguments", "undo_token must be a string")
    tok = decode_undo_token(token)
    ctx = require_write_context(db_path, "undo_change", config)
    note_id = tok["note_id"]
    action = tok["action"]
    after = tok["after_op_id"]
    before = tok["before_op_id"]
    source = tok["source_op_id"]
    with _Reader(db_path) as reader:
        note = reader.get_note_any(note_id)
        ops = reader.list_ops(note_id)
    if note is None:
        raise BridgeError("undo_invalid", "undo target note is missing")
    ops_by_id = {}
    for item in ops:
        op = item["op"]
        op_id = op.get("op_id")
        if isinstance(op_id, str):
            ops_by_id[op_id] = op
    after_op = ops_by_id.get(after)
    if after_op is None:
        raise BridgeError("undo_invalid", "referenced operation is missing")
    if action == "delete":
        if after_op.get("op") != "delete":
            raise BridgeError("undo_invalid", "referenced operation is not a delete")
    else:
        if after_op.get("op") != "put":
            raise BridgeError("undo_invalid", "referenced operation is not a put")
    before_op = None
    source_op = None
    if action == "create":
        if before is not None or source is not None:
            raise BridgeError("undo_invalid", "undo token fields are invalid")
    elif action in ("append", "update"):
        if before is None or source is not None:
            raise BridgeError("undo_invalid", "undo token fields are invalid")
        before_op = ops_by_id.get(before)
        if before_op is None or before_op.get("op") != "put":
            raise BridgeError("undo_invalid", "referenced operation is missing")
    elif action == "restore":
        if before is None or source is None:
            raise BridgeError("undo_invalid", "undo token fields are invalid")
        before_op = ops_by_id.get(before)
        source_op = ops_by_id.get(source)
        if before_op is None or before_op.get("op") != "put" or source_op is None or source_op.get("op") != "put":
            raise BridgeError("undo_invalid", "referenced operation is missing")
    elif action == "delete":
        if before is None or source is not None:
            raise BridgeError("undo_invalid", "undo token fields are invalid")
        before_op = ops_by_id.get(before)
        if before_op is None or before_op.get("op") != "put":
            raise BridgeError("undo_invalid", "referenced operation is missing")
    elif action == "resurrect":
        if before is None or source is None:
            raise BridgeError("undo_invalid", "undo token fields are invalid")
        before_op = ops_by_id.get(before)
        source_op = ops_by_id.get(source)
        if before_op is None or before_op.get("op") != "delete" or source_op is None or source_op.get("op") != "put":
            raise BridgeError("undo_invalid", "referenced operation is missing")
    is_live = not bool(note.get("deleted"))
    current_revision = note.get("revision")
    if action == "delete":
        if is_live or current_revision != after:
            raise BridgeError("undo_conflict", "undo token no longer matches current state", _conflict_details(note))
    else:
        if not is_live or current_revision != after:
            raise BridgeError("undo_conflict", "undo token no longer matches current state", _conflict_details(note))
    current_content = _content_from_note(note)
    if action == "delete":
        scope_tags = _op_content(before_op)["tags"]
    else:
        scope_tags = current_content["tags"]
    check_scope(note_id, scope_tags, False)
    change_id = str(uuid.uuid4())
    empty_content = {"title": "", "body": "", "tags": []}
    if action in ("create", "resurrect"):
        before_content = current_content
        result = _normalize_writer_result(
            _writer_request(ctx, "delete", change_id, note_id=note_id, expected_op_id=after, content=None), "undo"
        )
        diff_obj = build_diff(before_content, empty_content)
        new_token = encode_undo_token(note_id, change_id, "delete", after, result["op_id"], None)
        journaled = _journal_for(
            ctx, change_id, "undo", note_id, after, result["op_id"],
            content_hash(before_content), None, tok["change_id"], None,
        )
        return built_delete_response(change_id, "undo", result, diff_obj, new_token, tok["change_id"], journaled)
    if action in ("append", "update", "restore"):
        before_content = current_content
        snapshot = _op_content(before_op)
        result = _normalize_writer_result(
            _writer_request(ctx, "restore", change_id, note_id=note_id, expected_op_id=after, source_op_id=before, content=snapshot), "undo"
        )
        diff_obj = build_diff(before_content, snapshot)
        new_token = encode_undo_token(note_id, change_id, "restore", after, result["op_id"], before)
        journaled = _journal_for(
            ctx, change_id, "undo", note_id, after, result["op_id"],
            content_hash(before_content), content_hash(snapshot), tok["change_id"], before,
        )
        return built_put_response(change_id, "undo", result, diff_obj, new_token, tok["change_id"], journaled, snapshot)
    if action == "delete":
        before_content = empty_content
        snapshot = _op_content(before_op)
        result = _normalize_writer_result(
            _writer_request(ctx, "resurrect", change_id, note_id=note_id, expected_op_id=after, source_op_id=before, content=snapshot), "undo"
        )
        diff_obj = build_diff(before_content, snapshot)
        new_token = encode_undo_token(note_id, change_id, "resurrect", after, result["op_id"], before)
        journaled = _journal_for(
            ctx, change_id, "undo", note_id, after, result["op_id"],
            None, content_hash(snapshot), tok["change_id"], before,
        )
        return built_put_response(change_id, "undo", result, diff_obj, new_token, tok["change_id"], journaled, snapshot)
    raise BridgeError("undo_invalid", "undo token action is invalid")


def call_write_tool(db_path, name, args, config=None):
    if name == "create_note":
        return create_note_impl(db_path, args, config)
    if name == "append_note":
        return append_note_impl(db_path, args, config)
    if name == "restore_note":
        return restore_note_impl(db_path, args, config)
    if name == "undo_change":
        return undo_change_impl(db_path, args, config)
    if name == "preview_update":
        return preview_update_impl(db_path, args, config)
    if name == "apply_update":
        return apply_update_impl(db_path, args, config)
    if name == "preview_delete":
        return preview_delete_impl(db_path, args, config)
    if name == "apply_delete":
        return apply_delete_impl(db_path, args, config)
    if name == "resurrect_note":
        return resurrect_note_impl(db_path, args, config)
    raise BridgeError("invalid_arguments", "unknown tool: %s" % name)


def _host_device_id_if_db(db_path):
    if not os.path.isfile(db_path):
        return None
    try:
        with _Reader(db_path) as reader:
            return reader.setting("device_id")
    except BridgeError:
        return None


def agent_init_impl(db_path, tooling_dir, writer_path, profile, display_name=None):
    if type(profile) is not str or not AGENT_SLUG_RE.match(profile):
        raise BridgeError("invalid_arguments", "agent name must match ^[a-z0-9][a-z0-9._-]{0,31}$")
    if display_name is None or display_name == "":
        display = profile
    else:
        if type(display_name) is not str or len(display_name) > 64:
            raise BridgeError("invalid_arguments", "display name must be at most 64 characters")
        display = display_name
    registry = load_registry(tooling_dir)
    existing = find_agent(registry, profile)
    if existing is not None:
        rec = existing
    else:
        existing_ids = set()
        for agent in registry["agents"]:
            if isinstance(agent, dict) and isinstance(agent.get("device_id"), str):
                existing_ids.add(agent["device_id"])
        host_device = _host_device_id_if_db(db_path)
        device_id = str(uuid.uuid4())
        while device_id in existing_ids or (host_device and device_id == host_device):
            device_id = str(uuid.uuid4())
        now = int(time.time() * 1000)
        rec = {
            "profile": profile,
            "display_name": display,
            "device_id": device_id,
            "created_at": now,
            "updated_at": now,
        }
        registry["agents"].append(rec)
        save_registry(tooling_dir, registry)
    state = None
    raw_writer = writer_path if writer_path is not None else os.environ.get("MDC_WRITER_PATH")
    if raw_writer and os.path.isfile(db_path):
        writer_abs = os.path.abspath(os.path.expanduser(raw_writer))
        if os.path.isfile(writer_abs) and os.access(writer_abs, os.X_OK):
            try:
                state = writer_ensure_agent_state(writer_abs, db_path, rec["device_id"], profile, False)
            except Exception:
                state = None
    return {
        "agent": rec,
        "state": state,
        "state_queued": bool(isinstance(state, dict) and state.get("queued")),
    }


def agent_list_impl(tooling_dir):
    registry = load_registry(tooling_dir)
    return {"v": 1, "agents": registry.get("agents", [])}


def agent_show_impl(db_path, tooling_dir, profile):
    if type(profile) is not str or not AGENT_SLUG_RE.match(profile):
        raise BridgeError("invalid_arguments", "agent name must match ^[a-z0-9][a-z0-9._-]{0,31}$")
    registry = load_registry(tooling_dir)
    agent = find_agent(registry, profile)
    if agent is None:
        raise BridgeError("agent_not_registered", "agent profile is not registered: %s" % profile)
    device_id = agent.get("device_id")
    if type(device_id) is not str or not UUID_RE.match(device_id):
        raise BridgeError("agent_invalid", "agent profile has invalid device id")
    with _Reader(db_path) as reader:
        exists = reader.has_client_state(device_id)
        pending = reader.outbox_pending_for_device(device_id)
    return {
        "agent": agent,
        "roster_record_exists": exists,
        "outbox_pending": pending,
    }


def startup_ensure_agent_state(db_path, config=None):
    if current_write_mode() not in ("append", "full"):
        return
    try:
        profile = _resolve_override(config, "agent_profile", "MDC_AGENT_PROFILE")
        if not profile:
            return
        tooling_dir = resolve_tooling_dir(config)
        agent = find_agent(load_registry(tooling_dir), profile)
        if agent is None:
            return
        device_id = agent.get("device_id")
        if type(device_id) is not str or not AGENT_DEVICE_ID_RE.match(device_id):
            return
        writer_raw = _resolve_override(config, "writer_path", "MDC_WRITER_PATH")
        if not writer_raw:
            return
        writer_path = os.path.abspath(os.path.expanduser(writer_raw))
        if not os.path.isfile(writer_path) or not os.access(writer_path, os.X_OK):
            return
        if not os.path.isfile(db_path):
            return
        with _Reader(db_path) as reader:
            host_device = reader.setting("device_id")
        if host_device and host_device == device_id:
            return
        probe_writer(writer_path, db_path)
        writer_ensure_agent_state(writer_path, db_path, device_id, profile, False)
    except Exception:
        return

ANNOTATIONS = {
    "readOnlyHint": True,
    "destructiveHint": False,
    "idempotentHint": True,
    "openWorldHint": False,
}

UUID_PATTERN = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
OP_ID_PATTERN = "^[0-9a-f]{16,64}$"


def _write_annotations(destructive):
    return {
        "readOnlyHint": False,
        "destructiveHint": bool(destructive),
        "idempotentHint": False,
        "openWorldHint": False,
    }


def _uuid_prop(description):
    return {
        "type": "string",
        "minLength": 36,
        "maxLength": 36,
        "pattern": UUID_PATTERN,
        "description": description,
    }


def _op_id_prop(description):
    return {
        "type": "string",
        "minLength": 16,
        "maxLength": 64,
        "pattern": OP_ID_PATTERN,
        "description": description,
    }


def _title_prop(description, with_default=False):
    prop = {"type": "string", "maxLength": MAX_WRITE_TITLE_CHARS, "description": description}
    if with_default:
        prop["default"] = ""
    return prop


def _body_prop(description, with_default=False):
    prop = {
        "type": "string",
        "description": description + " UTF-8 size is limited by MDC_MAX_WRITE_BODY_BYTES.",
    }
    if with_default:
        prop["default"] = ""
    return prop


def _tags_prop(description, with_default=False):
    prop = {
        "type": "array",
        "items": {"type": "string", "minLength": 1, "maxLength": MAX_WRITE_TAG_CHARS},
        "maxItems": MAX_WRITE_TAGS,
        "description": description,
    }
    if with_default:
        prop["default"] = []
    return prop


READ_TOOLS = [
    {
        "name": "search_notes",
        "description": (
            "Search the user's local Markdown City notes (read-only). Returns compact "
            "summaries with snippets, ids, and revisions; call get_note with an id for the full "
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
            "and metadata with its current revision (read-only). Large bodies may be "
            "truncated with body_truncated=true."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {
                    "type": "string",
                    "minLength": 36,
                    "maxLength": 36,
                    "pattern": UUID_PATTERN,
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
            "summaries with revisions, newest first (read-only). Use search_notes to find "
            "content by keyword."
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
    {
        "name": "get_note_history",
        "description": (
            "Read all Note Operations for one Markdown City note (puts and deletes, "
            "newest first) with attribution, action, timestamps, previews, and optional "
            "bodies (read-only). Works for live and deleted notes."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "string", "pattern": UUID_PATTERN},
                "limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 20},
                "offset": {"type": "integer", "minimum": 0, "maximum": 100000, "default": 0},
                "include_body": {"type": "boolean", "default": False},
            },
            "required": ["id"],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
]

WRITE_TOOL_DEFS = {
    "create_note": {
        "name": "create_note",
        "description": (
            "Create a new note as an attributed, reversible Note Operation. Returns the "
            "new revision, note, diff, undo token, and journal status."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": _title_prop("Note title (optional, default empty).", True),
                "body": _body_prop("Markdown body (optional, default empty).", True),
                "tags": _tags_prop("Tag list (optional, default empty).", True),
            },
            "required": [],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(False),
    },
    "append_note": {
        "name": "append_note",
        "description": (
            "Append text to a live note using compare-and-swap on expected_op_id. "
            "Returns the new revision, note, diff, and undo token."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": _uuid_prop("Note id."),
                "expected_op_id": _op_id_prop("Current revision from get_note/search_notes/list_recent."),
                "text": {"type": "string", "minLength": 1, "description": "Text to append verbatim."},
            },
            "required": ["id", "expected_op_id", "text"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(False),
    },
    "restore_note": {
        "name": "restore_note",
        "description": (
            "Restore the title/body/tags of a prior put revision onto a live note as a new "
            "Note Operation using compare-and-swap. Returns the new revision, note, diff, "
            "and undo token."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": _uuid_prop("Note id."),
                "version_op_id": _op_id_prop("Historical put revision to restore."),
                "expected_op_id": _op_id_prop("Current revision for compare-and-swap."),
            },
            "required": ["id", "version_op_id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(False),
    },
    "undo_change": {
        "name": "undo_change",
        "description": (
            "Undo a previous change using its undo token if the token still matches the "
            "current state. Writes a new attributed Note Operation and returns a new undo "
            "token."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "undo_token": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": MAX_UNDO_TOKEN_LEN,
                    "description": "Undo token returned by an earlier change.",
                }
            },
            "required": ["undo_token"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(False),
    },
    "preview_update": {
        "name": "preview_update",
        "description": (
            "Preview an overwriting update without writing: validates expected_op_id, "
            "computes the resulting full content, diff, hashes, and a change token binding "
            "the supplied fields and base revision."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": _uuid_prop("Note id."),
                "expected_op_id": _op_id_prop("Current revision for compare-and-swap."),
                "title": _title_prop("Replacement title (optional; omitted fields are preserved)."),
                "body": _body_prop("Replacement body (optional; omitted fields are preserved)."),
                "tags": _tags_prop("Replacement tags (optional; omitted fields are preserved)."),
            },
            "required": ["id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    "apply_update": {
        "name": "apply_update",
        "description": (
            "Apply an overwriting update only when change_token matches the supplied "
            "fields and base revision, writing a new attributed Note Operation."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "change_token": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": MAX_CHANGE_TOKEN_LEN,
                    "description": "Change token from preview_update.",
                },
                "id": _uuid_prop("Note id."),
                "expected_op_id": _op_id_prop("Current revision for compare-and-swap."),
                "title": _title_prop("Replacement title (must match preview_update)."),
                "body": _body_prop("Replacement body (must match preview_update)."),
                "tags": _tags_prop("Replacement tags (must match preview_update)."),
            },
            "required": ["change_token", "id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(True),
    },
    "preview_delete": {
        "name": "preview_delete",
        "description": (
            "Preview deleting a note without writing: validates expected_op_id and returns "
            "a change token plus the before metadata."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": _uuid_prop("Note id."),
                "expected_op_id": _op_id_prop("Current revision for compare-and-swap."),
            },
            "required": ["id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": ANNOTATIONS,
    },
    "apply_delete": {
        "name": "apply_delete",
        "description": (
            "Delete a note only when change_token matches the id and expected_op_id, "
            "writing an attributed delete Note Operation with an undo token."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "change_token": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": MAX_CHANGE_TOKEN_LEN,
                    "description": "Change token from preview_delete.",
                },
                "id": _uuid_prop("Note id."),
                "expected_op_id": _op_id_prop("Current revision for compare-and-swap."),
            },
            "required": ["change_token", "id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(True),
    },
    "resurrect_note": {
        "name": "resurrect_note",
        "description": (
            "Restore a deleted note by writing a new put Note Operation from a historical "
            "put revision, using compare-and-swap against the delete revision."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": _uuid_prop("Note id."),
                "version_op_id": _op_id_prop("Historical put revision to resurrect."),
                "expected_op_id": _op_id_prop("Current delete revision for compare-and-swap."),
            },
            "required": ["id", "version_op_id", "expected_op_id"],
            "additionalProperties": False,
        },
        "annotations": _write_annotations(False),
    },
}

READ_TOOL_NAMES = {tool["name"] for tool in READ_TOOLS}
ALL_TOOL_NAMES = READ_TOOL_NAMES | set(ALL_WRITE_TOOLS)
TOOLS = READ_TOOLS
TOOL_NAMES = ALL_TOOL_NAMES


def exposed_tools(config=None):
    tools = list(READ_TOOLS)
    mode = current_write_mode()
    if mode == "append":
        tools.extend(WRITE_TOOL_DEFS[name] for name in APPEND_TOOLS)
    elif mode == "full":
        tools.extend(WRITE_TOOL_DEFS[name] for name in ALL_WRITE_TOOLS)
    return tools


def server_instructions():
    if current_write_mode() in ("append", "full"):
        return WRITE_INSTRUCTIONS
    return INSTRUCTIONS


def call_tool(db_path, name, args, config=None):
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
    if name == "get_note_history":
        note_id, limit, offset, include_body = _validate_history_args(args)
        return get_note_history_impl(db_path, note_id, limit, offset, include_body)
    if name in ALL_WRITE_TOOLS:
        return call_write_tool(db_path, name, args, config)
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


def _handle_message(db_path, msg, config=None):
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
            "instructions": server_instructions(),
        }
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": result})
    elif method == "ping":
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": {}})
    elif method == "tools/list":
        _mcp_write({"jsonrpc": "2.0", "id": id_, "result": {"tools": exposed_tools(config)}})
    elif method == "tools/call":
        if not isinstance(params, dict):
            _mcp_write(_mcp_error(id_, -32602, "invalid params"))
            return
        name = params.get("name")
        if not isinstance(name, str) or not name:
            _mcp_write(_mcp_error(id_, -32602, "invalid params: missing tool name"))
            return
        if name not in ALL_TOOL_NAMES:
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
            envelope = call_tool(db_path, name, arguments, config)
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


def run_mcp(db_path, config=None):
    try:
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    except (AttributeError, ValueError):
        pass
    startup_ensure_agent_state(db_path, config)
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
        _handle_message(db_path, msg, config)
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


def _parse_flags(cmd, tokens, allowed, bool_flags=()):
    out = {}
    bool_set = set(bool_flags)
    i = 0
    while i < len(tokens):
        token = tokens[i]
        if token in bool_set:
            out[token[2:].replace("-", "_")] = True
            i += 1
            continue
        if token not in allowed:
            raise BridgeError("invalid_arguments", "unknown argument for %s: %s" % (cmd, token))
        if i + 1 >= len(tokens):
            raise BridgeError("invalid_arguments", "missing value for %s" % token)
        out[token[2:].replace("-", "_")] = tokens[i + 1]
        i += 2
    return out


def _parse_command_flags(cmd, tokens, allowed):
    return _parse_flags(cmd, tokens, allowed)


def _parse_int_flag(name, raw):
    if not re.fullmatch(r"[+-]?[0-9]+", raw.strip()):
        raise BridgeError("invalid_arguments", "%s must be an integer" % name)
    return int(raw, 10)


def _read_cli_text_file(value, flag):
    try:
        if value == "-":
            data = sys.stdin.buffer.read()
        else:
            with open(value, "rb") as f:
                data = f.read()
    except OSError as exc:
        raise BridgeError("invalid_arguments", "cannot read %s: %s" % (flag, exc))
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise BridgeError("invalid_arguments", "%s must be UTF-8 text" % flag)


def _cli_tags_from_flags(raw):
    if "tags" in raw and "tags_json" in raw:
        raise BridgeError("invalid_arguments", "use only one of --tags or --tags-json")
    if "tags_json" in raw:
        try:
            value = json.loads(raw["tags_json"])
        except ValueError:
            raise BridgeError("invalid_arguments", "--tags-json must be a JSON array of strings")
        if not isinstance(value, list) or not all(isinstance(t, str) for t in value):
            raise BridgeError("invalid_arguments", "--tags-json must be a JSON array of strings")
        return value
    if "tags" in raw:
        raw_tags = raw["tags"]
        if raw_tags.strip() == "":
            return []
        return [part.strip() for part in raw_tags.split(",") if part.strip() != ""]
    return None


def _cli_fields_from_flags(raw, require_any):
    args = {}
    if "title" in raw:
        args["title"] = raw["title"]
    if "body" in raw and "body_file" in raw:
        raise BridgeError("invalid_arguments", "use only one of --body or --body-file")
    if "body" in raw:
        args["body"] = raw["body"]
    elif "body_file" in raw:
        args["body"] = _read_cli_text_file(raw["body_file"], "--body-file")
    tags = _cli_tags_from_flags(raw)
    if tags is not None:
        args["tags"] = tags
    if require_any and not any(key in args for key in ("title", "body", "tags")):
        raise BridgeError("invalid_arguments", "at least one of --title, --body/--body-file, --tags/--tags-json is required")
    return args


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    db_arg = None
    pretty = False
    tooling_arg = None
    writer_arg = None
    profile_arg = None
    try:
        idx = 0
        while idx < len(argv):
            token = argv[idx]
            if token == "--pretty":
                pretty = True
                idx += 1
                continue
            if token in ("--db", "--tooling-dir", "--writer", "--agent-profile"):
                if idx + 1 >= len(argv):
                    raise BridgeError("invalid_arguments", "missing value for %s" % token)
                value = argv[idx + 1]
                if token == "--db":
                    db_arg = value
                elif token == "--tooling-dir":
                    tooling_arg = value
                elif token == "--writer":
                    writer_arg = value
                else:
                    profile_arg = value
                idx += 2
                continue
            if token.startswith("--"):
                raise BridgeError("invalid_arguments", "unknown global option: %s" % token)
            break
        if idx >= len(argv):
            raise BridgeError(
                "invalid_arguments",
                "usage: mdc.py [--db PATH] [--pretty] [--tooling-dir PATH] [--writer PATH] [--agent-profile NAME] <search|get|recent|tags|status|history|agent|create|append|preview-update|apply-update|restore|undo|preview-delete|apply-delete|resurrect|mcp> ...",
            )
        cmd = argv[idx]
        rest = argv[idx + 1:]
        db_path = resolve_db_path(db_arg)
        config = {
            "tooling_dir": os.path.abspath(os.path.expanduser(tooling_arg)) if tooling_arg else None,
            "writer_path": os.path.abspath(os.path.expanduser(writer_arg)) if writer_arg else None,
            "agent_profile": profile_arg if profile_arg is not None else None,
        }
        if cmd == "search":
            raw = _parse_flags(cmd, rest, {"--query", "--tag", "--limit", "--offset"})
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
            raw = _parse_flags(cmd, rest, {"--id"})
            if "id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --id")
            note_id = validate_note_id(raw["id"])
            _print_json(get_note_impl(db_path, note_id), pretty)
            return 0
        if cmd == "recent":
            raw = _parse_flags(cmd, rest, {"--tag", "--limit", "--offset"})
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
        if cmd == "history":
            raw = _parse_flags(cmd, rest, {"--id", "--limit", "--offset"}, {"--include-body"})
            args = {}
            if "id" in raw:
                args["id"] = raw["id"]
            if "limit" in raw:
                args["limit"] = _parse_int_flag("limit", raw["limit"])
            if "offset" in raw:
                args["offset"] = _parse_int_flag("offset", raw["offset"])
            if raw.get("include_body"):
                args["include_body"] = True
            note_id, limit, offset, include_body = _validate_history_args(args)
            _print_json(get_note_history_impl(db_path, note_id, limit, offset, include_body), pretty)
            return 0
        if cmd == "agent":
            if not rest:
                raise BridgeError("invalid_arguments", "usage: agent <init|list|show> ...")
            sub = rest[0]
            subrest = rest[1:]
            if sub == "init":
                raw = _parse_flags("agent init", subrest, {"--name", "--display-name"})
                if "name" not in raw:
                    raise BridgeError("invalid_arguments", "missing required argument: --name")
                result = agent_init_impl(
                    db_path, resolve_tooling_dir(config), config.get("writer_path"),
                    raw["name"], raw.get("display_name"),
                )
                _print_json(result, pretty)
                return 0
            if sub == "list":
                if subrest:
                    raise BridgeError("invalid_arguments", "unknown argument for agent list: %s" % subrest[0])
                _print_json(agent_list_impl(resolve_tooling_dir(config)), pretty)
                return 0
            if sub == "show":
                raw = _parse_flags("agent show", subrest, {"--name"})
                if "name" not in raw:
                    raise BridgeError("invalid_arguments", "missing required argument: --name")
                result = agent_show_impl(db_path, resolve_tooling_dir(config), raw["name"])
                _print_json(result, pretty)
                return 0
            raise BridgeError("invalid_arguments", "unknown agent command: %s" % sub)
        if cmd == "create":
            raw = _parse_flags(cmd, rest, {"--title", "--body", "--body-file", "--tags", "--tags-json"})
            args = _cli_fields_from_flags(raw, False)
            _print_json(call_tool(db_path, "create_note", args, config), pretty)
            return 0
        if cmd == "append":
            raw = _parse_flags(cmd, rest, {"--id", "--expected-op-id", "--text", "--text-file"})
            if "id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --id")
            if "expected_op_id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --expected-op-id")
            if "text" in raw and "text_file" in raw:
                raise BridgeError("invalid_arguments", "use only one of --text or --text-file")
            if "text" in raw:
                text = raw["text"]
            elif "text_file" in raw:
                text = _read_cli_text_file(raw["text_file"], "--text-file")
            else:
                raise BridgeError("invalid_arguments", "missing required argument: --text or --text-file")
            args = {"id": raw["id"], "expected_op_id": raw["expected_op_id"], "text": text}
            _print_json(call_tool(db_path, "append_note", args, config), pretty)
            return 0
        if cmd in ("preview-update", "apply-update"):
            allowed = {"--change-token", "--id", "--expected-op-id", "--title", "--body", "--body-file", "--tags", "--tags-json"}
            if cmd == "preview-update":
                allowed = {"--id", "--expected-op-id", "--title", "--body", "--body-file", "--tags", "--tags-json"}
            raw = _parse_flags(cmd, rest, allowed)
            if cmd == "apply-update" and "change_token" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --change-token")
            if "id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --id")
            if "expected_op_id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --expected-op-id")
            args = _cli_fields_from_flags(raw, True)
            args["id"] = raw["id"]
            args["expected_op_id"] = raw["expected_op_id"]
            if cmd == "apply-update":
                args["change_token"] = raw["change_token"]
                _print_json(call_tool(db_path, "apply_update", args, config), pretty)
            else:
                _print_json(call_tool(db_path, "preview_update", args, config), pretty)
            return 0
        if cmd == "restore":
            raw = _parse_flags(cmd, rest, {"--id", "--version-op-id", "--expected-op-id"})
            for flag, key in (("--id", "id"), ("--version-op-id", "version_op_id"), ("--expected-op-id", "expected_op_id")):
                if key not in raw:
                    raise BridgeError("invalid_arguments", "missing required argument: %s" % flag)
            args = {"id": raw["id"], "version_op_id": raw["version_op_id"], "expected_op_id": raw["expected_op_id"]}
            _print_json(call_tool(db_path, "restore_note", args, config), pretty)
            return 0
        if cmd == "undo":
            raw = _parse_flags(cmd, rest, {"--undo-token"})
            if "undo_token" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --undo-token")
            _print_json(call_tool(db_path, "undo_change", {"undo_token": raw["undo_token"]}, config), pretty)
            return 0
        if cmd == "preview-delete":
            raw = _parse_flags(cmd, rest, {"--id", "--expected-op-id"})
            if "id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --id")
            if "expected_op_id" not in raw:
                raise BridgeError("invalid_arguments", "missing required argument: --expected-op-id")
            args = {"id": raw["id"], "expected_op_id": raw["expected_op_id"]}
            _print_json(call_tool(db_path, "preview_delete", args, config), pretty)
            return 0
        if cmd == "apply-delete":
            raw = _parse_flags(cmd, rest, {"--change-token", "--id", "--expected-op-id"})
            for flag, key in (("--change-token", "change_token"), ("--id", "id"), ("--expected-op-id", "expected_op_id")):
                if key not in raw:
                    raise BridgeError("invalid_arguments", "missing required argument: %s" % flag)
            args = {"change_token": raw["change_token"], "id": raw["id"], "expected_op_id": raw["expected_op_id"]}
            _print_json(call_tool(db_path, "apply_delete", args, config), pretty)
            return 0
        if cmd == "resurrect":
            raw = _parse_flags(cmd, rest, {"--id", "--version-op-id", "--expected-op-id"})
            for flag, key in (("--id", "id"), ("--version-op-id", "version_op_id"), ("--expected-op-id", "expected_op_id")):
                if key not in raw:
                    raise BridgeError("invalid_arguments", "missing required argument: %s" % flag)
            args = {"id": raw["id"], "version_op_id": raw["version_op_id"], "expected_op_id": raw["expected_op_id"]}
            _print_json(call_tool(db_path, "resurrect_note", args, config), pretty)
            return 0
        if cmd == "mcp":
            if rest:
                raise BridgeError("invalid_arguments", "mcp takes no arguments")
            return run_mcp(db_path, config)
        raise BridgeError("invalid_arguments", "unknown command: %s" % cmd)
    except BridgeError as err:
        if err.code == "invalid_arguments":
            exit_code = 2
        elif err.code in ("conflict", "undo_conflict"):
            exit_code = 3
        else:
            exit_code = 1
        return _cli_error(err, exit_code)
    except Exception as exc:
        if os.environ.get("MDC_DEBUG") == "1":
            print("mdc: internal error: %s" % exc, file=sys.stderr)
        return _cli_error(BridgeError("internal_error", "unexpected internal error"), 1)


if __name__ == "__main__":
    sys.exit(main())
