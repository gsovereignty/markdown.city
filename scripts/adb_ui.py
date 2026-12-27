#!/usr/bin/env python3
"""Tiny adb UI automation helper for driving the Markdown City Android app.
Usage:
  adb_ui.py dump                        # list text/desc nodes with center coords
  adb_ui.py tap "Text"                  # tap node whose text or content-desc matches exactly (or substring with --contains)
  adb_ui.py longtap "Text"
  adb_ui.py type "some text"            # types into focused field (spaces as %s; newlines via keyevents)
  adb_ui.py tapxy X Y
  adb_ui.py key KEYCODE_EVENT
  adb_ui.py wait "Text" [seconds]
  adb_ui.py screenshot /path/file.png
"""
import re, subprocess, sys, time, xml.etree.ElementTree as ET

ADB = "/Volumes/SSD/Android/sdk/platform-tools/adb"

def sh(args, check=False, binary=False):
    p = subprocess.run(args, capture_output=True)
    if check and p.returncode != 0:
        raise RuntimeError(p.stderr.decode(errors="replace"))
    return p.stdout if binary else p.stdout.decode(errors="replace")

def dump_nodes():
    for _ in range(3):
        sh([ADB, "shell", "uiautomator", "dump", "/sdcard/mc_ui.xml"])
        out = sh([ADB, "exec-out", "cat", "/sdcard/mc_ui.xml"])
        if out.strip().startswith("<?xml"):
            break
        time.sleep(0.7)
    root = ET.fromstring(out)
    nodes = []
    for n in root.iter("node"):
        text = n.attrib.get("text", "")
        desc = n.attrib.get("content-desc", "")
        cls = n.attrib.get("class", "").split(".")[-1]
        rid = n.attrib.get("resource-id", "")
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.attrib.get("bounds", ""))
        if not m:
            continue
        x1, y1, x2, y2 = map(int, m.groups())
        nodes.append({"text": text, "desc": desc, "cls": cls, "id": rid, "x": (x1 + x2) // 2, "y": (y1 + y2) // 2, "b": (x1, y1, x2, y2), "clickable": n.attrib.get("clickable") == "true"})
    return nodes

def find_node(label, contains=False):
    nodes = dump_nodes()
    for n in nodes:
        for v in (n["text"], n["desc"]):
            v = v or ""
            if (contains and label in v) or (not contains and v == label):
                return n
    return None

def cmd_tap(label, contains=False):
    n = find_node(label, contains)
    if not n:
        print("NOT FOUND:", label)
        sys.exit(2)
    sh([ADB, "shell", "input", "tap", str(n["x"]), str(n["y"])])
    print("tapped", label, n["x"], n["y"])

def cmd_type(text):
    # Must be focused already. Use %s for spaces; newlines are sent as ENTER keyevents.
    lines = text.split("\n")
    for i, line in enumerate(lines):
        if line:
            esc = line.replace(" ", "%s").replace("'", "'\\''")
            # Wrap in single quotes so the device shell does not interpret #, *, (, ), etc.
            sh([ADB, "shell", "input text '" + esc + "'"])
        if i < len(lines) - 1:
            sh([ADB, "shell", "input", "keyevent", "66"])
            time.sleep(0.15)
    print("typed", len(text), "chars")

def main():
    if len(sys.argv) < 2:
        print(__doc__); return
    c = sys.argv[1]
    if c == "dump":
        for n in dump_nodes():
            if n["text"] or n["desc"]:
                print(repr(n["text"]), "desc=" + repr(n["desc"]), n["cls"], f"@({n['x']},{n['y']})", "id=" + n["id"])
    elif c == "tap":
        cmd_tap(sys.argv[2], contains="--contains" in sys.argv)
    elif c == "longtap":
        n = find_node(sys.argv[2])
        if not n:
            print("NOT FOUND:", sys.argv[2]); sys.exit(2)
        sh([ADB, "shell", "input", "swipe", str(n["x"]), str(n["y"]), str(n["x"]), str(n["y"]), "1200"])
        print("longtapped", sys.argv[2])
    elif c == "tapxy":
        sh([ADB, "shell", "input", "tap", sys.argv[2], sys.argv[3]])
    elif c == "type":
        cmd_type(sys.argv[2])
    elif c == "key":
        sh([ADB, "shell", "input", "keyevent", sys.argv[2]])
    elif c == "wait":
        deadline = time.time() + float(sys.argv[3] if len(sys.argv) > 3 else 10)
        while time.time() < deadline:
            if find_node(sys.argv[2], contains="--contains" in sys.argv):
                print("found", sys.argv[2]); return
            time.sleep(0.5)
        print("TIMEOUT waiting for", sys.argv[2]); sys.exit(3)
    elif c == "screenshot":
        data = sh([ADB, "exec-out", "screencap", "-p"], binary=True)
        open(sys.argv[2], "wb").write(data)
        print("saved", sys.argv[2], len(data))
    else:
        print(__doc__)

if __name__ == "__main__":
    main()
