------------------------------ MODULE BoxLocks ------------------------------
(***************************************************************************)
(* The WCUE LED Box firmware's tasks and locks (firmware/wcue_box/src/main.cpp, *)
(* ESPAsyncWebServer 3.7.4, AsyncTCP, the Arduino core's lwIP).            *)
(*                                                                         *)
(* Tasks:                                                                  *)
(*   loop   Arduino loop(): proto->tick, the frame (engine, hub), the DMX  *)
(*          and Art-Net / sACN out, the clients that are gone              *)
(*          (WsClients::dropGone) or fell behind (sink.behind), pollUdp,   *)
(*          saveWhenQuiet ... ("none": also ws.cleanupClients())           *)
(*   tcp    AsyncTCP's async_tcp task: every web server callback - onWs,   *)
(*          onNodeWs, the /api handlers, a new WebSocket (_newClient),     *)
(*          the library's own sends (_onAck / _onPoll -> _runQueue);       *)
(*          "own": cleanupClients() after an event (cleanupGone)           *)
(*   audio  audioTask (the mic, WCUE_MIC_SD: both boards)                  *)
(*   tcpip  lwIP's tcpip thread: a TCP packet in -> AsyncTCP's callback    *)
(*          (_tcp_recv / _tcp_sent ...) puts an event in AsyncTCP's queue  *)
(*                                                                         *)
(* Locks and shared things:                                                *)
(*   lk       protoLock: xSemaphoreCreateMutex, NOT recursive; struct Lock *)
(*            waits, feeding the watchdog; after 20 s it notes who held   *)
(*            it and restarts the box: here it waits for ever (a hang)     *)
(*   core     lwIP's core lock (CONFIG_LWIP_TCPIP_CORE_LOCKING=y): every   *)
(*            send (tcp_write via tcpip_api_call, udp.broadcastTo) needs   *)
(*            it free; the tcpip thread holds it while it hands a packet   *)
(*            to AsyncTCP                                                  *)
(*   queue    AsyncTCP's event queue (async_tcp is the only one that       *)
(*            empties it)                                                  *)
(*   clients  AsyncWebSocket::_clients (a std::list) of ws / nodeWs        *)
(*   boxclients  wsClients / nodeClients (WsClients): the box's own lists  *)
(*            of the same clients ("own")                                  *)
(*   behind   WsSink::behind (a std::vector): clients that fell behind     *)
(*                                                                         *)
(* One step of the model is one thing the code does without letting go.   *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
  QueueSize,      \* AsyncTCP's queue (CONFIG_ASYNC_TCP_QUEUE_SIZE 64; small here: full is full)
  TcpQueue,       \* "bounded": AsyncTCP 3.4.0, lwIP's callback waits for room
                  \*   (xQueueSend(_async_queue, e, portMAX_DELAY)) holding the core lock
                  \* "unbounded": AsyncTCP 3.5.0, a list: lwIP's thread never waits for it
  ListGuard,      \* "none": the box looks clients up in _clients (ws.client(c)) and
                  \*   loop() calls cleanupClients(): _clients (no lock in 3.7.4)
                  \*   used by every task
                  \* "own": the box looks clients up in its own lists (WsClients,
                  \*   under lk); only async_tcp touches _clients (_newClient,
                  \*   cleanupClients() in cleanupGone)
  CleanupLocked,  \* TRUE: cleanupClients() runs with lk held
  BehindLocked    \* TRUE: loop()'s walk over sink.behind runs with lk held

None == "none"
Out == <<"-", "-">>   \* using: in no list
Workers == {"loop", "tcp", "audio"}
Things == {"clients", "boxclients", "behind"}
Cleaner == IF ListGuard = "own" THEN "tcp" ELSE "loop"            \* who calls cleanupClients()
Lookup == IF ListGuard = "own" THEN "boxclients" ELSE "clients"   \* where c is looked up

VARIABLES
  pc,       \* each task's place
  lk,       \* protoLock's owner, or None
  core,     \* "tcpip" while lwIP's thread holds the core lock, else None
  queue,    \* AsyncTCP's queue: the kinds of the events waiting ("app" / "lib")
  tin,      \* the kind of event the tcpip thread is handing on
  ev,       \* the kind of event async_tcp took
  using     \* [worker -> <<thing, "read" / "write">> or Out]: inside a shared list

vars == <<pc, lk, core, queue, tin, ev, using>>

Init ==
  /\ pc = [loop |-> "frame_lock", tcp |-> "idle", audio |-> "lock", tcpip |-> "idle"]
  /\ lk = None /\ core = None /\ queue = << >> /\ tin = "app" /\ ev = "app"
  /\ using = [w \in Workers |-> Out]

Goto(t, l) == pc' = [pc EXCEPT ![t] = l]
Take(t) == lk = None /\ lk' = t   \* Lock(): xSemaphoreTake(protoLock); lk = t already: waits for ever
Give(t) == lk = t /\ lk' = None
LwipCall == core = None           \* one lwIP call: needs the core lock free

\* starts / ends using a shared list
Enter(t, thing, how) == using' = [using EXCEPT ![t] = <<thing, how>>]
Leave(t) == using' = [using EXCEPT ![t] = Out]

-----------------------------------------------------------------------------
(* A block under Lock lock; (every one in main.cpp has this shape): the   *)
(* protocol works, and may send to a client: WsSink::text / NodeSink ->   *)
(* the client looked up (Lookup), maybe behind.push_back(c) (the client's *)
(* queue nearly full), cl->text() -> AsyncTCP's tcp_write (an lwIP call). *)

After(t) == CASE t = "loop" -> "dmx" [] t = "tcp" -> "ack" [] t = "audio" -> "udp"

LockTake(t) ==
  /\ pc[t] = "lock" /\ Take(t) /\ Goto(t, "work")
  /\ UNCHANGED <<core, queue, tin, ev, using>>

Work(t) ==     \* the protocol: a message to a client, or none
  /\ pc[t] = "work"
  /\ \/ Goto(t, "find")
     \/ Goto(t, "unlock")
     \/ ListGuard = "own" /\ t \in {"loop", "tcp"} /\ Goto(t, "edit")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

Edit(t) ==     \* "own": onWs CONNECT / DISCONNECT (wsClients.add / remove), loop()'s
               \* dropGone: the box's own list changed
  /\ pc[t] = "edit" /\ Enter(t, "boxclients", "write") /\ Goto(t, "edited")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Edited(t) ==
  /\ pc[t] = "edited" /\ Leave(t) /\ Goto(t, "find")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Find(t) ==     \* ws.client(c) walks _clients ("none"); wsClients.get(c) ("own")
  /\ pc[t] = "find" /\ Enter(t, Lookup, "read") /\ Goto(t, "found")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Found(t) ==    \* ... found it; behind.push_back(c) if its queue is nearly full
  /\ pc[t] = "found" /\ Leave(t)
  /\ \/ Goto(t, "mark")
     \/ Goto(t, "send")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Mark(t) ==     \* behind.push_back(c)
  /\ pc[t] = "mark" /\ using' = [using EXCEPT ![t] = <<"behind", "write">>]
  /\ Goto(t, "marked")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Marked(t) ==
  /\ pc[t] = "marked" /\ using' = [using EXCEPT ![t] = Out] /\ Goto(t, "unlock")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Send(t) ==     \* cl->text(): _queueMessage -> _runQueue -> tcp_write (tcpip_api_call)
  /\ pc[t] = "send" /\ LwipCall /\ Goto(t, "unlock")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

Unlock(t) ==
  /\ pc[t] = "unlock" /\ Give(t) /\ Goto(t, After(t))
  /\ UNCHANGED <<core, queue, tin, ev, using>>

Locked(t) == LockTake(t) \/ Work(t) \/ Edit(t) \/ Edited(t) \/ Find(t) \/ Found(t) \/ Mark(t) \/ Marked(t)
             \/ Send(t) \/ Unlock(t)

-----------------------------------------------------------------------------
(* loop() *)

FrameLock ==   \* the frame: Lock lock; engine->tick, render, hub->tick (the other
               \* Lock blocks of loop() - tick, save, live, ... - are the same shape)
  /\ pc.loop = "frame_lock" /\ Goto("loop", "lock")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

CleanFirst == IF CleanupLocked THEN "clean_lock" ELSE "clean"
CleanEnd(t) == IF t = "loop" THEN "behind_start" ELSE "idle"
CleanDone(t) == IF CleanupLocked THEN "clean_unlock" ELSE CleanEnd(t)

Dmx ==         \* dmxOut.send(), sendNetwork(): udp.broadcastTo / writeTo (lwIP), lk not held
  /\ pc.loop = "dmx" /\ LwipCall
  /\ Goto("loop", IF Cleaner = "loop" THEN CleanFirst ELSE "behind_start")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

(* cleanupClients(): loop() ("none") or async_tcp after an event ("own") *)

CleanLock(t) ==
  /\ pc[t] = "clean_lock" /\ Take(t) /\ Goto(t, "clean")
  /\ UNCHANGED <<core, queue, tin, ev, using>>

Clean(t) ==    \* cleanupClients(): count() walks _clients
  /\ pc[t] = "clean" /\ Enter(t, "clients", "read") /\ Goto(t, "clean_scan")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

CleanScan(t) == \* a client whose connection is gone (shouldBeDeleted): _clients.erase(i)
  /\ pc[t] = "clean_scan"
  /\ \/ Enter(t, "clients", "write") /\ Goto(t, "erase")
     \/ Leave(t) /\ Goto(t, CleanDone(t))
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

Erase(t) ==    \* unhooked; ~AsyncWebSocketClient() next
  /\ pc[t] = "erase" /\ Leave(t) /\ Goto(t, "dtor_lock")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

DtorLock(t) == \* ~AsyncWebSocketClient -> onWs(WS_EVT_DISCONNECT): Lock lock;
               \* ("own": wsClients.remove(id))
  /\ pc[t] = "dtor_lock" /\ Take(t) /\ Goto(t, "dtor_unlock")
  /\ IF ListGuard = "own" THEN Enter(t, "boxclients", "write") ELSE UNCHANGED using
  /\ UNCHANGED <<core, queue, tin, ev>>

DtorUnlock(t) == \* proto->closed(id); onWs gives lk
  /\ pc[t] = "dtor_unlock" /\ Give(t) /\ Leave(t) /\ Goto(t, CleanDone(t))
  /\ UNCHANGED <<core, queue, tin, ev>>

CleanUnlock(t) ==
  /\ pc[t] = "clean_unlock" /\ Give(t) /\ Goto(t, CleanEnd(t))
  /\ UNCHANGED <<core, queue, tin, ev, using>>

Cleanup(t) == CleanLock(t) \/ Clean(t) \/ CleanScan(t) \/ Erase(t) \/ DtorLock(t)
              \/ DtorUnlock(t) \/ CleanUnlock(t)

BehindStart == \* for (... sink.behind ...): with BehindLocked, under lk
  /\ pc.loop = "behind_start"
  /\ IF BehindLocked THEN Take("loop") ELSE UNCHANGED lk
  /\ Goto("loop", "behind")
  /\ UNCHANGED <<core, queue, tin, ev, using>>

Behind ==      \* sink.behind[i], sink.behind.erase(...)
  /\ pc.loop = "behind" /\ using' = [using EXCEPT !.loop = <<"behind", "write">>]
  /\ Goto("loop", "behind_find")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

BehindFind ==  \* ws.client(c) / wsClients.get(c) for it
  /\ pc.loop = "behind_find" /\ Enter("loop", Lookup, "read") /\ Goto("loop", "behind_found")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

BehindFound == \* (resyncClient(c) under lk: a Lock block like the others, not drawn again)
  /\ pc.loop = "behind_found" /\ Leave("loop")
  /\ IF BehindLocked THEN Give("loop") ELSE UNCHANGED lk
  /\ Goto("loop", "frame_lock")
  /\ UNCHANGED <<core, queue, tin, ev>>

Loop == FrameLock \/ Locked("loop") \/ Dmx \/ Cleanup("loop") \/ BehindStart \/ Behind \/ BehindFind
        \/ BehindFound

-----------------------------------------------------------------------------
(* async_tcp *)

TcpTake ==     \* _get_async_event: xQueueReceive (a slot is free again)
  /\ pc.tcp = "idle" /\ queue # << >>
  /\ ev' = Head(queue) /\ queue' = Tail(queue)
  /\ Goto("tcp", IF Head(queue) = "app" THEN "app" ELSE "lib_send")
  /\ UNCHANGED <<lk, core, tin, using>>

TcpApp ==      \* a WebSocket handshake done (AsyncWebSocket::_newClient), or a
               \* message / request for onWs, onNodeWs, an /api handler
  /\ pc.tcp = "app"
  /\ \/ Enter("tcp", "clients", "write") /\ Goto("tcp", "insert")   \* _clients.emplace_back
     \/ Goto("tcp", "lock") /\ UNCHANGED using
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

TcpInserted == \* ... then onWs(WS_EVT_CONNECT): Lock lock;
  /\ pc.tcp = "insert" /\ Leave("tcp") /\ Goto("tcp", "lock")
  /\ UNCHANGED <<lk, core, queue, tin, ev>>

TcpAck ==      \* AsyncClient::_recv -> ackLater / _tcp_recved, the response: lwIP
               \* ("own": then cleanupGone -> cleanupClients(), here after every event)
  /\ pc.tcp = "ack" /\ LwipCall /\ Goto("tcp", IF Cleaner = "tcp" THEN CleanFirst ELSE "idle")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

TcpLibSend ==  \* _onAck / _onPoll: the client's own lock, _runQueue -> tcp_write
  /\ pc.tcp = "lib_send" /\ LwipCall /\ Goto("tcp", "idle")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

Tcp == TcpTake \/ TcpApp \/ TcpInserted \/ Locked("tcp") \/ TcpAck \/ Cleanup("tcp")
       \/ TcpLibSend

-----------------------------------------------------------------------------
(* audioTask *)

AudioUdp ==    \* udp.broadcastTo(pkt): the sound to the nodes, lk not held
  /\ pc.audio = "udp" /\ LwipCall /\ Goto("audio", "lock")
  /\ UNCHANGED <<lk, core, queue, tin, ev, using>>

Audio == Locked("audio") \/ AudioUdp

-----------------------------------------------------------------------------
(* lwIP's tcpip thread *)

TcpipArrive == \* a TCP packet (an app, a node, a browser): the core lock, AsyncTCP's callback
  /\ pc.tcpip = "idle" /\ core = None /\ core' = "tcpip"
  /\ \E k \in {"app", "lib"}: tin' = k
  /\ Goto("tcpip", "push")
  /\ UNCHANGED <<lk, queue, ev, using>>

TcpipPush ==   \* _send_async_event: with "bounded" it waits for room, the core lock held
  /\ pc.tcpip = "push" /\ Len(queue) < QueueSize
  /\ queue' = Append(queue, tin) /\ core' = None /\ Goto("tcpip", "idle")
  /\ UNCHANGED <<lk, tin, ev, using>>

TcpipLater ==  \* "unbounded": never waits (the model's queue is bounded only to stay
               \* finite: the packet is taken again later, the core lock given)
  /\ pc.tcpip = "push" /\ TcpQueue = "unbounded" /\ Len(queue) >= QueueSize
  /\ core' = None /\ Goto("tcpip", "idle")
  /\ UNCHANGED <<lk, queue, tin, ev, using>>

Tcpip == TcpipArrive \/ TcpipPush \/ TcpipLater

-----------------------------------------------------------------------------

Next == Loop \/ Tcp \/ Audio \/ Tcpip

\* every task that can go on goes on in the end; a lock free again and again
\* is got in the end. The network is free to send anything (no fairness on
\* what arrives: TcpipArrive is part of the tcpip thread's own steps).
Spec == Init /\ [][Next]_vars
        /\ SF_vars(Loop) /\ SF_vars(Tcp) /\ SF_vars(Audio)
        /\ WF_vars(TcpipPush \/ TcpipLater)

-----------------------------------------------------------------------------
(* What must hold *)

TypeOK ==
  /\ lk \in Workers \cup {None}
  /\ core \in {"tcpip", None}
  /\ Len(queue) <= QueueSize
  /\ \A w \in Workers: using[w] = Out \/ using[w][1] \in Things

\* no task changes a list while another task is in it
Alone(thing) ==
  \A a, b \in Workers:
    (a # b /\ using[a] # Out /\ using[b] # Out /\ using[a][1] = thing /\ using[b][1] = thing)
      => (using[a][2] = "read" /\ using[b][2] = "read")
ClientsAlone == Alone("clients") /\ Alone("boxclients")
BehindAlone == Alone("behind")

\* the frame always finishes again, and its DMX / Art-Net goes out
LedsKeepRunning == [](pc.loop = "lock" => <>(pc.loop = "behind_start"))
\* every packet lwIP starts on is handed on (the box's network never hangs)
NetworkKeepsRunning == [](pc.tcpip = "push" => <>(pc.tcpip = "idle"))
\* every web server event is handled to the end (apps, nodes, /api)
ServerKeepsRunning == [](pc.tcp # "idle" => <>(pc.tcp = "idle"))
\* the mic keeps reaching the effects and the nodes
AudioKeepsRunning == [](pc.audio = "lock" => <>(pc.audio = "udp"))

=============================================================================
