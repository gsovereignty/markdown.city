#!/usr/bin/env python3
"""Tests for tools/notes-bridge/mdc.py (see docs/NOTES_BRIDGE_SPEC.md §9)."""

import datetime
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
MDC = os.path.join(HERE, "mdc.py")
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))

BASE = 1766700000000

FULL_SCHEMA = """
CREATE TABLE IF NOT EXISTS notes(
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    tags TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    win_ts INTEGER NOT NULL,
    win_rank INTEGER NOT NULL,
    win_device TEXT NOT NULL,
    win_op_id TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS ops(
    note_id TEXT NOT NULL,
    op_id TEXT NOT NULL,
    rumor_id TEXT NOT NULL UNIQUE,
    op_json TEXT NOT NULL,
    ts INTEGER NOT NULL,
    rank INTEGER NOT NULL,
    device TEXT NOT NULL,
    PRIMARY KEY(note_id, op_id)
);
CREATE TABLE IF NOT EXISTS outbox(
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id TEXT NOT NULL,
    op_id TEXT NOT NULL,
    wrap_event_id TEXT NOT NULL UNIQUE,
    wrap_json TEXT NOT NULL,
    published INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS processed_events(
    event_id TEXT PRIMARY KEY,
    received_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS settings(
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS note_meta(
    note_id TEXT NOT NULL,
    op_id TEXT NOT NULL,
    rumor_id TEXT NOT NULL UNIQUE,
    content_hash TEXT NOT NULL,
    sidecar_json TEXT NOT NULL,
    generated_at INTEGER NOT NULL,
    device TEXT NOT NULL,
    PRIMARY KEY(note_id, op_id)
);
CREATE TABLE IF NOT EXISTS client_states(
    device_id TEXT PRIMARY KEY,
    rumor_id TEXT NOT NULL UNIQUE,
    platform TEXT NOT NULL,
    version_name TEXT NOT NULL,
    version_code INTEGER NOT NULL,
    git_commit TEXT NOT NULL,
    build_type TEXT NOT NULL,
    capabilities_json TEXT NOT NULL,
    seq INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    last_synced_at INTEGER NOT NULL,
    state_json TEXT NOT NULL,
    received_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(deleted, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_processed ON processed_events(event_id);
CREATE INDEX IF NOT EXISTS idx_note_meta_lookup ON note_meta(note_id, content_hash);
"""


def nid(n):
    return "00000000-0000-4000-8000-%012d" % n


def fixture_notes():
    return [
        dict(id=nid(1), title="Alpha Note", body="# Alpha\nHello World todo and CAF\u00c9 \u00fcber stra\u00dfe", tags=["todo", "work"], created_at=BASE - 1000, updated_at=BASE + 2000),
        dict(id=nid(2), title="Beta", body="line one\nline   two **bold** with 50%_off\\path", tags=["ideas"], created_at=BASE - 2000, updated_at=BASE + 3000),
        dict(id=nid(3), title="\u00dcber Note", body="\u00dcBER content CAF\u00c9", tags=["todo"], created_at=BASE - 3000, updated_at=BASE + 3000),
        dict(id=nid(4), title="Tag only", body="plain body no match", tags=["special-tag"], created_at=BASE - 4000, updated_at=BASE + 4000),
        dict(id=nid(5), title="Long", body=("A" * 1000) + "\n\nneedle in long" + ("B" * 500), tags=[], created_at=BASE - 5000, updated_at=BASE + 5000),
        dict(id=nid(6), title="Empty", body="", tags=[], created_at=BASE - 6000, updated_at=BASE + 500),
        dict(id=nid(7), title="Bad tags", body="malformed tags note", tags="not-json", created_at=BASE - 7000, updated_at=BASE + 800),
        dict(id=nid(8), title="Deleted", body="deleted secret", tags=["todo"], created_at=BASE - 8000, updated_at=BASE + 9000, deleted=1),
        dict(id=nid(9), title="Percent", body="100% done _under_ back\\slash", tags=["todo"], created_at=BASE - 9000, updated_at=BASE + 900),
        dict(id=nid(10), title="Equal A", body="tie", tags=[], created_at=BASE - 11000, updated_at=BASE + 1000),
        dict(id=nid(11), title="Equal B", body="tie", tags=[], created_at=BASE - 12000, updated_at=BASE + 1000),
    ]


LIVE_IDS = [nid(n) for n in (5, 4, 2, 3, 1, 10, 11, 9, 7, 6)]  # updated_at DESC, id ASC


def make_fixture(path, notes=None):
    conn = sqlite3.connect(path)
    conn.executescript(FULL_SCHEMA)
    conn.execute("INSERT INTO settings(key,value) VALUES('schema_version','3')")
    for n in (fixture_notes() if notes is None else notes):
        tags = n.get("tags", [])
        tags_json = tags if isinstance(tags, str) else json.dumps(tags)
        conn.execute(
            "INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) "
            "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
            (
                n["id"], n["title"], n["body"], tags_json, n["created_at"], n["updated_at"],
                n.get("deleted", 0), n["updated_at"], 0, "test-device", "op" + n["id"][-12:],
            ),
        )
    conn.commit()
    conn.close()


def expected_iso(ms):
    dt = datetime.datetime.fromtimestamp(ms / 1000.0, tz=datetime.timezone.utc)
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (dt.microsecond // 1000)


def run_mdc(db, args, env=None):
    cmd = [sys.executable, MDC]
    if db is not None:
        cmd += ["--db", db]
    cmd += list(args)
    full_env = os.environ.copy()
    full_env.pop("MDC_DB_PATH", None)
    full_env.pop("MDC_MAX_BODY_CHARS", None)
    full_env.pop("MDC_DEBUG", None)
    if env:
        full_env.update(env)
    p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", env=full_env)
    return p.returncode, p.stdout, p.stderr


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


class CliTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "fixture.sqlite")
        make_fixture(self.db)

    def cli(self, *args, env=None, expect=0):
        rc, out, err = run_mdc(self.db, args, env=env)
        self.assertEqual(rc, expect, "args=%r stdout=%r stderr=%r" % (args, out, err))
        if expect == 0:
            self.assertEqual(err, "", "unexpected stderr: %r" % err)
            self.assertTrue(out.endswith("\n"))
            return json.loads(out)
        self.assertEqual(out, "", "stdout should be empty on error: %r" % out)
        obj = json.loads(err)
        return obj

    def ids(self, payload):
        return [n["id"] for n in payload["notes"]]

    # --- status / env / output ---
    def test_status_and_key_order(self):
        st = self.cli("status")
        self.assertEqual(
            list(st.keys()),
            ["bridge_version", "db_path", "read_only", "note_count", "newest_updated_at",
             "newest_updated_at_iso", "schema_version", "generated_at", "generated_at_iso"],
        )
        self.assertEqual(st["bridge_version"], "1.0.0")
        self.assertEqual(st["db_path"], os.path.abspath(self.db))
        self.assertIs(st["read_only"], True)
        self.assertEqual(st["note_count"], 10)
        self.assertEqual(st["newest_updated_at"], BASE + 5000)
        self.assertEqual(st["newest_updated_at_iso"], expected_iso(BASE + 5000))
        self.assertEqual(st["schema_version"], "3")
        self.assertIsInstance(st["generated_at"], int)
        self.assertEqual(st["generated_at_iso"], expected_iso(st["generated_at"]))

    def test_env_db_path_and_db_override(self):
        rc, out, err = run_mdc(None, ["status"], env={"MDC_DB_PATH": self.db})
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["db_path"], os.path.abspath(self.db))
        # --db overrides a bad MDC_DB_PATH
        rc, out, err = run_mdc(self.db, ["status"], env={"MDC_DB_PATH": "/nonexistent/nope.sqlite"})
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["note_count"], 10)
        # --db pointing at a missing path wins over a good env path
        missing = os.path.join(self.tmp.name, "missing.sqlite")
        rc, out, err = run_mdc(missing, ["status"], env={"MDC_DB_PATH": self.db})
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "db_not_found")

    def test_pretty_flag_actually_indents(self):
        p = subprocess.run(
            [sys.executable, MDC, "--db", self.db, "--pretty", "tags"],
            capture_output=True, text=True, encoding="utf-8",
        )
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("\n  \"total_tags\": 4", p.stdout)
        self.assertEqual(json.loads(p.stdout)["total_tags"], 4)

    # --- search ---
    def test_search_ascii_and_unicode(self):
        self.assertEqual(self.ids(self.cli("search", "--query", "hello")), [nid(1)])
        self.assertEqual(self.ids(self.cli("search", "--query", "CAF\u00c9")), [nid(3), nid(1)])
        self.assertEqual(self.ids(self.cli("search", "--query", "caf\u00e9")), [nid(3), nid(1)])
        self.assertEqual(self.ids(self.cli("search", "--query", "\u00fcber")), [nid(3), nid(1)])
        # lowercase substring, not casefold expansion (stra\u00dfe does not contain strasse)
        self.assertEqual(self.ids(self.cli("search", "--query", "STRASSE")), [])

    def test_search_envelope_and_summary_keys(self):
        res = self.cli("search", "--query", "hello")
        self.assertEqual(list(res.keys()), ["total", "offset", "limit", "returned", "truncated", "notes"])
        self.assertEqual(res["total"], 1)
        self.assertEqual(res["offset"], 0)
        self.assertEqual(res["limit"], 20)
        self.assertEqual(res["returned"], 1)
        self.assertIs(res["truncated"], False)
        note = res["notes"][0]
        self.assertEqual(list(note.keys()), ["id", "revision", "title", "tags", "updated_at", "updated_at_iso", "snippet"])
        self.assertNotIn("body", note)
        self.assertEqual(note["updated_at_iso"], expected_iso(BASE + 2000))

    def test_search_tag_queries(self):
        self.assertEqual(self.ids(self.cli("search", "--query", "#todo")), [nid(3), nid(1), nid(9)])
        self.assertEqual(self.ids(self.cli("search", "--query", "special-tag")), [nid(4)])
        self.assertEqual(self.ids(self.cli("search", "--query", "todo", "--tag", "todo")), [nid(3), nid(1), nid(9)])
        self.assertEqual(self.ids(self.cli("search", "--query", "hello", "--tag", "#WORK")), [nid(1)])
        self.assertEqual(self.ids(self.cli("search", "--query", "plain", "--tag", "special-tag")), [nid(4)])
        # exact tag filter is not substring
        self.assertEqual(self.ids(self.cli("search", "--query", "plain", "--tag", "tag")), [])

    def test_search_special_chars_are_literal(self):
        self.assertEqual(self.ids(self.cli("search", "--query", "%")), [nid(2), nid(9)])
        self.assertEqual(self.ids(self.cli("search", "--query", "_")), [nid(2), nid(9)])
        self.assertEqual(self.ids(self.cli("search", "--query", "\\")), [nid(2), nid(9)])
        self.assertEqual(self.ids(self.cli("search", "--query", "50%")), [nid(2)])

    def test_deleted_notes_excluded(self):
        res = self.cli("search", "--query", "deleted")
        self.assertEqual(res["total"], 0)
        self.assertEqual(self.ids(self.cli("search", "--query", "#todo")), [nid(3), nid(1), nid(9)])
        self.assertNotIn(nid(8), self.ids(self.cli("recent", "--limit", "100")))
        err = self.cli("get", "--id", nid(8), expect=1)
        self.assertEqual(err["error"]["code"], "note_not_found")

    def test_ordering_and_paging(self):
        res = self.cli("search", "--query", "tie")
        self.assertEqual(self.ids(res), [nid(10), nid(11)])
        full = self.cli("recent", "--limit", "100")
        self.assertEqual(self.ids(full), LIVE_IDS)
        self.assertEqual(full["total"], 10)
        self.assertIs(full["truncated"], False)
        page = self.cli("recent", "--limit", "2", "--offset", "1")
        self.assertEqual(self.ids(page), [nid(4), nid(2)])
        self.assertEqual(page["total"], 10)
        self.assertEqual(page["returned"], 2)
        self.assertIs(page["truncated"], True)
        last = self.cli("recent", "--limit", "2", "--offset", "8")
        self.assertEqual(self.ids(last), [nid(7), nid(6)])
        self.assertIs(last["truncated"], False)

    def test_recent_tag_filter(self):
        res = self.cli("recent", "--tag", "ideas")
        self.assertEqual(self.ids(res), [nid(2)])
        res = self.cli("recent", "--tag", "#TODO")
        self.assertEqual(self.ids(res), [nid(3), nid(1), nid(9)])

    def test_search_validation_errors(self):
        for args in [
            ("search", "--query", "   "),
            ("search",),
            ("search", "--query", "x", "--limit", "0"),
            ("search", "--query", "x", "--limit", "101"),
            ("search", "--query", "x", "--limit", "abc"),
            ("search", "--query", "x", "--offset", "-1"),
            ("search", "--query", "x", "--bogus", "1"),
            ("search", "--query", "x" * 513),
            ("search", "--query", "x", "--tag", "#"),
        ]:
            err = self.cli(*args, expect=2)
            self.assertEqual(err["error"]["code"], "invalid_arguments", args)

    # --- snippets ---
    def test_snippet_window_and_collapse(self):
        res = self.cli("search", "--query", "needle")
        self.assertEqual(self.ids(res), [nid(5)])
        snip = res["notes"][0]["snippet"]
        flat = ("A" * 1000) + " needle in long" + ("B" * 500)
        expected = "\u2026" + flat[921:1127] + "\u2026"
        self.assertEqual(snip, expected)
        self.assertNotIn("\n", snip)
        self.assertIn("needle", snip)

        res = self.cli("search", "--query", "line one")
        self.assertEqual(self.ids(res), [nid(2)])
        snip = res["notes"][0]["snippet"]
        self.assertEqual(snip, "line one line two **bold** with 50%_off\\path")
        self.assertNotIn("\n", snip)
        self.assertNotIn("  ", snip)

    def test_snippet_title_only_and_tag_only(self):
        res = self.cli("search", "--query", "tag only")
        self.assertEqual(self.ids(res), [nid(4)])
        self.assertEqual(res["notes"][0]["snippet"], "plain body no match")
        # n3 matches #todo by tag only: prefix fallback
        res = self.cli("search", "--query", "#todo", "--limit", "100")
        by_id = {n["id"]: n["snippet"] for n in res["notes"]}
        self.assertEqual(by_id[nid(3)], "\u00dcBER content CAF\u00c9")
        self.assertIn("todo", by_id[nid(1)])

    def test_snippet_recent_empty_and_long(self):
        res = self.cli("recent", "--limit", "100")
        by_id = {n["id"]: n["snippet"] for n in res["notes"]}
        self.assertEqual(by_id[nid(6)], "")
        long_snip = by_id[nid(5)]
        self.assertEqual(len(long_snip), 201)
        self.assertTrue(long_snip.startswith("A" * 200))
        self.assertTrue(long_snip.endswith("\u2026"))

    # --- get ---
    def test_get_note(self):
        res = self.cli("get", "--id", nid(2))
        note = res["note"]
        self.assertEqual(
            list(note.keys()),
            ["id", "revision", "title", "body", "tags", "created_at", "created_at_iso", "updated_at",
             "updated_at_iso", "body_chars", "body_truncated"],
        )
        self.assertEqual(note["revision"], "op" + nid(2)[-12:])
        self.assertEqual(note["id"], nid(2))
        self.assertEqual(note["title"], "Beta")
        self.assertEqual(note["body"], "line one\nline   two **bold** with 50%_off\\path")
        self.assertEqual(note["tags"], ["ideas"])
        self.assertEqual(note["created_at"], BASE - 2000)
        self.assertEqual(note["created_at_iso"], expected_iso(BASE - 2000))
        self.assertEqual(note["updated_at"], BASE + 3000)
        self.assertEqual(note["updated_at_iso"], expected_iso(BASE + 3000))
        self.assertEqual(note["body_chars"], len(note["body"]))
        self.assertIs(note["body_truncated"], False)

    def test_get_note_not_found_and_invalid_id(self):
        err = self.cli("get", "--id", nid(8), expect=1)
        self.assertEqual(err["error"]["code"], "note_not_found")
        err = self.cli("get", "--id", nid(99), expect=1)
        self.assertEqual(err["error"]["code"], "note_not_found")
        err = self.cli("get", "--id", "not-a-uuid", expect=2)
        self.assertEqual(err["error"]["code"], "invalid_arguments")
        err = self.cli("get", expect=2)
        self.assertEqual(err["error"]["code"], "invalid_arguments")

    def test_body_truncation_env(self):
        note = self.cli("get", "--id", nid(5), env={"MDC_MAX_BODY_CHARS": "1000"})["note"]
        self.assertIs(note["body_truncated"], True)
        self.assertEqual(note["body"], "A" * 1000)
        self.assertEqual(note["body_chars"], 1516)
        note = self.cli("get", "--id", nid(5), env={"MDC_MAX_BODY_CHARS": "abc"})["note"]
        self.assertIs(note["body_truncated"], False)
        self.assertEqual(note["body_chars"], 1516)
        self.assertEqual(len(note["body"]), 1516)
        note = self.cli("get", "--id", nid(5), env={"MDC_MAX_BODY_CHARS": "500"})["note"]
        self.assertIs(note["body_truncated"], False)

    # --- tags / malformed tags ---
    def test_tags(self):
        res = self.cli("tags")
        self.assertEqual(res["total_tags"], 4)
        self.assertEqual(
            res["tags"],
            [
                {"tag": "todo", "count": 3},
                {"tag": "ideas", "count": 1},
                {"tag": "special-tag", "count": 1},
                {"tag": "work", "count": 1},
            ],
        )

    def test_malformed_tags_treated_as_empty(self):
        note = self.cli("get", "--id", nid(7))["note"]
        self.assertEqual(note["tags"], [])
        res = self.cli("search", "--query", "malformed")
        self.assertEqual(self.ids(res), [nid(7)])
        self.assertEqual(res["notes"][0]["tags"], [])

    # --- errors ---
    def test_db_error_codes(self):
        missing = os.path.join(self.tmp.name, "nope.sqlite")
        rc, out, err = run_mdc(missing, ["status"])
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertEqual(json.loads(err)["error"]["code"], "db_not_found")
        self.assertFalse(os.path.exists(missing))

        empty_db = os.path.join(self.tmp.name, "empty.sqlite")
        conn = sqlite3.connect(empty_db)
        conn.execute("CREATE TABLE foo(x)")
        conn.commit()
        conn.close()
        rc, out, err = run_mdc(empty_db, ["status"])
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "db_schema_unsupported")

        partial = os.path.join(self.tmp.name, "partial.sqlite")
        conn = sqlite3.connect(partial)
        conn.execute("CREATE TABLE notes(id TEXT, title TEXT, body TEXT, tags TEXT, created_at INTEGER, updated_at INTEGER)")
        conn.commit()
        conn.close()
        rc, out, err = run_mdc(partial, ["status"])
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "db_schema_unsupported")

        corrupt = os.path.join(self.tmp.name, "corrupt.sqlite")
        with open(corrupt, "wb") as f:
            f.write(b"not a database at all")
        rc, out, err = run_mdc(corrupt, ["status"])
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "db_unavailable")

    def test_usage_errors(self):
        p = subprocess.run([sys.executable, MDC, "--db", self.db, "bogus"], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(p.returncode, 2)
        self.assertEqual(p.stdout, "")
        self.assertEqual(json.loads(p.stderr)["error"]["code"], "invalid_arguments")
        p = subprocess.run([sys.executable, MDC, "--db", self.db, "tags", "--x", "1"], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(p.returncode, 2)
        self.assertEqual(json.loads(p.stderr)["error"]["code"], "invalid_arguments")
        p = subprocess.run([sys.executable, MDC, "--db"], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(p.returncode, 2)
        self.assertEqual(json.loads(p.stderr)["error"]["code"], "invalid_arguments")
        p = subprocess.run([sys.executable, MDC], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(p.returncode, 2)
        self.assertEqual(json.loads(p.stderr)["error"]["code"], "invalid_arguments")

    # --- read-only / WAL ---
    def test_reads_do_not_modify_database(self):
        before_hash = sha256_file(self.db)
        before_files = sorted(os.listdir(self.tmp.name))
        self.cli("status")
        self.cli("search", "--query", "todo")
        self.cli("recent")
        self.cli("tags")
        self.cli("get", "--id", nid(1))
        self.assertEqual(sha256_file(self.db), before_hash)
        self.assertEqual(sorted(os.listdir(self.tmp.name)), before_files)

    def test_wal_reader_while_writer_open(self):
        wal_db = os.path.join(self.tmp.name, "wal.sqlite")
        make_fixture(wal_db)
        writer = sqlite3.connect(wal_db)
        self.addCleanup(writer.close)
        writer.execute("PRAGMA journal_mode=WAL")
        writer.execute("PRAGMA wal_autocheckpoint=0")
        writer.execute(
            "INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) "
            "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
            (nid(99), "WAL Note", "wal-only content", json.dumps(["wal"]),
             BASE + 9000, BASE + 9999, 0, BASE + 9999, 0, "test-device", "op99"),
        )
        writer.commit()
        rc, out, err = run_mdc(wal_db, ["status"])
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["note_count"], 11)
        rc, out, err = run_mdc(wal_db, ["search", "--query", "wal-only"])
        self.assertEqual(rc, 0, err)
        self.assertEqual([n["id"] for n in json.loads(out)["notes"]], [nid(99)])

    # --- parity with existing Swift CLI ---
    def test_search_parity_with_swift_cli(self):
        candidate = None
        for rel in (
            "macos/.build/release/MarkdownCity",
            "macos/.build/arm64-apple-macosx/debug/MarkdownCity",
            "dist/macos/MarkdownCity.app/Contents/MacOS/MarkdownCity",
            "macos/.build/debug/MarkdownCity",
        ):
            path = os.path.join(REPO, rel)
            if os.path.isfile(path) and os.access(path, os.X_OK):
                candidate = path
                break
        if candidate is None:
            self.skipTest("existing MarkdownCity CLI binary not found")
        cli_db = os.path.join(self.tmp.name, "parity.sqlite")
        shutil.copyfile(self.db, cli_db)
        for query in ["hello", "CAF\u00c9", "\u00fcber", "#todo", "50%", "tie", "line   two", "todo", "special-tag", "caf\u00e9"]:
            p = subprocess.run(
                [candidate, "--cli", "search", "--query", query, "--db", cli_db],
                capture_output=True, text=True, encoding="utf-8",
            )
            self.assertEqual(p.returncode, 0, "query=%r stderr=%r" % (query, p.stderr))
            swift_ids = [n["id"] for n in json.loads(p.stdout)]
            bridge = self.cli("search", "--query", query, "--limit", "100")
            self.assertEqual(self.ids(bridge), swift_ids, "query=%r" % query)
            self.assertEqual(bridge["total"], len(swift_ids), "query=%r" % query)


class McpClient:
    def __init__(self, test, db, env=None):
        full_env = os.environ.copy()
        full_env.pop("MDC_DB_PATH", None)
        full_env.pop("MDC_MAX_BODY_CHARS", None)
        full_env.pop("MDC_DEBUG", None)
        if env:
            full_env.update(env)
        self.proc = subprocess.Popen(
            [sys.executable, MDC, "--db", db, "mcp"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", bufsize=1, env=full_env,
        )
        test.addCleanup(self._cleanup)

    def _cleanup(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()
        for stream in (self.proc.stdin, self.proc.stdout, self.proc.stderr):
            try:
                stream.close()
            except Exception:
                pass

    def send_raw(self, line):
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()

    def send(self, obj):
        self.send_raw(json.dumps(obj, ensure_ascii=False))

    def recv(self):
        line = self.proc.stdout.readline()
        if line == "":
            raise AssertionError(
                "server closed stdout rc=%r stderr=%r" % (self.proc.poll(), self.proc.stderr.read())
            )
        msg = json.loads(line)
        if isinstance(msg, dict):
            self.msg = msg
        return msg

    def req(self, id_, method, params=None):
        msg = {"jsonrpc": "2.0", "id": id_, "method": method}
        if params is not None:
            msg["params"] = params
        self.send(msg)
        return self.recv()

    def call(self, id_, name, arguments):
        return self.req(id_, "tools/call", {"name": name, "arguments": arguments})

    def close(self):
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        rc = self.proc.wait(timeout=10)
        err = self.proc.stderr.read()
        return rc, err


def tool_text(resp):
    return json.loads(resp["result"]["content"][0]["text"])


class McpTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "fixture.sqlite")
        make_fixture(self.db)
        self.client = McpClient(self, self.db)

    def cli_json(self, *args, env=None):
        rc, out, err = run_mdc(self.db, args, env=env)
        self.assertEqual(rc, 0, err)
        return json.loads(out)

    def test_initialize_negotiation_and_ids(self):
        r = self.client.req(1, "initialize", {
            "protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": "test", "version": "1"},
        })
        self.assertEqual(r["jsonrpc"], "2.0")
        self.assertEqual(r["id"], 1)
        result = r["result"]
        self.assertEqual(
            list(result.keys()),
            ["protocolVersion", "capabilities", "serverInfo", "instructions"],
        )
        self.assertEqual(result["protocolVersion"], "2024-11-05")
        self.assertEqual(result["capabilities"], {"tools": {"listChanged": False}})
        self.assertEqual(result["serverInfo"], {"name": "markdown-city-notes", "version": "1.0.0"})
        self.assertIn("read-only", result["instructions"].lower())

        r = self.client.req("str-id", "initialize", {"protocolVersion": "1999-01-01"})
        self.assertEqual(r["id"], "str-id")
        self.assertEqual(r["result"]["protocolVersion"], "2025-06-18")

        r = self.client.req(0, "initialize", {})
        self.assertEqual(r["id"], 0)
        self.assertEqual(r["result"]["protocolVersion"], "2025-06-18")

    def test_notifications_silent_and_ping(self):
        self.client.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.client.send({"jsonrpc": "2.0", "method": "notifications/unknown", "params": {}})
        r = self.client.req("p1", "ping")
        self.assertEqual(r, {"jsonrpc": "2.0", "id": "p1", "result": {}})

    def test_tools_list_exact(self):
        r = self.client.req(1, "tools/list", {})
        tools = r["result"]["tools"]
        self.assertEqual(
            [t["name"] for t in tools],
            ["search_notes", "get_note", "list_recent", "list_tags", "notes_status", "get_note_history"],
        )
        annotations = {
            "readOnlyHint": True, "destructiveHint": False,
            "idempotentHint": True, "openWorldHint": False,
        }
        for tool in tools:
            self.assertEqual(tool["annotations"], annotations)
            self.assertIs(tool["inputSchema"]["additionalProperties"], False)
            self.assertEqual(tool["inputSchema"]["type"], "object")
            self.assertTrue(tool["description"])
        by_name = {t["name"]: t for t in tools}
        search = by_name["search_notes"]["inputSchema"]
        self.assertEqual(search["required"], ["query"])
        self.assertEqual(search["properties"]["limit"]["default"], 20)
        self.assertEqual(search["properties"]["limit"]["maximum"], 100)
        self.assertEqual(search["properties"]["offset"]["maximum"], 100000)
        get = by_name["get_note"]["inputSchema"]
        self.assertEqual(get["required"], ["id"])
        self.assertEqual(
            get["properties"]["id"]["pattern"],
            "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
        )
        for name in ("list_tags", "notes_status"):
            self.assertEqual(by_name[name]["inputSchema"]["properties"], {})
            self.assertEqual(by_name[name]["inputSchema"]["required"], [])

    def test_tool_calls_match_cli(self):
        r1 = self.client.call(1, "search_notes", {"query": "todo", "limit": 2})
        self.assertIs(r1["result"]["isError"], False)
        self.assertEqual(r1["result"]["content"][0]["type"], "text")
        self.assertEqual(tool_text(r1), self.cli_json("search", "--query", "todo", "--limit", "2"))
        self.assertEqual(list(tool_text(r1).keys()), ["total", "offset", "limit", "returned", "truncated", "notes"])

        r2 = self.client.call(2, "get_note", {"id": nid(2)})
        self.assertEqual(tool_text(r2), self.cli_json("get", "--id", nid(2)))

        r3 = self.client.call(3, "list_recent", {"limit": 3, "offset": 1})
        self.assertEqual(tool_text(r3), self.cli_json("recent", "--limit", "3", "--offset", "1"))

        r4 = self.client.call(4, "list_tags", {})
        self.assertEqual(tool_text(r4), self.cli_json("tags"))

        st = tool_text(self.client.call(5, "notes_status", {}))
        cli_st = self.cli_json("status")
        self.assertEqual(list(st.keys()), list(cli_st.keys()))
        self.assertEqual(st["note_count"], 10)
        self.assertEqual(st["schema_version"], "3")
        self.assertIs(st["read_only"], True)
        self.assertEqual(st["db_path"], os.path.abspath(self.db))

    def test_tool_argument_and_domain_errors(self):
        cases = [
            ("search_notes", {"query": "   "}),
            ("search_notes", {"limit": 2}),
            ("search_notes", {"query": "x", "bogus": 1}),
            ("search_notes", {"query": "x", "limit": True}),
            ("search_notes", {"query": "x", "limit": "5"}),
            ("search_notes", {"query": "x", "offset": -1}),
            ("search_notes", {"query": "x" * 513}),
            ("get_note", {"id": "not-a-uuid"}),
            ("get_note", {"id": nid(8)}),
            ("get_note", {"id": nid(99)}),
            ("list_tags", {"x": 1}),
            ("notes_status", {"x": 1}),
        ]
        for name, args in cases:
            r = self.client.call("c", name, args)
            self.assertIs(r["result"]["isError"], True, (name, args))
            err = json.loads(r["result"]["content"][0]["text"])["error"]
            expected = "note_not_found" if args.get("id") in (nid(8), nid(99)) else "invalid_arguments"
            self.assertEqual(err["code"], expected, (name, args))

        # missing or non-object arguments
        for params in ({"name": "list_tags"}, {"name": "list_tags", "arguments": []}):
            r = self.client.req("m", "tools/call", params)
            self.assertIs(r["result"]["isError"], True)
            self.assertEqual(
                json.loads(r["result"]["content"][0]["text"])["error"]["code"],
                "invalid_arguments",
            )

    def test_jsonrpc_errors_and_noise(self):
        r = self.client.call(1, "nope", {})
        self.assertNotIn("result", r)
        self.assertEqual(r["error"]["code"], -32602)
        self.assertEqual(r["id"], 1)

        r = self.client.req(2, "no/such/method")
        self.assertEqual(r["error"]["code"], -32601)
        self.assertEqual(r["id"], 2)

        self.client.send_raw("this is not json")
        r = self.client.recv()
        self.assertEqual(r["error"]["code"], -32700)
        self.assertIsNone(r["id"])

        self.client.send_raw("[{}]")
        r = self.client.recv()
        self.assertEqual(r["error"]["code"], -32600)
        self.assertIsNone(r["id"])

        self.client.send({"id": 7, "method": "ping"})
        r = self.client.recv()
        self.assertEqual(r["error"]["code"], -32600)
        self.assertEqual(r["id"], 7)

        self.client.send_raw("42")
        r = self.client.recv()
        self.assertEqual(r["error"]["code"], -32600)
        self.assertIsNone(r["id"])

        r = self.client.req("p", "tools/call", "nope")
        self.assertEqual(r["error"]["code"], -32602)
        r = self.client.req("q", "tools/call", {"arguments": {}})
        self.assertEqual(r["error"]["code"], -32602)

        # blank lines ignored; notifications silent
        self.client.send_raw("")
        self.client.send_raw("   ")
        self.client.send({"jsonrpc": "2.0", "method": "custom/notification"})
        r = self.client.req("z", "ping")
        self.assertEqual(r, {"jsonrpc": "2.0", "id": "z", "result": {}})

    def test_stdout_pure_eof_exit_zero(self):
        self.client.send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}})
        self.client.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.client.send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        self.client.send({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "notes_status", "arguments": {}}})
        msgs = [self.client.recv() for _ in range(3)]
        self.assertEqual([m["id"] for m in msgs], [1, 2, 3])
        for m in msgs:
            self.assertEqual(m["jsonrpc"], "2.0")
        self.assertEqual(msgs[0]["result"]["protocolVersion"], "2025-03-26")
        rc, err = self.client.close()
        self.assertEqual(rc, 0)
        self.assertEqual(err, "")

    def test_body_truncation_via_mcp_env(self):
        c = McpClient(self, self.db, env={"MDC_MAX_BODY_CHARS": "1000"})
        note = tool_text(c.call(1, "get_note", {"id": nid(5)}))["note"]
        self.assertIs(note["body_truncated"], True)
        self.assertEqual(len(note["body"]), 1000)
        self.assertEqual(note["body_chars"], 1516)


if __name__ == "__main__":
    unittest.main(verbosity=2)
