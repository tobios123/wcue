"""Checks a WCUE LED Node through a real WCUE LED Box: the node is online, gets its
matrix, shows a colour, runs effects (rainbow, Scrolling Text) on the box's
clock, and its live view reaches the app. Run a node first, e.g. the PC one:

    firmware/wcue_node/.pio/build/pc/program.exe --box 192.168.1.102:80 --id pc-node-1
    python tools/node_check.py 192.168.1.102 pc-node-1

The box's show is backed up first and put back at the end.
"""

import json
import sys
import time

sys.path.insert(0, __import__("os").path.dirname(__import__("os").path.abspath(__file__)))
import box_check as b  # noqa: E402


def view(ws, secs=0.6):
    """The latest matrix view frame: (w, h, [rgb...])."""
    ws.pump(secs)
    for f in reversed(ws.bins):
        if f[0] == 4 and len(f) >= 4:
            w, h = f[2], f[3]
            px = f[4:4 + w * h * 3]
            return w, h, [tuple(px[i:i + 3]) for i in range(0, len(px), 3)]
    return None


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    b.HOST = args[0] if args else b.HOST
    node = args[1] if len(args) > 1 else "pc-node-1"
    print(f"WCUE LED Box at {b.HOST}, node {node}")
    backup = b.http("/api/backup", timeout=30)
    a = b.Ws()
    _, snap, _ = a.hello()
    st = snap["state"]
    on = st.get("nodes", {}).get(node, {})
    b.check("node online at the box", on.get("online") is True, json.dumps(on)[:160])
    a.cmd({"t": "show", "do": "new", "name": "node_check"})
    a.cmd({"t": "set", "path": "matrices/1", "v": {"name": "Screen", "node": node,
                                                    "outputs": [{"gpio": 2, "type": "WS2812B", "order": "GRB", "count": 256}],
                                                    "panels": {"w": 16, "h": 16, "serpentine": True},
                                                    "gamma": False, "maxmA": 0}})
    a.cmd({"t": "set", "path": "fixtures/1", "v": {"type": "matrix", "matrix": 1, "label": "Screen"}})
    time.sleep(1.5)
    a.pump(0.5)
    a.texts.clear()
    r = a.cmd({"t": "get", "what": f"nodes/{node}"})
    a.pump(0.5)
    vals = [m for m in a.texts if m.get("t") == "value"]
    nst = vals[-1]["v"] if vals else {}
    b.check("node got matrix 1", (nst or {}).get("matrix") == 1, json.dumps(nst)[:160])
    a.send({"t": "sub", "view": "matrices/1"})
    a.cmd({"t": "edit", "on": True})
    a.cmd({"t": "sel", "fixtures": [1]})
    a.cmd({"t": "colour", "rgb": [65535, 0, 0], "slot": "C1"})
    time.sleep(0.5)
    v = view(a, 1.0)
    reds = sum(1 for p in v[2] if p[0] > 200 and p[1] < 30 and p[2] < 30) if v else 0
    b.check("colour: the screen is red (live view)", v is not None and reds >= len(v[2]) * 0.9,
            f"{v[0]}x{v[1]}, {reds} red" if v else "no view frames")
    a.cmd({"t": "effect", "fx": "rainbow", "sx": 200, "ix": 128, "pal": 0})
    v1 = view(a, 0.5)
    v2 = view(a, 0.5)
    b.check("effect: rainbow moves", v1 and v2 and v1[2] != v2[2] and len(set(v2[2])) > 8,
            f"{len(set(v2[2])) if v2 else 0} colours")
    a.cmd({"t": "effect", "fx": "scrolling_text", "sx": 200, "ix": 128, "pal": 0, "text": "WCUE LED"})
    frames = [view(a, 0.4) for _ in range(5)]
    lit = [sum(1 for p in f[2] if sum(p) > 60) for f in frames if f]
    b.check("Scrolling Text: letters, moving", lit and max(lit) > 5 and len(set(map(str, frames))) > 1,
            f"lit pixels {lit}")
    a.cmd({"t": "effect", "fx": "none"})
    a.cmd({"t": "prog", "do": "clear_all"})
    a.cmd({"t": "edit", "on": False})
    v = view(a, 0.8)
    b.check("EDIT closed: dark", v is not None and all(sum(p) < 10 for p in v[2]))
    r = b.http("/api/backup", backup, "PUT", 60)
    b.check("show put back", b"ok" in r)
    a.close()
    print(f"\n{len(b.failures)} failed" + (": " + ", ".join(b.failures) if b.failures else ""))


if __name__ == "__main__":
    main()
