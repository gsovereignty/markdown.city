#!/usr/bin/env python3
"""Tests for tools/notes-bridge/mdc.py write tooling and read additions."""

import base64
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
MDC = os.path.join(HERE, "mdc.py")
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
BASE = 1766700000000
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
V4_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")

FULL_SCHEMA = """
CREATE TABLE IF NOT EXISTS notes(
    id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL,
    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0, win_ts INTEGER NOT NULL,
    win_rank INTEGER NOT NULL, win_device TEXT NOT NULL, win_op_id TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS ops(
    note_id TEXT NOT NULL, op_id TEXT NOT NULL, rumor_id TEXT NOT NULL UNIQUE,
    op_json TEXT NOT NULL, ts INTEGER NOT NULL, rank INTEGER NOT NULL, device TEXT NOT NULL,
    PRIMARY KEY(note_id, op_id)
);
CREATE TABLE IF NOT EXISTS outbox(
    seq INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL, op_id TEXT NOT NULL,
    wrap_event_id TEXT NOT NULL UNIQUE, wrap_json TEXT NOT NULL,
    published INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS processed_events(event_id TEXT PRIMARY KEY, received_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS note_meta(
    note_id TEXT NOT NULL, op_id TEXT NOT NULL, rumor_id TEXT NOT NULL UNIQUE,
    content_hash TEXT NOT NULL, sidecar_json TEXT NOT NULL, generated_at INTEGER NOT NULL,
    device TEXT NOT NULL, PRIMARY KEY(note_id, op_id)
);
CREATE TABLE IF NOT EXISTS client_states(
    device_id TEXT PRIMARY KEY, rumor_id TEXT NOT NULL UNIQUE, platform TEXT NOT NULL,
    version_name TEXT NOT NULL, version_code INTEGER NOT NULL, git_commit TEXT NOT NULL,
    build_type TEXT NOT NULL, capabilities_json TEXT NOT NULL, seq INTEGER NOT NULL,
    updated_at INTEGER NOT NULL, last_synced_at INTEGER NOT NULL, state_json TEXT NOT NULL,
    received_at INTEGER NOT NULL
);
"""

MDC_ENV_KEYS = [
    "MDC_DB_PATH", "MDC_MAX_BODY_CHARS", "MDC_DEBUG", "MDC_WRITE_MODE",
    "MDC_WRITE_TAG", "MDC_WRITE_NOTE_IDS", "MDC_MAX_WRITE_BODY_BYTES",
    "MDC_WRITER_PATH", "MDC_WRITER_TIMEOUT_MS", "MDC_AGENT_PROFILE",
    "MDC_TOOLING_DIR", "MDC_HARNESS", "MDC_AGENT_MODEL",
]


def find_writer():
    candidates = [
        os.environ.get("MDC_TEST_WRITER"),
        os.path.join(REPO, "macos", ".build", "debug", "MarkdownCity"),
        os.path.join(REPO, "macos", ".build", "release", "MarkdownCity"),
        os.path.join(REPO, "dist", "macos", "MarkdownCity.app", "Contents", "MacOS", "MarkdownCity"),
    ]
    for path in candidates:
        if not path or not os.path.isfile(path) or not os.access(path, os.X_OK):
            continue
        req = json.dumps({"v": 1, "request_id": str(uuid.uuid4()), "action": "probe"}) + "\n"
        try:
            proc = subprocess.run(
                [path, "--cli", "agent-write", "--db", os.devnull],
                input=req, capture_output=True, text=True, encoding="utf-8", timeout=10,
            )
            resp = json.loads(proc.stdout.strip().splitlines()[0]) if proc.stdout.strip() else {}
            if resp.get("ok") and resp.get("result", {}).get("protocol") == 1:
                return path
        except Exception:
            continue
    return None


WRITER = find_writer()


def run_mdc(db, args, env=None, tooling=None, writer=None, profile=None, input_text=None):
    cmd = [sys.executable, MDC]
    if db is not None:
        cmd += ["--db", db]
    if tooling is not None:
        cmd += ["--tooling-dir", tooling]
    if writer is not None:
        cmd += ["--writer", writer]
    if profile is not None:
        cmd += ["--agent-profile", profile]
    cmd += list(args)
    full_env = os.environ.copy()
    for key in MDC_ENV_KEYS:
        full_env.pop(key, None)
    if env:
        full_env.update(env)
    proc = subprocess.run(
        cmd, input=input_text, capture_output=True, text=True, encoding="utf-8", env=full_env,
    )
    return proc.returncode, proc.stdout, proc.stderr


def nid(n):
    return "00000000-0000-4000-8000-%012d" % n


def opid(s):
    return hashlib.sha256(s.encode("utf-8")).hexdigest()[:32]


def make_read_fixture(path):
    conn = sqlite3.connect(path)
    conn.executescript(FULL_SCHEMA)
    conn.execute("INSERT INTO settings(key,value) VALUES('schema_version','3')")
    conn.execute("INSERT INTO settings(key,value) VALUES('device_id','11111111-1111-4111-8111-111111111111')")
    conn.execute(
        "INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) "
        "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
        (nid(1), "Note", "body", json.dumps(["todo"]), BASE - 1000, BASE, 0, BASE, 0, "agent-device-1", opid("op3")),
    )
    host = "11111111-1111-4111-8111-111111111111"
    agent = "22222222-2222-4222-8222-222222222222"
    plain = "33333333-3333-4333-8333-333333333333"
    ops = [
        {"v": 1, "op": "put", "id": nid(1), "title": "First", "body": "first body", "tags": [],
         "created_at": BASE - 5000, "updated_at": BASE - 2000, "device": host,
         "op_id": opid("op1")},
        {"v": 1, "op": "put", "id": nid(1), "title": "Second", "body": "second body\nline2", "tags": ["todo"],
         "created_at": BASE - 5000, "updated_at": BASE - 1000, "device": agent,
         "op_id": opid("op2")},
        {"v": 1, "op": "delete", "id": nid(1), "deleted_at": BASE, "device": plain,
         "op_id": opid("op3")},
    ]
    for idx, op in enumerate(ops):
        conn.execute(
            "INSERT INTO ops(note_id,op_id,rumor_id,op_json,ts,rank,device) VALUES(?,?,?,?,?,?,?)",
            (nid(1), op["op_id"], "rumor-%d" % idx, json.dumps(op, separators=(",", ":")),
             op.get("updated_at", op.get("deleted_at")), 1 if op["op"] == "delete" else 0, op["device"]),
        )
    # Deleted projection for nid(1), matching delete op.
    conn.execute(
        "UPDATE notes SET title='', body='', tags='[]', updated_at=?, deleted=1, win_ts=?, win_rank=1, win_device=?, win_op_id=? WHERE id=?",
        (BASE, BASE, plain, opid("op3"), nid(1)),
    )
    caps = ["agent", "agent-name-mcode", "agent-write-1", "client-state-1", "mc1", "mc2"]
    cap_json = json.dumps(caps, separators=(",", ":"))
    state_json = json.dumps({"v": 1, "device": agent, "platform": "macos",
                             "build": {"version_name": "1.0.0", "version_code": 1, "git_commit": "unknown", "build_type": "release"},
                             "capabilities": caps, "seq": 1, "updated_at": BASE, "last_synced_at": BASE,
                             "frontier": {"v": 1, "ops": {}}}, separators=(",", ":"))
    conn.execute(
        "INSERT INTO client_states(device_id,rumor_id,platform,version_name,version_code,git_commit,build_type,capabilities_json,seq,updated_at,last_synced_at,state_json,received_at) "
        "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (agent, "rumor-agent", "macos", "1.0.0", 1, "unknown", "release", cap_json, 1, BASE, BASE, state_json, BASE),
    )
    plain_caps = ["client-state-1", "mc1", "mc2"]
    plain_state = json.dumps({"v": 1, "device": plain, "platform": "ios",
                              "build": {"version_name": "1.0.0", "version_code": 1, "git_commit": "unknown", "build_type": "release"},
                              "capabilities": plain_caps, "seq": 1, "updated_at": BASE, "last_synced_at": BASE,
                              "frontier": {"v": 1, "ops": {}}}, separators=(",", ":"))
    conn.execute(
        "INSERT INTO client_states(device_id,rumor_id,platform,version_name,version_code,git_commit,build_type,capabilities_json,seq,updated_at,last_synced_at,state_json,received_at) "
        "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (plain, "rumor-plain", "ios", "1.0.0", 1, "unknown", "release", json.dumps(plain_caps, separators=(",", ":")), 1, BASE, BASE, plain_state, BASE),
    )
    # A live second note with two puts for restore tests.
    conn.execute(
        "INSERT INTO notes(id,title,body,tags,created_at,updated_at,deleted,win_ts,win_rank,win_device,win_op_id) "
        "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
        (nid(2), "Live", "current", json.dumps(["x"]), BASE - 1000, BASE + 1000, 0, BASE + 1000, 0, host, opid("live2")),
    )
    live_ops = [
        {"v": 1, "op": "put", "id": nid(2), "title": "Old", "body": "old", "tags": ["x"],
         "created_at": BASE - 1000, "updated_at": BASE, "device": host, "op_id": opid("live1")},
        {"v": 1, "op": "put", "id": nid(2), "title": "Live", "body": "current", "tags": ["x"],
         "created_at": BASE - 1000, "updated_at": BASE + 1000, "device": host, "op_id": opid("live2")},
    ]
    for idx, op in enumerate(live_ops):
        conn.execute(
            "INSERT INTO ops(note_id,op_id,rumor_id,op_json,ts,rank,device) VALUES(?,?,?,?,?,?,?)",
            (nid(2), op["op_id"], "rumor-live-%d" % idx, json.dumps(op, separators=(",", ":")),
             op["updated_at"], 0, op["device"]),
        )
    conn.commit()
    conn.close()


def tool_text(resp):
    return json.loads(resp["result"]["content"][0]["text"])


class ReadAdditionsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "fixture.sqlite")
        make_read_fixture(self.db)

    def cli(self, *args, env=None, expect=0):
        rc, out, err = run_mdc(self.db, args, env=env)
        self.assertEqual(rc, expect, "args=%r out=%r err=%r" % (args, out, err))
        if expect == 0:
            self.assertEqual(err, "")
            return json.loads(out)
        self.assertEqual(out, "")
        return json.loads(err)

    def test_revision_fields(self):
        note = self.cli("get", "--id", nid(2))["note"]
        self.assertEqual(note["revision"], opid("live2"))
        self.assertEqual(note["title"], "Live")
        recent = self.cli("recent")
        self.assertEqual(list(recent["notes"][0].keys()), ["id", "revision", "title", "tags", "updated_at", "updated_at_iso", "snippet"])
        by_id = {n["id"]: n for n in recent["notes"]}
        self.assertEqual(by_id[nid(2)]["revision"], opid("live2"))
        self.assertNotIn(nid(1), by_id)

    def test_history_deleted_note_attribution_and_order(self):
        hist = self.cli("history", "--id", nid(1))
        self.assertEqual(list(hist.keys()), ["note_id", "deleted", "total", "offset", "limit", "returned", "truncated", "revisions"])
        self.assertTrue(hist["deleted"])
        self.assertEqual(hist["total"], 3)
        revs = hist["revisions"]
        self.assertEqual([r["op_id"] for r in revs], [opid("op3"), opid("op2"), opid("op1")])
        self.assertEqual([r["action"] for r in revs], ["deleted", "edited", "created"])
        self.assertEqual([r["is_current"] for r in revs], [True, False, False])
        self.assertEqual([r["superseded"] for r in revs], [False, True, True])
        self.assertEqual([r["revision"] for r in revs], [True, False, False])
        self.assertEqual(revs[0]["actor"]["device_type"], "device")
        self.assertEqual(revs[0]["actor"]["device_label"], "33333333")
        self.assertEqual(revs[1]["actor"]["device_type"], "agent")
        self.assertEqual(revs[1]["actor"]["device_label"], "mcode (agent)")
        self.assertEqual(revs[1]["actor"]["agent_name"], "mcode")
        self.assertEqual(revs[1]["actor"]["agent_device_id"], "22222222-2222-4222-8222-222222222222")
        self.assertEqual(revs[2]["actor"]["device_type"], "this-device")
        self.assertEqual(revs[2]["actor"]["device_label"], "This device")
        self.assertIsNone(revs[2]["actor"]["agent_name"])
        self.assertIsNone(revs[0]["title"])
        self.assertEqual(revs[0]["tags"], [])
        self.assertEqual(revs[0]["body_preview"], "")
        self.assertEqual(revs[0]["body_chars"], 0)
        self.assertEqual(revs[1]["title"], "Second")
        self.assertEqual(revs[1]["tags"], ["todo"])
        self.assertEqual(revs[1]["body_chars"], len("second body\nline2"))
        self.assertEqual(revs[1]["body_preview"], "second body line2")
        self.assertEqual(list(revs[1].keys())[:7], ["op_id", "op_kind", "revision", "timestamp", "timestamp_iso", "action", "is_current"])

    def test_history_include_body_paging(self):
        hist = self.cli("history", "--id", nid(1), "--limit", "1", "--offset", "1", "--include-body")
        self.assertEqual(hist["returned"], 1)
        self.assertTrue(hist["truncated"])
        rev = hist["revisions"][0]
        self.assertEqual(rev["op_id"], opid("op2"))
        self.assertEqual(rev["body"], "second body\nline2")
        self.assertFalse(rev["body_truncated"])
        hist = self.cli("history", "--id", nid(2), "--include-body", env={"MDC_MAX_BODY_CHARS": "1000"})
        self.assertEqual(hist["revisions"][0]["body"], "current")
        self.assertFalse(hist["revisions"][0]["body_truncated"])
        delete_hist = self.cli("history", "--id", nid(1), "--include-body")
        self.assertNotIn("body", delete_hist["revisions"][0])

    def test_history_errors(self):
        self.assertEqual(self.cli("history", "--id", nid(99), expect=1)["error"]["code"], "note_not_found")
        self.assertEqual(self.cli("history", "--id", "bad", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("history", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("history", "--id", nid(1), "--limit", "0", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("history", "--id", nid(1), "--offset", "-1", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("history", "--id", nid(1), "--include-body", "x", expect=2)["error"]["code"], "invalid_arguments")

    def test_restore_list_history_preserves_superseded_puts(self):
        hist = self.cli("history", "--id", nid(2))["revisions"]
        self.assertEqual([r["action"] for r in hist], ["edited", "created"])
        self.assertIsNone(hist[1]["actor"]["agent_name"])


class RegistryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "missing.sqlite")
        self.tooling = os.path.join(self.tmp.name, "tooling")

    def cli(self, *args, env=None, expect=0):
        rc, out, err = run_mdc(self.db, args, env=env, tooling=self.tooling)
        self.assertEqual(rc, expect, "args=%r out=%r err=%r" % (args, out, err))
        if expect == 0:
            return json.loads(out)
        self.assertEqual(out, "")
        return json.loads(err)

    def test_agent_init_list_show_permissions_and_idempotency(self):
        first = self.cli("agent", "init", "--name", "mcode")
        agent = first["agent"]
        self.assertEqual(agent["profile"], "mcode")
        self.assertEqual(agent["display_name"], "mcode")
        self.assertTrue(V4_RE.match(agent["device_id"]))
        self.assertEqual(agent["created_at"], agent["updated_at"])
        self.assertIsNone(first["state"])
        self.assertFalse(first["state_queued"])
        self.assertEqual(os.stat(self.tooling).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(os.path.join(self.tooling, "agents.json")).st_mode & 0o777, 0o600)
        again = self.cli("agent", "init", "--name", "mcode")
        self.assertEqual(again["agent"], agent)
        second = self.cli("agent", "init", "--name", "claude-code", "--display-name", "Claude Code")
        self.assertEqual(second["agent"]["display_name"], "Claude Code")
        self.assertNotEqual(second["agent"]["device_id"], agent["device_id"])
        listed = self.cli("agent", "list")
        self.assertEqual([a["profile"] for a in listed["agents"]], ["mcode", "claude-code"])
        self.assertEqual(self.cli("agent", "init", "--name", "Bad Slug", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("agent", "init", "--name", "x", "--display-name", "y" * 65, expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("agent", "show", "--name", "nope", expect=1)["error"]["code"], "agent_not_registered")
        self.assertEqual(self.cli("agent", "show", expect=2)["error"]["code"], "invalid_arguments")

    def test_registry_corrupt_and_unknown_executable(self):
        os.makedirs(self.tooling)
        with open(os.path.join(self.tooling, "agents.json"), "w") as f:
            f.write("not json")
        rc, out, err = run_mdc(self.db, ["agent", "list"], tooling=self.tooling)
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "internal_error")

    def test_writer_unavailable_validation(self):
        os.makedirs(self.tooling)
        conn = sqlite3.connect(self.db)
        conn.executescript(FULL_SCHEMA)
        conn.commit()
        conn.close()
        rc, out, err = run_mdc(
            self.db, ["create", "--title", "x"],
            env={"MDC_WRITE_MODE": "append", "MDC_AGENT_PROFILE": "missing", "MDC_WRITER_PATH": "/nonexistent"},
            tooling=self.tooling,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "agent_not_registered")
        # Register a profile without a writer, then retry.
        run_mdc(self.db, ["agent", "init", "--name", "mcode"], tooling=self.tooling)
        rc, out, err = run_mdc(
            self.db, ["create", "--title", "x"],
            env={"MDC_WRITE_MODE": "append", "MDC_AGENT_PROFILE": "mcode", "MDC_WRITER_PATH": "/nonexistent"},
            tooling=self.tooling,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "writer_unavailable")
        rc, out, err = run_mdc(
            self.db, ["create", "--title", "x"],
            env={"MDC_WRITE_MODE": "off", "MDC_AGENT_PROFILE": "mcode", "MDC_WRITER_PATH": "/nonexistent"},
            tooling=self.tooling,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(err)["error"]["code"], "write_disabled")


class IntegrationBase(unittest.TestCase):
    def setUp(self):
        if WRITER is None:
            self.skipTest("Writer binary with agent-write not found")
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "store.sqlite")
        self.tooling = os.path.join(self.tmp.name, "tooling")
        proc = subprocess.run(
            [WRITER, "--cli", "create", "--title", "Seed", "--body", "seed", "--db", self.db],
            capture_output=True, text=True, encoding="utf-8",
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.writer = WRITER
        init = run_mdc(
            self.db, ["agent", "init", "--name", "mcode"],
            tooling=self.tooling, writer=self.writer,
        )
        self.assertEqual(init[0], 0, init[2])
        self.init_out = json.loads(init[1])
        self.agent = self.init_out["agent"]
        self.agent_id = self.agent["device_id"]

    def env(self, mode="append", extra=None):
        env = {
            "MDC_WRITE_MODE": mode,
            "MDC_AGENT_PROFILE": "mcode",
            "MDC_WRITER_PATH": self.writer,
            "MDC_TOOLING_DIR": self.tooling,
        }
        if extra:
            env.update(extra)
        return env

    def cli(self, *args, env=None, expect=0, input_text=None):
        rc, out, err = run_mdc(
            self.db, args, env=env if env is not None else self.env(), input_text=input_text,
        )
        self.assertEqual(rc, expect, "args=%r out=%r err=%r" % (args, out, err))
        if expect == 0:
            return json.loads(out)
        self.assertEqual(out, "")
        return json.loads(err)

    def read_db(self, sql, params=()):
        conn = sqlite3.connect("file:" + self.db + "?mode=ro", uri=True)
        try:
            return conn.execute(sql, params).fetchall()
        finally:
            conn.close()

    def create(self, title="Note", body="body", tags=None, mode="append", expect=0):
        args = ["create", "--title", title, "--body", body]
        if tags is not None:
            args += ["--tags-json", json.dumps(tags)]
        return self.cli(*args, env=self.env(mode), expect=expect)


class AgentInitIntegrationTests(IntegrationBase):
    def test_agent_init_queues_state_and_show(self):
        self.assertTrue(self.init_out["state_queued"])
        self.assertEqual(self.init_out["state"]["seq"], 1)
        shown = self.cli("agent", "show", "--name", "mcode")
        self.assertTrue(shown["roster_record_exists"])
        self.assertGreaterEqual(shown["outbox_pending"], 1)
        rows = self.read_db("SELECT capabilities_json FROM client_states WHERE device_id=?", (self.agent_id,))
        self.assertEqual(len(rows), 1)
        self.assertEqual(json.loads(rows[0][0]), ["agent", "agent-name-mcode", "agent-write-1", "client-state-1", "mc1", "mc2"])
        # Idempotent second init does not add a new roster record.
        again = self.cli("agent", "init", "--name", "mcode")
        self.assertEqual(again["agent"], self.agent)
        self.assertFalse(again["state_queued"])
        self.assertEqual(len(self.read_db("SELECT 1 FROM client_states WHERE device_id=?", (self.agent_id,))), 1)

    def test_agent_invalid_when_device_equals_host(self):
        host = self.read_db("SELECT value FROM settings WHERE key='device_id'")[0][0]
        # Create a registry profile whose device id equals host by rewriting registry.
        reg_path = os.path.join(self.tooling, "agents.json")
        with open(reg_path) as f:
            reg = json.load(f)
        # Host id must still be a v4 uuid to be accepted; create a valid uuid and set it as host.
        new_agent_id = str(uuid.uuid4())
        reg["agents"][0]["device_id"] = new_agent_id
        with open(reg_path, "w") as f:
            json.dump(reg, f)
        conn = sqlite3.connect(self.db)
        conn.execute("UPDATE settings SET value=? WHERE key='device_id'", (new_agent_id,))
        conn.commit()
        conn.close()
        err = self.cli("create", "--title", "x", expect=1)
        self.assertEqual(err["error"]["code"], "agent_invalid")


class AppendModeTests(IntegrationBase):
    def test_create_append_get_history_and_journal(self):
        res = self.create("Agent note", "first line", ["todo", "work"])
        self.assertEqual(list(res.keys()), ["change_id", "action", "kind", "revision", "previous_revision", "note", "diff", "undo_token", "undo_of_change_id", "journaled"])
        self.assertEqual(res["action"], "create")
        self.assertEqual(res["kind"], "put")
        self.assertIsNone(res["previous_revision"])
        self.assertIsNone(res["undo_of_change_id"])
        self.assertTrue(res["journaled"])
        self.assertEqual(res["note"]["title"], "Agent note")
        self.assertEqual(res["note"]["tags"], ["todo", "work"])
        self.assertEqual(res["note"]["revision"], res["revision"])
        self.assertEqual(res["diff"]["title"], {"before": "", "after": "Agent note"})
        self.assertEqual(res["diff"]["body"]["added_lines"], 1)
        self.assertTrue(res["undo_token"].startswith("mdu1."))
        note_id = res["note"]["id"]
        self.assertTrue(UUID_RE.match(note_id))
        self.assertEqual(res["change_id"], json.loads(base64.urlsafe_b64decode(
            res["undo_token"][5:] + "=" * ((4 - len(res["undo_token"][5:]) % 4) % 4)
        ).decode())["change_id"])
        op_rows = self.read_db("SELECT device FROM ops WHERE note_id=? AND op_id=?", (note_id, res["revision"]))
        self.assertEqual(op_rows, [(self.agent_id,)])
        get = self.cli("get", "--id", note_id)["note"]
        self.assertEqual(get["revision"], res["revision"])
        self.assertEqual(get["body"], "first line")
        hist = self.cli("history", "--id", note_id)
        self.assertEqual(hist["total"], 1)
        rev = hist["revisions"][0]
        self.assertEqual(rev["action"], "created")
        self.assertTrue(rev["is_current"])
        self.assertEqual(rev["actor"]["device_type"], "agent")
        self.assertEqual(rev["actor"]["device_label"], "mcode (agent)")
        self.assertEqual(rev["actor"]["agent_device_id"], self.agent_id)
        # Journal line: schema, key order, no bodies/titles, hashes.
        jpath = os.path.join(self.tooling, "writes.jsonl")
        self.assertEqual(os.stat(jpath).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(os.path.join(self.tooling, "writes.lock")).st_mode & 0o777, 0o600)
        with open(jpath) as f:
            lines = [json.loads(line) for line in f if line.strip()]
        self.assertEqual(len(lines), 1)
        line = lines[0]
        self.assertEqual(list(line.keys()), ["v", "change_id", "timestamp", "profile", "agent_device_id", "harness", "tool", "action", "note_id", "before_op_id", "after_op_id", "before_hash", "after_hash", "undo_of_change_id", "source_op_id"])
        self.assertEqual(line["change_id"], res["change_id"])
        self.assertEqual(line["profile"], "mcode")
        self.assertEqual(line["agent_device_id"], self.agent_id)
        self.assertEqual(line["harness"], "mcode")
        self.assertEqual(line["tool"], "create_note")
        self.assertEqual(line["action"], "create")
        self.assertEqual(line["note_id"], note_id)
        self.assertIsNone(line["before_op_id"])
        self.assertEqual(line["after_op_id"], res["revision"])
        self.assertIsNone(line["before_hash"])
        self.assertIsNone(line["undo_of_change_id"])
        self.assertIsNone(line["source_op_id"])
        self.assertNotIn("Agent note", json.dumps(line))

    def test_append_separator_rules_and_conflicts(self):
        cases = [("", "x", "x"), ("line", "x", "line\n\nx"), ("line\n", "x", "line\n\nx"), ("line\n\n", "x", "line\n\nx")]
        for existing, text, expected in cases:
            created = self.create("Sep", existing)
            nid_ = created["note"]["id"]
            appended = self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", text)
            self.assertEqual(appended["note"]["body"], expected)
            self.assertEqual(appended["action"], "append")
            self.assertEqual(appended["previous_revision"], created["revision"])
            self.assertEqual(appended["note"]["created_at"], created["note"]["created_at"])
            self.assertGreater(appended["note"]["updated_at"], created["note"]["updated_at"])
        # Stale revision conflict with details, exit 3.
        created = self.create("Conflict", "v1")
        nid_ = created["note"]["id"]
        second = self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", "v2")
        ops_before = self.read_db("SELECT COUNT(*) FROM ops WHERE note_id=?", (nid_,))[0][0]
        err = self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", "stale", expect=3)
        self.assertEqual(err["error"]["code"], "conflict")
        self.assertEqual(err["error"]["details"]["current_revision"], second["revision"])
        self.assertIs(err["error"]["details"]["deleted"], False)
        self.assertIsInstance(err["error"]["details"]["updated_at"], int)
        self.assertEqual(self.read_db("SELECT COUNT(*) FROM ops WHERE note_id=?", (nid_,))[0][0], ops_before)
        self.assertEqual(self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", "", expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("append", "--id", "bad", "--expected-op-id", created["revision"], "--text", "x", expect=2)["error"]["code"], "invalid_arguments")

    def test_body_limit_and_scope(self):
        env = self.env("append", {"MDC_MAX_WRITE_BODY_BYTES": "1024"})
        created = self.cli("create", "--title", "Big", "--body", "a" * 1000, env=env)
        err = self.cli("append", "--id", created["note"]["id"], "--expected-op-id", created["revision"], "--text", "b" * 100, env=env, expect=1)
        self.assertEqual(err["error"]["code"], "body_too_large")
        env_too = self.env("append", {"MDC_MAX_WRITE_BODY_BYTES": "1024"})
        self.assertEqual(self.cli("create", "--title", "Big", "--body", "a" * 1025, env=env_too, expect=1)["error"]["code"], "body_too_large")
        # Note id allowlist.
        scoped = self.create("Scoped", "body", ["safe"])
        nid_ = scoped["note"]["id"]
        env_ids = self.env("append", {"MDC_WRITE_NOTE_IDS": nid_})
        denied = self.cli("create", "--title", "Other", env=env_ids, expect=1)
        self.assertEqual(denied["error"]["code"], "write_scope_denied")
        self.cli("append", "--id", nid_, "--expected-op-id", scoped["revision"], "--text", "ok", env=env_ids)
        # Tag allowlist.
        env_tag = self.env("append", {"MDC_WRITE_TAG": "safe"})
        denied = self.cli("create", "--title", "No tag", env=env_tag, expect=1)
        self.assertEqual(denied["error"]["code"], "write_scope_denied")
        tagged = self.cli("create", "--title", "Tagged", "--tags-json", json.dumps(["safe"]), env=env_tag)
        other = self.create("No safe", "body", ["x"])
        denied = self.cli("append", "--id", other["note"]["id"], "--expected-op-id", other["revision"], "--text", "x", env=env_tag, expect=1)
        self.assertEqual(denied["error"]["code"], "write_scope_denied")
        self.cli("append", "--id", tagged["note"]["id"], "--expected-op-id", tagged["revision"], "--text", "x", env=env_tag)

    def test_append_mode_rejects_full_tools_and_bad_writer(self):
        err = self.cli("preview-update", "--id", nid(1), "--expected-op-id", opid("x"), "--title", "t", expect=1)
        self.assertEqual(err["error"]["code"], "write_disabled")
        err = self.cli("delete", expect=2)
        self.assertEqual(err["error"]["code"], "invalid_arguments")
        err = self.cli("create", "--title", "x", env=self.env("bogus"), expect=1)
        self.assertEqual(err["error"]["code"], "write_disabled")
        bad_writer = os.path.join(self.tmp.name, "bad-writer.sh")
        with open(bad_writer, "w") as f:
            f.write("#!/bin/sh\nexit 7\n")
        os.chmod(bad_writer, 0o755)
        err = self.cli("create", "--title", "x", env=self.env("append", {"MDC_WRITER_PATH": bad_writer}), expect=1)
        self.assertEqual(err["error"]["code"], "writer_failed")
        slow_writer = os.path.join(self.tmp.name, "slow-writer.sh")
        with open(slow_writer, "w") as f:
            f.write("#!/bin/sh\nsleep 3\n")
        os.chmod(slow_writer, 0o755)
        err = self.cli("create", "--title", "x", env=self.env("append", {"MDC_WRITER_PATH": slow_writer, "MDC_WRITER_TIMEOUT_MS": "1000"}), expect=1)
        self.assertEqual(err["error"]["code"], "writer_timeout")

    def test_restore_note(self):
        created = self.create("Restore", "v1")
        nid_ = created["note"]["id"]
        appended = self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", "more")
        restored = self.cli("restore", "--id", nid_, "--version-op-id", created["revision"], "--expected-op-id", appended["revision"])
        self.assertEqual(restored["action"], "restore")
        self.assertEqual(restored["note"]["body"], "v1")
        self.assertEqual(restored["note"]["title"], "Restore")
        self.assertEqual(restored["previous_revision"], appended["revision"])
        self.assertEqual(restored["diff"]["body"]["before_chars"], 8)
        self.assertEqual(restored["diff"]["body"]["after_chars"], 2)
        # Restoring current content -> no_change.
        err = self.cli("restore", "--id", nid_, "--version-op-id", restored["revision"], "--expected-op-id", restored["revision"], expect=1)
        self.assertEqual(err["error"]["code"], "no_change")
        # Unknown / delete version.
        err = self.cli("restore", "--id", nid_, "--version-op-id", "0" * 32, "--expected-op-id", restored["revision"], expect=1)
        self.assertEqual(err["error"]["code"], "version_not_found")
        deleted = self.cli("preview-delete", "--id", nid_, "--expected-op-id", restored["revision"], env=self.env("full"))
        # Delete via full mode then restore must be note_deleted.
        deleted = self.cli("apply-delete", "--change-token", deleted["change_token"], "--id", nid_, "--expected-op-id", restored["revision"], env=self.env("full"))
        err = self.cli("restore", "--id", nid_, "--version-op-id", created["revision"], "--expected-op-id", deleted["revision"], expect=1)
        self.assertEqual(err["error"]["code"], "note_deleted")

    def test_journal_failure_and_rotation_and_metadata(self):
        # Journal failure after commit: make writes.jsonl a directory.
        jpath = os.path.join(self.tooling, "writes.jsonl")
        if os.path.exists(jpath):
            os.unlink(jpath)
        os.mkdir(jpath)
        rc, out, err = run_mdc(self.db, ["create", "--title", "NoJournal", "--body", "b"], env=self.env("append"))
        self.assertEqual(rc, 0, err)
        res = json.loads(out)
        self.assertFalse(res["journaled"])
        self.assertIn("journal append failed", err)
        self.assertEqual(self.cli("get", "--id", res["note"]["id"])["note"]["revision"], res["revision"])
        os.rmdir(jpath)
        # Metadata env recorded only in journal.
        rc, out, err = run_mdc(
            self.db, ["create", "--title", "Meta", "--body", "b"],
            env=self.env("append", {"MDC_HARNESS": "custom-harness", "MDC_AGENT_MODEL": "test-model"}),
        )
        self.assertEqual(rc, 0, err)
        with open(jpath) as f:
            line = json.loads(f.read().strip().splitlines()[-1])
        self.assertEqual(line["harness"], "custom-harness")
        self.assertEqual(line["model"], "test-model")
        # Rotation at 5 MiB.
        filler = {"v": 1}
        line_bytes = (json.dumps(filler, separators=(",", ":")) + "\n").encode()
        with open(jpath, "wb") as f:
            f.write(line_bytes * (5 * 1024 * 1024 // len(line_bytes) + 1))
        before_size = os.path.getsize(jpath)
        self.assertGreater(before_size, 5 * 1024 * 1024)
        self.create("AfterRotate", "b")
        self.assertTrue(os.path.isfile(jpath + ".1"))
        with open(jpath) as f:
            lines = [json.loads(line) for line in f if line.strip()]
        self.assertEqual(len(lines), 1)
        self.assertEqual(lines[0]["tool"], "create_note")

    def test_concurrent_append_same_revision(self):
        created = self.create("Race", "base")
        nid_ = created["note"]["id"]
        env = os.environ.copy()
        for key in MDC_ENV_KEYS:
            env.pop(key, None)
        env.update(self.env("append"))
        cmd = [sys.executable, MDC, "--db", self.db, "append", "--id", nid_, "--expected-op-id", created["revision"]]
        procs = [
            subprocess.Popen(cmd + ["--text", "one"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8", env=env),
            subprocess.Popen(cmd + ["--text", "two"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8", env=env),
        ]
        outs = [p.communicate(timeout=30) for p in procs]
        codes = sorted(p.returncode for p in procs)
        self.assertEqual(codes, [0, 3], outs)
        hist = self.cli("history", "--id", nid_)
        self.assertEqual(hist["total"], 2)
        self.assertEqual(hist["revisions"][0]["action"], "edited")
        with open(os.path.join(self.tooling, "writes.jsonl")) as f:
            lines = [json.loads(line) for line in f if line.strip()]
        self.assertEqual(len(lines), 2)


class FullModeTests(IntegrationBase):
    def test_preview_apply_update_and_tokens(self):
        created = self.create("Update", "line1\nline2", ["a"])
        nid_ = created["note"]["id"]
        env = self.env("full")
        preview = self.cli(
            "preview-update", "--id", nid_, "--expected-op-id", created["revision"],
            "--title", "Updated", "--body", "line1\nline2\nline3", "--tags-json", json.dumps(["a", "b"]), env=env,
        )
        self.assertEqual(list(preview.keys()), ["change_token", "id", "base_revision", "expected_op_id", "title", "tags", "body", "before_hash", "after_hash"])
        self.assertTrue(preview["change_token"].startswith("mdt1."))
        self.assertEqual(len(preview["change_token"]), len("mdt1.") + 64)
        self.assertEqual(preview["base_revision"], created["revision"])
        self.assertEqual(preview["title"], {"before": "Update", "after": "Updated"})
        self.assertEqual(preview["tags"], {"before": ["a"], "after": ["a", "b"]})
        self.assertFalse(preview["body"]["truncated"])
        self.assertEqual(preview["body"]["added_lines"], 1)
        self.assertEqual(preview["body"]["removed_lines"], 0)
        self.assertEqual(preview["before_hash"], "sha256:" + hashlib.sha256(json.dumps(["Update", "line1\nline2", ["a"]], separators=(",", ":"), ensure_ascii=False).encode()).hexdigest())
        # Preview did not mutate ops.
        self.assertEqual(self.read_db("SELECT COUNT(*) FROM ops WHERE note_id=?", (nid_,))[0][0], 1)
        # Wrong fields -> change_token_mismatch.
        err = self.cli(
            "apply-update", "--change-token", preview["change_token"], "--id", nid_,
            "--expected-op-id", created["revision"], "--title", "Different",
            "--body", "line1\nline2\nline3", "--tags-json", json.dumps(["a", "b"]), env=env, expect=1,
        )
        self.assertEqual(err["error"]["code"], "change_token_mismatch")
        applied = self.cli(
            "apply-update", "--change-token", preview["change_token"], "--id", nid_,
            "--expected-op-id", created["revision"], "--title", "Updated",
            "--body", "line1\nline2\nline3", "--tags-json", json.dumps(["a", "b"]), env=env,
        )
        self.assertEqual(applied["action"], "update")
        self.assertEqual(applied["kind"], "put")
        self.assertEqual(applied["note"]["title"], "Updated")
        self.assertEqual(applied["note"]["tags"], ["a", "b"])
        self.assertEqual(applied["previous_revision"], created["revision"])
        self.assertEqual(applied["diff"]["body"]["added_lines"], 1)
        # Omitted fields are preserved.
        preview2 = self.cli("preview-update", "--id", nid_, "--expected-op-id", applied["revision"], "--title", "Only title", env=env)
        self.assertEqual(preview2["tags"], {"before": ["a", "b"], "after": ["a", "b"]})
        applied2 = self.cli("apply-update", "--change-token", preview2["change_token"], "--id", nid_, "--expected-op-id", applied["revision"], "--title", "Only title", env=env)
        self.assertEqual(applied2["note"]["body"], "line1\nline2\nline3")
        self.assertEqual(applied2["note"]["tags"], ["a", "b"])
        # No-op preview -> no_change.
        err = self.cli("preview-update", "--id", nid_, "--expected-op-id", applied2["revision"], "--title", "Only title", env=env, expect=1)
        self.assertEqual(err["error"]["code"], "no_change")
        # Stale preview -> conflict exit 3.
        err = self.cli("preview-update", "--id", nid_, "--expected-op-id", created["revision"], "--title", "x", env=env, expect=3)
        self.assertEqual(err["error"]["code"], "conflict")
        self.assertEqual(err["error"]["details"]["current_revision"], applied2["revision"])
        # Apply race: preview, mutate, apply old token -> conflict.
        preview3 = self.cli("preview-update", "--id", nid_, "--expected-op-id", applied2["revision"], "--title", "Race", env=env)
        appended = self.cli("append", "--id", nid_, "--expected-op-id", applied2["revision"], "--text", "more")
        err = self.cli("apply-update", "--change-token", preview3["change_token"], "--id", nid_, "--expected-op-id", applied2["revision"], "--title", "Race", env=env, expect=3)
        self.assertEqual(err["error"]["code"], "conflict")
        self.assertEqual(err["error"]["details"]["current_revision"], appended["revision"])
        # Validation limits.
        self.assertEqual(self.cli("preview-update", "--id", nid_, "--expected-op-id", appended["revision"], "--title", "x" * 4097, env=env, expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("preview-update", "--id", nid_, "--expected-op-id", appended["revision"], "--tags-json", json.dumps(["a", "a"]), env=env, expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("preview-update", "--id", nid_, "--expected-op-id", appended["revision"], env=env, expect=2)["error"]["code"], "invalid_arguments")
        self.assertEqual(self.cli("preview-update", "--id", nid_, "--expected-op-id", appended["revision"], "--body", "a", "--body-file", "/nonexistent", env=env, expect=2)["error"]["code"], "invalid_arguments")

    def test_delete_resurrect_and_history(self):
        created = self.create("Delete me", "content here", ["tag"])
        nid_ = created["note"]["id"]
        env = self.env("full")
        appended = self.cli("append", "--id", nid_, "--expected-op-id", created["revision"], "--text", "more")
        preview = self.cli("preview-delete", "--id", nid_, "--expected-op-id", appended["revision"], env=env)
        self.assertEqual(list(preview.keys()), ["change_token", "id", "base_revision", "expected_op_id", "before"])
        self.assertEqual(preview["before"]["title"], "Delete me")
        self.assertEqual(preview["before"]["body_chars"], len("content here\n\nmore"))
        self.assertEqual(preview["before"]["body_preview"], "content here more")
        err = self.cli("apply-delete", "--change-token", "mdt1." + "0" * 64, "--id", nid_, "--expected-op-id", appended["revision"], env=env, expect=1)
        self.assertEqual(err["error"]["code"], "change_token_mismatch")
        deleted = self.cli("apply-delete", "--change-token", preview["change_token"], "--id", nid_, "--expected-op-id", appended["revision"], env=env)
        self.assertEqual(list(deleted.keys()), ["change_id", "action", "kind", "deleted", "id", "revision", "previous_revision", "diff", "undo_token", "undo_of_change_id", "journaled"])
        self.assertEqual(deleted["kind"], "delete")
        self.assertTrue(deleted["deleted"])
        self.assertEqual(deleted["id"], nid_)
        self.assertEqual(deleted["previous_revision"], appended["revision"])
        self.assertEqual(deleted["diff"]["title"], {"before": "Delete me", "after": ""})
        self.assertEqual(deleted["diff"]["body"]["removed_lines"], 3)
        self.assertEqual(self.read_db("SELECT deleted FROM notes WHERE id=?", (nid_,))[0][0], 1)
        err = self.cli("get", "--id", nid_, expect=1)
        self.assertEqual(err["error"]["code"], "note_not_found")
        hist = self.cli("history", "--id", nid_)
        self.assertTrue(hist["deleted"])
        self.assertEqual(hist["total"], 3)
        self.assertEqual(hist["revisions"][0]["action"], "deleted")
        self.assertEqual(hist["revisions"][0]["op_kind"], "delete")
        self.assertEqual(hist["revisions"][0]["actor"]["device_label"], "mcode (agent)")
        # Resurrect errors and success.
        err = self.cli("resurrect", "--id", nid_, "--version-op-id", created["revision"], "--expected-op-id", appended["revision"], env=env, expect=3)
        self.assertEqual(err["error"]["code"], "conflict")
        self.assertTrue(err["error"]["details"]["deleted"])
        err = self.cli("resurrect", "--id", nid_, "--version-op-id", deleted["revision"], "--expected-op-id", deleted["revision"], env=env, expect=1)
        self.assertEqual(err["error"]["code"], "version_not_found")
        res = self.cli("resurrect", "--id", nid_, "--version-op-id", created["revision"], "--expected-op-id", deleted["revision"], env=env)
        self.assertEqual(res["action"], "resurrect")
        self.assertEqual(res["note"]["title"], "Delete me")
        self.assertEqual(res["note"]["body"], "content here")
        self.assertEqual(res["note"]["tags"], ["tag"])
        self.assertEqual(res["previous_revision"], deleted["revision"])
        self.assertEqual(res["note"]["created_at"], created["note"]["created_at"])
        self.assertGreater(res["note"]["updated_at"], deleted["diff"]["body"]["before_chars"])
        # Live target -> not_deleted.
        err = self.cli("resurrect", "--id", nid_, "--version-op-id", created["revision"], "--expected-op-id", res["revision"], env=env, expect=1)
        self.assertEqual(err["error"]["code"], "not_deleted")
        # Delete projection cleared content but ops retain it.
        self.assertEqual(self.read_db("SELECT COUNT(*) FROM ops WHERE note_id=? AND op_id=?", (nid_, created["revision"]))[0][0], 1)
        # Scope checks resurrect historical tags and delete current tags.
        env_tag = self.env("full", {"MDC_WRITE_TAG": "other"})
        preview2 = self.cli("preview-delete", "--id", nid_, "--expected-op-id", res["revision"], env=env, expect=0)
        err = self.cli("apply-delete", "--change-token", preview2["change_token"], "--id", nid_, "--expected-op-id", res["revision"], env=env_tag, expect=1)
        self.assertEqual(err["error"]["code"], "write_scope_denied")

    def test_undo_matrix(self):
        env = self.env("full")
        # create -> undo delete -> undo resurrect
        c = self.create("UndoCreate", "body", ["t"])
        nid_ = c["note"]["id"]
        u1 = self.cli("undo", "--undo-token", c["undo_token"], env=env)
        self.assertEqual(u1["action"], "undo")
        self.assertEqual(u1["kind"], "delete")
        self.assertEqual(u1["undo_of_change_id"], c["change_id"])
        self.assertEqual(u1["previous_revision"], c["revision"])
        self.assertEqual(self.cli("get", "--id", nid_, expect=1)["error"]["code"], "note_not_found")
        # returned token action delete -> re-undo resurrects
        tok2 = json.loads(base64.urlsafe_b64decode(u1["undo_token"][5:] + "=" * ((4 - len(u1["undo_token"][5:]) % 4) % 4)).decode())
        self.assertEqual(tok2["action"], "delete")
        self.assertEqual(tok2["before_op_id"], c["revision"])
        self.assertEqual(tok2["after_op_id"], u1["revision"])
        self.assertIsNone(tok2["source_op_id"])
        u2 = self.cli("undo", "--undo-token", u1["undo_token"], env=env)
        self.assertEqual(u2["action"], "undo")
        self.assertEqual(u2["kind"], "put")
        self.assertEqual(u2["undo_of_change_id"], u1["change_id"])
        self.assertEqual(u2["note"]["title"], "UndoCreate")
        self.assertEqual(u2["note"]["body"], "body")
        # append -> undo restore -> undo re-restore
        a1 = self.cli("append", "--id", nid_, "--expected-op-id", u2["revision"], "--text", "appended")
        ua = self.cli("undo", "--undo-token", a1["undo_token"], env=env)
        self.assertEqual(ua["action"], "undo")
        self.assertEqual(ua["kind"], "put")
        self.assertEqual(ua["note"]["body"], "body")
        self.assertEqual(ua["undo_of_change_id"], a1["change_id"])
        toka = json.loads(base64.urlsafe_b64decode(ua["undo_token"][5:] + "=" * ((4 - len(ua["undo_token"][5:]) % 4) % 4)).decode())
        self.assertEqual(toka["action"], "restore")
        self.assertEqual(toka["source_op_id"], a1["previous_revision"])
        ua2 = self.cli("undo", "--undo-token", ua["undo_token"], env=env)
        self.assertEqual(ua2["note"]["body"], "body\n\nappended")
        # update -> undo restores prior content
        preview = self.cli("preview-update", "--id", nid_, "--expected-op-id", ua2["revision"], "--body", "changed", env=env)
        upd = self.cli("apply-update", "--change-token", preview["change_token"], "--id", nid_, "--expected-op-id", ua2["revision"], "--body", "changed", env=env)
        uu = self.cli("undo", "--undo-token", upd["undo_token"], env=env)
        self.assertEqual(uu["note"]["body"], "body\n\nappended")
        # restore -> undo restores content before restore
        restored = self.cli("restore", "--id", nid_, "--version-op-id", c["revision"], "--expected-op-id", uu["revision"])
        self.assertEqual(restored["note"]["body"], "body")
        ur = self.cli("undo", "--undo-token", restored["undo_token"], env=env)
        self.assertEqual(ur["note"]["body"], "body\n\nappended")
        # delete -> undo resurrects -> undo deletes again
        pd = self.cli("preview-delete", "--id", nid_, "--expected-op-id", ur["revision"], env=env)
        dl = self.cli("apply-delete", "--change-token", pd["change_token"], "--id", nid_, "--expected-op-id", ur["revision"], env=env)
        ud = self.cli("undo", "--undo-token", dl["undo_token"], env=env)
        self.assertEqual(ud["action"], "undo")
        self.assertEqual(ud["kind"], "put")
        self.assertEqual(ud["note"]["body"], "body\n\nappended")
        tokd = json.loads(base64.urlsafe_b64decode(ud["undo_token"][5:] + "=" * ((4 - len(ud["undo_token"][5:]) % 4) % 4)).decode())
        self.assertEqual(tokd["action"], "resurrect")
        self.assertEqual(tokd["before_op_id"], dl["revision"])
        self.assertEqual(tokd["source_op_id"], dl["previous_revision"])
        ud2 = self.cli("undo", "--undo-token", ud["undo_token"], env=env)
        self.assertEqual(ud2["kind"], "delete")
        # resurrect -> undo deletes -> undo resurrects
        r = self.cli("resurrect", "--id", nid_, "--version-op-id", c["revision"], "--expected-op-id", ud2["revision"], env=env)
        urn = self.cli("undo", "--undo-token", r["undo_token"], env=env)
        self.assertEqual(urn["kind"], "delete")
        self.assertEqual(self.cli("get", "--id", nid_, expect=1)["error"]["code"], "note_not_found")
        urn2 = self.cli("undo", "--undo-token", urn["undo_token"], env=env)
        self.assertEqual(urn2["note"]["body"], "body")
        # All undo operations attributed to agent in history.
        hist = self.cli("history", "--id", nid_, "--limit", "100")
        for rev in hist["revisions"]:
            self.assertEqual(rev["actor"]["agent_device_id"], self.agent_id)
            self.assertEqual(rev["actor"]["device_label"], "mcode (agent)")

    def test_undo_stale_and_invalid_tokens(self):
        env = self.env("full")
        c = self.create("Stale", "v1")
        nid_ = c["note"]["id"]
        self.cli("append", "--id", nid_, "--expected-op-id", c["revision"], "--text", "v2")
        err = self.cli("undo", "--undo-token", c["undo_token"], env=env, expect=3)
        self.assertEqual(err["error"]["code"], "undo_conflict")
        self.assertIn("current_revision", err["error"]["details"])
        for bad in ("", "mdu1.", "mdu1.!!!", "notatoken", "mdu1." + base64.urlsafe_b64encode(b"{}").decode().rstrip("=")):
            err = self.cli("undo", "--undo-token", bad, env=env, expect=1)
            self.assertEqual(err["error"]["code"], "undo_invalid", bad)
        # Forged token with unknown action / missing referenced op.
        def forge(obj):
            raw = json.dumps(obj, separators=(",", ":")).encode()
            return "mdu1." + base64.urlsafe_b64encode(raw).decode().rstrip("=")
        good = json.loads(base64.urlsafe_b64decode(c["undo_token"][5:] + "=" * ((4 - len(c["undo_token"][5:]) % 4) % 4)).decode())
        bad_action = dict(good, action="nope")
        self.assertEqual(self.cli("undo", "--undo-token", forge(bad_action), env=env, expect=1)["error"]["code"], "undo_invalid")
        missing_op = dict(good, after_op_id="f" * 32)
        self.assertEqual(self.cli("undo", "--undo-token", forge(missing_op), env=env, expect=1)["error"]["code"], "undo_invalid")
        self.assertEqual(self.cli("undo", "--undo-token", "x" * 2049, env=env, expect=1)["error"]["code"], "undo_invalid")

    def test_update_scope_and_delete_scope(self):
        c = self.create("Scoped", "body", ["alpha"])
        nid_ = c["note"]["id"]
        env_full = self.env("full")
        env_other = self.env("full", {"MDC_WRITE_TAG": "beta"})
        preview = self.cli("preview-update", "--id", nid_, "--expected-op-id", c["revision"], "--title", "New", env=env_other, expect=1)
        self.assertEqual(preview["error"]["code"], "write_scope_denied")
        env_ids = self.env("full", {"MDC_WRITE_NOTE_IDS": nid(2)})
        self.assertEqual(self.cli("preview-update", "--id", nid_, "--expected-op-id", c["revision"], "--title", "New", env=env_ids, expect=1)["error"]["code"], "write_scope_denied")
        # Undo scope checks token note id and current tags.
        env_only_other = self.env("full", {"MDC_WRITE_NOTE_IDS": nid(2)})
        self.assertEqual(self.cli("undo", "--undo-token", c["undo_token"], env=env_only_other, expect=1)["error"]["code"], "write_scope_denied")
        env_alpha = self.env("full", {"MDC_WRITE_TAG": "alpha"})
        self.cli("undo", "--undo-token", c["undo_token"], env=env_alpha)


class McpWriteTests(IntegrationBase):
    def start_mcp(self, env, extra_global=None):
        full_env = os.environ.copy()
        for key in MDC_ENV_KEYS:
            full_env.pop(key, None)
        full_env.update(env)
        cmd = [sys.executable, MDC, "--db", self.db]
        if extra_global:
            cmd += extra_global
        cmd += ["mcp"]
        proc = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", bufsize=1, env=full_env,
        )
        self.addCleanup(self._stop, proc)
        return proc

    def _stop(self, proc):
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            try:
                stream.close()
            except Exception:
                pass

    def send(self, proc, obj):
        proc.stdin.write(json.dumps(obj, ensure_ascii=False) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        if line == "":
            self.fail("server closed stdout stderr=%r" % proc.stderr.read())
        return json.loads(line)

    def call(self, proc, id_, name, args):
        return self.send(proc, {"jsonrpc": "2.0", "id": id_, "method": "tools/call", "params": {"name": name, "arguments": args}})

    def test_tools_list_by_mode_and_annotations(self):
        # Default/off read server exposes read tools only and no write tools.
        read_proc = self.start_mcp({})
        r = self.send(read_proc, {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}})
        names = [t["name"] for t in r["result"]["tools"]]
        self.assertEqual(names, ["search_notes", "get_note", "list_recent", "list_tags", "notes_status", "get_note_history"])
        r = self.send(read_proc, {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "create_note", "arguments": {"title": "x"}}})
        self.assertTrue(r["result"]["isError"])
        self.assertEqual(json.loads(r["result"]["content"][0]["text"])["error"]["code"], "write_disabled")
        r = self.send(read_proc, {"jsonrpc": "2.0", "id": 3, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}})
        self.assertIn("read-only", r["result"]["instructions"].lower())
        # Append mode.
        proc = self.start_mcp(self.env("append"))
        r = self.send(proc, {"jsonrpc": "2.0", "id": 4, "method": "tools/list", "params": {}})
        tools = r["result"]["tools"]
        names = [t["name"] for t in tools]
        self.assertEqual(names, ["search_notes", "get_note", "list_recent", "list_tags", "notes_status", "get_note_history", "create_note", "append_note", "restore_note", "undo_change"])
        by_name = {t["name"]: t for t in tools}
        for name in ("create_note", "append_note", "restore_note", "undo_change"):
            self.assertEqual(by_name[name]["annotations"], {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False})
        for name in ("search_notes", "get_note_history"):
            self.assertEqual(by_name[name]["annotations"], {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False})
        # Call create_note via MCP.
        r = self.call(proc, 5, "create_note", {"title": "MCP", "body": "hello", "tags": ["m"]})
        self.assertFalse(r["result"]["isError"])
        env = tool_text(r)
        self.assertEqual(env["action"], "create")
        self.assertEqual(env["note"]["title"], "MCP")
        # Full-mode tool in append mode -> write_disabled.
        r = self.call(proc, 6, "preview_update", {"id": env["note"]["id"], "expected_op_id": env["revision"], "title": "x"})
        self.assertTrue(r["result"]["isError"])
        self.assertEqual(json.loads(r["result"]["content"][0]["text"])["error"]["code"], "write_disabled")
        # Full mode lists all write tools and annotations.
        full_proc = self.start_mcp(self.env("full"))
        r = self.send(full_proc, {"jsonrpc": "2.0", "id": 7, "method": "tools/list", "params": {}})
        names = [t["name"] for t in r["result"]["tools"]]
        self.assertEqual(names[-5:], ["preview_update", "apply_update", "preview_delete", "apply_delete", "resurrect_note"])
        by_name = {t["name"]: t for t in r["result"]["tools"]}
        self.assertEqual(by_name["preview_update"]["annotations"]["readOnlyHint"], True)
        self.assertEqual(by_name["preview_delete"]["annotations"]["readOnlyHint"], True)
        self.assertEqual(by_name["preview_delete"]["annotations"]["destructiveHint"], False)
        self.assertEqual(by_name["apply_update"]["annotations"], {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False})
        self.assertEqual(by_name["apply_delete"]["annotations"], {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False})
        self.assertEqual(by_name["resurrect_note"]["annotations"]["destructiveHint"], False)
        # Unknown tool still JSON-RPC -32602.
        r = self.call(full_proc, 8, "nope", {})
        self.assertEqual(r["error"]["code"], -32602)
        # MCP tool error envelope includes details for conflict.
        r = self.call(full_proc, 9, "append_note", {"id": env["note"]["id"], "expected_op_id": "0" * 32, "text": "x"})
        self.assertTrue(r["result"]["isError"])
        obj = json.loads(r["result"]["content"][0]["text"])
        self.assertEqual(obj["error"]["code"], "conflict")
        self.assertIn("current_revision", obj["error"]["details"])

    def test_mcp_startup_ensure_and_missing_config(self):
        # Register a second profile without ensuring state, then start write server.
        reg_path = os.path.join(self.tooling, "agents.json")
        with open(reg_path) as f:
            reg = json.load(f)
        profile = {"profile": "claude-code", "display_name": "claude-code",
                   "device_id": str(uuid.uuid4()), "created_at": BASE, "updated_at": BASE}
        reg["agents"].append(profile)
        with open(reg_path, "w") as f:
            json.dump(reg, f)
        env = self.env("append", {"MDC_AGENT_PROFILE": "claude-code"})
        proc = self.start_mcp(env)
        r = self.send(proc, {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}})
        self.assertEqual(len(r["result"]["tools"]), 10)
        rows = self.read_db("SELECT capabilities_json FROM client_states WHERE device_id=?", (profile["device_id"],))
        self.assertEqual(len(rows), 1)
        self.assertIn("agent-name-claude-code", rows[0][0])
        # Missing profile/writer: tools still listed, calls return structured errors.
        env_bad = {"MDC_WRITE_MODE": "append", "MDC_AGENT_PROFILE": "missing", "MDC_WRITER_PATH": "/nonexistent", "MDC_TOOLING_DIR": self.tooling}
        proc2 = self.start_mcp(env_bad)
        r = self.send(proc2, {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
        self.assertEqual(len(r["result"]["tools"]), 10)
        r = self.call(proc2, 3, "create_note", {"title": "x"})
        self.assertTrue(r["result"]["isError"])
        self.assertEqual(json.loads(r["result"]["content"][0]["text"])["error"]["code"], "agent_not_registered")

    def test_mcp_global_config_overrides_env(self):
        env = {"MDC_WRITE_MODE": "append", "MDC_AGENT_PROFILE": "missing", "MDC_WRITER_PATH": "/nonexistent"}
        proc = self.start_mcp(env, extra_global=["--writer", self.writer, "--agent-profile", "mcode", "--tooling-dir", self.tooling])
        r = self.call(proc, 1, "create_note", {"title": "Override", "body": "x"})
        self.assertFalse(r["result"]["isError"])
        self.assertEqual(tool_text(r)["action"], "create")


if __name__ == "__main__":
    unittest.main(verbosity=2)
