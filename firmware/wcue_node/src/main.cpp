// WCUE LED Node firmware (WCUE_REQUIREMENTS.md R60-R66b): LED screens for a WCUE LED
// Box. The picture comes from the shared node code (common/lib/wcue_node):
// this file only does the network, finding the box, the WebSocket, and the
// LED outputs.
//  - network: Ethernet on the WT32-ETH01 (the box's board code), or Wi-Fi
//    (WCUE_WIFI_SSID / WCUE_WIFI_PASS)
//  - the box: WCUE_BOX_HOST when set, else mDNS _dled._tcp with role=box (every
//    box has it, those of 2.1.6 and before only that one);
//    the node announces itself as _wcue._tcp and _dled._tcp role=node
//  - ws://<box>/node; when the box is gone the node keeps playing its last
//    look on its own clock and reconnects (R60d)
//  - LED outputs from the matrix setup: WS281x (RGB) and SK6812 / WS2814
//    (RGBW) on up to 4 outputs (RMT channels), any GPIO, colour order per
//    output; 40 frames / s
//  - the network: the cable when one is plugged in (WT32), else the Wi-Fi;
//    settings kept in flash (Wi-Fi, the box's address). Only when there is
//    no network at all (no Wi-Fi set, or it isn't found for 20 s) the node
//    opens its own access point "WCUE-Node-xxxxxx" (R120); a phone that
//    joins it gets the node's page by itself (captive portal), to set the
//    Wi-Fi. A network without a box opens no access point.
//  - Improv over the USB serial line: the web flasher (flasher/) sets the
//    Wi-Fi right after installing
//  - http://<node>/: status, settings, and UPDATE (a firmware.bin, R6);
//    the app sends updates there too (OPTIONS > BOX & NODES)

#include <Arduino.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <Update.h>
#include <WebServer.h>
#include <NeoPixelBus.h>
#include <AsyncUDP.h>
#include <WebSocketsClient.h>

#include <algorithm>
#include <memory>
#include <vector>

#include "audio.h"
#include "improv.h"
#include "node_client.h"
#include "pixel_stream.h"

#include <DNSServer.h>
#include <WiFi.h>
#include <esp_mac.h>
#include <driver/gpio.h>

#if WCUE_NODE_ETH
#include "board.h"
#include "eth_link.h"
static wcue::EthLink eth;
#endif

#ifndef WCUE_WIFI_SSID
#define WCUE_WIFI_SSID ""
#define WCUE_WIFI_PASS ""
#endif
#define WCUE_WIFI_SSID_DEFAULT WCUE_WIFI_SSID
#define WCUE_WIFI_PASS_DEFAULT WCUE_WIFI_PASS

#ifndef WCUE_FW_VERSION
#define WCUE_FW_VERSION "2.0.0-dev"
#endif

static WebSocketsClient ws;

// The box connection runs in a task of its own (netTask): the WebSocket
// library connects blocking, and while the box is gone each attempt held the
// LEDs for ~4 s. The client (looks, frame) is shared: this lock guards it.
static SemaphoreHandle_t lk;
struct Lock {
  Lock() { xSemaphoreTakeRecursive(lk, portMAX_DELAY); }
  ~Lock() { xSemaphoreGiveRecursive(lk); }
};
static volatile bool pendingConnect = false;  // set in the connect, handled under the lock
// UDP packets come in on the network's own tasks: they never wait long for the
// lock (waiting there stalled the whole network: the box task, holding the
// lock, waited on a send). Pixel streams try for 10 ms; audio is kept aside
// and taken over at the next frame.
struct TryLock {
  bool ok;
  TryLock() : ok(xSemaphoreTakeRecursive(lk, pdMS_TO_TICKS(10)) == pdTRUE) {}
  ~TryLock() {
    if (ok) xSemaphoreGiveRecursive(lk);
  }
};
static portMUX_TYPE audioMux = portMUX_INITIALIZER_UNLOCKED;
static wcue::AudioFrame audioLast;
static volatile bool audioNew = false;
static WebServer web(80);
static Preferences prefs;
static String wifiSsid, wifiPass, boxHost;
static bool apOn = false, restartSoon = false;
static bool wifiOn = false;       // the Wi-Fi is started (no cable)
static uint32_t wifiLost = 0;     // since when the Wi-Fi isn't connected
static uint32_t nextTry = 0;      // the next try for the Wi-Fi while the access point is open
static DNSServer dns;             // the access point: every name is the node (captive portal)
static String nets;               // the Wi-Fi networks around, for the page's list
static wcue::improv::Reader improvIn;
static uint32_t improvSince = 0;  // Improv's Wi-Fi was given: waiting for the network (0: not)
static AsyncUDP discovery;  // answers "WCUE?" and "DLED?" on UDP 21330 as role node
// who asked "WCUE?" last: the handler only notes it, loop() answers. An
// answer from the handler (an lwIP call on the async_udp task) can hang the
// network: verify/NodeLocks.tla, DiscoveryReplies.
static portMUX_TYPE discMux = portMUX_INITIALIZER_UNLOCKED;
static IPAddress discIp;
static volatile uint16_t discPort = 0;  // 0: nobody waits for an answer
static AsyncUDP audioIn;    // the box's sound (UDP 21332, R74)
static AsyncUDP ddpIn, artIn;  // pixel streams (R121)

struct WsLink : wcue::NodeClient::Link {
  void text(const std::string &m) override { ws.sendTXT(m.c_str(), m.size()); }
  void binary(const uint8_t *d, size_t n) override { ws.sendBIN(d, n); }
};
static WsLink boxLink;
static wcue::NodeClient *client;
static String nodeId;

// --- LED outputs ---------------------------------------------------------------------

// One output: an RGB or an RGBW strip on its own RMT channel; the bytes go
// out in the output's colour order (we order them, the bus sends them raw).
struct Strip {
  virtual ~Strip() = default;
  virtual void set(int i, uint32_t wrgb) = 0;
  virtual void show() = 0;
};
template <class Method>
struct Rgb : Strip {
  NeoPixelBus<NeoRgbFeature, Method> bus;
  uint8_t o[3];
  Rgb(int n, int pin, NeoBusChannel ch, const char *order) : bus(n, pin, ch) {
    for (int k = 0; k < 3; k++) o[k] = order[k] == 'R' ? 16 : order[k] == 'G' ? 8 : 0;
    bus.Begin();
  }
  void set(int i, uint32_t c) override {
    bus.SetPixelColor(i, RgbColor((c >> o[0]) & 255, (c >> o[1]) & 255, (c >> o[2]) & 255));
  }
  void show() override { bus.Show(); }
};
template <class Method>
struct Rgbw : Strip {
  NeoPixelBus<NeoRgbwFeature, Method> bus;
  uint8_t o[3];
  Rgbw(int n, int pin, NeoBusChannel ch, const char *order) : bus(n, pin, ch) {
    for (int k = 0; k < 3; k++) o[k] = order[k] == 'R' ? 16 : order[k] == 'G' ? 8 : 0;
    bus.Begin();
  }
  void set(int i, uint32_t c) override {
    bus.SetPixelColor(i, RgbwColor((c >> o[0]) & 255, (c >> o[1]) & 255, (c >> o[2]) & 255, c >> 24));
  }
  void show() override { bus.Show(); }
};

// APA102 (DotStar): data + clock pin, bit-banged
struct Apa102 : Strip {
  NeoPixelBus<DotStarBgrFeature, DotStarMethod> bus;
  Apa102(int n, int clock, int data) : bus(n, clock, data) { bus.Begin(); }
  void set(int i, uint32_t c) override { bus.SetPixelColor(i, RgbColor((c >> 16) & 255, (c >> 8) & 255, c & 255)); }
  void show() override { bus.Show(); }
};
// WS2805 (RGB + warm + cold white, 5 bytes a LED, WS281x timing): the LEDs'
// bytes packed into a raw 3-byte bus
struct Ws2805 : Strip {
  NeoPixelBus<NeoRgbFeature, NeoEsp32RmtNWs2812xMethod> bus;
  uint8_t o[3];
  Ws2805(int n, int pin, NeoBusChannel ch, const char *order) : bus((n * 5 + 2) / 3, pin, ch) {
    for (int k = 0; k < 3; k++) o[k] = order[k] == 'R' ? 16 : order[k] == 'G' ? 8 : 0;
    bus.Begin();
  }
  void set(int i, uint32_t c) override {
    uint8_t *p = bus.Pixels() + i * 5;
    uint8_t w = c >> 24;
    p[0] = (c >> o[0]) & 255, p[1] = (c >> o[1]) & 255, p[2] = (c >> o[2]) & 255, p[3] = w, p[4] = w;
    bus.Dirty();
  }
  void show() override { bus.Show(); }
};

static std::vector<std::unique_ptr<Strip>> strips;
static std::vector<wcue::NodeOutput> stripsFor;

static bool updating = false;  // a firmware upload runs: no LED output (flash writes and RMT don't mix)

// The old outputs dark, then gone (their RMT channels freed).
static void stopStrips() {
  for (size_t i = 0; i < strips.size() && i < stripsFor.size(); i++) {
    if (!strips[i]) continue;
    for (int k = 0; k < stripsFor[i].count; k++) strips[i]->set(k, 0);
    strips[i]->show();
  }
  if (!strips.empty()) delay(40);  // the black frame out (750 LEDs: 23 ms)
  strips.clear();
  stripsFor.clear();
}

static bool sameOutputs(const std::vector<wcue::NodeOutput> &a, const std::vector<wcue::NodeOutput> &b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); i++)
    if (a[i].gpio != b[i].gpio || a[i].count != b[i].count || a[i].type != b[i].type || a[i].order != b[i].order)
      return false;
  return true;
}

// (Re)creates the strips when the setup's outputs change.
// A pin the box may drive LEDs on: an output, not the flash's or the
// PSRAM's (those crash the node, at every setup the box sends again)
static bool outputPinOk(int p) {
  if (p < 0 || !GPIO_IS_VALID_OUTPUT_GPIO((gpio_num_t)p)) return false;
#if CONFIG_IDF_TARGET_ESP32
  if (p >= 6 && p <= 11) return false;
#elif CONFIG_IDF_TARGET_ESP32S3
  if (p >= 26 && p <= 32) return false;
#if CONFIG_SPIRAM_MODE_OCT
  if (p >= 33 && p <= 37) return false;
#endif
#endif
  return true;
}

static void makeStrips() {
  const auto &outs = client->core().outputs();
  if (updating || sameOutputs(outs, stripsFor)) return;
  stopStrips();
  stripsFor = outs;
  static const NeoBusChannel channels[4] = {NeoBusChannel_0, NeoBusChannel_1, NeoBusChannel_2, NeoBusChannel_3};
  for (size_t i = 0; i < outs.size() && i < 4; i++) {
    const wcue::NodeOutput &o = outs[i];
    if (o.count <= 0 || o.gpio <= 0) {
      strips.emplace_back();
      continue;
    }
    if (!outputPinOk(o.gpio) || (o.type == "APA102" && o.clock >= 0 && !outputPinOk(o.clock))) {
      Serial.printf("output %u: GPIO %d / %d can't drive LEDs here, left off\n", (unsigned)i + 1, o.gpio, o.clock);
      strips.emplace_back();
      continue;
    }
    const char *order = o.order.size() >= 3 ? o.order.c_str() : "GRB";
    if (o.type == "APA102" && o.clock >= 0)
      strips.emplace_back(new Apa102(o.count, o.clock, o.gpio));
    else if (o.cct())
      strips.emplace_back(new Ws2805(o.count, o.gpio, channels[i], order));
    else if (o.rgbw())
      strips.emplace_back(new Rgbw<NeoEsp32RmtNSk6812Method>(o.count, o.gpio, channels[i], order));
    else
      strips.emplace_back(new Rgb<NeoEsp32RmtNWs2812xMethod>(o.count, o.gpio, channels[i], order));
    Serial.printf("output %d: %s %s, %d LEDs on GPIO%d\n", (int)i + 1, o.type.c_str(), order, o.count, o.gpio);
  }
}

static void showFrame() {
  makeStrips();
  const auto &f = client->core().frame();
  const auto &outs = client->core().outputs();
  for (size_t i = 0; i < strips.size() && i < outs.size(); i++) {
    if (!strips[i]) continue;
    for (int k = 0; k < outs[i].count && outs[i].start + k < (int)f.size(); k++) strips[i]->set(k, f[outs[i].start + k]);
    strips[i]->show();
  }
}

// --- the box -------------------------------------------------------------------------

static bool wired() {
#if WCUE_NODE_ETH
  return eth.up();
#else
  return false;
#endif
}

static bool wifiUp() { return wifiOn && WiFi.status() == WL_CONNECTED; }

static bool netUp() { return wired() || wifiUp(); }

static IPAddress localIp() {
#if WCUE_NODE_ETH
  if (wired()) return eth.ip();
#endif
  return WiFi.localIP();
}

// The box: WCUE_BOX_HOST, or the first _dled._tcp service with role=box.
static bool findBox(String &host, uint16_t &port) {
  if (boxHost.length()) {  // set on the node's page (host or host:port)
    int c = boxHost.indexOf(':');
    host = c < 0 ? boxHost : boxHost.substring(0, c);
    port = c < 0 ? 80 : boxHost.substring(c + 1).toInt();
    return true;
  }
#ifdef WCUE_BOX_HOST
  host = WCUE_BOX_HOST;
  port = 80;
  return true;
#else
  int n = MDNS.queryService("dled", "tcp");
  for (int i = 0; i < n; i++) {
    if (MDNS.txt(i, "role") != "box") continue;
    host = MDNS.address(i).toString();
    port = MDNS.port(i);
    return true;
  }
  return false;
#endif
}

static void onWs(WStype_t type, uint8_t *payload, size_t len) {
  if (type == WStype_CONNECTED) {  // inside a connect that runs without the lock
    Serial.println("box: connected");
    pendingConnect = true;
    return;
  }
  Lock lock;
  switch (type) {
    case WStype_DISCONNECTED:
      if (client->isConnected()) Serial.println("box: gone, keeping the last look");
      client->disconnected();
      break;
    case WStype_TEXT:
      client->onText((const char *)payload, len, millis());
      break;
    default:
      break;
  }
}

// --- the node's own page: status, settings, update ------------------------------------

static String esc(const String &s) {
  String o;
  for (char c : s) o += c == '<' ? "&lt;" : c == '"' ? "&quot;" : c == '&' ? "&amp;" : String(c);
  return o;
}

#if WCUE_NODE_ETH
#define WCUE_WIFI_NOTE " (used without a cable)"
#else
#define WCUE_WIFI_NOTE ""
#endif

static void page() {
  Lock lock;
  String h = F("<!doctype html><meta name=viewport content='width=device-width'><title>WCUE LED Node</title>"
               "<style>body{font:15px sans-serif;background:#2b2b2f;color:#ddd;margin:16px}input{font:inherit;"
               "margin:4px 0;width:100%;max-width:320px}button{font:inherit;padding:6px 16px}</style>");
  String net = wired() ? String("cable") : wifiUp() ? "Wi-Fi " + esc(wifiSsid) + ", " + String(WiFi.RSSI()) + " dBm"
                                                     : String("none");
  h += "<h2>WCUE LED Node " + nodeId + "</h2><p>Firmware " WCUE_FW_VERSION "<br>Network " + net + "<br>Address " +
       (netUp() ? localIp().toString() : String("-")) + (apOn ? "<br>Setup access point open" : "") +
       "<br>Box: " + (client->isConnected() ? "connected" : "not connected") +
       "<br>Matrix " + String(client->matrix()) + ", " + String(client->fps()) + " fps, " +
       String(client->core().currentMa()) + " mA</p>";
  h += "<h3>Settings</h3><form method=post action=/settings>";
  h += "Wi-Fi name" WCUE_WIFI_NOTE "<br><input name=ssid list=nets value=\"" + esc(wifiSsid) + "\"><datalist id=nets>" +
       nets + "</datalist><br>Wi-Fi password<br><input name=pass type=password placeholder='(unchanged)'><br>";
  h += "Box address (empty: find it)<br><input name=box value=\"" + esc(boxHost) +
       "\"><br><button>Save and restart</button></form>";
  h += "<h3>Update</h3><form method=post action=/update enctype=multipart/form-data><input type=file name=fw "
       "accept=.bin><br><button>Update</button></form>";
  web.send(200, "text/html", h);
}

static void setupWeb() {
  web.on("/", HTTP_GET, page);
  web.on("/settings", HTTP_POST, [] {
    if (web.hasArg("ssid")) prefs.putString("ssid", web.arg("ssid"));
    if (web.hasArg("pass") && web.arg("pass").length()) prefs.putString("pass", web.arg("pass"));
    if (web.hasArg("box")) prefs.putString("box", web.arg("box"));
    web.send(200, "text/html",
             "<meta name=viewport content='width=device-width'><style>body{font:15px sans-serif;background:#2b2b2f;"
             "color:#ddd;margin:16px}</style>Saved: the node restarts and joins the Wi-Fi. Find it in the WCUE LED app "
             "(OPTIONS &gt; BOX &amp; NODES). If the Wi-Fi isn't found, this setup network comes back in about 20 s.");
    restartSoon = true;
  });
  web.on(
      "/update", HTTP_POST,
      [] {
        bool ok = !Update.hasError();
        web.sendHeader("Access-Control-Allow-Origin", "*");
        web.send(ok ? 200 : 500, "application/json", ok ? "{\"t\":\"ok\"}" : "{\"t\":\"err\",\"code\":\"update\"}");
        if (ok) restartSoon = true;
      },
      [] {
        HTTPUpload &u = web.upload();
        if (u.status == UPLOAD_FILE_START) {
          updating = true;  // a node driving 3,000 LEDs restarted half way through the upload
          stopStrips();
          Update.begin(UPDATE_SIZE_UNKNOWN);
        } else if (u.status == UPLOAD_FILE_WRITE) {
          Update.write(u.buf, u.currentSize);
        } else if (u.status == UPLOAD_FILE_END) {
          bool ok = Update.end(true);
          Serial.printf("update %s\n", ok ? "done" : "FAILED");
          if (!ok) updating = false;
        } else if (u.status == UPLOAD_FILE_ABORTED) {
          Update.abort();
          updating = false;
        }
      });
  web.onNotFound([] {
    if (web.method() == HTTP_OPTIONS) {  // the app's upload from another origin
      web.sendHeader("Access-Control-Allow-Origin", "*");
      web.sendHeader("Access-Control-Allow-Methods", "POST");
      web.send(204);
    } else if (apOn && web.hostHeader() != WiFi.softAPIP().toString()) {
      // a phone's internet check (generate_204, hotspot-detect): send it to
      // the page, so the phone opens it by itself
      web.sendHeader("Location", "http://" + WiFi.softAPIP().toString() + "/");
      web.send(302, "text/plain", "");
    } else {
      page();
    }
  });
  web.begin();
}

// --- the network: the cable, else the Wi-Fi, else the setup access point -------------

static void openAccessPoint() {
  if (apOn) return;
  // the networks around, for the page's list (before the access point: a
  // scan hops channels, the phone on it would lose it)
  int n = WiFi.scanNetworks();
  nets = "";
  for (int i = 0; i < n; i++) {
    String s = WiFi.SSID(i);
    if (s.length() && nets.indexOf("\"" + esc(s) + "\"") < 0) nets += "<option value=\"" + esc(s) + "\">";
  }
  WiFi.scanDelete();
  WiFi.setAutoReconnect(false);  // its tries hop channels too: they are made below, when no phone is on
  WiFi.mode(WIFI_AP_STA);
  WiFi.softAP(("WCUE-Node-" + nodeId.substring(5)).c_str());
  dns.setErrorReplyCode(DNSReplyCode::NoError);
  dns.start(53, "*", WiFi.softAPIP());
  apOn = true;
  nextTry = millis() + 15000;
  Serial.printf("setup access point: WCUE-Node-%s, http://192.168.4.1\n", nodeId.substring(5).c_str());
}

static void closeAccessPoint() {
  if (!apOn) return;
  dns.stop();
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  apOn = false;
  Serial.println("setup access point closed");
}

static void wifiStart(uint32_t now) {
  WiFi.setHostname(nodeId.c_str());
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);  // power save: 100 ms and more for each packet
  WiFi.setAutoReconnect(true);
  if (wifiSsid.length()) WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
  wifiOn = true;
  wifiLost = now;
  Serial.printf("Wi-Fi: %s\n", wifiSsid.length() ? wifiSsid.c_str() : "(not set)");
}

#if WCUE_NODE_ETH
static void wifiStop() {
  if (apOn) dns.stop();
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
  wifiOn = apOn = false;
  Serial.println("cable: Wi-Fi off");
}
#endif

static void network(uint32_t now) {
#if WCUE_NODE_ETH
  static uint32_t noCable = 0;  // since when no cable is plugged in
  if (eth.linkUp()) {
    noCable = 0;
    if (wifiOn) wifiStop();
    return;
  }
  if (!noCable) noCable = now ? now : 1;
  if (now - noCable < 3000) return;  // a cable takes a moment to come up
#endif
  if (!wifiOn) wifiStart(now);
  if (WiFi.status() == WL_CONNECTED) {
    wifiLost = now;
    if (apOn && WiFi.softAPgetStationNum() == 0) closeAccessPoint();
    return;
  }
  if (!apOn && (!wifiSsid.length() || now - wifiLost > 20000)) openAccessPoint();  // no network at all
  if (apOn && wifiSsid.length() && (int32_t)(now - nextTry) >= 0) {  // keep looking for the Wi-Fi
    nextTry = now + 15000;
    if (WiFi.softAPgetStationNum() == 0) WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
  }
}

// --- Improv over serial: the web flasher gives the Wi-Fi ---------------------------------

static void improvSend(const std::vector<uint8_t> &p) { Serial.write(p.data(), p.size()); }

static std::string nodeUrl() { return std::string("http://") + localIp().toString().c_str() + "/"; }

static void improvProvisioned(wcue::improv::Cmd cmd) {
  improvSend(wcue::improv::state(wcue::improv::kProvisioned));
  improvSend(wcue::improv::result(cmd, {nodeUrl()}));
}

static void improv(uint32_t now) {
  using namespace wcue::improv;
  while (Serial.available()) {
    Command c;
    Error e = kNoError;
    Read r = improvIn.feed((uint8_t)Serial.read(), c, e);
    if (r == kBad) improvSend(error(e));
    if (r != kCommand) continue;
    switch (c.cmd) {
      case kGetState:
        if (netUp() && !improvSince)
          improvProvisioned(kGetState);
        else
          improvSend(state(improvSince ? kProvisioning : kAuthorized));
        break;
      case kGetInfo:
        improvSend(result(kGetInfo, {"WCUE LED Node", WCUE_FW_VERSION, CONFIG_IDF_TARGET, nodeId.c_str()}));
        break;
      case kScan: {
        int n = WiFi.scanNetworks();
        std::vector<String> seen;  // a network with several access points: once (the strongest, first)
        for (int i = 0; i < n; i++)
          if (WiFi.SSID(i).length() && std::find(seen.begin(), seen.end(), WiFi.SSID(i)) == seen.end()) {
            seen.push_back(WiFi.SSID(i));
            improvSend(result(kScan, {WiFi.SSID(i).c_str(), std::to_string(WiFi.RSSI(i)),
                                      WiFi.encryptionType(i) == WIFI_AUTH_OPEN ? "NO" : "YES"}));
          }
        WiFi.scanDelete();
        improvSend(result(kScan, {}));
        break;
      }
      case kWifi:
        if (c.args.size() < 2 || c.args[0].empty()) {
          improvSend(error(kInvalidRpc));
          break;
        }
        wifiSsid = c.args[0].c_str();
        wifiPass = c.args[1].c_str();
        prefs.putString("ssid", wifiSsid);
        prefs.putString("pass", wifiPass);
        Serial.printf("\nImprov: Wi-Fi %s\n", wifiSsid.c_str());
        improvSend(state(kProvisioning));
        improvSince = now ? now : 1;
        if (wired()) break;  // on the cable: the Wi-Fi is kept for later
        if (!wifiOn)
          wifiStart(now);
        else
          WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
        wifiLost = now;
        break;
      default:
        improvSend(error(kUnknownRpc));
        break;
    }
  }
  if (!improvSince) return;
  bool joined = wired() || (now - improvSince > 1500 && wifiUp() && WiFi.SSID() == wifiSsid);
  if (joined) {
    improvSince = 0;
    improvProvisioned(kWifi);
  } else if (now - improvSince > 25000) {  // the Wi-Fi wasn't found, or the password is wrong
    improvSince = 0;
    improvSend(error(kNoConnect));
    improvSend(state(kAuthorized));
  }
}

void setup() {
  lk = xSemaphoreCreateRecursiveMutex();
  Serial.begin(115200);
  delay(300);
  uint8_t mac[6];
#if WCUE_NODE_ETH
  eth.begin(wcue::board(), "wcue-node");
  eth.mac(mac);
#else
  esp_read_mac(mac, ESP_MAC_WIFI_STA);
#endif
  prefs.begin("dled-node", false);  // the old name: it holds the Wi-Fi of nodes in use
  wifiSsid = prefs.getString("ssid", WCUE_WIFI_SSID_DEFAULT);
  wifiPass = prefs.getString("pass", WCUE_WIFI_PASS_DEFAULT);
  boxHost = prefs.getString("box", "");
  char id[24];
  snprintf(id, sizeof id, "node-%02x%02x%02x", mac[3], mac[4], mac[5]);
  nodeId = id;
  client = new wcue::NodeClient(boxLink, id, WCUE_FW_VERSION);
  Serial.printf("\nWCUE LED Node %s, id %s\n", WCUE_FW_VERSION, id);
#if !WCUE_NODE_ETH
  wifiStart(millis());  // no cable on this board; the web server needs the network started
#endif
  setupWeb();
}

// The box connection: while connected the WebSocket runs under the lock (it
// sends and takes looks); a connect attempt runs without it, so the LEDs go on.
static void netTask(void *) {
  for (;;) {
    bool on = client->isConnected();
    if (on) xSemaphoreTakeRecursive(lk, portMAX_DELAY);
    ws.loop();
    if (on) xSemaphoreGiveRecursive(lk);
    if (pendingConnect) {
      Lock lock;
      pendingConnect = false;
      client->connected(millis());
    }
    vTaskDelay(1);
  }
}

void loop() {
  static bool mdnsOn = false, wsStarted = false;
  static uint32_t nextFrame = 0, nextFind = 0;
  uint32_t now = millis();
  web.handleClient();
  if (restartSoon) {
    delay(500);
    ESP.restart();
  }
  network(now);
  improv(now);
  if (apOn) dns.processNextRequest();
  if (netUp() && mdnsOn) {  // the cable plugged in or out: the other address
    std::string ip = localIp().toString().c_str();
    if (ip != client->ip) {
      Lock lock;
      client->ip = ip;
      client->link = wired() ? "cable" : "Wi-Fi";
      Serial.printf("network now: %s (%s)\n", ip.c_str(), client->link.c_str());
    }
  }
  if (netUp() && !mdnsOn) {
    mdnsOn = MDNS.begin(nodeId.c_str());
    if (mdnsOn) {
      for (const char *type : {"dled", "wcue"}) {  // "dled": for the apps of 2.1.6 and before
        MDNS.addService(type, "tcp", 80);
        MDNS.addServiceTxt(type, "tcp", "role", "node");
        MDNS.addServiceTxt(type, "tcp", "fw", WCUE_FW_VERSION);
      }
    }
    client->ip = localIp().toString().c_str();
    client->link = wired() ? "cable" : "Wi-Fi";
    if (discovery.listen(21330))
      discovery.onPacket([](AsyncUDPPacket p) {
        if (p.length() < 5 || (memcmp(p.data(), "WCUE?", 5) != 0 && memcmp(p.data(), "DLED?", 5) != 0)) return;
        IPAddress ip = p.remoteIP();
        uint16_t port = p.remotePort();
        taskENTER_CRITICAL(&discMux);
        discIp = ip;
        discPort = port;
        taskEXIT_CRITICAL(&discMux);
      });
    if (ddpIn.listen(wcue::kDdpPort))
      ddpIn.onPacket([](AsyncUDPPacket p) {
        TryLock lock;
        if (!lock.ok) return;  // a frame or the box holds it: this packet is dropped
        int off, len;
        bool push;
        const uint8_t *data;
        if (wcue::readDdp(p.data(), (int)p.length(), off, data, len, push))
          client->core().streamPixels(off, data, len, millis());
      });
    if (artIn.listen(wcue::kArtnetPort))
      artIn.onPacket([](AsyncUDPPacket p) {
        TryLock lock;
        if (!lock.ok) return;  // a frame or the box holds it: this packet is dropped
        const uint8_t *d = p.data();
        int n = (int)p.length();
        if (n < 18 || memcmp(d, "Art-Net", 7) || d[8] != 0 || d[9] != 0x50) return;
        int u = d[14] | (d[15] & 0x7f) << 8, cnt = d[16] << 8 | d[17], start = client->core().streamUniverse();
        if (start >= 0 && u >= start && n >= 18 + cnt) client->core().streamPixels((u - start) * 510, d + 18, cnt > 510 ? 510 : cnt, millis());
      });
    if (audioIn.listen(wcue::kAudioPort))
      audioIn.onPacket([](AsyncUDPPacket p) {
        wcue::AudioFrame f;
        if (!wcue::readAudioPacket(p.data(), (int)p.length(), f)) return;
        taskENTER_CRITICAL(&audioMux);
        audioLast = f;
        audioNew = true;
        taskEXIT_CRITICAL(&audioMux);
      });
    Serial.printf("network up: %s\n", client->ip.c_str());
  }
  if (netUp() && !wsStarted && (int32_t)(now - nextFind) >= 0) {
    nextFind = now + 5000;
    String host;
    uint16_t port;
    if (findBox(host, port)) {
      Serial.printf("box at %s:%u\n", host.c_str(), port);
      ws.begin(host, port, "/node");
      ws.onEvent(onWs);
      ws.setReconnectInterval(2000);
      wsStarted = true;
      xTaskCreatePinnedToCore(netTask, "box", 8192, nullptr, 1, nullptr, 0);
    } else {
      Serial.println("no WCUE LED Box found yet");
    }
  }
  if (discPort) {  // answer "WCUE?" (here, not in the handler: see discMux)
    taskENTER_CRITICAL(&discMux);
    IPAddress ip = discIp;
    uint16_t port = discPort;
    discPort = 0;
    taskEXIT_CRITICAL(&discMux);
    String out = String("{\"wcue\":1,\"dled\":1,\"role\":\"node\",\"name\":\"") + nodeId + "\",\"ip\":\"" +
                 localIp().toString() + "\",\"port\":80,\"fw\":\"" WCUE_FW_VERSION "\"}";
    discovery.writeTo((const uint8_t *)out.c_str(), out.length(), ip, port);
  }
  if ((int32_t)(now - nextFrame) >= 0) {  // 40 frames / s
    Lock lock;
    nextFrame += 25;  // on the 25 ms grid, so a slow frame doesn't lower the rate
    if ((int32_t)(now - nextFrame) >= 0) nextFrame = now + 25;  // too far behind: start again
    if (audioNew) {  // the box's sound, for the sound effects
      taskENTER_CRITICAL(&audioMux);
      wcue::AudioFrame f = audioLast;
      audioNew = false;
      taskEXIT_CRITICAL(&audioMux);
      client->audioAt = now ? now : 1;
      uint8_t b[16];
      for (int i = 0; i < 16; i++) b[i] = (uint8_t)(f.bands[i] * 255);
      wcue::setAudio(f.level * 255, b, f.beat, f.majorPeakHz, client->boxNow(now));
    }
    uint32_t t0 = micros();
    client->heapFree = ESP.getFreeHeap();
    client->frame(now);
    uint32_t t1 = micros();
    showFrame();
    uint32_t t2 = micros();
    client->work(t2 - t0, t2 - t1);
  }
}
