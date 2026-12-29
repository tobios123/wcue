"""Checks the WCUE LED Node's tasks and locks with TLC (the TLA+ model checker):
NodeLocks.tla is a model of firmware/wcue_node/src/main.cpp's tasks.

    python firmware/wcue_node/verify/verify.py            # all checks
    python firmware/wcue_node/verify/verify.py leds net   # only these
    python firmware/wcue_node/verify/verify.py --set=DiscoveryReplies='"handler"'   # what if (not the code)

1. Reads main.cpp (and the Arduino core) for the facts the model is built
   on. The model's switches come from the code (which lock the UDP handlers
   take, ...); a fact the model has no switch for that isn't there any more
   stops the run: "MODEL OUT OF DATE".
2. Runs TLC once per property and tells each counterexample as steps.
3. Pass A: the code as it is; only the KNOWN findings may fail. Pass B: the
   known findings set aside (as if fixed); everything must pass, so a new
   bug can't hide behind a known one.
4. Exit 0 when every result is as expected; 1 when something new fails or a
   known finding is gone (fixed: update KNOWN); 2 when the model is out of
   date.

Needs Java 17+ and tla2tools.jar (v1.7.4) next to this file (see
.claude/skills/verify-node-locks/SKILL.md).
"""

import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
NODE = os.path.dirname(HERE)
MAIN = os.path.join(NODE, "src", "main.cpp")
JAR = os.path.join(HERE, "tla2tools.jar")
CORE = os.path.expanduser("~/.platformio/packages/framework-arduinoespressif32")
CORE_LIBS = os.path.expanduser("~/.platformio/packages/framework-arduinoespressif32-libs")

# What each check proves, and the result expected at the sync commit.
CHECKS = {
    "deadlock": ("No state where every task waits (the node hangs).", "deadlock"),
    "ws": ("One task at a time in the WebSocket library.", "WsOneAtATime"),
    "connect": ("No connect attempt while lk is held (the LEDs would stop for seconds).", "NoConnectUnderLock"),
    "leds": ("The LEDs keep getting frames.", "LedsKeepRunning"),
    "net": ("Every packet lwIP starts on is handed on (the network never hangs).", "NetworkKeepsRunning"),
    "udp": ("Every UDP handler finishes.", "UdpKeepsRunning"),
}
# The findings at the sync commit (SKILL.md, "Known findings"). Each is there
# while main.cpp shows [present]; it makes [fails] fail. Pass B sets it aside
# ([aside]: what a fix would look like to the model) so every check still
# guards the rest of the design.
KNOWN = []  # none: "discovery answers from the UDP task" was fixed (SKILL.md, "Fixed findings")

# How a step of a counterexample reads, by the model's action name.
WORDS = {
    "LoopIdle": "loop(): {pc_loop_words}",
    "PageLock": "loop(): page() takes lk",
    "PageSend": "loop(): page() sends the page (web.send, an lwIP call)",
    "PageUnlock": "loop(): page() gives lk",
    "FrameLock": "loop(): the frame takes lk",
    "FrameWork": "loop(): client->frame()",
    "FrameSend": "loop(): the frame's stats go out over ws ({sock})",
    "FrameShow": "loop(): showFrame()",
    "FrameUnlock": "loop(): the frame gives lk (the LEDs got a frame)",
    "NetTop": "netTask: on = client->isConnected() = {on}",
    "NetLock": "netTask: takes lk for ws.loop()",
    "NetWsEnter": "netTask: ws.loop() starts",
    "NetWsIo": "netTask: ws.loop() (the connection is now {sock}, reconnect interval running: {holdoff})",
    "NetCbLock": "netTask: onWs(DISCONNECTED) takes lk, client->disconnected()",
    "NetTextLock": "netTask: onWs(TEXT) takes lk, client->onText()",
    "NetTextReply": "netTask: onText() answers a ping: send(pong) over ws ({sock})",
    "NetCbUnlock": "netTask: onWs() gives lk",
    "NetWsLeave": "netTask: ws.loop() returns",
    "NetUnlock": "netTask: gives lk",
    "NetPend": "netTask: checks pendingConnect ({pending})",
    "NetPendLock": "netTask: pendingConnect: takes lk, client->connected() (connected = TRUE)",
    "NetPendSend": "netTask: the hello goes out over ws ({sock})",
    "NetPendUnlock": "netTask: gives lk",
    "UdpWait": "async_udp: takes the next packet from its queue (queue now {queue})",
    "StreamTake": "async_udp: the ddpIn / artIn handler gets lk",
    "StreamGiveUp": "async_udp: TryLock gives up after 10 ms, the packet is dropped",
    "AudioTake": "async_udp: the audioIn handler gets lk",
    "UdpUnlock": "async_udp: the handler gives lk",
    "LoopDiscReply": "loop(): answers a \"DLED?\" with discovery.writeTo() (an lwIP call, lk not held)",
    "DiscSend": "async_udp: discovery answers with p.write() (an lwIP call)",
    "TcpipArrive": "tcpip: a {tin} packet arrives, tcpip takes lwIP's core lock",
    "TcpipDeliver": "tcpip: hands the {tin} packet on, gives the core lock (queue now {queue})",
    "BoxGoes": "the box connection dies (box restarts, cable out), not noticed yet",
    "IntervalOver": "2 s pass: the WebSocket may try to connect again",
}


def fail_out_of_date(msg):
    print(f"MODEL OUT OF DATE: {msg}")
    print("main.cpp changed in a way NodeLocks.tla does not describe: update the model (SKILL.md, 'Changing the model').")
    sys.exit(2)


def body(src, start):
    """The text of the block that opens at the first '{' at or after [start]."""
    i = src.index("{", start)
    d = 0
    for j in range(i, len(src)):
        d += src[j] == "{"
        d -= src[j] == "}"
        if d == 0:
            return src[i:j + 1]
    return src[i:]


def handler(src, name):
    i = src.find(f"{name}.onPacket(")
    if i < 0:
        fail_out_of_date(f"no {name}.onPacket handler")
    return body(src, i)


def code_facts():
    src = open(MAIN, encoding="utf-8").read()
    blocking = re.compile(r"(?<!Try)\bLock lock;")
    facts = {}

    kinds = set()
    for n in ("ddpIn", "artIn"):
        b = handler(src, n)
        kinds.add("try" if "TryLock lock;" in b else "block" if blocking.search(b) else "none")
    if kinds - {"try", "block"} or len(kinds) != 1:
        fail_out_of_date(f"ddpIn / artIn take {sorted(kinds)}: the model has TryLock or Lock, the same in both")
    facts["StreamLock"] = f'"{kinds.pop()}"'

    b = handler(src, "audioIn")
    if blocking.search(b) or "TryLock" in b:
        facts["AudioLocks"] = "TRUE"
        if "TryLock" in b:
            fail_out_of_date("audioIn takes TryLock: the model has Lock or audioMux")
    elif "taskENTER_CRITICAL(&audioMux)" in b:
        facts["AudioLocks"] = "FALSE"
    else:
        fail_out_of_date("audioIn takes neither Lock nor audioMux")

    for n in ("ddpIn", "artIn", "audioIn"):  # the model has no lwIP call in these
        if re.search(r"(?<!Serial)\.(write|send\w*|broadcast\w*)\(", handler(src, n)):
            fail_out_of_date(f"{n}'s handler now sends (an lwIP call on the async_udp task)")

    b = handler(src, "discovery")
    if "Lock" in b:
        fail_out_of_date("discovery's handler takes a lock")
    if "p.write(" in b:
        facts["DiscoveryReplies"] = '"handler"'
    elif re.search(r"(?<!Serial)\.(write|send\w*|broadcast\w*)\(", b):
        fail_out_of_date("discovery's handler sends another way")
    else:
        # loop() answers: outside every lock, before the frame
        m = re.search(r"\n  if \(discPort\) \{[^\n]*\n(.*?)\n  \}\n  if \(\(int32_t\)\(now - nextFrame\)", src, re.S)
        if not m or "discovery.writeTo(" not in m.group(1) or "Lock" in m.group(1):
            fail_out_of_date("discovery is no longer answered from loop() (if (discPort) ... writeTo, before the frame)")
        facts["DiscoveryReplies"] = '"loop"'

    i = src.find("static void netTask(")
    if i < 0:
        fail_out_of_date("no netTask()")
    nt = body(src, i)
    if "ws.loop();" not in nt or "pendingConnect" not in nt or "client->connected(" not in nt:
        fail_out_of_date("netTask() no longer runs ws.loop() and the pendingConnect hand-over")
    before = nt[:nt.index("ws.loop();")]
    if re.search(r"if \(on\) xSemaphoreTakeRecursive\(lk", before):
        facts["NetWsLock"] = '"connected"'
    elif "xSemaphoreTakeRecursive(lk" in before or blocking.search(before):
        facts["NetWsLock"] = '"always"'
    else:
        facts["NetWsLock"] = '"never"'

    # facts the model has no switch for
    need = {
        "Lock waits for ever": r"Lock\(\) \{ xSemaphoreTakeRecursive\(lk, portMAX_DELAY\); \}",
        "TryLock waits 10 ms": r"TryLock\(\) : ok\(xSemaphoreTakeRecursive\(lk, pdMS_TO_TICKS\(10\)\)",
        "page() takes lk first": r"static void page\(\) \{\s*Lock lock;",
        "onWs: CONNECTED without lk, the rest with": r"if \(type == WStype_CONNECTED\) \{[^}]*pendingConnect = true;[^}]*return;\s*\}\s*Lock lock;",
        "the frame under lk": r"Lock lock;\s*nextFrame \+= 25;",
    }
    for what, rx in need.items():
        if not re.search(rx, src):
            fail_out_of_date(what)
    fr = body(src, src.index("Lock lock;\n    nextFrame += 25;") - 60)
    if fr.find("client->frame(now)") < 0 or fr.find("showFrame()") < 0:
        fail_out_of_date("the frame block no longer calls client->frame() and showFrame() under lk")
    # every place that takes lk, and every use of the WebSocket, is in the model
    locks = len(blocking.findall(src)) + src.count("TryLock lock;")
    # page, onWs, netTask pend, frame, ddp, art (+ audio); and loop()'s address change (lk, no
    # lwIP call inside: the frame's lock already covers what it can do)
    known_locks = 7 + (1 if facts["AudioLocks"] == "TRUE" else 0)
    if not re.search(r"if \(ip != client->ip\) \{\s*Lock lock;\s*client->ip = ip;\s*client->link = [^;]*;\s*Serial.printf\([^;]*;\s*\}", src):
        fail_out_of_date("loop()'s address change under lk is not just the two fields and a log line any more")
    if locks != known_locks:
        fail_out_of_date(f"{locks} places take lk, the model knows {known_locks}")
    ws_uses = sorted(set(re.findall(r"\bws\.(\w+)\(", src)))
    if ws_uses != ["begin", "loop", "onEvent", "sendBIN", "sendTXT", "setReconnectInterval"]:
        fail_out_of_date(f"the WebSocket is used as {ws_uses}")
    if src.count("ws.loop()") != 1:
        fail_out_of_date("ws.loop() is called from more than netTask")

    # the libraries
    udp = open(os.path.join(CORE, "libraries", "AsyncUDP", "src", "AsyncUDP.cpp"), encoding="utf-8").read()
    if "xQueueSend(_udp_queue, &e, portMAX_DELAY)" not in udp or "tcpip_api_call(_udp_sendto_api" not in udp:
        fail_out_of_date("AsyncUDP no longer waits for a full queue in lwIP's thread, or sends another way")
    cfgs = [os.path.join(CORE_LIBS, c, "sdkconfig") for c in ("esp32", "esp32s3")]
    for c in cfgs:
        if "CONFIG_LWIP_TCPIP_CORE_LOCKING=y" not in open(c, encoding="utf-8").read():
            fail_out_of_date(f"lwIP core locking is off in {c}")
    return facts


def java():
    j = shutil.which("java")
    if j:
        return j
    for root in (r"C:\Program Files\Eclipse Adoptium", r"C:\Program Files\Java"):
        if os.path.isdir(root):
            for d in sorted(os.listdir(root), reverse=True):
                p = os.path.join(root, d, "bin", "java.exe")
                if os.path.exists(p):
                    return p
    sys.exit("No java: install Java 17+ (winget install EclipseAdoptium.Temurin.21.JRE)")


def state_vars(block):
    v, last = {}, None
    for line in block.splitlines():
        m = re.match(r"/\\ (\w+) = (.*)", line.strip())
        if m:
            last = m.group(1)
            v[last] = m.group(2)
        elif last and line.strip():  # TLC wraps long values onto more lines
            v[last] += " " + line.strip()
    return v


def story(out):
    """TLC's counterexample as steps in main.cpp's words."""
    steps = re.findall(r"^State (\d+): <(\w+)[^\n]*>\n(.*?)(?=^State \d+:|^Back to state|\Z|^\d+ states generated)", out, re.S | re.M)
    lines = []
    for n, action, block in steps:
        v = state_vars(block)
        if action == "Initial":
            continue
        pc = v.get("pc", "")
        loop_pc = re.search(r'loop \|-> "(\w+)"', pc)
        fmt = dict(
            on=v.get("on"), tin=v.get("tin", "").strip('"'), queue=v.get("queue"), pending=v.get("pending"),
            sock=v.get("sock", "").strip('"'), holdoff=v.get("holdoff"),
            pc_loop_words={"page_lock": "a web request for the node's page", "frame_lock": "no web request", "disc_reply": "a \"DLED?\" to answer"}.get(
                loop_pc.group(1) if loop_pc else "", "next"),
        )
        text = WORDS.get(action, action)
        try:
            text = text.format(**fmt)
        except (KeyError, IndexError):
            pass
        lines.append(f"  {int(n) - 1:>2}. {text}   [lk {v.get('lk', '?').strip(chr(34))}, core {v.get('core', '?').strip(chr(34))}]")
    back = re.search(r"Back to state (\d+)", out)
    if back:
        lines.append(f"      ... and from step {int(back.group(1)) - 1} it goes round like this for ever")
    if "Stuttering" in out:
        lines.append("      ... and then nothing moves any more")
    if steps:
        last = state_vars(steps[-1][2])
        lines.append(f"  waiting: {last.get('pc')}")
    return "\n".join(lines)


def run(name, facts, jv):
    what, prop = CHECKS[name]
    meta = os.path.join(HERE, "states", name)
    os.makedirs(meta, exist_ok=True)
    cfg = os.path.join(meta, "check.cfg")
    with open(cfg, "w", encoding="utf-8", newline="\n") as f:
        f.write("SPECIFICATION Spec\nCONSTANTS\n  QueueSize = 2\n")
        for k, v in facts.items():
            f.write(f"  {k} = {v}\n")
        f.write("INVARIANT TypeOK\n")
        if prop in ("WsOneAtATime", "NoConnectUnderLock"):
            f.write(f"INVARIANT {prop}\n")
        elif prop != "deadlock":
            f.write(f"PROPERTY {prop}\n")
    args = [jv, "-XX:+UseParallelGC", "-cp", JAR, "tlc2.TLC", "-workers", "auto", "-metadir", meta,
            "-config", cfg, os.path.join(HERE, "NodeLocks.tla")]
    if prop != "deadlock":
        args.insert(5, "-deadlock")
    p = subprocess.run(args, capture_output=True, text=True, cwd=HERE)
    out = p.stdout + p.stderr
    ok = "Model checking completed. No error has been found." in out
    if not ok and not re.search(r"Error: (Deadlock reached|Invariant|Temporal properties were violated)", out):
        print(out[-3000:])
        sys.exit(f"TLC did not run through for {name}")
    states = re.search(r"(\d[\d,]*) distinct states found", out)
    return ok, out, states.group(1) if states else "?"


def run_pass(title, names, facts, jv, expect_fail):
    print(f"\n== {title}: " + ", ".join(f"{k} = {v}" for k, v in facts.items()))
    surprises = 0
    for n in names:
        ok, out, states = run(n, facts, jv)
        expect_ok = n not in expect_fail
        note = "" if ok == expect_ok else ("  <- NEW" if not ok else "  <- expected to fail: the finding is fixed? update KNOWN")
        surprises += ok != expect_ok
        print(f"\n[{'pass' if ok else 'FAIL'}{note}] {n}: {CHECKS[n][0]}  ({states} states)")
        if not ok:
            print(story(out))
    return surprises


def main():
    names = [a for a in sys.argv[1:] if not a.startswith("-")] or list(CHECKS)
    for n in names:
        if n not in CHECKS:
            sys.exit(f"unknown check {n}: {', '.join(CHECKS)}")
    if not os.path.exists(JAR):
        sys.exit(f"tla2tools.jar missing: put v1.7.4 at {JAR} (SKILL.md)")
    facts = code_facts()
    what_if = False
    for a in sys.argv[1:]:  # --set=Name=Value: what if the code did this (not a check of the code)
        if a.startswith("--set="):
            k, v = a[6:].split("=", 1)
            if k not in facts:
                sys.exit(f"--set: no switch {k}")
            facts[k] = v
            what_if = True
    jv = java()
    present = [f for f in KNOWN if all(facts.get(k) == v for k, v in f["present"].items())]
    expect = set().union(*(f["fails"] for f in present)) if present else set()
    for f in present:
        print(f"known finding: {f['name']} (expected to fail: {', '.join(sorted(f['fails']))})")
    surprises = run_pass("A. the code" + (" (with --set: a what-if)" if what_if else ""), names, facts, jv, expect)
    if present:
        aside = dict(facts)
        for f in present:
            aside.update(f["aside"])
        surprises += run_pass("B. the known findings set aside: everything else must pass", names, aside, jv, set())
    print("\nas expected" if not surprises else f"\n{surprises} result(s) not as expected")
    sys.exit(1 if surprises else 0)


if __name__ == "__main__":
    main()
