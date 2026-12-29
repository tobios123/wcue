"""R60d / R66b on a real node: a cue with an effect running on the node;
the node restarts and comes back with the look by itself; then the box goes
away (--box-down: the PC box's program.exe is stopped) and the node keeps
playing. The show is backed up first and put back (unless the box is down).

    python tools/node_dropout.py <box>:8090 <node id> <node address> [--box-down]
"""

import re
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, __import__("os").path.dirname(__import__("os").path.abspath(__file__)))
import box_check as b  # noqa: E402
from node_check import view  # noqa: E402


def node_page(ip):
    t = urllib.request.urlopen(f"http://{ip}/", timeout=3).read().decode()
    m = re.search(r"Box: ([a-z ]+)<br>Matrix (\d+), (\d+) fps, (\d+) mA", t)
    return (m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4))) if m else None


def main():
    args = [x for x in sys.argv[1:] if not x.startswith("--")]
    b.HOST, node, ip = args[0], args[1], args[2]
    backup = b.http("/api/backup", timeout=30)
    a = b.Ws()
    a.hello()
    a.cmd({"t": "show", "do": "new", "name": "node_dropout"})
    a.cmd({"t": "set", "path": "matrices/1", "v": {"name": "S", "node": node, "outputs": [
        {"gpio": 2, "type": "WS2812B", "order": "GRB", "count": 256}], "panels": {"w": 16, "h": 16, "serpentine": True},
        "gamma": False, "maxmA": 0}})
    a.cmd({"t": "set", "path": "fixtures/1", "v": {"type": "matrix", "matrix": 1, "label": "S"}})
    time.sleep(1.5)
    a.cmd({"t": "edit", "on": True})
    a.cmd({"t": "sel", "fixtures": [1]})
    a.cmd({"t": "effect", "fx": "rainbow", "sx": 200, "ix": 128, "pal": 0})
    b.check("record cue", (a.cmd({"t": "cue", "pb": 1, "do": "record"}) or {}).get("t") == "ok")
    a.cmd({"t": "effect", "fx": "none"})
    a.cmd({"t": "prog", "do": "clear_all"})
    a.cmd({"t": "edit", "on": False})
    a.cmd({"t": "pb", "pb": 1, "do": "go"})
    a.send({"t": "sub", "view": "matrices/1"})
    time.sleep(1)
    v1, v2 = view(a, 0.5), view(a, 0.5)
    b.check("cue: rainbow on the node", v1 and v2 and v1[2] != v2[2] and len(set(v2[2])) > 8)

    # the node restarts (Save on its page): back with the look by itself
    urllib.request.urlopen(urllib.request.Request(f"http://{ip}/settings", data=f"box={b.HOST}".encode()), timeout=5)
    t0 = time.time()
    back = None
    while time.time() - t0 < 30:
        time.sleep(1)
        try:
            p = node_page(ip)
        except OSError:
            continue
        if p and p[0] == "connected" and p[1] == 1 and p[3] > 300:
            back = time.time() - t0
            break
    b.check("node restarted: back with the look", back is not None, f"{back:.1f} s" if back else str(p))
    time.sleep(1)
    a.bins.clear()
    v1, v2 = view(a, 0.5), view(a, 0.5)
    b.check("live view moving again", v1 and v2 and v1[2] != v2[2])

    if "--box-down" in sys.argv:  # the PC box goes away: the node keeps playing
        a.close()
        subprocess.run(["taskkill", "/F", "/IM", "program.exe"], capture_output=True)
        time.sleep(8)
        p1 = node_page(ip)
        time.sleep(2)
        p2 = node_page(ip)
        b.check("box gone: node says not connected", p1 and p1[0] == "not connected", str(p1))
        b.check("box gone: still 38+ fps and lit", p2 and p2[2] >= 38 and p2[3] > 300, str(p2))
        print("  (start the PC box again; the show stays node_dropout until put back)")
    else:
        r = b.http("/api/backup", backup, "PUT", 60)
        b.check("show put back", b"ok" in r)
        a.close()
    print(f"\n{len(b.failures)} failed" + (": " + ", ".join(b.failures) if b.failures else ""))


if __name__ == "__main__":
    main()
