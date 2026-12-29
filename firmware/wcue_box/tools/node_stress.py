"""Loads a WCUE LED Node and reads its own numbers: a 3,000-pixel screen on four
outputs (R60: 3,000 px at 40 fps), plain and heavy 1D / 2D / sound effects,
each held a few seconds; prints the node's fps, its worst frame (ms: render
and LED output) and free heap. Use a box whose show may change, e.g. the PC
box (the show is backed up and put back):

    python tools/node_stress.py 192.168.1.171:8090 node-af74ef
"""

import json
import sys
import time

sys.path.insert(0, __import__("os").path.dirname(__import__("os").path.abspath(__file__)))
import box_check as b  # noqa: E402

FX = ["none", "rainbow", "fire_2012", "pacifica", "noise_1", "black_hole", "julia", "metaballs",
      "octopus", "dna", "game_of_life", "distortion_waves", "geq", "waterfall", "scrolling_text"]


def node_stats(a, node, secs):
    """The node's stats over [secs] (two stat reports at least)."""
    seen = []
    end = time.time() + secs
    while time.time() < end:
        a.texts.clear()
        a.cmd({"t": "get", "what": f"nodes/{node}"})
        a.pump(0.3)
        for m in a.texts:
            if m.get("t") == "value" and isinstance(m.get("v"), dict):
                seen.append(m["v"])
        time.sleep(1.7)
    return seen


def main():
    args = [x for x in sys.argv[1:] if not x.startswith("--")]
    b.HOST = args[0] if args else b.HOST
    node = args[1] if len(args) > 1 else "pc-node-1"
    w, h = 60, 50
    print(f"WCUE LED Box at {b.HOST}, node {node}, {w}x{h} = {w * h} px on 4 outputs")
    backup = b.http("/api/backup", timeout=30)
    a = b.Ws()
    a.hello()
    a.cmd({"t": "show", "do": "new", "name": "node_stress"})
    per = w * h // 4
    outs = [{"gpio": g, "type": "WS2812B", "order": "GRB", "count": per, "start": i * per}
            for i, g in enumerate([2, 4, 14, 15])]
    a.cmd({"t": "set", "path": "matrices/1", "v": {"name": "Big", "node": node, "outputs": outs,
                                                    "panels": {"w": w, "h": h, "serpentine": True},
                                                    "gamma": True, "maxmA": 0}})
    a.cmd({"t": "set", "path": "fixtures/1", "v": {"type": "matrix", "matrix": 1, "label": "Big"}})
    time.sleep(2)
    a.cmd({"t": "edit", "on": True})
    a.cmd({"t": "sel", "fixtures": [1]})
    a.cmd({"t": "colour", "rgb": [65535, 20000, 0], "slot": "C1"})
    rows = []
    for fx in FX:
        a.cmd({"t": "effect", "fx": fx, "sx": 160, "ix": 160, "pal": 0, "text": "WCUE LED"})
        st = node_stats(a, node, 6)[-2:]
        fps = min((s.get("fps", 0) for s in st), default=0)
        ms = max((s.get("ms", 0) for s in st), default=0)
        heap = min((s.get("heap", 0) for s in st), default=0)
        out = max((s.get("outMs", 0) for s in st), default=0)
        avg = max((s.get("avgMs", 0) for s in st), default=0)
        on = st[-1] if st else {}
        rows.append((fx, fps, ms, heap))
        print(f"  {fx:18} {fps:3} fps  avg {avg:5.1f} ms  worst {ms:3} ms (out {out:3})  heap {heap:6}  leds {on.get('leds')} online {on.get('online')}")
        b.check(f"{fx}: 38+ fps", fps >= 38)
    a.cmd({"t": "effect", "fx": "none"})
    a.cmd({"t": "prog", "do": "clear_all"})
    a.cmd({"t": "edit", "on": False})
    r = b.http("/api/backup", backup, "PUT", 60)
    b.check("show put back", b"ok" in r)
    a.close()
    print(f"\n{len(b.failures)} failed" + (": " + ", ".join(b.failures) if b.failures else ""))


if __name__ == "__main__":
    main()
