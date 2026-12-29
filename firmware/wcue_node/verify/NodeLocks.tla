----------------------------- MODULE NodeLocks -----------------------------
(***************************************************************************)
(* The WCUE LED Node's tasks and locks (firmware/wcue_node/src/main.cpp on an  *)
(* ESP32, Arduino core 3, lwIP with core locking). Run it with verify.py.  *)
(*                                                                         *)
(* Two locks:                                                              *)
(*   lk    the node's recursive mutex (struct Lock / TryLock in main.cpp): *)
(*         guards the NodeClient and the WebSocket `ws`                    *)
(*   core  lwIP's core lock (CONFIG_LWIP_TCPIP_CORE_LOCKING=y): every      *)
(*         socket or UDP send takes it; the tcpip thread holds it while it *)
(*         hands a received packet on                                      *)
(* Four tasks:                                                             *)
(*   "loop"  Arduino's loop(): web.handleClient() (page() takes lk and     *)
(*           sends), then the frame (lk; stats over ws when connected;     *)
(*           showFrame()).                                                 *)
(*   "net"   netTask(): ws.loop() under lk while connected, without lk     *)
(*           while not (connect attempts); onWs(); the pendingConnect      *)
(*           hand-over (client->connected() sends the hello).              *)
(*   "udp"   AsyncUDP's "async_udp" task: runs the onPacket handlers of    *)
(*           ddpIn / artIn (stream), audioIn, discovery, one packet at a   *)
(*           time from its queue (32 in the library).                      *)
(*   "tcpip" lwIP's thread: takes core, hands a UDP packet to AsyncUDP's   *)
(*           queue (_udp_recv: xQueueSend(..., portMAX_DELAY): it WAITS    *)
(*           with core held while the queue is full) or handles TCP input. *)
(* The WebSocket library (links2004/WebSockets 2.6.1, WebSocketsClient::   *)
(* loop()): a call either tries a connect (socket closed, the 2 s          *)
(* reconnect interval over) or reads one thing; it raises at most one      *)
(* event; a drop (DISCONNECTED) starts the 2 s interval. sendTXT() checks  *)
(* the socket first and can raise DISCONNECTED in the sender's task.       *)
(* One step of the model is one thing the code does without letting go:   *)
(* taking or giving a lock, one lwIP call (core free -> done), one event.  *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
  QueueSize,        \* AsyncUDP's queue length (32 in the library; small here: full is full)
  StreamLock,       \* "try": ddpIn / artIn take TryLock (10 ms, else the packet is dropped)
                    \* "block": they take Lock (waits for ever)
  AudioLocks,       \* FALSE: audioIn only stashes the frame under audioMux (a spinlock)
                    \* TRUE: audioIn takes Lock
  DiscoveryReplies, \* "handler": discovery's onPacket answers with p.write() (an lwIP call)
                    \* "loop": the handler notes the asker under discMux, loop() answers
  NetWsLock         \* when netTask takes lk around ws.loop(): "connected" (if (on) ...),
                    \* "always", or "never"

None == "none"
Workers == {"loop", "net", "udp"}
UdpKinds == {"stream", "audio", "discovery"}
Socks == {"closed", "handshake", "open", "dead"}

VARIABLES
  pc,         \* each task's place: [ {"loop","net","udp","tcpip"} -> label ]
  lk, depth,  \* lk's owner (or None) and its recursion depth
  core,       \* who holds lwIP's core lock: "tcpip" or None (a worker's lwIP call is one step)
  queue,      \* AsyncUDP's queue: the kinds of the packets waiting
  tin,        \* the input the tcpip thread is handing on
  sock,       \* the box connection in the WebSocket library:
              \*   closed / handshake (TCP up, waiting for the 101) / open / dead (dropped, not noticed yet)
  holdoff,    \* the 2 s reconnect interval runs (_lastConnectionFail)
  connected,  \* client->isConnected()
  pending,    \* pendingConnect
  on,         \* netTask's local `on` (read without lk at the top of its loop)
  inWs        \* the tasks inside the WebSocket library right now

vars == <<pc, lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

Init ==
  /\ pc = [loop |-> "idle", net |-> "top", udp |-> "wait", tcpip |-> "idle"]
  /\ lk = None /\ depth = 0
  /\ core = None
  /\ queue = << >>
  /\ tin = "tcp"
  /\ sock = "closed" /\ holdoff = FALSE
  /\ connected = FALSE /\ pending = FALSE /\ on = FALSE
  /\ inWs = {}

Goto(t, l) == pc' = [pc EXCEPT ![t] = l]

\* lk: xSemaphoreTakeRecursive (blocking) / xSemaphoreGiveRecursive
Take(t) ==
  \/ /\ lk = None /\ lk' = t /\ depth' = 1
  \/ /\ lk = t /\ depth' = depth + 1 /\ UNCHANGED lk
Give(t) ==
  /\ lk = t
  /\ IF depth = 1 THEN lk' = None /\ depth' = 0 ELSE depth' = depth - 1 /\ UNCHANGED lk

\* an lwIP call (socket send / recv / connect, tcpip_api_call): needs the core lock free
LwipCall == core = None

\* the WebSocket notices a dropped connection: clientDisconnect() ->
\* onWs(WStype_DISCONNECTED) in this task (Lock lock: lk is held already or
\* free; client->disconnected())
Dropped == sock' = "closed" /\ holdoff' = TRUE /\ connected' = FALSE

-----------------------------------------------------------------------------
(* the outside world *)

BoxGoes ==      \* the box restarts, the cable is pulled: the connection dies unnoticed
  /\ sock \in {"handshake", "open"} /\ sock' = "dead"
  /\ UNCHANGED <<pc, lk, depth, core, queue, tin, holdoff, connected, pending, on, inWs>>

IntervalOver == \* 2 s passed (much longer than one round of netTask's loop)
  /\ holdoff /\ pc.net = "top" /\ holdoff' = FALSE
  /\ UNCHANGED <<pc, lk, depth, core, queue, tin, sock, connected, pending, on, inWs>>

-----------------------------------------------------------------------------
(* loop(): web.handleClient() -> page() (if a request is there), then the frame *)

LoopIdle ==   \* a request for the node's page, or none
  /\ pc.loop = "idle"
  /\ \/ Goto("loop", "page_lock")
     \/ Goto("loop", "frame_lock")
     \/ DiscoveryReplies = "loop" /\ Goto("loop", "disc_reply")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

LoopDiscReply == \* if (discPort) discovery.writeTo(...): an lwIP call, lk not held
                 \* (any time: more than the code, which answers only after a "DLED?")
  /\ pc.loop = "disc_reply" /\ LwipCall /\ Goto("loop", "frame_lock")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

PageLock ==   \* page(): Lock lock;
  /\ pc.loop = "page_lock" /\ Take("loop") /\ Goto("loop", "page_send")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

PageSend ==   \* web.send(200, ...) with lk held
  /\ pc.loop = "page_send" /\ LwipCall /\ Goto("loop", "page_unlock")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

PageUnlock ==
  /\ pc.loop = "page_unlock" /\ Give("loop") /\ Goto("loop", "frame_lock")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

FrameLock ==  \* the frame: Lock lock;
  /\ pc.loop = "frame_lock" /\ Take("loop") /\ Goto("loop", "frame_work")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

FrameWork ==  \* client->frame(now): stats / live view go out over ws when connected
  /\ pc.loop = "frame_work"
  /\ IF connected
       THEN inWs' = inWs \cup {"loop"} /\ Goto("loop", "frame_send")
       ELSE UNCHANGED inWs /\ Goto("loop", "frame_show")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on>>

FrameSend ==  \* ws.sendTXT / sendBIN (boxLink): clientIsConnected() first
  /\ pc.loop = "frame_send"
  /\ IF sock = "dead"
       THEN Dropped
       ELSE LwipCall /\ UNCHANGED <<sock, holdoff, connected>>
  /\ inWs' = inWs \ {"loop"} /\ Goto("loop", "frame_show")
  /\ UNCHANGED <<lk, depth, core, queue, tin, pending, on>>

FrameShow ==  \* showFrame(): RMT, no lwIP
  /\ pc.loop = "frame_show" /\ Goto("loop", "frame_unlock")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

FrameUnlock == \* the frame is out: the LEDs moved on
  /\ pc.loop = "frame_unlock" /\ Give("loop") /\ Goto("loop", "idle")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

Loop == LoopIdle \/ LoopDiscReply \/ PageLock \/ PageSend \/ PageUnlock \/ FrameLock \/ FrameWork
        \/ FrameSend \/ FrameShow \/ FrameUnlock

-----------------------------------------------------------------------------
(* netTask() *)

NetTop ==     \* bool on = client->isConnected(); if (on) take lk
  /\ pc.net = "top"
  /\ on' = connected
  /\ Goto("net", IF NetWsLock = "always" \/ (NetWsLock = "connected" /\ connected) THEN "lock" ELSE "ws_enter")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, inWs>>

NetLock ==
  /\ pc.net = "lock" /\ Take("net") /\ Goto("net", "ws_enter")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetWsEnter == \* ws.loop()
  /\ pc.net = "ws_enter" /\ inWs' = inWs \cup {"net"} /\ Goto("net", "ws_io")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on>>

\* one call of WebSocketsClient::loop()
NetWsIo ==
  /\ pc.net = "ws_io"
  /\ CASE sock = "closed" /\ holdoff ->              \* "do not flood the server": nothing
            UNCHANGED <<sock, holdoff, connected, pending>> /\ Goto("net", "ws_leave")
       [] sock = "closed" ->                         \* tcp->connect(): blocking, seconds if the box is gone
            LwipCall /\ UNCHANGED <<connected, pending>> /\ Goto("net", "ws_leave")
            /\ \/ sock' = "handshake" /\ UNCHANGED holdoff
               \/ holdoff' = TRUE /\ UNCHANGED sock  \* connectFailedCb
       [] sock = "dead" ->                           \* clientIsConnected(): the drop is noticed
            Dropped /\ UNCHANGED pending /\ Goto("net", "cb_lock")
       [] sock = "handshake" ->                      \* reads the 101: onWs(WStype_CONNECTED)
            LwipCall /\ UNCHANGED <<holdoff, connected>> /\ Goto("net", "ws_leave")
            /\ \/ sock' = "open" /\ pending' = TRUE  \*   pendingConnect = true (no lk)
               \/ UNCHANGED <<sock, pending>>        \*   not yet
       [] sock = "open" ->                           \* reads a frame
            LwipCall /\ UNCHANGED <<sock, holdoff, connected, pending>>
            /\ \/ Goto("net", "text_lock")           \*   onWs(WStype_TEXT)
               \/ Goto("net", "ws_leave")
  /\ UNCHANGED <<lk, depth, core, queue, tin, on, inWs>>

NetCbLock ==  \* onWs(): Lock lock; (recursive when ws.loop() runs under lk)
  /\ pc.net = "cb_lock" /\ Take("net") /\ Goto("net", "cb_unlock")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetTextLock == \* onWs(WStype_TEXT): Lock lock; client->onText()
  /\ pc.net = "text_lock" /\ Take("net") /\ Goto("net", "text_reply")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetTextReply == \* onText(): a "ping" is answered at once, send(pong) -> ws.sendTXT (lk held)
  /\ pc.net = "text_reply"
  /\ \/ LwipCall /\ UNCHANGED <<sock, holdoff, connected>>
     \/ sock = "dead" /\ Dropped                  \*   sendTXT() notices the drop
     \/ UNCHANGED <<sock, holdoff, connected>>     \*   other messages: no answer
  /\ Goto("net", "cb_unlock")
  /\ UNCHANGED <<lk, depth, core, queue, tin, pending, on, inWs>>

NetCbUnlock ==
  /\ pc.net = "cb_unlock" /\ Give("net") /\ Goto("net", "ws_leave")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetWsLeave == \* ws.loop() returns; give lk if it was taken
  /\ pc.net = "ws_leave" /\ inWs' = inWs \ {"net"}
  /\ Goto("net", IF NetWsLock = "always" \/ (NetWsLock = "connected" /\ on) THEN "unlock" ELSE "pend")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on>>

NetUnlock ==
  /\ pc.net = "unlock" /\ Give("net") /\ Goto("net", "pend")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetPend ==    \* if (pendingConnect) { Lock lock; pendingConnect = false; client->connected(millis()); }
  /\ pc.net = "pend"
  /\ Goto("net", IF pending THEN "pend_lock" ELSE "top")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

NetPendLock == \* client->connected(): connected, and the hello goes out over ws
  /\ pc.net = "pend_lock" /\ Take("net")
  /\ pending' = FALSE /\ connected' = TRUE /\ inWs' = inWs \cup {"net"}
  /\ Goto("net", "pend_send")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, on>>

NetPendSend == \* ws.sendTXT(hello)
  /\ pc.net = "pend_send"
  /\ IF sock = "dead"
       THEN Dropped
       ELSE LwipCall /\ UNCHANGED <<sock, holdoff, connected>>
  /\ inWs' = inWs \ {"net"} /\ Goto("net", "pend_unlock")
  /\ UNCHANGED <<lk, depth, core, queue, tin, pending, on>>

NetPendUnlock ==
  /\ pc.net = "pend_unlock" /\ Give("net") /\ Goto("net", "top")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

Net == NetTop \/ NetLock \/ NetWsEnter \/ NetWsIo \/ NetCbLock \/ NetTextLock \/ NetTextReply \/ NetCbUnlock
       \/ NetWsLeave \/ NetUnlock \/ NetPend \/ NetPendLock \/ NetPendSend \/ NetPendUnlock

-----------------------------------------------------------------------------
(* the async_udp task: one packet at a time *)

UdpWait ==    \* xQueueReceive: a slot in the queue is free again
  /\ pc.udp = "wait" /\ queue # << >>
  /\ queue' = Tail(queue)
  /\ Goto("udp", CASE Head(queue) = "stream"    -> "stream_lock"
                   [] Head(queue) = "audio"     -> (IF AudioLocks THEN "audio_lock" ELSE "wait")
                   [] Head(queue) = "discovery" -> (IF DiscoveryReplies = "handler" THEN "disc_send" ELSE "wait"))
  /\ UNCHANGED <<lk, depth, core, tin, sock, holdoff, connected, pending, on, inWs>>

StreamTake == \* TryLock / Lock got lk: client->core().streamPixels(...)
  /\ pc.udp = "stream_lock" /\ lk = None /\ lk' = "udp" /\ depth' = 1
  /\ Goto("udp", "udp_unlock")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

StreamGiveUp == \* TryLock: 10 ms passed, the packet is dropped
  /\ pc.udp = "stream_lock" /\ StreamLock = "try" /\ lk # None
  /\ Goto("udp", "wait")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

AudioTake ==  \* only with AudioLocks: Lock lock; wcue::setAudio(...)
  /\ pc.udp = "audio_lock" /\ lk = None /\ lk' = "udp" /\ depth' = 1
  /\ Goto("udp", "udp_unlock")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

UdpUnlock ==
  /\ pc.udp = "udp_unlock" /\ Give("udp") /\ Goto("udp", "wait")
  /\ UNCHANGED <<core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

DiscSend ==   \* p.write(answer): AsyncUDP's _udp_sendto -> tcpip_api_call
  /\ pc.udp = "disc_send" /\ LwipCall /\ Goto("udp", "wait")
  /\ UNCHANGED <<lk, depth, core, queue, tin, sock, holdoff, connected, pending, on, inWs>>

Udp == UdpWait \/ StreamTake \/ StreamGiveUp \/ AudioTake \/ UdpUnlock \/ DiscSend

-----------------------------------------------------------------------------
(* lwIP's tcpip thread: packets arrive whenever the network sends them *)

TcpipArrive ==  \* LOCK_TCPIP_CORE(); a packet from the driver
  /\ pc.tcpip = "idle" /\ core = None
  /\ \E k \in UdpKinds \cup {"tcp"} : tin' = k
  /\ core' = "tcpip" /\ Goto("tcpip", "deliver")
  /\ UNCHANGED <<lk, depth, queue, sock, holdoff, connected, pending, on, inWs>>

TcpipDeliver == \* _udp_recv: xQueueSend(_udp_queue, ..., portMAX_DELAY) with core held
  /\ pc.tcpip = "deliver"
  /\ IF tin = "tcp" THEN UNCHANGED queue
                    ELSE Len(queue) < QueueSize /\ queue' = Append(queue, tin)
  /\ core' = None /\ Goto("tcpip", "idle")
  /\ UNCHANGED <<lk, depth, tin, sock, holdoff, connected, pending, on, inWs>>

Tcpip == TcpipArrive \/ TcpipDeliver

-----------------------------------------------------------------------------

Next == Loop \/ Net \/ Udp \/ Tcpip \/ BoxGoes \/ IntervalOver

\* FreeRTOS runs every ready task again and again; a lock that is free again
\* and again is got in the end (strong fairness). The network and the box do
\* what they like (no fairness on arrivals, drops, time), but a packet lwIP
\* started on is handed on when it can be.
Fairness ==
  /\ SF_vars(Loop) /\ SF_vars(Net) /\ SF_vars(Udp)
  /\ WF_vars(TcpipDeliver)

Spec == Init /\ [][Next]_vars /\ Fairness

-----------------------------------------------------------------------------
(* What the node promises *)

TypeOK ==
  /\ lk \in Workers \cup {None} /\ depth \in 0..3
  /\ core \in {"tcpip", None}
  /\ Len(queue) <= QueueSize
  /\ sock \in Socks
  /\ inWs \subseteq Workers

\* The WebSocket library is not thread safe: one task in it at a time.
WsOneAtATime == Cardinality(inWs) <= 1

\* No connect attempt (seconds while the box is gone) with lk held: the frame
\* would wait for it and the LEDs would stop.
NoConnectUnderLock == ~(pc.net = "ws_io" /\ sock = "closed" /\ ~holdoff /\ lk = "net")

\* The LEDs keep getting frames.
LedsKeepRunning == []<>(pc.loop = "frame_unlock")

\* A packet lwIP started on is handed on: the node's network never hangs.
NetworkKeepsRunning == [](pc.tcpip = "deliver" => <>(pc.tcpip = "idle"))

\* Every UDP packet's handler finishes.
UdpKeepsRunning == [](pc.udp # "wait" => <>(pc.udp = "wait"))
=============================================================================
