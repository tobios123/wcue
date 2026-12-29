"""Checks the WCUE LED Box's tasks and locks with TLC (the TLA+ model checker):
BoxLocks.tla is a model of firmware/wcue_box/src/main.cpp's tasks, with
ESPAsyncWebServer and AsyncTCP as platformio.ini pins them.

    python firmware/wcue_box/verify/verify.py              # all checks
    python firmware/wcue_box/verify/verify.py leds net     # only these
    python firmware/wcue_box/verify/verify.py --set=CleanupLocked=TRUE   # what if (not the code)

1. Reads main.cpp and the two libraries for the facts the model is built on.
   The model's switches come from the code; a fact the model has no switch
   for that isn't there any more stops the run: "MODEL OUT OF DATE".
2. Runs TLC once per property and tells each counterexample as steps.
3. Pass A: the code as it is; only the KNOWN findings may fail. Pass B: the
   known findings set aside (as if fixed); everything must pass, so a new
   bug can't hide behind a known one.
4. Exit 0 when every result is as expected; 1 when something new fails or a
   known finding is gone (fixed: update KNOWN); 2 when the model is out of
   date.

Needs Java 17+ and tla2tools.jar (v1.7.4) next to this file or in
firmware/wcue_node/verify (see .claude/skills/verify-box-locks/SKILL.md).
"""

import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BOX = os.path.dirname(HERE)
MAIN = os.path.join(BOX, "src", "main.cpp")
INI = os.path.join(BOX, "platformio.ini")
LIBDEPS = os.path.join(BOX, ".pio", "libdeps", "esp32-s3-eth")
JARS = [os.path.join(HERE, "tla2tools.jar"), os.path.join(BOX, "..", "wcue_node", "verify", "tla2tools.jar")]
CORE_LIBS = os.path.expanduser("~/.platformio/packages/framework-arduinoespressif32-libs")

CHECKS = {
    "deadlock": ("No state where every task waits (the box hangs until the watchdog restarts it).", "deadlock"),
    "clients": ("One task at a time changes the web server's client list (AsyncWebSocket::_clients).", "ClientsAlone"),
    "behind": ("One task at a time changes the list of apps that fell behind (sink.behind).", "BehindAlone"),
    "leds": ("The frame always finishes again and its DMX / Art-Net goes out.", "LedsKeepRunning"),
    "net": ("Every packet lwIP starts on is handed on (the box's network never hangs).", "NetworkKeepsRunning"),
    "server": ("Every web server event (apps, nodes, /api) is handled to the end.", "ServerKeepsRunning"),
    "audio": ("The mic keeps reaching the effects and the nodes.", "AudioKeepsRunning"),
}
INVARIANTS = {"ClientsAlone", "BehindAlone"}

# The findings at the sync commit (SKILL.md, "Known findings"). Each is there
# while the code shows [present]; it makes [fails] fail. Pass B sets it aside
# ([aside]: what a fix would look like to the model) so every check still
# guards the rest of the design.
KNOWN = []  # fixed 2026-11-23 (SKILL.md, "Fixed findings"): AsyncTCP 3.4.0's
# bounded queue, the web server's client list with no lock, sink.behind
# walked without the lock

WORDS = {
    "FrameLock": "loop(): the frame (or another Lock block of loop())",
    "LockTake": "{t}: Lock lock; (takes protoLock)",
    "Work": "{t}: the protocol works ({next})",
    "Edit": "{t}: changes the box's own client list (wsClients.add / remove / dropGone)",
    "Edited": "{t}: (the box's client list changed)",
    "Find": "{t}: looks the client up (ws.client(c): the web server's list; wsClients.get(c): the box's)",
    "Found": "{t}: found the client",
    "Mark": "{t}: its queue is nearly full: sink.behind.push_back(c)",
    "Marked": "{t}: (behind noted)",
    "Send": "{t}: cl->text(): AsyncTCP's tcp_write (an lwIP call)",
    "Unlock": "{t}: gives protoLock",
    "Dmx": "loop(): dmxOut.send(), sendNetwork() (Art-Net / sACN, an lwIP call)",
    "CleanLock": "{t}: takes protoLock for cleanupClients()",
    "Clean": "{t}: cleanupClients() walks the web server's client list",
    "CleanScan": "{t}: cleanupClients: {next}",
    "Erase": "{t}: the client is unhooked; ~AsyncWebSocketClient() next",
    "DtorLock": "{t}: ~AsyncWebSocketClient -> onWs(WS_EVT_DISCONNECT): Lock lock; (wsClients.remove)",
    "DtorUnlock": "{t}: proto->closed(id), onWs gives protoLock",
    "CleanUnlock": "{t}: gives protoLock after cleanupClients",
    "BehindStart": "loop(): starts the walk over sink.behind",
    "Behind": "loop(): sink.behind[i] / sink.behind.erase(...)",
    "BehindFind": "loop(): looks that client up",
    "BehindFound": "loop(): done with the clients that fell behind",
    "TcpTake": "async_tcp: takes the next event from its queue (queue now {queue})",
    "TcpApp": "async_tcp: {next}",
    "TcpInserted": "async_tcp: the new client is in the list; onWs(WS_EVT_CONNECT) next",
    "TcpAck": "async_tcp: _tcp_recved / the response (an lwIP call)",
    "TcpLibSend": "async_tcp: _onAck / _onPoll -> _runQueue -> tcp_write (an lwIP call)",
    "AudioUdp": "audioTask: udp.broadcastTo(pkt) (an lwIP call)",
    "TcpipArrive": "tcpip: a TCP packet arrives ({tin} event), tcpip takes lwIP's core lock",
    "TcpipPush": "tcpip: puts the event in async_tcp's queue, gives the core lock (queue now {queue})",
    "TcpipLater": "tcpip: (unbounded queue) the packet waits, the core lock given",
}
NEXT_WORDS = {
    "find": "a message to a client", "unlock": "nothing to send", "mark": "", "send": "",
    "erase": "a client whose connection is gone: _clients.erase(i)", "clean_unlock": "nothing to delete",
    "behind_start": "nothing to delete", "idle": "nothing to delete",
    "edit": "a client in or out of the box's own list", "clean": "", "clean_lock": "", "insert": "a WebSocket handshake: _newClient -> _clients.emplace_back",
    "lock": "a message or request: onWs / onNodeWs / an /api handler takes Lock",
}


def fail_out_of_date(msg):
    print(f"MODEL OUT OF DATE: {msg}")
    print("The code changed in a way BoxLocks.tla does not describe: update the model (SKILL.md, 'Changing the model').")
    sys.exit(2)


def blank_comments_and_strings(src):
    """The source with comments, strings and char literals blanked (same length)."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2) + 2
            out.append(re.sub(r"[^\n]", " ", src[i:j]))
            i = j
        elif c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            out.append(c + " " * (j - i - 1) + c)
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def scopes(code):
    """For each position: (locked, function). locked: a `Lock lock;` is in force
    there (an enclosing block took it before this point)."""
    locked_at = [False] * len(code)
    func_at = [""] * len(code)
    stack = []  # [has_lock]
    func, depth = "", 0
    i = 0
    while i < len(code):
        if code.startswith("Lock lock;", i) and (i == 0 or not code[i - 1].isalnum()):
            if any(stack):
                # protoLock is not recursive: the task waits for itself for ever
                print(f"FINDING (no model needed): a Lock inside a Lock at main.cpp line {code.count(chr(10), 0, i) + 1}: "
                      "protoLock is not recursive, this task hangs for ever")
                sys.exit(1)
            if stack:
                stack[-1] = True
        c = code[i]
        if c == "{":
            if not stack:
                head = code[max(0, code.rfind(";", 0, i), code.rfind("}", 0, i)) + 1:i]
                m = re.findall(r"(\w+)\s*\(", head)
                func = m[0] if m else head.strip().split()[-1] if head.strip() else ""
            stack.append(False)
        elif c == "}" and stack:
            stack.pop()
        locked_at[i] = any(stack)
        func_at[i] = func if stack else ""
        i += 1
    return locked_at, func_at


def lib_version(name):
    m = re.search(rf"esp32async/{name} @ ([\d.]+)", open(INI, encoding="utf-8").read())
    if not m:
        fail_out_of_date(f"platformio.ini no longer pins esp32async/{name}")
    ver = m.group(1)
    for d in (f"{name}@{ver}", name):
        p = os.path.join(LIBDEPS, d)
        lj = os.path.join(p, "library.json")
        if os.path.exists(lj) and json.load(open(lj, encoding="utf-8")).get("version") == ver:
            return ver, os.path.join(p, "src")
    sys.exit(f"{name} {ver} is not in {LIBDEPS}: build once (python -m platformio run -e esp32-s3-eth in firmware/wcue_box)")


def code_facts():
    src = open(MAIN, encoding="utf-8").read()
    code = blank_comments_and_strings(src)
    locked, func = scopes(code)
    facts = {}

    def at(rx, what):
        m = re.search(rx, code)
        if not m:
            fail_out_of_date(f"no {what} in main.cpp")
        return m.start()

    # the switches
    tcp_ver, tcp_src = lib_version("AsyncTCP")
    tcp = open(os.path.join(tcp_src, "AsyncTCP.cpp"), encoding="utf-8").read()
    if re.search(r"_send_async_event\(lwip_tcp_event_packet_t \*\*e, TickType_t wait = portMAX_DELAY\)", tcp) and \
            "xQueueSend(_async_queue, e, wait)" in tcp:
        facts["TcpQueue"] = '"bounded"'
    elif "SimpleIntrusiveList<lwip_tcp_event_packet_t> _async_queue" in tcp:
        facts["TcpQueue"] = '"unbounded"'
    else:
        fail_out_of_date(f"AsyncTCP {tcp_ver} queues its events another way")
    if facts["TcpQueue"] == '"bounded"':
        # lwIP's receive callback (tcpip thread, core lock held) waits for room
        m = re.search(r"int8_t AsyncTCP_detail::tcp_recv\(.*?\n\}", tcp, re.S)
        if not m or "if (!_send_async_event(&e))" not in m.group(0):
            fail_out_of_date(f"AsyncTCP {tcp_ver}'s tcp_recv no longer waits for room in the queue")
    if "tcpip_api_call(_tcp_write_api" not in tcp:
        fail_out_of_date("AsyncTCP sends another way than tcpip_api_call(_tcp_write_api)")

    ws_ver, ws_src = lib_version("ESPAsyncWebServer")
    w = open(os.path.join(ws_src, "AsyncWebSocket.cpp"), encoding="utf-8").read()

    def fn(text, sig):
        i = text.find(sig)
        if i < 0:
            fail_out_of_date(f"ESPAsyncWebServer {ws_ver}: no {sig}")
        j, d = text.index("{", i), 0
        for k in range(j, len(text)):
            d += text[k] == "{"
            d -= text[k] == "}"
            if d == 0:
                return text[j:k + 1]

    guarded = [("lock" in fn(w, s)) for s in ("AsyncWebSocketClient *AsyncWebSocket::_newClient(",
                                               "void AsyncWebSocket::cleanupClients(",
                                               "AsyncWebSocketClient *AsyncWebSocket::client(")]
    if any(guarded):
        # newer versions: _clients under their own lock, and WS_EVT_CONNECT /
        # DISCONNECT raised with it held (onWs then takes Lock): the model has
        # no switch for that lock
        fail_out_of_date(f"ESPAsyncWebServer {ws_ver} locks _clients")
    if not re.search(r"_clients\.emplace_back\(request, this\);\s*_handleEvent\(&_clients\.back\(\), WS_EVT_CONNECT",
                     fn(w, "AsyncWebSocketClient *AsyncWebSocket::_newClient(")):
        fail_out_of_date("_newClient no longer adds the client, then raises WS_EVT_CONNECT")
    if "_handleEvent(this, WS_EVT_DISCONNECT" not in fn(w, "AsyncWebSocketClient::~AsyncWebSocketClient("):
        fail_out_of_date("~AsyncWebSocketClient no longer raises WS_EVT_DISCONNECT")
    if "_clients.erase(" not in fn(w, "void AsyncWebSocket::cleanupClients("):
        fail_out_of_date("cleanupClients no longer erases from _clients")

    # who looks clients up, who calls cleanupClients()
    lib_calls = [m for m in re.finditer(r"\b(ws|nodeWs)\.(\w+)\(", code)
                 if m.group(2) not in ("onEvent", "cleanupClients")]
    own = [m.start() for m in re.finditer(r"\b(wsClients|nodeClients)\.", code)]
    loop_cl = [m.start() for m in re.finditer(r"\b(ws|nodeWs)\.cleanupClients\(\w*\)", code)]
    gone_cl = [m.start() for m in re.finditer(r"\bs->cleanupClients\(\w*\)", code)]
    if not lib_calls and own and not loop_cl:
        facts["ListGuard"] = '"own"'
        # WsClients is used under Lock: in Lock blocks, and in WsSink / NodeSink
        # (the protocol calls them, under its caller's Lock)
        for p in own:
            if not locked[p] and not func[p].endswith("Sink"):
                fail_out_of_date(f"wsClients / nodeClients used without Lock in {func[p]}() "
                                 f"(main.cpp line {code.count(chr(10), 0, p) + 1})")
        if len(gone_cl) != 1 or func[gone_cl[0]] != "cleanupGone":
            fail_out_of_date("cleanupClients() is not called once, in cleanupGone()")
        for name, handler in (("ws", "onWs"), ("nodeWs", "onNodeWs")):
            # ws: then libCatchUp (the show's new fixture types into the library, no lock held)
            tail = r"\s*libCatchUp\(\);" if name == "ws" else ""
            if not re.search(rf"\b{name}\.onEvent\(\[\]\([^)]*\)\s*\{{\s*{handler}\(s, c, t, a, d, n\);\s*cleanupGone\(s, t\);{tail}\s*\}}\);", code):
                fail_out_of_date(f"{name}'s events no longer go to {handler}, then cleanupGone (async_tcp)")
        calls = [c.start() for c in re.finditer(r"\bcleanupGone\(", code) if func[c.start()] not in ("", "cleanupGone")]
        if len(calls) != 2:
            fail_out_of_date("cleanupGone() is called elsewhere than the two onEvent handlers")
        if len({locked[p] for p in calls}) != 1:
            fail_out_of_date("one onEvent handler calls cleanupGone() under Lock, the other not")
        # Lock held at the call: by the handler, or taken in cleanupGone itself
        facts["CleanupLocked"] = "TRUE" if locked[gone_cl[0]] or locked[calls[0]] else "FALSE"
        for name in ("wsClients", "nodeClients"):
            if not re.search(rf"if \({name}\.remove\(id\)\)", code) or not re.search(rf"{name}\.add\(client\);", code):
                fail_out_of_date(f"onWs / onNodeWs no longer add to / remove from {name}")
    elif lib_calls and len(loop_cl) == 2 and not own:
        facts["ListGuard"] = '"none"'
        if {func[p] for p in loop_cl} != {"loop"}:
            fail_out_of_date("ws.cleanupClients() / nodeWs.cleanupClients() are not called once each from loop()")
        if len({locked[p] for p in loop_cl}) != 1:
            fail_out_of_date("one cleanupClients() runs under Lock, the other not")
        facts["CleanupLocked"] = "TRUE" if locked[loop_cl[0]] else "FALSE"
    else:
        fail_out_of_date("main.cpp looks clients up partly in the web server's lists (ws.client, ws.text ...), "
                         "partly in its own (wsClients), or cleanupClients() moved")

    beh = [m.start() for m in re.finditer(r"\bsink\.behind\b", code)]
    loop_beh = [p for p in beh if func[p] == "loop"]
    if not loop_beh or len(beh) != len(loop_beh):
        fail_out_of_date("sink.behind is used outside loop() (other than WsSink::text's `behind`)")
    if len({locked[p] for p in loop_beh}) != 1:
        fail_out_of_date("loop() uses sink.behind partly under Lock")
    facts["BehindLocked"] = "TRUE" if locked[loop_beh[0]] else "FALSE"

    # facts the model has no switch for
    need = {
        "protoLock is a plain (not recursive) mutex": r"protoLock = xSemaphoreCreateMutex\(\);",
        # the model's Lock waits for ever; the code gives up after kLockStuckMs
        # with a note and a restart: a wait that long is a hang all the same
        "Lock waits (feeding the watchdog), then restarts the box": r"while \(xSemaphoreTake\(protoLock, pdMS_TO_TICKS\(1000\)\) != pdTRUE\) \{\s*feedWdt\(\);\s*if \(millis\(\) - t0 < kLockStuckMs\) continue;[^}]*abort\(\);\s*\}",
        # libRequest (the fixture library) runs before it without the lock:
        # it takes Lock twice, one after the other (never nested), as the
        # model's tcp handler takes it once; the library is async_tcp's alone
        # showRequest (the show files) the same: Lock for each look at the
        # state, never nested, and /shows is async_tcp's alone
        "onWs takes Lock first (after libRequest, showRequest)": r"static void onWs\([^)]*\)\s*\{\s*if \(libRequest\(client, type, arg, data, len\) \|\| showRequest\(client, type, arg, data, len\)\) return;\s*Lock lock;",
        "onNodeWs takes Lock first": r"static void onNodeWs\([^)]*\)\s*\{\s*Lock lock;",
        "WsSink::text: the client looked up, behind.push_back, cl->text": r"void text\(int c, const std::string &m\) override \{\s*AsyncWebSocketClient \*cl = (ws\.client\(\(uint32_t\)c\)|wsClients\.get\(c\));",
    }
    for what, rx in need.items():
        if not re.search(rx, src):
            fail_out_of_date(what)
    if "xSemaphoreCreateRecursiveMutex" in src:
        fail_out_of_date("a recursive mutex now: the model's Lock is not recursive")
    tasks = re.findall(r"xTaskCreate\w*\((\w+)", code)
    if tasks != ["audioTask", "guardTask"]:
        fail_out_of_date(f"the tasks main.cpp starts are {tasks}, the model knows audioTask (and guardTask, left out)")
    # guardTask (the hang guard) holds no lock and waits only inside its own
    # lwIP socket calls (with timeouts): it cannot be part of a wait cycle,
    # so the model leaves it out. It must stay that way: no Lock, nothing of
    # the protocol, the web server's clients, the library or the box's UDP.
    guard = ("guardTask", "probeHttp", "probeDiscovery", "probeTimeouts", "tcpCounts")
    for m in re.finditer(r"\bLock\b|\b(proto|hub|engine|input|fixLib|audioProc)->|\b(ws|nodeWs|sink|wsClients|nodeClients|libFeed|udp|discovery|artIn|sacnIn)\.", code):
        if func[m.start()] in guard:
            fail_out_of_date(f"guardTask's code ({func[m.start()]}) uses {m.group(0)} (the model leaves guardTask out: it holds no lock)")
    if not all(re.search(rf"static \w+ {f}\(", code) for f in guard):
        fail_out_of_date("guardTask's functions renamed")
    # the fixture library is used only by async_tcp (libRequest, the /api
    # handlers in setupServer) and by setup() before the tasks start
    for m in re.finditer(r"\bfixLib->", code):
        if func[m.start()] not in ("libRequest", "libCatchUp", "setupServer", "setup"):
            fail_out_of_date(f"fixLib used in {func[m.start()]}() (the model has it async_tcp's alone)")
    # libCatchUp runs in async_tcp (the ws handler, the /api handlers), never under Lock;
    # libFeed (the show's types on their way) only under Lock, or in setup()
    for m in re.finditer(r"\blibCatchUp\(\)", code):
        if func[m.start()] not in ("", "libCatchUp", "setupServer") or locked[m.start()]:  # "": its definition
            fail_out_of_date(f"libCatchUp() called in {func[m.start()]}() or under Lock")
    for m in re.finditer(r"\blibFeed\.", code):
        if not locked[m.start()] and func[m.start()] != "setup":
            fail_out_of_date(f"libFeed used without Lock in {func[m.start()]}()")
    if "TryLock" in code or "xSemaphoreTake(" in code.replace("xSemaphoreTake(protoLock", ""):
        fail_out_of_date("another way to take a lock")
    # the protocol's state is used only under Lock (setup() and loadShow() run
    # before the other tasks; the proto->on... lambdas in setup() run inside
    # the protocol, so under its caller's lock)
    allowed = {("audioProc", "setupServer"), ("audioProc", "startMic")}  # /api/status reads mic levels (floats)
    for m in re.finditer(r"\b(proto|hub|engine|input|audioProc)->", code):
        p = m.start()
        if locked[p] or func[p] in ("setup", "loadShow") or (m.group(1), func[p]) in allowed:
            continue
        # a helper that is only called under Lock (readOutputs)
        calls = [c.start() for c in re.finditer(rf"\b{func[p]}\(", code) if func[c.start()] not in ("", func[p])]
        if calls and all(locked[c] for c in calls):
            continue
        fail_out_of_date(f"{m.group(1)}-> used without Lock in {func[p]}() (main.cpp line {code.count(chr(10), 0, p) + 1})")
    if not re.search(r"for \(int i = 0; i < n; i\+\+\) buf\[i\] >>= 8;", src):
        fail_out_of_date("audioTask's loop")
    at(r"udp\.broadcastTo\(pkt, sizeof pkt, wcue::kAudioPort\)", "audioTask's udp.broadcastTo outside Lock")

    for c in ("esp32", "esp32s3"):
        f = os.path.join(CORE_LIBS, c, "sdkconfig")
        if "CONFIG_LWIP_TCPIP_CORE_LOCKING=y" not in open(f, encoding="utf-8").read():
            fail_out_of_date(f"lwIP core locking is off in {f}")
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
        elif last and line.strip():
            v[last] += " " + line.strip()
    return v


def pcs(v):
    return dict(re.findall(r'(\w+) \|-> "(\w+)"', v.get("pc", "")))


def story(out):
    """TLC's counterexample as steps in main.cpp's words."""
    steps = re.findall(r"^State (\d+): <(\w+)[^\n]*>\n(.*?)(?=^State \d+:|^Back to state|\Z|^\d+ states generated)", out, re.S | re.M)
    lines, prev = [], {}
    for n, action, block in steps:
        v = state_vars(block)
        pc = pcs(v)
        if action == "Initial":
            prev = pc
            continue
        moved = [t for t in pc if pc.get(t) != prev.get(t)] or ["?"]
        t = moved[0]
        task = {"loop": "loop()", "tcp": "async_tcp", "audio": "audioTask", "tcpip": "tcpip"}.get(t, t)
        text = WORDS.get(action, action).format(t=task, next=NEXT_WORDS.get(pc.get(t, ""), pc.get(t, "")),
                                                queue=v.get("queue", "?"), tin=v.get("tin", "").strip('"'))
        lines.append(f"  {int(n) - 1:>2}. {text}   [protoLock {v.get('lk', '?').strip(chr(34))}, core {v.get('core', '?').strip(chr(34))}]")
        prev = pc
    back = re.search(r"Back to state (\d+)", out)
    if back:
        lines.append(f"      ... and from step {int(back.group(1)) - 1} it goes round like this for ever")
    if "Stuttering" in out:
        lines.append("      ... and then nothing moves any more")
    if steps:
        lines.append(f"  where each task is: {state_vars(steps[-1][2]).get('pc')}")
        lines.append(f"  in a list: {state_vars(steps[-1][2]).get('using')}")
    return "\n".join(lines)


def jar():
    for j in JARS:
        if os.path.exists(j):
            return j
    sys.exit(f"tla2tools.jar missing: put v1.7.4 at {JARS[0]} (SKILL.md)")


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
        if prop in INVARIANTS:
            f.write(f"INVARIANT {prop}\n")
        elif prop != "deadlock":
            f.write(f"PROPERTY {prop}\n")
    args = [jv, "-XX:+UseParallelGC", "-cp", jar(), "tlc2.TLC", "-workers", "auto", "-metadir", meta,
            "-config", cfg, os.path.join(HERE, "BoxLocks.tla")]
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
    jar()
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
