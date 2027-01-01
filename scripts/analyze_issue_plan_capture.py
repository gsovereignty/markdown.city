#!/usr/bin/env python3
"""Verifies the issue-plan local-relay capture: events published, ciphertext-only, no canaries."""
import json
import sys
from collections import Counter

capture, out_path = sys.argv[1], sys.argv[2]
rows = [json.loads(line) for line in open(capture, encoding="utf-8") if line.strip()]
events = []
seen_ids = set()
outside_parts = []
inside_parts = []
for row in rows:
    raw = row.get("raw")
    if row.get("dir") == "in" and isinstance(raw, str) and raw.startswith('["EVENT"'):
        ev = json.loads(raw)[1]
        if ev.get("id") not in seen_ids:
            seen_ids.add(ev.get("id"))
            events.append(ev)
        inside_parts.append(ev.get("content", ""))
        clone = dict(row)
        ev2 = dict(ev)
        ev2["content"] = "<NIP44_CIPHERTEXT>"
        clone["raw"] = json.dumps(["EVENT", ev2])
        outside_parts.append(json.dumps(clone, sort_keys=True))
    elif row.get("dir") == "stored" and isinstance(row.get("event"), dict):
        ev = row["event"]
        if ev.get("id") not in seen_ids:
            seen_ids.add(ev.get("id"))
            events.append(ev)
        inside_parts.append(ev.get("content", ""))
        clone = dict(row)
        ev2 = dict(ev)
        ev2["content"] = "<NIP44_CIPHERTEXT>"
        clone["event"] = ev2
        outside_parts.append(json.dumps(clone, sort_keys=True))
    else:
        outside_parts.append(json.dumps(row, sort_keys=True))

outside = "\n".join(outside_parts).lower()
inside = "\n".join(inside_parts).lower()
canaries = [
    "local e2e note", "canary_local_auto_sync", "pre_sync_marker", "during_sync_marker",
    '"title"', '"body"', '"op_id"', "mc1",
]
lines = []
lines.append("ISSUE PLAN LOCAL RELAY CAPTURE ANALYSIS")
lines.append("file: " + capture)
lines.append("rows: %d  events: %d  kinds: %s" % (len(rows), len(events), dict(Counter(e.get("kind") for e in events))))
lines.append("")
lines.append("CANARY SCAN (outside = protocol metadata/tags/filters; inside = base64 ciphertext):")
ok = True
for c in canaries:
    cl = c.lower()
    o = outside.count(cl)
    i = inside.count(cl)
    if o != 0:
        ok = False
    lines.append("  %-28s outside=%d inside=%d" % (c, o, i))
lines.append("")
lines.append("outside plaintext canaries: %s" % ("PASS" if ok else "FAIL"))
wrap_count = sum(1 for e in events if e.get("kind") == 1059)
lines.append("kind-1059 wraps (unique): %d" % wrap_count)
if wrap_count < 2:
    ok = False
lines.append("")
lines.append("events:")
for e in events:
    tags = e.get("tags") or []
    p = tags[0][1][:12] + "…" if len(tags) == 1 and tags[0][0] == "p" else "?"
    lines.append("  %s kind=%s p=%s created_at=%s content_len=%d" % (
        (e.get("id") or "")[:16] + "…", e.get("kind"), p, e.get("created_at"), len(e.get("content", ""))))
text = "\n".join(lines)
open(out_path, "w", encoding="utf-8").write(text + "\n")
print(text)
if not ok:
    sys.exit(1)
