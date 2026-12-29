"""Checks a real WCUE LED Box over the network: the protocol (WCUE_PROTOCOL.md),
DMX levels as the box sends them to clients, many clients, a big show, the
mic, PIN, backup / restore and a restart. The box's own backup is taken
first and put back at the end, so the show on the box stays as it was.

    python tools/box_check.py 192.168.1.102 [--no-restart] [--keep]

Prints one line per check and the box's heap (GET /api/status) as it goes.
"""

import base64
import json
import os
import socket
import struct
import sys
import time
import urllib.request

HOST = "192.168.1.102"
failures = []


def check(name, ok, detail=""):
    print(("  ok   " if ok else "  FAIL ") + name + (f"  ({detail})" if detail else ""))
    if not ok:
        failures.append(name)


def http(path, data=None, method=None, timeout=20):
    req = urllib.request.Request(f"http://{HOST}{path}", data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def status():
    return json.loads(http("/api/status"))


class Ws:
    """A small WebSocket client: text frames as dicts, binary frames as bytes."""

    def __init__(self, path="/ws"):
        h, _, port = HOST.partition(":")  # host or host:port (the PC box)
        self.s = socket.create_connection((h, int(port or 80)), timeout=5)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.send((f"GET {path} HTTP/1.1\r\nHost: {HOST}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        self.buf = b""
        while b"\r\n\r\n" not in self.buf:
            self.buf += self.s.recv(4096)
        head, self.buf = self.buf.split(b"\r\n\r\n", 1)
        assert b" 101 " in head.split(b"\r\n")[0], head[:80]
        self.texts, self.bins = [], []
        self.parts, self.op = b"", 0

    def send(self, msg):
        data = json.dumps(msg).encode() if isinstance(msg, dict) else msg
        op = 0x81 if isinstance(msg, dict) else 0x82
        mask = os.urandom(4)
        n = len(data)
        head = bytes([op]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n)
                              if n < 65536 else bytes([0x80 | 127]) + struct.pack(">Q", n))
        self.s.send(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _frame(self):
        while True:
            if len(self.buf) >= 2:
                b0, b1 = self.buf[0], self.buf[1]
                n, at = b1 & 127, 2
                if n == 126 and len(self.buf) >= 4:
                    n, at = struct.unpack(">H", self.buf[2:4])[0], 4
                elif n == 127 and len(self.buf) >= 10:
                    n, at = struct.unpack(">Q", self.buf[2:10])[0], 10
                if n < 126 or at > 2:
                    if len(self.buf) >= at + n:
                        data, self.buf = self.buf[at:at + n], self.buf[at + n:]
                        return b0, data
            more = self.s.recv(65536)
            if not more:
                raise ConnectionError("closed")
            self.buf += more

    def pump(self, secs):
        """Reads for [secs]; keeps what comes in."""
        end = time.time() + secs
        while time.time() < end:
            self.s.settimeout(max(0.01, end - time.time()))
            try:
                b0, data = self._frame()
            except socket.timeout:
                break
            op = b0 & 15
            if op in (1, 2):
                self.op, self.parts = op, data
            elif op == 0:
                self.parts += data
            elif op == 9:  # ping
                continue
            elif op == 8:
                raise ConnectionError("closed by the box")
            if b0 & 0x80 and op in (0, 1, 2):
                if self.op == 1:
                    m = json.loads(self.parts.decode("utf-8", "replace"), strict=False)
                    if m.get("t") == "ping":
                        self.send({"t": "pong"})
                    self.texts.append(m)
                else:
                    self.bins.append(self.parts)

    def wait(self, pred, secs=3):
        end = time.time() + secs
        while time.time() < end:
            for m in self.texts:
                if pred(m):
                    self.texts.remove(m)
                    return m
            self.pump(0.05)
        return None

    def cmd(self, msg, secs=3):
        """Sends with an id; the box's ok / err for it."""
        Ws.n = getattr(Ws, "n", 0) + 1
        msg = dict(msg, id=Ws.n)
        self.send(msg)
        return self.wait(lambda m: m.get("id") == Ws.n and m.get("t") in ("ok", "err"), secs)

    def hello(self):
        t0 = time.time()
        self.send({"t": "hello", "app": "box_check", "ver": "1", "proto": 1})
        w = self.wait(lambda m: m.get("t") == "welcome", 5)
        snap = self.wait(lambda m: m.get("t") == "snapshot", 5)
        return w, snap, time.time() - t0

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def dmx_of(ws, universe=1, secs=0.3):
    """The latest DMX frame of [universe] the box sent (sub dmx)."""
    ws.pump(secs)
    for b in reversed(ws.bins):
        if b[0] == 3 and b[1] == universe and len(b) >= 514:
            return b[2:514]
    return None


def heap(label):
    s = status()
    print(f"  heap {s['heap'] // 1024} kB (min {s['heapMin'] // 1024}, block {s['heapBlock'] // 1024})  "
          f"clients {s['clients']}  fs free {s['fs'] // 1024} kB  -- {label}")
    return s


LIB = {
    "library/par": {"maker": "T", "model": "Par", "modes": [{"name": "5 ch", "channels": 5, "attrs": [
        "Dimmer", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B", "ColorAdd_W"]}]},
    "library/bar": {"maker": "T", "model": "Bar", "modes": [{"name": "24 ch", "channels": 24, "cells": 8,
                                                             "attrs": ["ColorAdd_R", "ColorAdd_G", "ColorAdd_B"] * 8}]},
}


def main():
    global HOST
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if args:
        HOST = args[0]
    restart = "--no-restart" not in sys.argv
    print(f"WCUE LED Box at {HOST}")
    s0 = heap("start")
    check("status", s0["fw"] != "", f"{s0['board']} {s0['fw']}, up {s0['uptime']} s")
    backup = http("/api/backup", timeout=30)
    check("backup taken", json.loads(backup.decode("utf-8", "replace"), strict=False).get("dledBackup") == 1, f"{len(backup)} bytes")

    a = Ws()
    w, snap, t = a.hello()
    check("hello: welcome + snapshot", w is not None and snap is not None, f"{t * 1000:.0f} ms")

    # --- a small show from scratch
    check("new show", (a.cmd({"t": "show", "do": "new", "name": "box_check"}) or {}).get("t") == "ok")
    for p, v in LIB.items():
        a.cmd({"t": "set", "path": p, "v": v})
    a.cmd({"t": "set", "path": "fixtures/1", "v": {"type": "par", "mode": "5 ch", "univ": 1, "addr": 1, "label": "Par"}})
    a.cmd({"t": "set", "path": "fixtures/2", "v": {"type": "bar", "mode": "24 ch", "univ": 1, "addr": 11, "label": "Bar"}})
    a.send({"t": "sub", "dmx": [1]})
    a.cmd({"t": "edit", "on": True})
    a.cmd({"t": "sel", "fixtures": [1]})
    a.cmd({"t": "prog", "set": {"1": {"Dimmer": 65535, "ColorAdd_B": 65535}}})
    d = dmx_of(a)
    check("EDIT: programmer to DMX", d is not None and d[0] == 255 and d[3] == 255, f"{list(d[:5]) if d else None}")
    r = a.cmd({"t": "cue", "pb": 1, "do": "record"})
    check("record cue", (r or {}).get("t") == "ok")
    a.cmd({"t": "set", "path": "playbacks/1/cues/1", "v": {"fade": 2000}})
    a.cmd({"t": "prog", "do": "clear_all"})
    a.cmd({"t": "edit", "on": False})
    d = dmx_of(a)
    check("EDIT closed: dark", d is not None and d[0] == 0)
    a.cmd({"t": "pb", "pb": 1, "do": "go"})
    t0 = time.time()
    mids = []
    while time.time() - t0 < 2.6:
        d = dmx_of(a, secs=0.1)
        if d is not None:
            mids.append((time.time() - t0, d[0]))
    half = [v for (tt, v) in mids if 0.8 < tt < 1.2]
    check("GO: 2 s fade", mids and mids[-1][1] == 255 and half and 60 < half[0] < 190,
          f"at 1 s: {half[:1]}, end {mids[-1][1] if mids else None}")
    a.send(bytes([1]) + struct.pack("<HHBH", 1, 1, 0, 32768)[:0] + struct.pack("<H", 1) + struct.pack("<HBH", 1, 0, 32768))
    d = dmx_of(a, secs=0.4)
    check("fader to half", d is not None and abs(d[0] - 128) <= 2, f"{d[0] if d else None}")
    a.send(bytes([1]) + struct.pack("<H", 1) + struct.pack("<HBH", 1, 0, 65535))
    a.cmd({"t": "blackout", "on": True})
    d = dmx_of(a, secs=0.4)
    check("blackout", d is not None and d[0] == 0)
    a.cmd({"t": "blackout", "on": False})
    a.cmd({"t": "pb", "pb": 1, "do": "release"})
    time.sleep(0.3)

    # --- a WLED effect on the bar's 8 cells
    a.cmd({"t": "edit", "on": True})
    a.cmd({"t": "sel", "fixtures": [2]})
    r = a.cmd({"t": "effect", "fx": "rainbow", "sx": 200, "ix": 128, "pal": 0})
    f1 = dmx_of(a, secs=0.3)
    f2 = dmx_of(a, secs=0.5)
    moving = f1 is not None and f2 is not None and f1[10:34] != f2[10:34] and any(f2[10:34])
    check("effect on fixtures", (r or {}).get("t") == "ok" and moving)
    a.cmd({"t": "effect", "fx": "none"})
    a.cmd({"t": "prog", "do": "clear_all"})
    a.cmd({"t": "edit", "on": False})

    # --- the mic
    a.send({"t": "sub", "audio": True})
    a.bins.clear()
    a.pump(1.0)
    au = [b for b in a.bins if b[0] == 5]
    vols = [b[1] for b in au]
    check("mic: audio frames", len(au) >= 5, f"{len(au)} in 1 s, volume {min(vols) if vols else '-'}-"
                                                f"{max(vols) if vols else '-'}, bands {list(au[-1][4:20]) if au else '-'}")
    a.send({"t": "sub", "audio": False})

    # --- many clients: each one hears the others' changes
    many = []
    for i in range(7):
        c = Ws()
        c.hello()
        many.append(c)
    heap("8 clients")
    a.cmd({"t": "set", "path": "playbacks/1", "v": {"label": "Check"}})
    got = sum(1 for c in many if c.wait(lambda m: m.get("t") == "changed" and "playbacks/1" in m.get("path", ""), 3))
    check("8 clients: change reaches all", got == 7, f"{got} / 7")
    for c in many:
        c.close()

    # --- a bigger show (the WT32 has no PSRAM: a smaller one there)
    big = s0["psram"] > 0
    # the WT32 (160 kB, no PSRAM) holds about 30 fixtures with a few playbacks
    nfix, npb, ncue, step = (96, 24, 8, 3) if big else (24, 8, 4, 3)
    t0 = time.time()
    refused = 0
    for n in range(3, 3 + nfix):
        a.cmd({"t": "set", "path": f"fixtures/{n}",
               "v": {"type": "par", "mode": "5 ch", "univ": 2 + (n - 3) // 102, "addr": 1 + ((n - 3) % 102) * 5,
                     "label": f"P{n}"}})
    for pb in range(2, 2 + npb):
        cues = [{"n": k, "fade": 500, "values": {str(f): {"Dimmer": 1000 * k, "ColorAdd_R": 65535}
                                               for f in range(3, 3 + nfix, step)}} for k in range(1, ncue + 1)]
        if (a.cmd({"t": "set", "path": f"playbacks/{pb}", "v": {"label": f"PB {pb}", "cues": cues}}, 5) or {}).get("t") != "ok":
            refused += 1
    r = a.cmd({"t": "show", "do": "save"}, 10)
    check(f"show of {nfix} fixtures, {npb} x {ncue} cues: built and saved", (r or {}).get("t") == "ok" and not refused,
          f"{time.time() - t0:.1f} s, {refused} refused")
    a.texts.clear()
    s = heap("bigger show")
    check("heap left", s["heap"] > 40000)
    for pb in range(2, 2 + npb):
        a.send({"t": "pb", "pb": pb, "do": "go"})
    f0 = status()["frames"]
    a.pump(2.0)
    check(f"{npb} playbacks running: 40 frames / s", status()["frames"] - f0 >= 70, f"{status()['frames'] - f0} in 2 s")
    a.cmd({"t": "pb", "pb": 0, "do": "release_all"})
    b2 = Ws()
    _, snap2, t = b2.hello()
    check("snapshot of the bigger show", snap2 is not None, f"{t * 1000:.0f} ms")
    b2.close()

    # --- too much for the memory: the box says full and keeps running
    up0 = status()["uptime"]
    full, added = False, []
    for pb in range(100, 160):
        cues = [{"n": k, "values": {str(f): {"Dimmer": 1000 * k, "ColorAdd_G": 65535} for f in range(3, 3 + nfix)}}
                for k in range(1, 9)]
        r = a.cmd({"t": "set", "path": f"playbacks/{pb}", "v": {"cues": cues}}, 8)
        if (r or {}).get("code") == "full":
            full = True
            break
        added.append(pb)
    s = status()
    # with PSRAM (the S3, 8 MB) all 60 may fit: then it must just keep running
    check("memory full: refused, still running", (full or big) and s["uptime"] >= up0,
          f"{len(added)} big playbacks in, heap {s['heap'] // 1024} kB")
    for pb in added:
        a.cmd({"t": "del", "path": f"playbacks/{pb}"})
    heap("after removing them")

    # --- PIN
    r = a.cmd({"t": "box", "do": "pin", "pin": "4321"})
    check("PIN set", (r or {}).get("t") == "ok")
    c = Ws()
    c.hello()
    r = c.cmd({"t": "set", "path": "fixtures/1", "v": {"label": "x"}})
    check("PIN: PATCH locked", (r or {}).get("code") == "pin")
    r = c.cmd({"t": "pb", "pb": 1, "do": "go"})
    check("PIN: PLAYBACK free", (r or {}).get("t") == "ok", str(r))
    c.cmd({"t": "pin", "pin": "4321"})
    r = c.cmd({"t": "set", "path": "fixtures/1", "v": {"label": "Par"}})
    check("PIN: unlocked", (r or {}).get("t") == "ok")
    c.cmd({"t": "pb", "pb": 0, "do": "release_all"})
    c.close()
    a.cmd({"t": "box", "do": "pin", "pin": ""})

    # --- restart: the show stays
    if restart:
        a.cmd({"t": "show", "do": "save"}, 10)
        time.sleep(1.5)
        a.cmd({"t": "box", "do": "restart"})
        a.close()
        t0 = time.time()
        back = None
        time.sleep(3)
        while time.time() - t0 < 40 and back is None:
            try:
                back = Ws()
            except OSError:
                time.sleep(1)
        check("restart: back", back is not None, f"{time.time() - t0:.0f} s")
        _, snap, _ = back.hello()
        st = (snap or {}).get("state", {})
        check("restart: show kept", len(st.get("fixtures", {})) >= 2 + nfix and len(st.get("playbacks", {})) >= 1 + npb,
              f"{len(st.get('fixtures', {}))} fixtures, {len(st.get('playbacks', {}))} playbacks")
        a = back

    # --- backup / restore: the box as it was before
    if "--keep" not in sys.argv:
        r = http("/api/backup", backup, "PUT", 60)
        check("restore the backup", json.loads(r or b"{}").get("t", "ok") != "err", r[:80].decode(errors="replace"))
        a.pump(2)
        b3 = Ws()
        _, snap, _ = b3.hello()
        st = (snap or {}).get("state", {})
        old = json.loads(backup.decode("utf-8", "replace"), strict=False).get("show", {})
        check("backup: show back as it was", len(st.get("fixtures", {})) == len(old.get("fixtures", {})),
              f"{len(st.get('fixtures', {}))} fixtures")
        b3.close()
    a.close()
    heap("end")
    print(f"\n{len(failures)} failed" + (": " + ", ".join(failures) if failures else ""))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
