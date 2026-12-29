// WCUE LED Box -- board bring-up and the WCUE LED protocol (WCUE_REQUIREMENTS.md
// R1-R7, WCUE_PROTOCOL.md). Runs the same on the WT32-ETH01 (LAN8720) and
// the ESP32-S3-ETH (W5500): the board comes from lib/board, the rest
// doesn't know which one it is.
//  - Ethernet with DHCP, hostname and mDNS wcue.local and dled.local, services
//    _wcue._tcp and _dled._tcp with TXT name / fw / proto / role (protocol 2)
//  - the WCUE LED protocol (lib/proto) on ws://<box>/ws; GET / PUT /api/show
//  - the show saved in LittleFS (/show.json) 2 s after the last change,
//    loaded at the start
//  - the engine (lib/show_engine): playbacks, programmer, colour, FX,
//    EFFECTS; 40 frames / s into 4 universes
//  - universe 1 on the MAX485 (XLR), every universe as Art-Net and / or
//    sACN as OPTIONS > DMX OUTPUTS sets it (universe 1 Art-Net on by default)
//  - show files in LittleFS /shows (OPTIONS > SHOW FILES); the app's web
//    build from LittleFS /www when it is there
//  - every 10 s on the serial log: board, address, clients, heap, PSRAM

#include <Arduino.h>
#include <AsyncUDP.h>
#include <ESPAsyncWebServer.h>
#include <ESPmDNS.h>
#include <mdns.h>
#include <LittleFS.h>
#include <Update.h>

#include <math.h>

#include <ArduinoOTA.h>
#include <algorithm>
#include <new>
#include <esp_core_dump.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>
#include <lwip/sockets.h>
#include <lwip/tcpip.h>
#include <lwip/priv/tcp_priv.h>
#include <esp_task_wdt.h>
#include <esp_debug_helpers.h>
#include <sys/time.h>
#include <cctype>
#include <cstring>
#include <map>
#include <vector>
#include <string>

#include "board.h"
#include "dmx_port.h"
#include "eth_link.h"
#include "net_out.h"
#include "proto.h"
#include "rdm.h"
#include "show_engine.h"
#include "audio_glue.h"
#include "box_settings.h"
#include "dmx_input.h"
#include "node_hub.h"
#include "shows.h"
#include "fixlib.h"
#include "flash_pace.h"
#include "updater.h"

// Memory the show and the messages can use: internal RAM, plus PSRAM where
// the board has it (the S3: 8 MB); the WT32 has internal RAM only.
#include <esp_heap_caps.h>
// The largest free block: walking the heap takes ~2.5 ms on the S3 (PSRAM full
// of small blocks), and it ran twice for every message sent: GO took 11 ms,
// RELEASE ALL with 8 playbacks 65 ms, the lights waiting meanwhile. Walked at
// most every 200 ms; memFree() (exact, a few us) stays in every check.
static size_t memBlock() {
  static size_t v = 0;
  static uint32_t at = 0;
  static bool have = false;
  uint32_t now = millis();
  if (!have || now - at >= 200) {
    v = heap_caps_get_largest_free_block(MALLOC_CAP_8BIT);
    at = now;
    have = true;
  }
  return v;
}
static size_t memFree() { return heap_caps_get_free_size(MALLOC_CAP_8BIT); }


#ifndef WCUE_FW_VERSION
#define WCUE_FW_VERSION "2.0.0-dev"
#endif

static wcue::EthLink eth;
// The DMX outputs: universe 1 on UART2, universe 2 on UART1 (on a board with
// a second one: the S3; its log is on the USB port, so UART1 is free).
constexpr int kDmxPorts = 2;
static wcue::DmxPort dmxOut[kDmxPorts] = {wcue::DmxPort(2), wcue::DmxPort(1)};
// RDM on the DMX ports (lib/rdm): only with the driver's RO wired (S3: GPIO18, 40).
// Used under the lock only: onRdm in the web server's task, the steps in
// loop() between DMX frames (one transaction a lock, a few ms).
static wcue::rdm::Lines *rdmCtl;
static uint8_t dmx[wcue::kUniverses][512];
static wcue::Engine *engine;
static AsyncUDP udp;
// Listening: plain sockets read in the loop, not AsyncUDP. AsyncUDP's
// receive deadlocks lwip when packets come faster than its task takes them
// (its queue full: lwip's thread waits for room while that task waits for
// lwip's thread), and then every send hangs: seen on the S3 with Art-Net on
// the network. A socket drops what it has no room for instead.
#include <NetworkUdp.h>
static NetworkUDP discovery;
static NetworkUDP artIn, sacnIn;  // DMX input (R114)
static wcue::DmxInput *input;
static volatile bool settingsDirty = false;

 // "WCUE?" on UDP 21330 (WCUE_PROTOCOL.md 2)
namespace wled {
extern uint32_t localTime;  // wled_segment.cpp: the clock effects
}

static AsyncWebServer server(80);
static AsyncWebSocket ws("/ws");
static AsyncWebSocket nodeWs("/node");  // WCUE LED Nodes
static bool mdnsOn = false;

// The protocol runs in loop() and in the web server's task: one lock.
static SemaphoreHandle_t protoLock;
// The task watchdog (15 s, setup) guards the loop and core 0's idle task: a
// big show takes seconds to write to the flash, so the writers feed it, and
// so does a task waiting for the lock meanwhile (only tasks it watches).
static void feedWdt() {
  if (esp_task_wdt_status(nullptr) == ESP_OK) esp_task_wdt_reset();
}
// Between the library's steps (FixLib::idle): fed, and the other tasks run
// (async_tcp, which adds, is above the idle task and the loop).
static volatile uint32_t libBeat = 0;  // the last such step (guardTask)
static void libIdle() {
  feedWdt();
  libBeat = millis();
  vTaskDelay(1);
}

// A wait for the lock longer than this is a hang (the longest hold, a big
// show written or loaded, is a few seconds): the box notes who waited, who
// held it and from which line, and restarts; /api/status shows the note
// ("stuck") after the restart. Without this, a waiter feeding the watchdog
// kept a hung box running but dead (seen on the S3 and the WT32).
static constexpr uint32_t kLockStuckMs = 20000;
struct LockStuck {
  uint32_t magic;
  char waiter[16], holder[16];
  int waiterLine, holderLine;
  uint32_t heldMs;
};
static constexpr uint32_t kLockStuckMagic = 0x10c5d00d;
RTC_NOINIT_ATTR static LockStuck lockStuck;
static volatile int lockLine = 0;         // where the holder took it

// The hang guard (guardTask): the box asks itself (127.0.0.1) every
// 15 s, an HTTP request and a discovery question, as an app would. When
// either stays unanswered for a minute the box notes what failed, aborts
// (the core dump in flash keeps every task's stack: GET /api/coredump) and
// restarts. Seen twice on the S3: ping answered, HTTP and discovery dead,
// no restart (neither watchdog nor the stuck-lock note fired).
struct Probe {
  uint8_t step;   // 0 answered; else where it failed: 1 socket, 2 connect, 3 send, 4 no answer
  int16_t err;    // errno there
  uint16_t ms;    // how long it took
};
// lwIP's TCP connections by state (CLOSED .. TIME_WAIT), and the most
// half-open ones a listener holds (its backlog: AsyncTCP's is 5)
struct TcpCounts {
  uint8_t state[11];
  uint8_t pending;
};
static TcpCounts tcpCounts() {
  TcpCounts t = {};
  LOCK_TCPIP_CORE();
  for (tcp_pcb *p = tcp_active_pcbs; p; p = p->next)
    if (p->state < 11 && t.state[p->state] < 255) t.state[p->state]++;
  for (tcp_pcb *p = tcp_tw_pcbs; p; p = p->next)
    if (t.state[TIME_WAIT] < 255) t.state[TIME_WAIT]++;
  for (tcp_pcb_listen *p = tcp_listen_pcbs.listen_pcbs; p; p = p->next) {
    t.state[LISTEN]++;
#if TCP_LISTEN_BACKLOG
    t.pending = std::max(t.pending, p->accepts_pending);
#endif
  }
  UNLOCK_TCPIP_CORE();
  return t;
}
static void tcpJson(JsonObject o, const TcpCounts &t) {
  JsonArray a = o["tcp"].to<JsonArray>();  // CLOSED LISTEN SYN_SENT SYN_RCVD ESTABLISHED FIN_WAIT_1 FIN_WAIT_2 CLOSE_WAIT CLOSING LAST_ACK TIME_WAIT
  for (uint8_t n : t.state) a.add(n);
  o["tcpPending"] = t.pending;
}

struct HangNote {
  uint32_t magic;
  TcpCounts tcp;
  Probe http, udp;
  uint8_t httpBad, udpBad;   // failed probes in a row
  uint32_t uptime, frames, framesBefore, heap, heapBlock, ethDrops;
  bool ethUp;
};
// (with the note's size in it: a note from a build with another layout is not read)
static constexpr uint32_t kHangMagic = 0x4a46a12d ^ (uint32_t)sizeof(HangNote);
RTC_NOINIT_ATTR static HangNote hangNote;
static Probe guardHttp, guardUdp;  // the last probes (GET /api/status)
static volatile uint32_t lockSince = 0;   // and when

struct Lock {
  explicit Lock(int line = __builtin_LINE()) {
    uint32_t t0 = millis();
    while (xSemaphoreTake(protoLock, pdMS_TO_TICKS(1000)) != pdTRUE) {
      feedWdt();
      if (millis() - t0 < kLockStuckMs) continue;
      TaskHandle_t h = xSemaphoreGetMutexHolder(protoLock);
      LockStuck &n = lockStuck;
      n.magic = kLockStuckMagic;
      strlcpy(n.waiter, pcTaskGetName(nullptr), sizeof n.waiter);
      strlcpy(n.holder, h ? pcTaskGetName(h) : "-", sizeof n.holder);
      n.waiterLine = line;
      n.holderLine = lockLine;
      n.heldMs = millis() - lockSince;
      Serial.printf("Lock stuck: %s (line %d) waited %lu ms for %s (line %d)\n", n.waiter, line,
                    (unsigned long)kLockStuckMs, n.holder, n.holderLine);
      abort();
    }
    lockLine = line;
    lockSince = millis();
  }
  ~Lock() { xSemaphoreGive(protoLock); }
};

// ESPAsyncWebServer 3.7.4 keeps each server's clients in a list
// (AsyncWebSocket::_clients) with no lock: async_tcp adds a new client while
// another task looks one up (ws.client(c)) and loop() deletes the gone ones
// (cleanupClients). So the box keeps its own list of each server's clients,
// under protoLock, and only async_tcp touches the web server's (onWsEvent).
// Newer versions lock _clients, but raise WS_EVT_CONNECT / DISCONNECT with
// that lock held, while WsSink would take it with protoLock held: the two
// locks in the other order, a hang (see verify-box-locks).
struct WsClients {
  std::vector<AsyncWebSocketClient *> v;
  AsyncWebSocketClient *get(int id) const {
    for (AsyncWebSocketClient *c : v)
      if ((int)c->id() == id) return c->status() == WS_CONNECTED ? c : nullptr;
    return nullptr;
  }
  void add(AsyncWebSocketClient *c) { v.push_back(c); }
  bool remove(int id) {
    for (size_t i = 0; i < v.size(); i++)
      if ((int)v[i]->id() == id) {
        v.erase(v.begin() + i);
        return true;
      }
    return false;
  }
  // the clients whose connection is gone (the web server deletes them later)
  std::vector<int> dropGone() {
    std::vector<int> out;
    for (size_t i = 0; i < v.size();) {
      if (!v[i]->shouldBeDeleted()) {
        i++;
        continue;
      }
      out.push_back((int)v[i]->id());
      v.erase(v.begin() + i);
    }
    return out;
  }
};
static WsClients wsClients, nodeClients;

struct WsSink : wcue::Sink {
  // A client that falls behind (its queue nearly full: a slow network, a
  // burst of big changes) misses changes instead of being cut off by the
  // web server; when its queue is empty it gets a snapshot (loop()).
  std::vector<int> behind, refused;
  void text(int c, const std::string &m) override {
    AsyncWebSocketClient *cl = wsClients.get(c);
    if (!cl) return;
    if (std::find(behind.begin(), behind.end(), c) != behind.end()) return;
    if (cl->queueLen() >= WS_MAX_QUEUED_MESSAGES - 8) {
      behind.push_back(c);
      return;
    }
    // the web server copies it: no room for that copy, and the client gets
    // a snapshot later (Protocol::resyncMissed), not a crash now
    if (memBlock() < m.size() + 4096) {
      refused.push_back(c);
      return;
    }
    try {
      cl->text(m.c_str(), m.size());
    } catch (const std::bad_alloc &) {  // the check above is not enough when the heap is in pieces
      refused.push_back(c);
    }
  }
  // binary frames come again soon (live, DMX, view, audio): left out for a
  // client that is behind, so its queue keeps room for the state changes
  void binary(int c, const uint8_t *d, size_t n) override {
    AsyncWebSocketClient *cl = wsClients.get(c);
    if (cl && cl->queueLen() < 8) cl->binary(d, n);
  }
  void close(int c) override {
    if (AsyncWebSocketClient *cl = wsClients.get(c)) cl->close();
  }
};
static WsSink sink;

struct NodeSink : wcue::Sink {
  void text(int c, const std::string &m) override {
    if (AsyncWebSocketClient *cl = nodeClients.get(c)) cl->text(m.c_str(), m.size());
  }
  void binary(int c, const uint8_t *d, size_t n) override {
    if (AsyncWebSocketClient *cl = nodeClients.get(c)) cl->binary(d, n);
  }
  void close(int c) override {
    if (AsyncWebSocketClient *cl = nodeClients.get(c)) cl->close();
  }
};
static NodeSink nodeSink;
static wcue::NodeHub *hub;
static wcue::Protocol *proto;

// Files in a LittleFS folder: the show files (/shows, OPTIONS > SHOW FILES)
// and the fixture library (/lib, one file per maker).
struct FsShows : wcue::ShowFiles {
  const char *dir;
  explicit FsShows(const char *d) : dir(d) {}
  String file(const std::string &n) const { return String(dir) + "/" + n.c_str() + ".json"; }
  std::vector<std::string> list() override {
    std::vector<std::string> out;
    File d = LittleFS.open(dir);
    if (!d || !d.isDirectory()) return out;
    for (File f = d.openNextFile(); f; f = d.openNextFile()) {
      String n = f.name();
      if (n.endsWith(".json")) out.push_back(n.substring(0, n.length() - 5).c_str());
    }
    return out;
  }
  bool read(const std::string &n, std::string &out) override {
    File f = LittleFS.open(file(n), "r");
    if (!f) return false;
    out.resize(f.size());
    bool ok = f.read((uint8_t *)&out[0], out.size()) == out.size();
    f.close();
    return ok;
  }
  // Both writes go to a temp file first and replace the old file with one
  // rename (LittleFS replaces the target in one step): a power cut or a
  // full flash leaves the old file, never none or half of one.
  bool write(const std::string &n, const std::string &data) override {
    LittleFS.mkdir(dir);
    String tmp = String(dir) + "/save.tmp";
    File f = LittleFS.open(tmp, "w");
    bool ok = f;
    for (size_t at = 0; ok && at < data.size(); at += 4096) {
      size_t n = std::min<size_t>(4096, data.size() - at);
      feedWdt();
      ok = f.write((const uint8_t *)data.data() + at, n) == n;
    }
    if (f) f.close();
    ok = ok && LittleFS.rename(tmp, file(n));
    if (!ok) LittleFS.remove(tmp);
    return ok;
  }
  bool writeStream(const std::string &n, const std::function<bool(const wcue::StateStore::ByteOut &)> &produce) override {
    LittleFS.mkdir(dir);
    String tmp = String(dir) + "/save.tmp";
    File f = LittleFS.open(tmp, "w");
    if (!f) return false;
    bool ok = produce([&](const uint8_t *d, size_t len) { return feedWdt(), f.write(d, len) == len; });
    f.close();
    ok = ok && LittleFS.rename(tmp, file(n));
    if (!ok) LittleFS.remove(tmp);
    return ok;
  }
  bool roomFor(size_t bytes) override { return memBlock() > 2 * bytes + 64000; }
  uint32_t saved(const std::string &n) override {
    File f = LittleFS.open(file(n), "r");
    time_t t = f ? f.getLastWrite() : 0;
    if (f) f.close();
    return t > 1600000000 ? (uint32_t)t : 0;  // before the clock was set: not known
  }
  size_t size(const std::string &n) override {
    File f = LittleFS.open(file(n), "r");
    size_t s = f ? f.size() : 0;
    if (f) f.close();
    return s;
  }
  bool remove(const std::string &n) override { return LittleFS.remove(file(n)); }
  bool rename(const std::string &a, const std::string &b) override {
    return !LittleFS.exists(file(b)) && LittleFS.rename(file(a), file(b));
  }
};
static FsShows shows("/shows"), libFiles("/lib");
// The fixture library on the flash: the S3 (9.9 MB for shows and the
// library); the WT32's 192 kB is too small, it has none (no "lib" cap).
static wcue::FixLib *fixLib;
#ifdef ARDUINO
// setup() and loop() run in the loop task: fixLib->begin()'s move packs with
// the ROM's deflate, which takes ~6.5 kB of stack (8 kB, the default, overflowed)
SET_LOOP_TASK_STACK_SIZE(16 * 1024);
#endif
// the show's fixture types on their way into the library (under protoLock)
static wcue::LibFeed libFeed;
static bool restartSoon = false;
static volatile bool buildProved = false;  // proveBuild (guardTask), GET /api/status
static uint32_t identifyUntil = 0;
static bool clockSet = false;  // an app told the box the time (hello)
static int clockTz = 0;        // minutes east of UTC  // box IDENTIFY: live/identify blinks until then
#ifndef WCUE_OTA_PASSWORD
#define WCUE_OTA_PASSWORD ""
#endif
// A web app file on its way in (POST /api/www): one open file and whole
// sectors. Opened again for every packet, LittleFS copied the last sector
// and looked for a free one each time: 10 s for 100 KB, the lights still for
// up to 0.8 s at a time (2026-12-28).
struct WwwUp {
  bool ok = false;
  File f;
  size_t have = 0;
  uint8_t buf[4096];
  void add(const uint8_t *d, size_t n) {
    while (ok && n) {
      size_t k = std::min(n, sizeof buf - have);
      memcpy(buf + have, d, k);
      have += k, d += k, n -= k;
      if (have == sizeof buf) flush();
    }
  }
  void flush() {
    if (have && f.write(buf, have) != have) ok = false;
    have = 0;
  }
};
static volatile uint32_t frameCount = 0;  // GET /api/status
static volatile uint32_t frameGapMax = 0;  // ms between two frames, the longest since the last /api/status
// GET /api/status: how long a frame (tick + render) and a text command take, us (average of the last ~1 s, the most)
static volatile uint32_t renderAvg = 0, renderMax = 0, cmdAvg = 0, cmdMax = 0;
static char cmdMaxWhat[48] = "";  // the start of the slowest command since the last status
static volatile uint32_t oomCount = 0;    // out of memory, caught (GET /api/status)
static void noteOom() { oomCount++; }
static struct { bool ok = true; uint32_t bytes = 0, ms = 0, at = 0, fails = 0; int step = 0; } lastSave;

static void printBoard() {
  const wcue::Board &b = wcue::board();
  Serial.printf("\nWCUE LED Box %s on %s\n", WCUE_FW_VERSION, b.name);
  Serial.printf("  chip %s rev %d, %d cores, %lu MHz\n", ESP.getChipModel(), ESP.getChipRevision(),
                ESP.getChipCores(), (unsigned long)ESP.getCpuFreqMHz());
  Serial.printf("  flash %lu MB, PSRAM %lu kB, heap %lu kB\n", (unsigned long)(ESP.getFlashChipSize() >> 20),
                (unsigned long)(ESP.getPsramSize() >> 10), (unsigned long)(ESP.getFreeHeap() >> 10));
  Serial.printf("  Ethernet %s\n", eth.chipName());
  for (int i = 0; i < kDmxPorts; i++)
    if (dmxOut[i].ready())
      Serial.printf("  DMX %d: TX GPIO%d, enable %d, RX %d%s\n", i + 1, b.dmx[i].tx, b.dmx[i].en, b.dmx[i].rx,
                    dmxOut[i].rdm() ? " (RDM)" : "");
}

// WCUE LED Nodes on /node (small messages: one frame each)
static void onNodeWs(AsyncWebSocket *, AsyncWebSocketClient *client, AwsEventType type, void *arg, uint8_t *data,
                     size_t len) {
  Lock lock;
  uint32_t now = millis();
  int id = (int)client->id();
  if (type == WS_EVT_CONNECT) {
    if (client->client()) client->client()->setNoDelay(true);
    nodeClients.add(client);
    hub->opened(id, now);
  } else if (type == WS_EVT_DISCONNECT) {
    if (nodeClients.remove(id)) hub->closed(id);  // else loop() saw it gone
  } else if (type == WS_EVT_DATA) {
    AwsFrameInfo *info = (AwsFrameInfo *)arg;
    if (!info->final || info->index != 0 || info->len != len) return;
    if (info->opcode == WS_TEXT) hub->onText(id, (const char *)data, len, now);
    else if (info->opcode == WS_BINARY) hub->onBinary(id, data, len);
  }
}

// A `lib` command (the fixture library, fixlib.h) in one frame: run here
// without the lock, which it takes only to check the client and to send
// the reply. Reading a maker's file from the flash takes up to ~0.3 s, and
// the frame must not wait for it; only this task (async_tcp: here and
// POST /api/lib) uses the library. True when it was one.
// a frame bigger than one TCP segment (a fixture type with many modes, a
// ledmap, a library add) arrives in pieces: onWs collects them (up to
// 64 kB), libRequest its own (async_tcp only: no lock). A client's pieces go
// when it goes.
static std::map<int, std::string> wsParts, libParts;

// {"t":"lib" (or another [type]) at the start, spaces allowed (the apps send "t" first)
static bool isCommand(const uint8_t *data, size_t len, const char *type) {
  size_t at = 0;
  for (const char *want : {"{", "\"t\"", ":", type}) {
    while (at < len && std::isspace(data[at])) at++;
    size_t n = std::strlen(want);
    if (len - at < n || std::memcmp(data + at, want, n) != 0) return false;
    at += n;
  }
  return true;
}
static bool isLibCommand(const uint8_t *data, size_t len) { return isCommand(data, len, "\"lib\""); }

static bool libRequest(AsyncWebSocketClient *client, AwsEventType type, void *arg, uint8_t *data, size_t len) {
  if (!fixLib) return false;
  int id = (int)client->id();
  if (type == WS_EVT_DISCONNECT) libParts.erase(id);
  if (type != WS_EVT_DATA) return false;
  AwsFrameInfo *info = (AwsFrameInfo *)arg;
  if (!info->final || info->num != 0) return false;
  std::string whole;
  if (info->index != 0 || info->len != len) {  // in pieces
    if (info->index == 0) {
      libParts.erase(id);
      if (info->opcode != WS_TEXT || !isLibCommand(data, len)) return false;
      if (info->len > 65536 || memBlock() < info->len + 8000 || memFree() < 3 * info->len + 32000) {
        Lock lock;
        client->text("{\"t\":\"err\",\"code\":\"full\",\"msg\":\"message too big\"}");
        return true;
      }
      libParts[id].reserve(info->len);
    }
    auto it = libParts.find(id);
    if (it == libParts.end()) return false;  // not a lib command (onWs's)
    if (it->second.size() != info->index) {
      libParts.erase(it);
      return true;
    }
    it->second.append((const char *)data, len);
    if (it->second.size() < info->len) return true;
    whole.swap(it->second);
    libParts.erase(it);
    data = (uint8_t *)&whole[0];
    len = whole.size();
  } else if (info->opcode != WS_TEXT || !isLibCommand(data, len)) {
    return false;
  }
  JsonDocument c;
  if (deserializeJson(c, (const char *)data, len)) return false;  // the protocol answers it
  std::string err;
  {
    Lock lock;
    err = proto->libAllowed(id, c.as<JsonVariantConst>(), millis());
  }
  wcue::LibReply r;
  if (err.empty()) {
    try {
      err = fixLib->command(c.as<JsonVariantConst>(), r);
    } catch (const std::bad_alloc &) {
      noteOom();
      err = "full";
    }
  }
  Lock lock;
  proto->libReply(id, c["id"], err, r);
  return true;
}

// A `show` command (the show files): run here without the lock, taken only
// for each look at the state. Saving a show of 115 kB under it held every
// frame for more than 5 s: flash_pace's pauses are for the frame, which waited
// for this lock, so they only made it longer (2026-12-28). Only this
// task (async_tcp: here and the /api handlers) uses /shows. True when it was one.
static bool showRequest(AsyncWebSocketClient *client, AwsEventType type, void *arg, uint8_t *data, size_t len) {
  if (type != WS_EVT_DATA) return false;
  AwsFrameInfo *info = (AwsFrameInfo *)arg;
  if (!info->final || info->num != 0 || info->index != 0 || info->len != len || info->opcode != WS_TEXT ||
      !isCommand(data, len, "\"show\""))
    return false;
  JsonDocument c;
  if (deserializeJson(c, (const char *)data, len)) return false;  // the protocol answers it
  int id = (int)client->id();
  std::string err;
  {
    Lock lock;
    err = proto->showAllowed(id, c.as<JsonVariantConst>(), millis());
  }
  if (err.empty()) {
    try {
      err = wcue::showCommand(*proto, shows, c.as<JsonVariantConst>(), [](const std::function<void()> &f) {
        Lock lock;
        f();
      });
    } catch (const std::bad_alloc &) {
      noteOom();
      err = "full";
    }
  }
  Lock lock;
  proto->showReply(id, c["id"], err);
  return true;
}

// The fixture types the show got since the last time (an app's IMPORT GDTF
// or PERSONALITY, a Classic import, a show opened or restored) go into the
// library, here without the lock like libRequest (async_tcp, after an
// event or an /api handler); every app is told when that changed it.
static void libCatchUp() {
  if (!fixLib) return;
  std::string types;
  {
    Lock lock;
    if (!libFeed.take(types)) return;
  }
  wcue::LibReply r;
  try {
    JsonDocument d(wcue::showAllocator());
    if (deserializeJson(d, types)) return;
    fixLib->add(d.as<JsonVariantConst>(), r);
  } catch (const std::bad_alloc &) {
    noteOom();
    return;
  }
  if (r.changed.empty()) return;
  Lock lock;
  proto->libChanged(r.rev, r.changed);
}

// RDM transactions on [univ]'s line for up to ~12 ms (each a few ms, under the lock).
static void rdmSteps(int univ) {
  uint32_t t0 = micros();
  while (micros() - t0 < 12000) {
    Lock lock;
    if (!rdmCtl->step(univ)) break;
  }
}

// Every app hears what changed in the RDM list.
static void rdmTell() {
  Lock lock;
  if (!rdmCtl->takeChanged(millis())) return;
  JsonDocument d;
  rdmCtl->json(d);
  std::string body;
  serializeJson(d, body);
  proto->rdmChanged(body);
}

static void onWs(AsyncWebSocket *, AsyncWebSocketClient *client, AwsEventType type, void *arg, uint8_t *data,
                 size_t len) {
  if (libRequest(client, type, arg, data, len) || showRequest(client, type, arg, data, len)) return;
  Lock lock;
  uint32_t now = millis();
  int id = (int)client->id();
  if (type == WS_EVT_CONNECT) {
    // small messages go out at once: with Nagle each change waited ~50 ms for
    // the ACK of the one before (a fader drag over 9 fixtures lagged 1 s)
    if (client->client()) client->client()->setNoDelay(true);
    wsClients.add(client);
    proto->opened(id, now);
  } else if (type == WS_EVT_DISCONNECT) {
    if (wsClients.remove(id)) proto->closed(id);  // else loop() saw it gone
    wsParts.erase(id);  // a frame it was in the middle of
  } else if (type == WS_EVT_DATA) {
    AwsFrameInfo *info = (AwsFrameInfo *)arg;
    std::map<int, std::string> &parts = wsParts;
    const uint8_t *msg = data;
    size_t n = len;
    if (info->index != 0 || info->len != len) {
      if (info->index == 0) {
        // room for it, and for reading it (about 2 x): else the client hears `full`
        bool fits = info->len <= 65536 && memBlock() > info->len + 8000 &&
                    memFree() > 3 * info->len + 32000;
        parts.erase(id);
        if (!fits) {
          client->text("{\"t\":\"err\",\"code\":\"full\",\"msg\":\"message too big\"}");
          return;
        }
        parts[id].reserve(info->len);
      }
      auto it = parts.find(id);
      if (it == parts.end()) return;  // refused at its start
      std::string &b = it->second;
      if (b.size() != info->index) {
        parts.erase(id);
        return;
      }
      b.append((const char *)data, len);
      if (b.size() < info->len) return;
      msg = (const uint8_t *)b.data();
      n = b.size();
    }
    if (info->final && info->num == 0) {
      // out of memory in the middle of a command: the client hears `full`
      // (the command may be half done; the box keeps running)
      try {
        if (info->opcode == WS_TEXT) {
          uint32_t t0 = micros();
          proto->onText(id, (const char *)msg, n, now);
          uint32_t us = micros() - t0;
          cmdAvg = (cmdAvg * 7 + us) / 8;
          if (us > cmdMax) {
            cmdMax = us;
            size_t k = n < sizeof(cmdMaxWhat) - 1 ? n : sizeof(cmdMaxWhat) - 1;
            memcpy(cmdMaxWhat, msg, k);
            for (size_t i = 0; i < k; i++)  // plain text only: it goes into /api/status's JSON
              if (cmdMaxWhat[i] < ' ' || cmdMaxWhat[i] > '~') cmdMaxWhat[i] = '?';
            cmdMaxWhat[k] = 0;
          }
        } else if (info->opcode == WS_BINARY) proto->onBinary(id, msg, n, now);
      } catch (const std::bad_alloc &) {
        noteOom();
        client->text("{\"t\":\"err\",\"code\":\"full\"}");
      }
    }
    if (msg != data) parts.erase(id);
  }
}

// --- the show file ---------------------------------------------------------------

#ifdef WCUE_MIC_SD
// --- the mic (R70): an I2S MEMS mic (INMP441 / ICS-43434) or a line-in ADC
#include <ESP_I2S.h>
#include <esp_heap_caps.h>

#ifndef WCUE_BOX_MODEL  // platformio.ini: what this hardware is called, the box's name until it gets another
#define WCUE_BOX_MODEL "WCUE LED Box"
#endif
static I2SClass mic;
static wcue::AudioProcessor *audioProc;

static void audioTask(void *) {
  static int32_t buf[512];
  for (;;) {
    size_t got = mic.readBytes((char *)buf, sizeof buf);
    int n = (int)(got / 4);
    if (n <= 0) {
      vTaskDelay(10);
      continue;
    }
    for (int i = 0; i < n; i++) buf[i] >>= 8;  // 24-bit samples in 32-bit slots
    uint32_t now = millis();
    bool toNodes;
    wcue::AudioFrame f;
    {
      Lock lock;
      if (wcue::audioOff(*proto)) {  // Source OFF: no sound, the MIC dot off
        if (proto->state().get("live/mic") == true) {
          JsonDocument d;
          d.set(false);
          proto->change("live/mic", d.as<JsonVariantConst>());
        }
        continue;
      }
      wcue::audioSettingsFrom(*proto, audioProc->settings);
      f = audioProc->process(buf, n, now);
      try {
        toNodes = wcue::feedAudio(*proto, *engine, f, now, audioProc->agcGain());
      } catch (const std::bad_alloc &) {
        noteOom();
        toNodes = false;
      }
    }
    if (toNodes && eth.up()) {
      uint8_t pkt[wcue::kAudioPacketSize];
      wcue::audioPacket(f, pkt);
      udp.broadcastTo(pkt, sizeof pkt, wcue::kAudioPort);
    }
  }
}

// The I2S driver first thing at boot, while internal RAM is untouched: its
// DMA interrupt refuses a context in PSRAM, and later in the boot (show
// loaded, the engine running) it did not start on the S3.
static bool micI2s = false;
static void beginMicI2s() {
  mic.setPins(WCUE_MIC_SCK, WCUE_MIC_WS, -1, WCUE_MIC_SD);
#if CONFIG_SPIRAM_USE_MALLOC
  // with PSRAM (the S3) the I2S driver's objects must be in internal RAM: its
  // DMA interrupt refuses a context in PSRAM ("user context not in internal RAM")
  heap_caps_malloc_extmem_enable(SIZE_MAX);
#ifdef BOARD_HAS_PSRAM
  extern bool psramNew;  // psram_new.cpp: C++ new in internal RAM meanwhile
  psramNew = false;
#endif
#endif
  // the driver asks for "default" memory, which ESP-IDF serves from PSRAM
  // first: all of PSRAM is held for the moment, so it gets internal RAM
  std::vector<void *> held;
#if CONFIG_SPIRAM_USE_MALLOC
  for (size_t b; (b = heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM)) >= 16 && held.size() < 64;) {
    void *p = heap_caps_malloc(b, MALLOC_CAP_SPIRAM);
    if (!p) break;
    held.push_back(p);
  }
#endif
  bool ok = mic.begin(I2S_MODE_STD, 22050, I2S_DATA_BIT_WIDTH_32BIT, I2S_SLOT_MODE_MONO, I2S_STD_SLOT_LEFT);
  for (void *p : held) heap_caps_free(p);
#if CONFIG_SPIRAM_USE_MALLOC
  heap_caps_malloc_extmem_enable(CONFIG_SPIRAM_MALLOC_ALWAYSINTERNAL);
#ifdef BOARD_HAS_PSRAM
  psramNew = true;
#endif
#endif
  micI2s = ok;
}

static void startMic() {
  if (!micI2s) {
    Serial.println("mic: I2S did not start");
    return;
  }
  audioProc = new wcue::AudioProcessor(22050);
  xTaskCreatePinnedToCore(audioTask, "audio", 8192, nullptr, 2, nullptr, 0);
  Serial.printf("mic on I2S: SCK %d, WS %d, SD %d\n", WCUE_MIC_SCK, WCUE_MIC_WS, WCUE_MIC_SD);
}
#endif 
static void loadShow() {
  if (!LittleFS.begin(true)) {
    Serial.println("LittleFS: no file system, the show is not saved");
    return;
  }
  // left over from a download or a save that was cut off
  for (const char *t : {"/show.tmp", "/backup0.tmp", "/backup1.tmp", "/backup2.tmp", "/backup3.tmp", "/shows/save.tmp", "/lib/save.tmp"})
    LittleFS.remove(t);
  File f = LittleFS.open("/show.json", "r");
  if (!f) return;
  JsonDocument d(wcue::showAllocator());  // big: PSRAM where there is
  DeserializationError e = deserializeJson(d, f);
  f.close();
  if (e) {
    Serial.printf("saved show NOT readable: %s\n", e.c_str());
    return;
  }
  proto->state().loadShow(d.as<JsonVariantConst>());
  Serial.printf("saved show loaded: %s\n", proto->state().doc()["show"]["name"].as<const char *>());
}

// 2 s after the last change (an import is many changes at once).
// [now] 0: at once (before a restart)
static void saveWhenQuiet(uint32_t now) {
  static uint32_t seenRev = 0, changedAt = 0, savedEdits = 0;
  Lock lock;  // written straight from the state into the file (no copy)
  wcue::StateStore &st = proto->state();
  if (st.edits() == savedEdits) return;  // (not the dirty flag: SAVE to a show file clears that)
  if (now && st.edits() != seenRev) {
    seenRev = st.edits();
    changedAt = now;
    return;
  }
  if (now && (int32_t)(now - changedAt) < 2000) return;
  uint32_t t0 = millis();
  FlashUrgent urgent;
  File f = LittleFS.open("/show.tmp", "w");
  size_t bytes = 0;
  int step = f ? 1 : 0;
  bool ok = f && st.writeShow([&](const uint8_t *d, size_t n) { return feedWdt(), bytes += n, f.write(d, n) == n; });
  if (ok) step = 2;
  if (f) f.close();
  ok = ok && LittleFS.rename("/show.tmp", "/show.json");
  if (ok) step = 3;
  lastSave.ok = ok;
  lastSave.bytes = bytes;
  lastSave.ms = millis() - t0;
  lastSave.at = millis() / 1000;
  lastSave.step = step;  // 0 no file, 1 write failed, 2 rename failed, 3 saved
  if (!ok) lastSave.fails++;
  if (ok) savedEdits = st.edits();
  else seenRev = 0;  // tried again later
  Serial.printf("show %s (%u bytes)\n", ok ? "saved" : "NOT saved", (unsigned)bytes);
}

// R82: what plays, the faders and blackout survive a restart (/live.json).
// Written 2 s after the last GO / RELEASE / fader / blackout, not when cues
// follow by themselves (a chase would write the flash every step).
static uint32_t liveSaved = 0;

// After a power-on the playbacks that are "On at start" play instead, when the
// show has them. Not after any other restart (an update, a crash, the restart
// command): those may come during a show, which goes on as it was.
static void loadLive() {
  JsonDocument d;
  File f = LittleFS.open("/live.json", "r");
  if (f && deserializeJson(d, f)) d.clear();  // not readable: as none
  if (f) f.close();
  wcue::Engine::Resume r;
  for (JsonArrayConst c : d["cues"].as<JsonArrayConst>()) r.cues.push_back({c[0] | 0, c[1] | 0});
  for (JsonPairConst kv : d["faders"].as<JsonObjectConst>()) r.faders[std::atoi(kv.key().c_str())] = kv.value() | 0;
  for (JsonPairConst kv : d["knobs"].as<JsonObjectConst>()) r.knobs[std::atoi(kv.key().c_str())] = kv.value() | 32768;
  r.blackout = d["blackout"] | false;
  const esp_reset_reason_t why = esp_reset_reason();
  Lock lock;
  if (why == ESP_RST_POWERON || why == ESP_RST_BROWNOUT) r = engine->startLook(r);
  engine->resume(r, millis());
  // one less: written soon, so that a restart after an update a minute later
  // finds what plays now, not what played before the power went off
  liveSaved = engine->liveEdits() - 1;
  Serial.printf("live resumed: %u playbacks\n", (unsigned)r.cues.size());
}

// [now] 0: at once (before a restart)
static void saveLiveWhenQuiet(uint32_t now) {
  static uint32_t seen = 0, changedAt = 0;
  wcue::Engine::Resume r;
  uint32_t edits;
  {
    Lock lock;
    edits = engine->liveEdits();
    if (edits == liveSaved) return;
    if (now && edits != seen) {
      seen = edits;
      changedAt = now;
      return;
    }
    if (now && (int32_t)(now - changedAt) < 2000) return;
    r = engine->resumeState();
  }
  JsonDocument d;
  JsonArray cues = d["cues"].to<JsonArray>();
  for (auto &c : r.cues) {
    JsonArray a = cues.add<JsonArray>();
    a.add(c.first);
    a.add(c.second);
  }
  for (auto &kv : r.faders) d["faders"][std::to_string(kv.first)] = kv.second;
  for (auto &kv : r.knobs) d["knobs"][std::to_string(kv.first)] = kv.second;
  d["blackout"] = r.blackout;
  FlashUrgent urgent;
  File f = LittleFS.open("/live.tmp", "w");
  bool ok = f && serializeJson(d, f) > 0;
  if (f) f.close();
  ok = ok && LittleFS.rename("/live.tmp", "/live.json");
  if (ok) liveSaved = edits;
  else seen = 0;  // tried again later
}

// Removes a folder and everything in it (LittleFS only removes empty ones).
// The web server's content types (HAVE_EXTERN_GET_Content_Type_FUNCTION in
// platformio.ini): its own table and .wasm, which it lacks. A browser
// compiles WebAssembly only as application/wasm: as text/plain the app from
// the box stayed a white page. Through serveStatic (not a route of its own),
// so CanvasKit's 2.9 MB comes again as a 304 when it has not changed.
const char *getContentType(const String &path) {
  static const struct {
    const char *ext, *type;
  } kTypes[] = {{".html", "text/html"},          {".htm", "text/html"},          {".css", "text/css"},
                {".json", "application/json"},   {".js", "application/javascript"},
                {".wasm", "application/wasm"},   {".png", "image/png"},          {".gif", "image/gif"},
                {".jpg", "image/jpeg"},          {".ico", "image/x-icon"},       {".svg", "image/svg+xml"},
                {".eot", "font/eot"},            {".woff", "font/woff"},         {".woff2", "font/woff2"},
                {".ttf", "font/ttf"},            {".otf", "font/otf"},           {".xml", "text/xml"},
                {".pdf", "application/pdf"},     {".zip", "application/zip"},    {".gz", "application/x-gzip"}};
  for (auto &t : kTypes)
    if (path.endsWith(t.ext)) return t.type;
  return "text/plain";
}

static void removeTree(const String &dir) {
  File d = LittleFS.open(dir);
  if (!d || !d.isDirectory()) return;
  std::vector<String> files, dirs;
  for (File f = d.openNextFile(); f; f = d.openNextFile()) (f.isDirectory() ? dirs : files).push_back(f.path());
  d.close();
  for (auto &f : files) LittleFS.remove(f);
  for (auto &s : dirs) removeTree(s);
  LittleFS.rmdir(dir);
}

// async_tcp, after a new client or a message: the web server deletes the
// clients whose connection is gone (one per call), here and not in loop()
// (WsClients), and without Lock (each delete raises WS_EVT_DISCONNECT: Lock)
static void cleanupGone(AsyncWebSocket *s, AwsEventType type) {
  if (type != WS_EVT_CONNECT && type != WS_EVT_DATA) return;
  // (the web server's default closes the oldest client past 8: a 9th node
  // kicked the 1st, which came back and kicked the next; apps are capped by
  // the protocol, and lwIP's 16 TCP connections cap everything)
  for (int i = 0; i < 4; i++) s->cleanupClients(64);
}

// LittleFS's free space: usedBytes() walks every block of the flash
static uint32_t fsFree = 0;
static uint32_t fsFreeNow() {
  return LittleFS.totalBytes() ? (uint32_t)(LittleFS.totalBytes() - LittleFS.usedBytes()) : 0;
}

// R118: the HTTP writes (a show, a backup, the library, a firmware update,
// the web app) need the box's PIN when it has one, in the X-WCUE-PIN header
// (X-DLED-PIN until 2.1.6) as the app sends it (the WebSocket's pin command for the rest).
static bool httpPinOk(AsyncWebServerRequest *req) {
  const char *h = req->hasHeader("X-WCUE-PIN") ? "X-WCUE-PIN" : "X-DLED-PIN";
  std::string p = req->hasHeader(h) ? req->header(h).c_str() : "";
  Lock lock;
  return proto->pinOk(p, millis());
}
static void sendPinErr(AsyncWebServerRequest *req) {
  req->send(403, "application/json", "{\"t\":\"err\",\"code\":\"pin\"}");
}

// An upload's body (PUT /api/show, PUT /api/backup, POST /api/lib), in
// pieces, into a string in req->_tempObject; too big: left empty, the parse
// fails. The web server frees _tempObject with free(), without the
// destructor: the string's memory (up to 1 MB) leaked when an upload was cut
// off, so the string is deleted when the connection goes (the handler
// deletes it when the upload is done).
static void collectBody(AsyncWebServerRequest *req, uint8_t *data, size_t len, size_t index, size_t total, size_t max) {
  if (index == 0) {
    req->_tempObject = new (std::nothrow) std::string();
    req->onDisconnect([req] {
      delete (std::string *)req->_tempObject;
      req->_tempObject = nullptr;
    });
  }
  auto *b = (std::string *)req->_tempObject;
  if (!b || total > max || (index != 0 && b->size() != index)) return;
  try {
    b->append((const char *)data, len);
  } catch (const std::bad_alloc &) {  // no room: the parse fails, the box goes on
    noteOom();
    std::string().swap(*b);
  }
}

static void setupServer() {
  ws.onEvent([](AsyncWebSocket *s, AsyncWebSocketClient *c, AwsEventType t, void *a, uint8_t *d, size_t n) {
    onWs(s, c, t, a, d, n);
    cleanupGone(s, t);
    libCatchUp();
  });
  server.addHandler(&ws);
  nodeWs.onEvent([](AsyncWebSocket *s, AsyncWebSocketClient *c, AwsEventType t, void *a, uint8_t *d, size_t n) {
    onNodeWs(s, c, t, a, d, n);
    cleanupGone(s, t);
  });
  server.addHandler(&nodeWs);
  // the app may be served from elsewhere while developing
  DefaultHeaders::Instance().addHeader("Access-Control-Allow-Origin", "*");
  DefaultHeaders::Instance().addHeader("Access-Control-Allow-Methods", "GET, PUT, POST");
  DefaultHeaders::Instance().addHeader("Access-Control-Allow-Headers", "Content-Type, X-WCUE-PIN, X-DLED-PIN");
  // R119: backup / restore of the box settings, the show and the show files
  // GET /api/status: how the box is doing (for tests over the network)
  // the hang guard's question (guardTask): the web server answers
  server.on("/api/alive", HTTP_GET, [](AsyncWebServerRequest *req) { req->send(200, "text/plain", "ok"); });
  // the last crash's core dump (ELF, every task's stack), for
  // esp-coredump info_corefile against this build's firmware.elf
  server.on("/api/coredump", HTTP_GET, [](AsyncWebServerRequest *req) {
    size_t addr = 0, size = 0;
    const esp_partition_t *p =
        esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_COREDUMP, nullptr);
    if (!p || esp_core_dump_image_get(&addr, &size) != ESP_OK || !size) return req->send(404, "text/plain", "no core dump");
    size_t off = addr - p->address;
    AsyncWebServerResponse *r = req->beginResponse(
        "application/octet-stream", size, [p, off, size](uint8_t *buf, size_t max, size_t index) -> size_t {
          size_t n = std::min(max, size - index);
          return esp_partition_read(p, off + index, buf, n) == ESP_OK ? n : 0;
        });
    req->send(r);
  });
  server.on("/api/status", HTTP_GET, [](AsyncWebServerRequest *req) {
    JsonDocument d;
    d["fw"] = WCUE_FW_VERSION;
    d["board"] = wcue::board().name;
    d["build"] = __DATE__ " " __TIME__;
    d["uptime"] = millis() / 1000;
    d["frames"] = frameCount;
    d["frameGapMs"] = frameGapMax;  // over ~2 x 25: the lights stood still that long
    frameGapMax = 0;
    d["renderUs"] = renderAvg;
    d["renderMaxUs"] = renderMax;
    d["cmdUs"] = cmdAvg;
    d["cmdMaxUs"] = cmdMax;
    d["cmdMaxWhat"] = cmdMaxWhat;
    renderMax = cmdMax = 0;
    cmdMaxWhat[0] = 0;
    d["heap"] = ESP.getFreeHeap();
    d["heapMin"] = ESP.getMinFreeHeap();
    d["heapBlock"] = ESP.getMaxAllocHeap();
    d["psram"] = ESP.getFreePsram();
    // free flash: only with ?fs=1 and the PIN (it walks the flash: 3.3 s on
    // the S3 with the library, 2026-11-30, and the lights wait meanwhile);
    // else the last one read, 0 when none was
    if (req->hasParam("fs") && httpPinOk(req)) fsFree = fsFreeNow();
    d["fs"] = fsFree;
    {
      Lock lock;
      d["clients"] = proto->clients();
    }
#ifdef WCUE_MIC_SD
    d["mic"] = audioProc != nullptr;
    if (audioProc) {  // the mic before squelch / AGC, and what comes out
      d["micIn"] = (int)(audioProc->frame().input * 1000);
      d["micLevel"] = (int)(audioProc->frame().level * 1000);
      d["micPeakHz"] = (int)audioProc->frame().majorPeakHz;
    }
#endif
    d["reset"] = (int)esp_reset_reason();
    d["oom"] = oomCount;
    if (fixLib) {  // the fixture library on the flash
      JsonObject l = d["lib"].to<JsonObject>();
      l["makers"] = fixLib->makers();
      l["types"] = fixLib->types();
      l["rev"] = fixLib->rev();
    }
    JsonObject sv = d["save"].to<JsonObject>();  // the box's own copy of the show (/show.json)
    sv["ok"] = lastSave.ok;
    sv["bytes"] = lastSave.bytes;
    sv["ms"] = lastSave.ms;
    sv["at"] = lastSave.at;
    sv["step"] = lastSave.step;
    sv["fails"] = lastSave.fails;  // 1 power on, 3 software, 4 panic, 5-7 watchdogs
    // the last crash (core dump in flash): task, PC and backtrace, for
    // addr2line against firmware.elf; GET /api/status?clear=1 forgets it
    static esp_core_dump_summary_t sum;
    if (esp_core_dump_image_check() == ESP_OK && esp_core_dump_get_summary(&sum) == ESP_OK) {
      JsonObject c = d["crash"].to<JsonObject>();
      c["task"] = std::string(sum.exc_task);
      c["pc"] = sum.exc_pc;
      JsonArray bt = c["bt"].to<JsonArray>();
      for (uint32_t i = 0; i < sum.exc_bt_info.depth && i < 16; i++) bt.add(sum.exc_bt_info.bt[i]);
      c["cause"] = sum.ex_info.exc_cause;
      c["vaddr"] = sum.ex_info.exc_vaddr;
      if (req->hasParam("clear")) esp_core_dump_image_erase();
    }
    {
      JsonObject e = d["eth"].to<JsonObject>();
      e["up"] = eth.up();
      e["drops"] = eth.drops();
      JsonObject g = d["guard"].to<JsonObject>();  // the hang guard's last probes: step (0 ok), ms
      g["http"] = guardHttp.step;
      g["httpMs"] = guardHttp.ms;
      g["udp"] = guardUdp.step;
      g["udpMs"] = guardUdp.ms;
      tcpJson(g, tcpCounts());
    }
    {  // the updates: which slot runs, whether this build has proved itself
      JsonObject u = d["update"].to<JsonObject>();
      u["slot"] = std::string(esp_ota_get_running_partition()->label);
      u["proved"] = buildProved;
      updater::status(u);
    }
    if (hangNote.magic == kHangMagic) {  // the hang guard restarted the box
      JsonObject k = d["hang"].to<JsonObject>();
      const HangNote &n = hangNote;
      k["http"] = n.http.step;
      k["httpErr"] = n.http.err;
      k["httpMs"] = n.http.ms;
      k["httpBad"] = n.httpBad;
      k["udp"] = n.udp.step;
      k["udpErr"] = n.udp.err;
      k["udpMs"] = n.udp.ms;
      k["udpBad"] = n.udpBad;
      k["uptime"] = n.uptime;
      k["frames"] = n.frames;
      k["framesBefore"] = n.framesBefore;  // 15 s before: the loop ran meanwhile when they differ
      k["heap"] = n.heap;
      k["heapBlock"] = n.heapBlock;
      k["ethUp"] = n.ethUp;
      k["ethDrops"] = n.ethDrops;
      tcpJson(k, n.tcp);
      if (req->hasParam("clear")) hangNote.magic = 0;
    }
    if (lockStuck.magic == kLockStuckMagic) {  // a hang on the lock before the last restart
      JsonObject k = d["stuck"].to<JsonObject>();
      k["waiter"] = lockStuck.waiter;
      k["waiterLine"] = lockStuck.waiterLine;
      k["holder"] = lockStuck.holder;
      k["holderLine"] = lockStuck.holderLine;
      k["heldMs"] = lockStuck.heldMs;
      if (req->hasParam("clear")) lockStuck.magic = 0;
    }
    std::string out;
    serializeJson(d, out);
    req->send(200, "application/json", out.c_str());
  });
  // the backup is written into a file piece by piece (the show from the
  // state, the show files as they are) and sent from there: no copy of it
  // in memory (the same JSON as wcue::backupJson)
  server.on("/api/backup", HTTP_GET, [](AsyncWebServerRequest *req) {
    // a file of its own each time: an earlier download may still be reading
    // the last one (an aborted one keeps it open for a while)
    static uint32_t n = 0;
    char name[24], old[24];
    n++;
    snprintf(name, sizeof name, "/backup%lu.tmp", (unsigned long)(n % 4));
    snprintf(old, sizeof old, "/backup%lu.tmp", (unsigned long)((n + 2) % 4));
    LittleFS.remove(old);
    bool ok;
    {
      File f = LittleFS.open(name, "w");
      // a big show takes seconds on the flash: this runs in the web server's
      // task, which the watchdog guards too (15 s), so it is fed while writing
      auto write = [&](const uint8_t *d, size_t n) {
        feedWdt();
        return f.write(d, n) == n;
      };
      auto put = [&](const char *t) { return write((const uint8_t *)t, strlen(t)); };
      ok = f && put("{\"wcueBackup\":1,\"dledBackup\":1,\"box\":");
      std::string copy;  // the show, copied in RAM while locked when there is room (PSRAM)
      bool copied = false;
      {  // the lock only while the state is read (the loop waits for it; its watchdog bites after 15 s)
        Lock lock;
        if (ok) {
          JsonDocument b;
          wcue::boxSettingsJson(*proto, b);
          b.remove("pin");  // a backup file may travel: no PIN in it
          ok = serializeJson(b, f) > 0 && put(",\"show\":");
        }
        if (ok && memBlock() > 2 * proto->stateBytes() + 64000) {
          try {
            copy.reserve(proto->stateBytes() + 1024);
            proto->state().writeShow([&](const uint8_t *d, size_t n) { return copy.append((const char *)d, n), true; });
            copied = true;
          } catch (const std::bad_alloc &) {
            copy.clear();
            copy.shrink_to_fit();
          }
        }
        if (ok && !copied) ok = proto->state().writeShow(write);
      }
      for (size_t at = 0; ok && copied && at < copy.size(); at += 4096)
        ok = write((const uint8_t *)copy.data() + at, std::min<size_t>(4096, copy.size() - at));
      copy.clear();
      copy.shrink_to_fit();
      ok = ok && put(",\"shows\":{");
      bool first = true;
      for (const std::string &n : shows.list()) {
        File in = LittleFS.open(shows.file(n), "r");
        if (!ok || !in || !in.size()) continue;
        JsonDocument name;
        name.set(n);
        ok = put(first ? "" : ",") && serializeJson(name, f) > 0 && put(":");
        first = false;
        uint8_t buf[512];
        for (int got; ok && (got = in.read(buf, sizeof buf)) > 0;) ok = write(buf, got);
        in.close();
      }
      ok = ok && put("}}");
      if (f) f.close();
    }
    if (ok) req->send(LittleFS, name, "application/json");
    else req->send(500, "application/json", "{\"t\":\"err\",\"code\":\"full\"}");
  });
  server.on(
      "/api/backup", HTTP_PUT,
      [](AsyncWebServerRequest *req) {
        std::string *body = (std::string *)req->_tempObject;
        JsonDocument d(wcue::showAllocator());  // big: PSRAM where there is
        std::string err = "value";
        if (!httpPinOk(req)) {
          err = "pin";
        } else if (body && !deserializeJson(d, *body)) {
          Lock lock;
          err = wcue::restoreBackup(*proto, shows, d.as<JsonVariantConst>());
        }
        if (err == "pin") sendPinErr(req);
        else req->send(err.empty() ? 200 : 400, "application/json", err.empty() ? "{\"t\":\"ok\"}" : "{\"t\":\"err\"}");
        delete body;
        req->_tempObject = nullptr;
        libCatchUp();
      },
      nullptr,
      [](AsyncWebServerRequest *req, uint8_t *data, size_t len, size_t index, size_t total) {
        collectBody(req, data, len, index, total, 1024 * 1024);
      });
  server.on("/api/show", HTTP_GET, [](AsyncWebServerRequest *req) {
    std::string out;
    {
      Lock lock;
      proto->state().writeShow([&](const uint8_t *d, size_t n) { return out.append((const char *)d, n), true; });
    }
    req->send(200, "application/json", out.c_str());
  });
  // POST /api/lib: fixture types into the library ({"types":{"<id>":type}},
  // e.g. one maker of the converted library at a time); the reply as the
  // `lib` command's add, and every app is told (libChanged)
  server.on(
      "/api/lib", HTTP_POST,
      [](AsyncWebServerRequest *req) {
        std::string *body = (std::string *)req->_tempObject;
        JsonDocument d(wcue::showAllocator());
        wcue::LibReply r;
        std::string err = "busy";
        if (!fixLib) {
        } else if (!httpPinOk(req)) {
          err = "pin";
        } else if (!body || deserializeJson(d, *body)) {
          err = "value";
        } else {  // without the lock (only this task uses the library: see libRequest)
          try {
            err = fixLib->add(d["types"], r);
          } catch (const std::bad_alloc &) {
            noteOom();
            err = "full";
          }
          if (err.empty() && !r.changed.empty()) {
            Lock lock;
            proto->libChanged(r.rev, r.changed);
          }
        }
        std::string s = err.empty() ? "{\"t\":\"ok\"," + r.body.substr(1) : "{\"t\":\"err\",\"code\":\"" + err + "\"}";
        req->send(err.empty() ? 200 : 400, "application/json", s.c_str());
        delete body;
        req->_tempObject = nullptr;
      },
      nullptr,
      [](AsyncWebServerRequest *req, uint8_t *data, size_t len, size_t index, size_t total) {
        collectBody(req, data, len, index, total, 1024 * 1024);
      });
  // DELETE /api/lib: the library emptied (the apps bring theirs again when
  // they connect); every app is told
  server.on("/api/lib", HTTP_DELETE, [](AsyncWebServerRequest *req) {
    wcue::LibReply r;
    std::string err = !fixLib ? "busy" : !httpPinOk(req) ? "pin" : fixLib->clear(r);
    if (err.empty() && !r.changed.empty()) {
      Lock lock;
      proto->libChanged(r.rev, r.changed);
    }
    std::string s = err.empty() ? "{\"t\":\"ok\"," + r.body.substr(1) : "{\"t\":\"err\",\"code\":\"" + err + "\"}";
    req->send(err.empty() ? 200 : 400, "application/json", s.c_str());
  });
  // PUT /api/show: the whole show as JSON (the body arrives in pieces)
  server.on(
      "/api/show", HTTP_PUT,
      [](AsyncWebServerRequest *req) {
        std::string *body = (std::string *)req->_tempObject;
        JsonDocument d(wcue::showAllocator());  // big: PSRAM where there is
        if (!httpPinOk(req)) {
          sendPinErr(req);
        } else if (!body || deserializeJson(d, *body)) {
          req->send(400, "application/json", "{\"t\":\"err\",\"code\":\"value\",\"field\":\"json\"}");
        } else {
          Lock lock;
          proto->state().loadShow(d.as<JsonVariantConst>());
          proto->state().markEdited();  // save it
          proto->resync();
          req->send(200, "application/json", "{\"t\":\"ok\"}");
        }
        delete body;
        req->_tempObject = nullptr;
        libCatchUp();
      },
      nullptr,
      [](AsyncWebServerRequest *req, uint8_t *data, size_t len, size_t index, size_t total) {
        collectBody(req, data, len, index, total, 512 * 1024);
      });
  // firmware update from the page (OPTIONS > BOX & NODES > UPDATE, R6):
  // a multipart upload of firmware.bin; the box restarts when it is in
  server.on(
      "/update", HTTP_POST,
      [](AsyncWebServerRequest *req) {
        if (!req->_tempObject || !*(bool *)req->_tempObject) return sendPinErr(req);
        bool ok = !Update.hasError() && Update.isFinished();
        req->send(ok ? 200 : 500, "application/json",
                  ok ? "{\"t\":\"ok\"}" : "{\"t\":\"err\",\"code\":\"update\"}");
        if (ok) restartSoon = true;
      },
      [](AsyncWebServerRequest *req, const String &, size_t index, uint8_t *data, size_t len, bool final) {
        // as it was when it worked (2026-11-11, six updates in a row); the
        // version that paused the frames and the idle watchdogs here made
        // every update fail with a watchdog reset
        if (index == 0) {  // the PIN first (a bool by malloc: the web server free()s it)
          if (!req->_tempObject) req->_tempObject = malloc(sizeof(bool));
          if (req->_tempObject) *(bool *)req->_tempObject = httpPinOk(req);
        }
        if (!req->_tempObject || !*(bool *)req->_tempObject) return;
        // (the updater writes the same slot: refused until it is done)
        if (index == 0) {
          if (updater::busy() || !Update.begin(UPDATE_SIZE_UNKNOWN, U_FLASH))
            Serial.println("update: no room, or another one runs");
          else  // a cut-off upload must not stay "running": every later one failed until a restart
            req->onDisconnect([] {
              if (Update.isRunning()) Update.abort();
            });
        }
        if (Update.isRunning() && Update.write(data, len) != len) Update.abort();
        if (final && Update.isRunning()) Serial.printf("update %s\n", Update.end(true) ? "done" : "FAILED");
      });
  // POST /api/update?channel=off|stable|test: which releases the box takes
  // by itself (updater.h), from its next start on
  server.on("/api/update", HTTP_POST, [](AsyncWebServerRequest *req) {
    if (!httpPinOk(req)) return sendPinErr(req);
    bool ok = req->hasParam("channel") && updater::setChannel(req->getParam("channel")->value().c_str());
    req->send(ok ? 200 : 400, "application/json", ok ? "{\"t\":\"ok\"}" : "{\"t\":\"err\",\"code\":\"value\"}");
  });
  // the app's web build, file by file (OPTIONS > BOX & NODES > WEB APP):
  // POST /api/www?clear=1 empties /www, POST /api/www?path=<file> writes one
  server.on(
      "/api/www", HTTP_POST,
      [](AsyncWebServerRequest *req) {
        WwwUp *w = (WwwUp *)req->_tempObject;
        req->_tempObject = nullptr;
        bool ok = true;
        if (w) {
          w->flush();
          if (w->f) w->f.close();
          ok = w->ok;
          delete w;
        }
        if (!httpPinOk(req)) return sendPinErr(req);
        if (req->hasParam("clear")) removeTree("/www");
        else if (!w) ok = false;  // no file came
        req->send(ok ? 200 : 500, "application/json", "{}");
      },
      nullptr,
      [](AsyncWebServerRequest *req, uint8_t *data, size_t len, size_t index, size_t total) {
        if (index == 0) {  // the PIN first, as /update
          if (!httpPinOk(req) || !req->hasParam("path")) return;
          String p = req->getParam("path")->value();
          if (p.indexOf("..") >= 0 || !p.startsWith("/")) return;
          WwwUp *w = new (std::nothrow) WwwUp();
          if (!w) return;
          req->_tempObject = w;
          req->onDisconnect([req] {
            delete (WwwUp *)req->_tempObject;
            req->_tempObject = nullptr;
          });
          w->f = LittleFS.open("/www" + p, "w", true);
          w->ok = (bool)w->f;
        }
        if (WwwUp *w = (WwwUp *)req->_tempObject) w->add(data, len);
      });
  // the WCUE LED app's web build, when it is in LittleFS /www (its types:
  // getContentType; an unchanged file again: 304, by its ETag)
  // no-cache: a browser asks every time whether a file changed (else it goes
  // on with its old app for days after an update, until Ctrl+F5)
  server.serveStatic("/", LittleFS, "/www/").setDefaultFile("index.html").setCacheControl("no-cache");
  server.onNotFound([](AsyncWebServerRequest *req) {
    if (req->method() == HTTP_OPTIONS) return req->send(204);  // CORS preflight
    req->send(404, "text/plain", "WCUE LED Box " WCUE_FW_VERSION ": the WCUE LED app connects to ws://<this box>/ws");
  });
  server.begin();
  discovery.begin(21330);  // the UDP fallback of discovery (pollUdp)
}

// --- DMX out --------------------------------------------------------------------

// Each universe as OPTIONS > DMX OUTPUTS sets it (read under the lock).
struct OutCfg {
  bool xlr, artnet, sacn;
  uint16_t artnetUniverse, sacnUniverse;
  IPAddress artnetTo;  // 0.0.0.0: broadcast; else unicast to this one
};
static OutCfg outCfg[wcue::kUniverses];
static uint32_t frameMs = 25;  // box/fps: 40 frames / s (30 and 44 too)

static void readOutputs() {
  for (int u = 0; u < wcue::kUniverses; u++) {
    JsonVariantConst o = proto->state().get("outputs/" + std::to_string(u + 1));
    outCfg[u].xlr = o["xlr"] | (u < kDmxPorts && dmxOut[u].ready());  // on where there is a socket
    outCfg[u].artnet = o["artnet"] | (u == 0);
    outCfg[u].artnetUniverse = o["artnetUniverse"] | u;
    outCfg[u].sacn = o["sacn"] | false;
    outCfg[u].sacnUniverse = o["sacnUniverse"] | (u + 1);
    IPAddress ip;
    outCfg[u].artnetTo = ip.fromString(o["artnetIp"] | "") ? ip : IPAddress(0, 0, 0, 0);
  }
  int fps = proto->state().get("box/fps") | 40;
  frameMs = fps >= 44 ? 23 : fps <= 30 ? 33 : 25;
}

static void sendNetwork() {
  static uint8_t art[netout::kArtnetSize], sacn[netout::kSacnSize];
  static uint8_t seq = 0;
  static uint8_t cid[16];
  if (!eth.up()) return;
  if (!cid[0]) {
    eth.mac(cid);
    cid[6] = 0x44, cid[7] = 0x4c, cid[0] |= 1;
  }
  seq = seq == 255 ? 1 : seq + 1;
  for (int u = 0; u < wcue::kUniverses; u++) {
    if (outCfg[u].artnet) {
      size_t n = netout::artnetPacket(art, dmx[u], outCfg[u].artnetUniverse, seq);
      if (outCfg[u].artnetTo == IPAddress(0, 0, 0, 0)) udp.broadcastTo(art, n, netout::kArtnetPort);
      else udp.writeTo(art, n, outCfg[u].artnetTo, netout::kArtnetPort);
    }
    if (outCfg[u].sacn) {
      size_t n = netout::sacnPacket(sacn, dmx[u], outCfg[u].sacnUniverse, seq, cid, "WCUE LED Box");
      uint32_t g = netout::sacnGroup(outCfg[u].sacnUniverse);
      udp.writeTo(sacn, n, IPAddress(g >> 24, g >> 16 & 255, g >> 8 & 255, g & 255), netout::kSacnPort);
    }
  }
}

// --- the hang guard (HangNote) ---------------------------------------------------

static void probeTimeouts(int s) {
  timeval tv = {8, 0};
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
}

// GET /api/alive over the loopback (127.0.0.1): lwIP, async_tcp, the web
// server. (To the box's own Ethernet address it failed on the S3 while
// apps were answered: connect EHOSTUNREACH after 30 s.)
static Probe probeHttp(uint32_t ip) {
  Probe p = {0, 0, 0};
  uint32_t t0 = millis();
  int s = socket(AF_INET, SOCK_STREAM, 0);
  if (s < 0) return {1, (int16_t)errno, 0};
  probeTimeouts(s);
  sockaddr_in a = {};
  a.sin_family = AF_INET;
  a.sin_port = htons(80);
  a.sin_addr.s_addr = ip;
  static const char ask[] = "GET /api/alive HTTP/1.0\r\n\r\n";
  char got[16];
  int n;
  if (connect(s, (sockaddr *)&a, sizeof a) != 0) p = {2, (int16_t)errno, 0};
  else if (send(s, ask, sizeof ask - 1, 0) != (int)sizeof ask - 1) p = {3, (int16_t)errno, 0};
  else if ((n = recv(s, got, sizeof got, 0)) < 7 || std::memcmp(got, "HTTP/1.", 7) != 0) p = {4, (int16_t)(n < 0 ? errno : 0), 0};
  close(s);
  p.ms = (uint16_t)std::min<uint32_t>(millis() - t0, 65535);
  return p;
}

// "WCUE?" over the loopback: lwIP, the loop (pollUdp).
static Probe probeDiscovery(uint32_t ip) {
  Probe p = {0, 0, 0};
  uint32_t t0 = millis();
  int s = socket(AF_INET, SOCK_DGRAM, 0);
  if (s < 0) return {1, (int16_t)errno, 0};
  probeTimeouts(s);
  sockaddr_in a = {};
  a.sin_family = AF_INET;
  a.sin_port = htons(21330);
  a.sin_addr.s_addr = ip;
  char got[16];
  int n;
  if (sendto(s, "WCUE?", 5, 0, (sockaddr *)&a, sizeof a) != 5) p = {3, (int16_t)errno, 0};
  else if ((n = recv(s, got, sizeof got, 0)) < 1 || got[0] != '{') p = {4, (int16_t)(n < 0 ? errno : 0), 0};
  close(s);
  p.ms = (uint16_t)std::min<uint32_t>(millis() - t0, 65535);
  return p;
}

// A new build has to prove itself: Arduino would call it good before setup()
// (verifyRollbackLater says not to). Until proveBuild does, any restart (a
// crash, a watchdog, the power) starts the version before it again.
extern "C" bool verifyRollbackLater() { return true; }

// The first start of a new build: the web server, the loop and the frames
// must work 3 times in a row within 2 minutes, else back to the old version.
// Over the loopback: a pulled network cable doesn't count against it.
static void proveBuild() {
  esp_ota_img_states_t st;
  if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &st) == ESP_OK && st == ESP_OTA_IMG_PENDING_VERIFY) {
    int good = 0;
    uint32_t t0 = millis(), ip = htonl(INADDR_LOOPBACK);
    while (good < 3 && millis() - t0 < 120000) {
      uint32_t frames = frameCount;
      vTaskDelay(pdMS_TO_TICKS(5000));
      bool ok = frameCount - frames > 20 && !probeHttp(ip).step && !probeDiscovery(ip).step;
      good = ok ? good + 1 : 0;
    }
    if (good < 3) {
      Serial.println("new build: not working, back to the version before");
      esp_ota_mark_app_invalid_rollback_and_reboot();  // returns only when there is none
    }
    esp_ota_mark_app_valid_cancel_rollback();
    Serial.println("new build: works");
  }
  buildProved = true;
}

static void guardTask(void *) {
  static constexpr int kBad = 4;  // probes in a row (15 s apart): about a minute
  int httpBad = 0, udpBad = 0;
  proveBuild();
  updater::begin(WCUE_FW_VERSION, [] { return eth.up(); }, [] { restartSoon = true; });
  uint32_t framesBefore = frameCount;
  vTaskDelay(pdMS_TO_TICKS(60000));  // the start (a show loaded, the network up)
  for (;;) {
    vTaskDelay(pdMS_TO_TICKS(15000));
    uint32_t frames = frameCount;
    // an update writes the flash for a while
    if (Update.isRunning() || updater::busy()) {
      httpBad = udpBad = 0;
      framesBefore = frames;
      continue;
    }
    uint32_t ip = htonl(INADDR_LOOPBACK);
    guardHttp = probeHttp(ip);
    guardUdp = probeDiscovery(ip);
    // a long job on the fixture library (an import, 1 MB at a time) keeps the
    // web server's task: busy, not hung, as long as its steps go on. On
    // 2026-12-27 this restarted a box that was loading its library.
    uint32_t flash = flashBusyAt();
    bool libBusy = (libBeat && millis() - libBeat < 10000) || (flash && millis() - flash < 10000);
    httpBad = guardHttp.step && !libBusy ? httpBad + 1 : 0;
    udpBad = guardUdp.step ? udpBad + 1 : 0;
    if (httpBad < kBad && udpBad < kBad) {
      framesBefore = frames;
      continue;
    }
    HangNote &n = hangNote;
    n.http = guardHttp;
    n.udp = guardUdp;
    n.httpBad = (uint8_t)httpBad;
    n.udpBad = (uint8_t)udpBad;
    n.uptime = millis() / 1000;
    n.frames = frameCount;
    n.framesBefore = framesBefore;
    n.heap = ESP.getFreeHeap();
    n.heapBlock = heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL);
    n.ethUp = eth.up();
    n.ethDrops = eth.drops();
    n.tcp = tcpCounts();
    n.magic = kHangMagic;
    Serial.printf("Hang guard: http %d (errno %d, %u ms) x%d, discovery %d (errno %d, %u ms) x%d: restart\n",
                  guardHttp.step, guardHttp.err, guardHttp.ms, httpBad, guardUdp.step, guardUdp.err, guardUdp.ms,
                  udpBad);
    abort();  // the core dump keeps every task's stack
  }
}

void setup() {
  // 15 s, not 5: one LittleFS call can take seconds (compacting /lib's
  // directory read the flash for >5 s while the library was loaded, the
  // flash reads stall both cores, and the idle task's watchdog restarted the
  // box); a hang still restarts it
  esp_task_wdt_config_t wdt = {15000, 1 << 0, true};
  esp_task_wdt_reconfigure(&wdt);
#ifdef WCUE_MIC_SD
  beginMicI2s();
#endif
  Serial.begin(115200);
  delay(500);  // the S3's USB log needs a moment after reset
  const wcue::Board &b = wcue::board();
  if (!eth.begin(b, "wcue")) Serial.println("Ethernet: the chip did not start");
  for (int i = 0; i < kDmxPorts; i++)
    if (b.dmx[i].tx >= 0) dmxOut[i].begin(b.dmx[i].tx, b.dmx[i].en, b.dmx[i].rx);
  protoLock = xSemaphoreCreateMutex();
  if (esp_reset_reason() == ESP_RST_POWERON) lockStuck.magic = hangNote.magic = 0;  // RTC memory: random after power on
  wcue::BoxInfo info;
  info.name = WCUE_BOX_MODEL;
  info.fw = WCUE_FW_VERSION;
  info.board = b.name;
  uint8_t mac[6];
  eth.mac(mac);
  char m[18];
  snprintf(m, sizeof m, "%02x:%02x:%02x:%02x:%02x:%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  info.mac = m;
  info.epoch = esp_random();  // this start: an app resumes only into the same one
  info.caps = {"dmx", "universes:4", "gdtf", "effects", "matrix", "audio"};
  if (dmxOut[1].ready()) info.caps.push_back("xlr:2");
  // the box's own RDM uid: the prototype range (0x7FF0) and its MAC's last 4 bytes
  const wcue::rdm::Uid self{0x7FF0, (uint32_t)mac[2] << 24 | (uint32_t)mac[3] << 16 | mac[4] << 8 | mac[5]};
  for (int i = 0; i < kDmxPorts; i++) {
    if (!dmxOut[i].rdm()) continue;
    if (!rdmCtl) {
      rdmCtl = new wcue::rdm::Lines();
      info.caps.push_back("rdm");
    }
    rdmCtl->add(dmxOut[i], i + 1, self);
  }
  if (LittleFS.begin(true) && LittleFS.totalBytes() >= (4u << 20)) {  // (loadShow mounts it too)
    fixLib = new wcue::FixLib(libFiles);
    // adding keeps 1 MB free for the shows; the walk is slow, so the
    // library asks now and then and counts its own writes between
    fixLib->freeSpace = [] { return (int64_t)fsFreeNow(); };
    fixLib->idle = libIdle;
    fixLib->begin();  // a library from before: moved once (S3: ~15 min for 7,000 types)
    info.caps.push_back("lib");
  }
  proto = new wcue::Protocol(sink, info);
  if (rdmCtl)
    proto->onRdm = [](JsonVariantConst c, std::string &body) {
      std::string err = rdmCtl->command(c);
      if (err.empty() && std::string(c["do"] | "") == "get") {
        JsonDocument d;
        rdmCtl->json(d);
        serializeJson(d, body);
      }
      return err;
    };
  if (fixLib) {
    proto->onLib = [](JsonVariantConst c, wcue::LibReply &r) { return fixLib->command(c, r); };
    proto->onPushed = [](const std::string &path) { libFeed.seen(proto->state(), path); };
  }
  engine = new wcue::Engine(proto->state(), [](const std::string &p, JsonVariantConst v) { proto->change(p, v); });
  engine->attach(*proto);
  proto->onShow = [](JsonVariantConst c) { return wcue::showCommand(*proto, shows, c); };
  hub = new wcue::NodeHub(*proto, *engine, nodeSink);
  proto->onBox = [](JsonVariantConst c) {
    std::string err;
    if (hub->command(c, err)) return err;  // a node: identify / test
    std::string what = c["do"] | "";
    if (what == "restart") restartSoon = true;
    if (what == "identify") identifyUntil = millis() + 3000;  // the WCUE LED dot blinks in every app
    return std::string(what == "restart" || what == "identify" ? "" : "value");
  };
  input = new wcue::DmxInput(*proto, *engine);
  // a set takes about 3 x its JSON in the state and as much again in the
  // engine's compiled cues, plus room to send the change and keep the web
  // server and an update going (out of memory is an abort, not an error)
  // and the whole state must still go out as one snapshot (a string that
  // big, and the web server's copy of it)
  proto->roomFor = [](size_t bytes) {
    size_t snap = proto->stateBytes() + 2 * bytes;
    return memBlock() > 4000 + snap && memFree() > 32000 + 2 * snap + 4 * bytes && ESP.getFreeHeap() > 40000;
  };
  proto->canSend = [](size_t bytes) {
    return memBlock() > 6000 + bytes && memFree() > 24000 + 2 * bytes && ESP.getFreeHeap() > 24000;
  };
  proto->onSettings = [] { settingsDirty = true; };
  proto->onClock = [](uint32_t epoch, int tz) {  // an app brought the time
    struct timeval tv = {(time_t)epoch, 0};
    settimeofday(&tv, nullptr);
    clockTz = tz;
    bool first = !clockSet;
    clockSet = true;
    // the dates can be known now; once only: listing the files takes ~100 ms,
    // the lights stand still that long (every app connect brings the time)
    if (first) wcue::publishShows(*proto, shows);
  };
  loadShow();
  loadLive();
  if (fixLib) libFeed.seen(proto->state(), "");  // the saved show's types (added after the first app event)
  {  // the box settings (box.json): name, IP, palette timer, input map, PIN
    File f = LittleFS.open("/box.json", "r");
    JsonDocument d;
    if (f && !deserializeJson(d, f)) {
      wcue::loadBoxSettings(*proto, d.as<JsonVariantConst>());
      if (d["dhcp"] == false) {  // a fixed address
        IPAddress ip, mask;
        if (ip.fromString(d["ip"] | "") && mask.fromString(d["mask"] | "255.255.255.0")) eth.config(ip, mask);
      }
    }
    if (f) f.close();
    settingsDirty = false;
  }
  wcue::publishShows(*proto, shows);
  setupServer();
#ifdef WCUE_MIC_SD
  startMic();
#endif
#if defined(WCUE_RESET_PIN) && WCUE_RESET_PIN >= 0
  pinMode(WCUE_RESET_PIN, INPUT_PULLUP);
#endif
  // DMX input: Art-Net and sACN (universes 1-4) for the input map
  artIn.begin(6454);  // read in the loop (pollUdp)
  sacnIn.beginMulticast(IPAddress(239, 255, 0, 1), 5568);
  printBoard();
  // a loop that hangs (it did once, with the memory full) restarts the box
  // after 15 s, with a crash record in /api/status, instead of staying dead
  enableLoopWDT();
  // The loop makes the frames: above async_tcp (10), below lwIP (18). At
  // Arduino's 1 a long job in the web server's task (a library load packs
  // and compares for seconds) kept the frames waiting on this core for up to
  // 1.1 s (2026-12-28); now it goes on on the other core. The loop sleeps
  // between its frames (delay(1)), so the tasks below it get their time.
  vTaskPrioritySet(nullptr, 11);
  xTaskCreatePinnedToCore(guardTask, "guard", 4096, nullptr, 5, nullptr, tskNO_AFFINITY);
}

#if defined(WCUE_RESET_PIN) && WCUE_RESET_PIN >= 0
// R113: hold the reset button 10 s: DHCP again, no PIN, restart.
static void readResetButton(uint32_t now) {
  static uint32_t downSince = 0;
  static bool done = false;
  if (digitalRead(WCUE_RESET_PIN) == HIGH) {
    downSince = 0;
    return;
  }
  if (!downSince) downSince = now | 1;
  if (!done && now - downSince >= 10000) {
    done = true;
    Serial.println("reset button: network back to DHCP, PIN removed");
    {
      Lock lock;
      wcue::resetNetworkAndPin(*proto);
    }
    restartSoon = true;
  }
}
#endif

// The UDP the box listens to: DMX input (Art-Net, sACN) and the discovery
// question; a few packets each turn of the loop.
static void pollUdp() {
  static uint8_t buf[700];
  for (int k = 0; k < 2; k++) {
    NetworkUDP &in = k == 0 ? artIn : sacnIn;
    for (int i = 0; i < 16 && in.parsePacket() > 0; i++) {
      int got = in.read(buf, sizeof buf);
      in.clear();  // a longer packet's rest: left, NetworkUDP would take no new packet again
      if (got <= 0) continue;
      Lock lock;
      input->packet(buf, got, k == 0, millis());
    }
  }
  if (discovery.parsePacket() > 0) {  // "WCUE?" ("DLED?" until 2.1.6): one JSON line back to who asked
    int got = discovery.read(buf, sizeof buf);
    discovery.clear();  // (as above)
    if (got < 5 || (std::memcmp(buf, "WCUE?", 5) != 0 && std::memcmp(buf, "DLED?", 5) != 0)) return;
    std::string name;
    {
      Lock lock;
      name = proto->state().get("box/name") | WCUE_BOX_MODEL;
    }
    JsonDocument d;
    d["wcue"] = 1;
    d["dled"] = 1;  // apps of 2.1.6 and before
    d["role"] = "box";
    d["name"] = name;
    d["ip"] = std::string(eth.ip().toString().c_str());
    d["port"] = 80;
    d["fw"] = WCUE_FW_VERSION;
    d["proto"] = wcue::kProtoVersion;
    std::string out;
    serializeJson(d, out);
    discovery.beginPacket(discovery.remoteIP(), discovery.remotePort());
    discovery.write((const uint8_t *)out.data(), out.size());
    discovery.endPacket();
  }
}

void loop() {
  static uint32_t next = 0, frames = 0, lastLog = 0;
  uint32_t now = millis();
#if defined(WCUE_RESET_PIN) && WCUE_RESET_PIN >= 0
  readResetButton(now);
#endif
  static bool wasUp = false;
  if (eth.up() && !wasUp) Serial.printf("Ethernet up: %s\n", eth.ip().toString().c_str());
  wasUp = eth.up();
  // mDNS once there is an address, once: the responder follows the
  // network itself (a second MDNS.begin fails: it was tried every turn of
  // the loop after the network came back)
  static bool mdnsTried = false;
  if (eth.up() && !mdnsTried) {
    mdnsTried = true;
    mdnsOn = MDNS.begin("dled");
    if (mdnsOn) {
      for (const char *type : {"dled", "wcue"}) {  // "dled": what the apps and nodes of 2.1.6 and before look for
        MDNS.addService(type, "tcp", 80);
        MDNS.addServiceTxt(type, "tcp", "name", WCUE_BOX_MODEL);
        MDNS.addServiceTxt(type, "tcp", "fw", WCUE_FW_VERSION);
        MDNS.addServiceTxt(type, "tcp", "proto", String(wcue::kProtoVersion));
        MDNS.addServiceTxt(type, "tcp", "role", "box");
      }
    }
    Serial.printf("mDNS %s\n", mdnsOn ? "wcue.local, dled.local" : "FAILED");
    static bool otaOn = false;
    if (!otaOn && strlen(WCUE_OTA_PASSWORD)) {  // only with a password (it doesn't know the PIN): a second way in for updates (UDP 3232, pio -t upload), next to POST /update
      otaOn = true;
      ArduinoOTA.setHostname("wcue");
      ArduinoOTA.setMdnsEnabled(false);  // MDNS runs already
      ArduinoOTA.setPassword(WCUE_OTA_PASSWORD);
      ArduinoOTA.onStart([] { Serial.println("OTA: update started"); });
      ArduinoOTA.onEnd([] { Serial.println("OTA: done, restarting"); });
      ArduinoOTA.onProgress([](unsigned, unsigned) { esp_task_wdt_reset(); });  // the loop watchdog
      ArduinoOTA.onError([](ota_error_t e) { Serial.printf("OTA: error %u\n", (unsigned)e); });
      ArduinoOTA.begin();
    }
  }
  // wcue.local next to dled.local, which stays the box's own mDNS name: the
  // bookmarks and apps of 2.1.6 and before use it
  static uint32_t aliasIp = 0;
  if (mdnsOn && eth.up() && (uint32_t)eth.ip() != aliasIp) {
    const bool first = !aliasIp;
    mdns_ip_addr_t a = {};
    a.addr.type = ESP_IPADDR_TYPE_V4;
    a.addr.u_addr.ip4.addr = aliasIp = (uint32_t)eth.ip();
    const esp_err_t e = first ? mdns_delegate_hostname_add("wcue", &a) : mdns_delegate_hostname_set_address("wcue", &a);
    if (e != ESP_OK) Serial.printf("mDNS wcue.local: %s\n", esp_err_to_name(e));
  }
  if (!updater::busy()) ArduinoOTA.handle();
  {
    Lock lock;
    proto->tick(now);
    for (int c : wsClients.dropGone()) proto->closed(c);  // connections gone (WsClients)
    for (int c : nodeClients.dropGone()) hub->closed(c);
  }
  pollUdp();
  saveWhenQuiet(now);
  saveLiveWhenQuiet(now);
  {
    static uint32_t lastMissed = 0;
    if ((int32_t)(now - lastMissed) > 1000) {  // clients that missed a change (no memory): a snapshot
      lastMissed = now;
      Lock lock;
      for (int c : sink.refused) proto->markMissed(c);
      sink.refused.clear();
      proto->resyncMissed();
    }
  }
  {  // sACN in arrives on its universe's multicast group (239.255.hi.lo): the input universe's
    static uint32_t lastIn = 0;
    static int joined = 1;  // setup() joins universe 1
    if ((int32_t)(now - lastIn) > 1000) {
      lastIn = now;
      int u;
      {
        Lock lock;
        u = proto->state().get("input/universe") | 1;
      }
      if (u != joined && u >= 1 && u <= 63999) {
        joined = u;
        uint32_t g = netout::sacnGroup((uint16_t)u);
        sacnIn.stop();
        sacnIn.beginMulticast(IPAddress(g >> 24, g >> 16 & 255, g >> 8 & 255, g & 255), 5568);
      }
    }
  }
  {  // clients that fell behind: a snapshot once they caught up (WsSink adds to it under Lock)
    Lock lock;
    for (size_t i = 0; i < sink.behind.size();) {
      int c = sink.behind[i];
      AsyncWebSocketClient *cl = wsClients.get(c);
      if (cl && cl->queueLen() > 0) {
        i++;
        continue;
      }
      sink.behind.erase(sink.behind.begin() + i);
      if (cl) proto->resyncClient(c);
    }
  }
  if (settingsDirty) {
    settingsDirty = false;
    std::string out;
    {
      Lock lock;
      JsonDocument d;
      wcue::boxSettingsJson(*proto, d);
      serializeJson(d, out);
    }
    FlashUrgent urgent;
    File f = LittleFS.open("/box.json", "w");
    if (f) {
      f.write((const uint8_t *)out.data(), out.size());
      f.close();
    }
  }
  if ((int32_t)(now - next) < 0) {
    delay(1);
    return;
  }
  next = now + frameMs;  // 40 frames / s (box/fps)
  static uint32_t lastFrame = 0;
  if (lastFrame && now - lastFrame > frameGapMax) frameGapMax = now - lastFrame;
  lastFrame = now;
  flashFrame();
  {
    Lock lock;
    uint32_t t0 = micros();
    try {
      engine->tick(now);
      engine->render(now, dmx);
      hub->tick(now);
      uint32_t us = micros() - t0;
      renderAvg = (renderAvg * 31 + us) / 32;
      if (us > renderMax) renderMax = us;
    } catch (const std::bad_alloc &) {
      noteOom();
    }
    readOutputs();
  }
  // RDM work: every other frame one line is RDM's (its DMX at 20 frames / s
  // meanwhile; work on both lines: they take turns, 30 each); the other
  // line's DMX goes on
  int rdmTurn = 0;  // that line's universe
  if (rdmCtl && frames % 2 == 1) {
    Lock lock;
    rdmTurn = rdmCtl->turn();
  }
  for (int u = 0; u < kDmxPorts; u++)
    if (outCfg[u].xlr && dmxOut[u].ready() && rdmTurn != u + 1) dmxOut[u].send(dmx[u]);
  sendNetwork();
  if (rdmTurn) rdmSteps(rdmTurn);
  if (rdmCtl && frames % 2 == 1) rdmTell();
  if (frames % 4 == 0) {  // live levels 10 / s; DMX monitor for who asked
    Lock lock;
    for (int u = 0; u < wcue::kUniverses; u++) proto->sendDmx((uint8_t)(u + 1), dmx[u]);
    proto->sendLive(engine->live(now));
  }
  if (clockSet && frames % 40 == 0) {  // the time of day for the effects (Scrolling Text) and the nodes
    Lock lock;
    wled::localTime = (uint32_t)time(nullptr) + clockTz * 60;
    hub->clock((uint32_t)time(nullptr), clockTz, now);
  }
  if (identifyUntil && frames % 10 == 0) {  // 4 blinks a second
    Lock lock;
    bool on = (int32_t)(identifyUntil - now) > 0 && (frames / 10) % 2 == 0;
    JsonDocument d;
    d.set(on);
    proto->change("live/identify", d.as<JsonVariantConst>());
    if ((int32_t)(identifyUntil - now) <= 0) identifyUntil = 0;
  }
  if (restartSoon && frames % 40 == 0) {
    saveWhenQuiet(0);  // the last changes too
    saveLiveWhenQuiet(0);
    ESP.restart();
  }
  frames++;
  frameCount = frames;
  if (now - lastLog >= 10000) {
    lastLog = now;
    int clients;
    {
      Lock lock;
      clients = proto->clients();
    }
    Serial.printf("%s  %s  clients %d  frames %lu  ch1 %u  heap %lu kB  PSRAM free %lu kB\n", wcue::board().name,
                  eth.up() ? eth.ip().toString().c_str() : "no network", clients, (unsigned long)frames, dmx[0][0],
                  (unsigned long)(ESP.getFreeHeap() >> 10), (unsigned long)(ESP.getFreePsram() >> 10));
  }
}
