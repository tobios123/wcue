// The WCUE LED Box's protocol (lib/proto) as a Windows program, for developing
// and testing the WCUE LED app without the board (env:pc in platformio.ini):
// a small WebSocket + HTTP server (no libraries), the same Protocol code as
// the box, a DMX test pattern for the DMX monitor.
//
//   python -m platformio run -e pc
//   .pio/build/pc/program.exe [--port 8080] [--show-file show.json]
//
// Then the app connects to localhost:8080; GET /api/show gives the show.

#include <winsock2.h>
#include <ws2tcpip.h>

#include <ArduinoJson.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "show_engine.h"
#include "net_out.h"
#include "proto.h"
#include "audio_glue.h"
#include "box_settings.h"
#include "dmx_input.h"
#include "node_hub.h"
#include "shows.h"
#include "fixlib.h"
#include "rdm_sim.h"

namespace {

uint32_t nowMs() {
  using namespace std::chrono;
  static const auto t0 = steady_clock::now();
  return (uint32_t)duration_cast<milliseconds>(steady_clock::now() - t0).count();
}

// --- SHA-1 and Base64, only for the WebSocket handshake --------------------------

std::string sha1(const std::string &in) {
  uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  std::string m = in;
  uint64_t bits = (uint64_t)in.size() * 8;
  m += (char)0x80;
  while (m.size() % 64 != 56) m += (char)0;
  for (int i = 7; i >= 0; i--) m += (char)((bits >> (8 * i)) & 0xff);
  auto rol = [](uint32_t v, int n) { return (v << n) | (v >> (32 - n)); };
  for (size_t off = 0; off < m.size(); off += 64) {
    uint32_t w[80];
    for (int i = 0; i < 16; i++)
      w[i] = (uint32_t)(uint8_t)m[off + 4 * i] << 24 | (uint32_t)(uint8_t)m[off + 4 * i + 1] << 16 |
             (uint32_t)(uint8_t)m[off + 4 * i + 2] << 8 | (uint32_t)(uint8_t)m[off + 4 * i + 3];
    for (int i = 16; i < 80; i++) w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (int i = 0; i < 80; i++) {
      uint32_t f, k;
      if (i < 20) f = (b & c) | (~b & d), k = 0x5A827999;
      else if (i < 40) f = b ^ c ^ d, k = 0x6ED9EBA1;
      else if (i < 60) f = (b & c) | (b & d) | (c & d), k = 0x8F1BBCDC;
      else f = b ^ c ^ d, k = 0xCA62C1D6;
      uint32_t t = rol(a, 5) + f + e + k + w[i];
      e = d, d = c, c = rol(b, 30), b = a, a = t;
    }
    h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e;
  }
  std::string out;
  for (uint32_t v : h)
    for (int i = 3; i >= 0; i--) out += (char)((v >> (8 * i)) & 0xff);
  return out;
}

std::string base64(const std::string &in) {
  static const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  size_t i = 0;
  for (; i + 2 < in.size(); i += 3) {
    uint32_t v = (uint8_t)in[i] << 16 | (uint8_t)in[i + 1] << 8 | (uint8_t)in[i + 2];
    out += t[v >> 18], out += t[(v >> 12) & 63], out += t[(v >> 6) & 63], out += t[v & 63];
  }
  if (i + 1 == in.size()) {
    uint32_t v = (uint8_t)in[i] << 16;
    out += t[v >> 18], out += t[(v >> 12) & 63], out += "==";
  } else if (i + 2 == in.size()) {
    uint32_t v = (uint8_t)in[i] << 16 | (uint8_t)in[i + 1] << 8;
    out += t[v >> 18], out += t[(v >> 12) & 63], out += t[(v >> 6) & 63], out += '=';
  }
  return out;
}

// --- connections ------------------------------------------------------------------

struct Conn {
  SOCKET s;
  bool ws = false, node = false;  // node: a WCUE LED Node on /node
  std::string in;
  bool closing = false;
};

std::map<int, Conn> conns;
int nextId = 1;

void rawSend(Conn &c, const std::string &d) {
  size_t off = 0;
  while (off < d.size()) {
    int n = send(c.s, d.data() + off, (int)(d.size() - off), 0);
    if (n <= 0) {
      c.closing = true;
      return;
    }
    off += n;
  }
}

void wsSend(int id, uint8_t opcode, const uint8_t *data, size_t n) {
  auto it = conns.find(id);
  if (it == conns.end() || !it->second.ws) return;
  std::string f;
  f += (char)(0x80 | opcode);
  if (n < 126) {
    f += (char)n;
  } else if (n < 65536) {
    f += (char)126, f += (char)(n >> 8), f += (char)(n & 0xff);
  } else {
    f += (char)127;
    for (int i = 7; i >= 0; i--) f += (char)((uint64_t)n >> (8 * i) & 0xff);
  }
  f.append((const char *)data, n);
  rawSend(it->second, f);
}

struct PcSink : wcue::Sink {
  void text(int c, const std::string &m) override { wsSend(c, 1, (const uint8_t *)m.data(), m.size()); }
  void binary(int c, const uint8_t *d, size_t n) override { wsSend(c, 2, d, n); }
  void close(int c) override {
    auto it = conns.find(c);
    if (it != conns.end()) it->second.closing = true;
  }
};

PcSink sink;
wcue::Protocol *proto;
wcue::Engine *engine;
wcue::NodeHub *hub;
std::string showFile, webDir;
wcue::DmxInput *input;
bool settingsDirty = false;

// box.json next to the show file: the box settings (R118, R119)
std::string settingsFile() {
  if (showFile.empty()) return "";
  size_t slash = showFile.find_last_of("/\\");
  return (slash == std::string::npos ? std::string() : showFile.substr(0, slash + 1)) + "wcue_box.json";
}
bool artnetOn = true, simAudio = false;

// Show files in a folder (OPTIONS > SHOW FILES).
struct FolderShows : wcue::ShowFiles {
  std::filesystem::path dir;
  int slowMs = 0;  // --slow-files: a write takes this long, as on the S3's flash
  std::filesystem::path file(const std::string &n) { return dir / (n + ".json"); }
  std::vector<std::string> list() override {
    std::vector<std::string> out;
    std::error_code e;
    for (auto &f : std::filesystem::directory_iterator(dir, e))
      if (f.path().extension() == ".json") out.push_back(f.path().stem().string());
    return out;
  }
  bool read(const std::string &n, std::string &out) override {
    std::ifstream f(file(n), std::ios::binary);
    if (!f) return false;
    std::stringstream b;
    b << f.rdbuf();
    out = b.str();
    return true;
  }
  bool write(const std::string &n, const std::string &data) override {
    std::error_code e;
    std::filesystem::create_directories(dir, e);
    std::ofstream f(file(n), std::ios::binary);
    f << data;
    if (slowMs) Sleep(slowMs);
    return (bool)f;
  }
  bool remove(const std::string &n) override {
    std::error_code e;
    return std::filesystem::remove(file(n), e);
  }
  bool rename(const std::string &a, const std::string &b) override {
    std::error_code e;
    if (std::filesystem::exists(file(b))) return false;
    std::filesystem::rename(file(a), file(b), e);
    return !e;
  }
};
FolderShows shows, libFiles;  // show files; the fixture library (fixlib.h)
wcue::FixLib fixLib(libFiles);
wcue::LibFeed libFeed;  // the show's fixture types on their way into the library

// The show's new fixture types into the library (as on the box, after each
// message or request); every client is told when that changed it.
void libCatchUp() {
  std::string types;
  if (!libFeed.take(types)) return;
  JsonDocument d;
  if (deserializeJson(d, types)) return;
  wcue::LibReply r;
  fixLib.add(d.as<JsonVariantConst>(), r);
  if (!r.changed.empty()) proto->libChanged(r.rev, r.changed);
}

std::string header(const std::string &req, const char *name) {
  std::string lower = req;
  for (char &ch : lower) ch = (char)tolower(ch);
  std::string key = std::string("\r\n") + name + ":";
  for (char &ch : key) ch = (char)tolower(ch);
  size_t p = lower.find(key);
  if (p == std::string::npos) return "";
  p += key.size();
  size_t e = req.find("\r\n", p);
  std::string v = req.substr(p, e - p);
  while (!v.empty() && v.front() == ' ') v.erase(0, 1);
  return v;
}

void httpReply(Conn &c, int code, const char *type, const std::string &body, const char *extra = "") {
  std::ostringstream o;
  o << "HTTP/1.1 " << code << (code == 200 ? " OK" : " Not Found") << "\r\nContent-Type: " << type << extra
    << "\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: " << body.size() << "\r\nConnection: close\r\n\r\n"
    << body;
  rawSend(c, o.str());
  c.closing = true;
}

std::string urlDecode(const std::string &s) {
  std::string out;
  for (size_t i = 0; i < s.size(); i++) {
    if (s[i] == '%' && i + 2 < s.size()) {
      out += (char)std::strtol(s.substr(i + 1, 2).c_str(), nullptr, 16);
      i += 2;
    } else {
      out += s[i] == '+' ? ' ' : s[i];
    }
  }
  return out;
}

void onHttp(int id, Conn &c) {
  size_t end = c.in.find("\r\n\r\n");
  if (end == std::string::npos) return;
  std::string req = c.in.substr(0, end + 2);
  c.in.erase(0, end + 4);
  std::string line = req.substr(0, req.find("\r\n"));
  bool nodeWs = line.rfind("GET /node", 0) == 0;
  if ((line.rfind("GET /ws", 0) == 0 || nodeWs) && !header(req, "Sec-WebSocket-Key").empty()) {
    std::string accept = base64(sha1(header(req, "Sec-WebSocket-Key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"));
    rawSend(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
               "Sec-WebSocket-Accept: " + accept + "\r\n\r\n");
    c.ws = true;
    c.node = nodeWs;
    if (nodeWs) hub->opened(id, nowMs());
    else proto->opened(id, nowMs());
    return;
  }
  if (line.rfind("OPTIONS ", 0) == 0) {  // CORS preflight (the app served from elsewhere)
    rawSend(c, "HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, PUT, "
               "POST\r\nAccess-Control-Allow-Headers: Content-Type\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    c.closing = true;
    return;
  }
  std::string body;
  if (line.rfind("PUT ", 0) == 0 || line.rfind("POST ", 0) == 0) {
    size_t len = (size_t)std::atol(header(req, "Content-Length").c_str());
    if (c.in.size() < len) {  // wait for the rest of the body
      c.in.insert(0, req + "\r\n");
      return;
    }
    body = c.in.substr(0, len);
    c.in.erase(0, len);
  }
  if (line.rfind("POST /update", 0) == 0) {  // firmware update: nothing to flash on a PC
    httpReply(c, 200, "application/json", "{\"t\":\"ok\"}");
    return;
  }
  if (line.rfind("POST /api/www", 0) == 0) {  // the app's web build, file by file, into --web
    std::string target = line.substr(5, line.find(' ', 5) - 5);
    if (webDir.empty()) return httpReply(c, 500, "application/json", "{}");
    if (target.find("clear=1") != std::string::npos) {
      std::error_code e;
      std::filesystem::remove_all(webDir, e);
      std::filesystem::create_directories(webDir, e);
    }
    size_t q = target.find("path=");
    if (q != std::string::npos) {
      size_t amp = target.find('&', q);
      std::string p = urlDecode(target.substr(q + 5, amp == std::string::npos ? std::string::npos : amp - q - 5));
      if (p.empty() || p[0] != '/' || p.find("..") != std::string::npos)
        return httpReply(c, 400, "application/json", "{}");
      std::error_code e;
      std::filesystem::create_directories(std::filesystem::path(webDir + p).parent_path(), e);
      std::ofstream f(webDir + p, std::ios::binary);
      f << body;
    }
    httpReply(c, 200, "application/json", "{}");
    return;
  }
  if (line.rfind("POST /api/lib", 0) == 0) {  // fixture types into the library (as on the box)
    JsonDocument d;
    wcue::LibReply r;
    std::string err = body.empty() || deserializeJson(d, body) ? "value" : fixLib.add(d["types"], r);
    if (err.empty() && !r.changed.empty()) proto->libChanged(r.rev, r.changed);
    httpReply(c, err.empty() ? 200 : 400, "application/json",
              err.empty() ? "{\"t\":\"ok\"," + r.body.substr(1) : "{\"t\":\"err\",\"code\":\"" + err + "\"}");
    return;
  }
  if (line.rfind("DELETE /api/lib", 0) == 0) {  // the library emptied (as on the box)
    wcue::LibReply r;
    std::string err = fixLib.clear(r);
    if (err.empty() && !r.changed.empty()) proto->libChanged(r.rev, r.changed);
    httpReply(c, err.empty() ? 200 : 400, "application/json",
              err.empty() ? "{\"t\":\"ok\"," + r.body.substr(1) : "{\"t\":\"err\",\"code\":\"" + err + "\"}");
    return;
  }
  if (line.rfind("PUT /api/show", 0) == 0) {  // a whole show (OPTIONS > IMPORT)
    JsonDocument d;
    if (body.empty() || deserializeJson(d, body)) {
      httpReply(c, 400, "application/json", "{\"t\":\"err\",\"code\":\"value\",\"field\":\"json\"}");
      return;
    }
    proto->state().loadShow(d.as<JsonVariantConst>());
    proto->state().markEdited();
    proto->resync();
    httpReply(c, 200, "application/json", "{\"t\":\"ok\"}");
    return;
  }
  if (line.rfind("GET /api/backup", 0) == 0) {  // R119: settings + show + show files
    JsonDocument d;
    wcue::backupJson(*proto, shows, d);
    std::string out;
    serializeJson(d, out);
    httpReply(c, 200, "application/json", out);
    return;
  }
  if (line.rfind("PUT /api/backup", 0) == 0) {
    JsonDocument d;
    if (body.empty() || deserializeJson(d, body) || !wcue::restoreBackup(*proto, shows, d.as<JsonVariantConst>()).empty()) {
      httpReply(c, 400, "application/json", "{\"t\":\"err\",\"code\":\"value\"}");
      return;
    }
    httpReply(c, 200, "application/json", "{\"t\":\"ok\"}");
    return;
  }
  if (line.rfind("GET /api/show", 0) == 0) {
    JsonDocument d;
    proto->state().showJson(d);
    std::string out;
    serializeJson(d, out);
    httpReply(c, 200, "application/json", out);
    return;
  }
  if (!webDir.empty() && line.rfind("GET /", 0) == 0) {  // the app's web build, as the box serves it
    std::string path = line.substr(4, line.find(' ', 4) - 4);
    path = path.substr(0, path.find('?'));
    if (path == "/") path = "/index.html";
    std::ifstream f(webDir + path, std::ios::binary);
    bool gz = false;
    if (!f) {  // the box's way: file.gz, sent as is with Content-Encoding: gzip
      f.open(webDir + path + ".gz", std::ios::binary);
      gz = (bool)f;
    }
    if (f && path.find("..") == std::string::npos) {
      std::stringstream b;
      b << f.rdbuf();
      auto ends = [&](const char *x) {
        size_t n = std::strlen(x);
        return path.size() >= n && path.compare(path.size() - n, n, x) == 0;
      };
      const char *type = ends(".html")                  ? "text/html"
                         : ends(".js") || ends(".mjs")  ? "text/javascript"
                         : ends(".json")                ? "application/json"
                         : ends(".css")                 ? "text/css"
                         : ends(".wasm")                ? "application/wasm"
                         : ends(".png")                 ? "image/png"
                         : ends(".ttf") || ends(".otf") ? "font/ttf"
                                                        : "application/octet-stream";
      httpReply(c, 200, type, b.str(), gz ? "\r\nContent-Encoding: gzip" : "");
      return;
    }
  }
  httpReply(c, line.rfind("GET / ", 0) == 0 ? 200 : 404, "text/plain",
            "WCUE LED Box (PC build): the WCUE LED app connects to ws://<this host>/ws\n");
}

void onWsData(int id, Conn &c) {
  for (;;) {
    if (c.in.size() < 2) return;
    const uint8_t *b = (const uint8_t *)c.in.data();
    uint8_t op = b[0] & 0x0f;
    bool masked = b[1] & 0x80;
    uint64_t n = b[1] & 0x7f;
    size_t pos = 2;
    if (n == 126) {
      if (c.in.size() < 4) return;
      n = (uint64_t)b[2] << 8 | b[3];
      pos = 4;
    } else if (n == 127) {
      if (c.in.size() < 10) return;
      n = 0;
      for (int i = 0; i < 8; i++) n = n << 8 | b[2 + i];
      pos = 10;
    }
    size_t need = pos + (masked ? 4 : 0) + (size_t)n;
    if (c.in.size() < need) return;
    std::string payload = c.in.substr(pos + (masked ? 4 : 0), (size_t)n);
    if (masked)
      for (size_t i = 0; i < payload.size(); i++) payload[i] ^= c.in[pos + (i & 3)];
    c.in.erase(0, need);
    uint32_t now = nowMs();
    if (c.node) {
      if (op == 1) hub->onText(id, payload.data(), payload.size(), now);
      else if (op == 2) hub->onBinary(id, (const uint8_t *)payload.data(), payload.size());
    } else if (op == 1) {
      proto->onText(id, payload.data(), payload.size(), now);
    } else if (op == 2) {
      proto->onBinary(id, (const uint8_t *)payload.data(), payload.size(), now);
    }
    else if (op == 8) c.closing = true;
    else if (op == 9) wsSend(id, 10, (const uint8_t *)payload.data(), payload.size());
  }
}

void loadShow() {
  if (showFile.empty()) return;
  std::ifstream f(showFile, std::ios::binary);
  if (!f) return;
  JsonDocument d;
  if (deserializeJson(d, f)) {
    std::printf("%s: not readable\n", showFile.c_str());
    return;
  }
  proto->state().loadShow(d.as<JsonVariantConst>());
  std::printf("show loaded from %s\n", showFile.c_str());
}

void saveWhenQuiet(uint32_t now) {
  static uint32_t seenRev = 0, changedAt = 0, savedEdits = 0;
  if (showFile.empty()) return;
  wcue::StateStore &st = proto->state();
  if (st.edits() == savedEdits) return;  // (not the dirty flag: SAVE to a show file clears that)
  if (st.edits() != seenRev) {
    seenRev = st.edits();
    changedAt = now;
    return;
  }
  if (now - changedAt < 2000) return;
  JsonDocument d;
  st.showJson(d);
  std::ofstream f(showFile, std::ios::binary);
  serializeJson(d, f);
  savedEdits = st.edits();
  std::printf("show saved to %s\n", showFile.c_str());
}

}  // namespace

// --sim-rdm N: N made-up RDM fixtures on a simulated DMX line (rdm_sim.h),
// answering about as fast as real ones (a few transactions a frame);
// --sim-rdm-real N: N named as real ones instead (to try the library link)
// --sim-rdm2 N: a second DMX output with N more
static wcue::rdm::SimLine rdmLine[2];
static wcue::rdm::Lines *rdmCtl;

static void rdmSteps() {
  int univ = rdmCtl->turn();
  for (int i = 0; i < 4 && univ && rdmCtl->step(univ); i++) {
  }
  if (!rdmCtl->takeChanged(nowMs())) return;
  JsonDocument d;
  rdmCtl->json(d);
  std::string body;
  serializeJson(d, body);
  proto->rdmChanged(body);
}

int main(int argc, char **argv) {
  int port = 8080, simRdm = 0, simRdm2 = 0, simRdmReal = 0;
  for (int i = 1; i + 1 < argc; i += 2) {
    if (!std::strcmp(argv[i], "--port")) port = std::atoi(argv[i + 1]);
    if (!std::strcmp(argv[i], "--show-file")) showFile = argv[i + 1];
    if (!std::strcmp(argv[i], "--shows")) shows.dir = argv[i + 1];
    if (!std::strcmp(argv[i], "--slow-files")) shows.slowMs = std::atoi(argv[i + 1]);
    if (!std::strcmp(argv[i], "--lib")) libFiles.dir = argv[i + 1];
    if (!std::strcmp(argv[i], "--web")) webDir = argv[i + 1];
    if (!std::strcmp(argv[i], "--artnet")) artnetOn = std::atoi(argv[i + 1]) != 0;
    if (!std::strcmp(argv[i], "--sim-audio")) simAudio = std::atoi(argv[i + 1]) != 0;
    if (!std::strcmp(argv[i], "--sim-rdm")) simRdm = std::atoi(argv[i + 1]);
    if (!std::strcmp(argv[i], "--sim-rdm-real")) simRdmReal = std::atoi(argv[i + 1]);
    if (!std::strcmp(argv[i], "--sim-rdm2")) simRdm2 = std::atoi(argv[i + 1]);
  }
  WSADATA wsa;
  WSAStartup(MAKEWORD(2, 2), &wsa);
  SOCKET ls = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  BOOL yes = TRUE;
  setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof yes);
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_ANY);
  addr.sin_port = htons((u_short)port);
  if (bind(ls, (sockaddr *)&addr, sizeof addr) || listen(ls, 8)) {
    std::printf("cannot listen on port %d\n", port);
    return 1;
  }
  wcue::BoxInfo info;
  info.name = "WCUE LED Box (PC)";
  info.fw = "2.0.0-dev";
  info.board = "PC";
  info.caps = {"dmx", "universes:4", "gdtf", "effects", "matrix", "audio", "lib"};
  if (simRdmReal > 0) simRdm = simRdmReal, simRdm2 = 0;
  if (simRdm > 0 || simRdm2 > 0) {
    const wcue::rdm::Uid self{0x7FF0, 0x50430001};
    rdmLine[0] = simRdmReal > 0 ? wcue::rdm::SimLine::real(simRdmReal) : wcue::rdm::SimLine::demo(simRdm + simRdm2);
    auto &all = rdmLine[0].devices;  // (the last ones on the second line)
    rdmLine[1].devices.assign(all.begin() + simRdm, all.end());
    all.resize(simRdm);
    rdmCtl = new wcue::rdm::Lines();
    rdmCtl->add(rdmLine[0], 1, self);
    if (simRdm2 > 0) {
      rdmCtl->add(rdmLine[1], 2, self);
      info.caps.push_back("xlr:2");
    }
    info.caps.push_back("rdm");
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
  if (libFiles.dir.empty()) libFiles.dir = "library";
  fixLib.begin();
  proto->onLib = [](JsonVariantConst c, wcue::LibReply &r) { return fixLib.command(c, r); };
  proto->onPushed = [](const std::string &path) { libFeed.seen(proto->state(), path); };
  engine = new wcue::Engine(proto->state(), [](const std::string &p, JsonVariantConst v) { proto->change(p, v); });
  engine->attach(*proto);
  if (shows.dir.empty()) shows.dir = "shows";
  proto->onShow = [](JsonVariantConst c) { return wcue::showCommand(*proto, shows, c); };
  hub = new wcue::NodeHub(*proto, *engine, sink);
  input = new wcue::DmxInput(*proto, *engine);
  proto->onSettings = [] { settingsDirty = true; };
  {  // the box settings
    std::ifstream f(settingsFile(), std::ios::binary);
    JsonDocument d;
    if (f && !deserializeJson(d, f)) wcue::loadBoxSettings(*proto, d.as<JsonVariantConst>());
    settingsDirty = false;
  }
  proto->onBox = [](JsonVariantConst c) {  // nodes: identify / test; the PC box: its dot blinks once
    std::string err;
    return hub->command(c, err) ? err : std::string();
  };
  loadShow();
  engine->resume(engine->startLook({}), nowMs());  // PROPS > On at start (the PC box keeps no live state)
  libFeed.seen(proto->state(), "");
  wcue::publishShows(*proto, shows);
  SOCKET udp = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  // DMX input (R114): Art-Net on 6454, sACN on 5568 (the input universe's group)
  auto bindUdp = [&](int p) {
    SOCKET so = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    setsockopt(so, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof yes);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons((u_short)p);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    bind(so, (sockaddr *)&a, sizeof a);
    u_long nb = 1;
    ioctlsocket(so, FIONBIO, &nb);
    return so;
  };
  SOCKET artIn = bindUdp(6454), sacnIn = bindUdp(5568);
  for (int uni = 1; uni <= 4; uni++) {  // sACN universes 1-4
    ip_mreq m{};
    m.imr_multiaddr.s_addr = htonl(0xefff0000u | (uint32_t)uni);
    m.imr_interface.s_addr = htonl(INADDR_ANY);
    setsockopt(sacnIn, IPPROTO_IP, IP_ADD_MEMBERSHIP, (const char *)&m, sizeof m);
  }
  // discovery: "WCUE?" (or "DLED?") on UDP 21330 gets one JSON line back
  SOCKET disc = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  {
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(21330);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    setsockopt(disc, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof yes);
    if (bind(disc, (sockaddr *)&a, sizeof a)) std::printf("discovery: UDP 21330 busy\n");
    u_long nb = 1;
    ioctlsocket(disc, FIONBIO, &nb);
  }
  setsockopt(udp, SOL_SOCKET, SO_BROADCAST, (const char *)&yes, sizeof yes);
  std::printf("WCUE LED Box (PC build) on port %d: ws://localhost:%d/ws\n", port, port);
  std::fflush(stdout);

  static uint8_t dmx[wcue::kUniverses][512] = {};
  uint32_t nextFrame = 0, frames = 0;
  uint8_t seq = 0;
  for (;;) {
    fd_set rd;
    FD_ZERO(&rd);
    FD_SET(ls, &rd);
    for (auto &kv : conns) FD_SET(kv.second.s, &rd);
    timeval tv{0, 10000};  // 10 ms
    select(0, &rd, nullptr, nullptr, &tv);
    if (FD_ISSET(ls, &rd)) {
      SOCKET s = accept(ls, nullptr, nullptr);
      if (s != INVALID_SOCKET) conns[nextId++] = Conn{s};
    }
    for (auto &kv : conns) {
      Conn &c = kv.second;
      if (!FD_ISSET(c.s, &rd)) continue;
      char buf[8192];
      int n = recv(c.s, buf, sizeof buf, 0);
      if (n <= 0) {
        c.closing = true;
        continue;
      }
      c.in.append(buf, n);
      if (c.ws) onWsData(kv.first, c);
      else onHttp(kv.first, c);
      libCatchUp();
    }
    uint32_t now = nowMs();
    proto->tick(now);
    {
      char q[600];  // also Art-Net / sACN for the input (R114)
      sockaddr_in from{};
      int fl = sizeof from;
      int k = recvfrom(disc, q, sizeof q, 0, (sockaddr *)&from, &fl);
      if (k >= 5 && (!std::memcmp(q, "WCUE?", 5) || !std::memcmp(q, "DLED?", 5))) {
        // the address the asker reached us on
        SOCKET t = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        sockaddr_in me{};
        int ml = sizeof me;
        connect(t, (sockaddr *)&from, sizeof from);
        getsockname(t, (sockaddr *)&me, &ml);
        closesocket(t);
        char ip[32];
        inet_ntop(AF_INET, &me.sin_addr, ip, sizeof ip);
        JsonDocument d;
        d["wcue"] = 1;
        d["dled"] = 1;  // apps of 2.1.6 and before
        d["role"] = "box";
        d["name"] = proto->state().get("box/name") | "WCUE LED Box (PC)";
        d["ip"] = ip;
        d["port"] = port;
        d["fw"] = "2.0.0-dev";
        d["proto"] = wcue::kProtoVersion;
        std::string out;
        serializeJson(d, out);
        sendto(disc, out.data(), (int)out.size(), 0, (sockaddr *)&from, fl);
      }
    }
    if ((int32_t)(now - nextFrame) >= 0) {  // 40 frames / s, as the box
      nextFrame = now + 25;
      if (simAudio) {  // no mic on a PC: 120 BPM for the triggers, effects and nodes
        static wcue::AudioFrame af;
        wcue::simulatedAudio(now, af);
        if (wcue::feedAudio(*proto, *engine, af, now)) {
          uint8_t pkt[wcue::kAudioPacketSize];
          wcue::audioPacket(af, pkt);
          sockaddr_in to{};
          to.sin_family = AF_INET;
          to.sin_port = htons(wcue::kAudioPort);
          to.sin_addr.s_addr = htonl(INADDR_BROADCAST);
          sendto(udp, (const char *)pkt, sizeof pkt, 0, (sockaddr *)&to, sizeof to);
        }
      }
      engine->tick(now);
      engine->render(now, dmx);
      hub->tick(now);
      if (rdmCtl) rdmSteps();
      seq = seq == 255 ? 1 : seq + 1;
      for (int u = 0; u < wcue::kUniverses; u++) {
        JsonVariantConst o = proto->state().get("outputs/" + std::to_string(u + 1));
        if (artnetOn && (o["artnet"] | (u == 0))) {  // Art-Net: universe 1 on by default
          uint8_t pkt[netout::kArtnetSize];
          size_t n = netout::artnetPacket(pkt, dmx[u], (uint16_t)(o["artnetUniverse"] | u), seq);
          sockaddr_in to{};
          to.sin_family = AF_INET;
          to.sin_port = htons(netout::kArtnetPort);
          to.sin_addr.s_addr = htonl(INADDR_BROADCAST);
          sendto(udp, (const char *)pkt, (int)n, 0, (sockaddr *)&to, sizeof to);
        }
      }
      if (frames++ % 4 == 0) {  // DMX monitor and live levels, 10 / s
        for (int u = 0; u < wcue::kUniverses; u++) proto->sendDmx((uint8_t)(u + 1), dmx[u]);
        proto->sendLive(engine->live(now));
      }
    }
    saveWhenQuiet(now);
    if (settingsDirty && !settingsFile().empty()) {
      settingsDirty = false;
      JsonDocument d;
      wcue::boxSettingsJson(*proto, d);
      std::ofstream f(settingsFile(), std::ios::binary);
      serializeJson(d, f);
    }
    for (int k = 0; k < 4; k++) {  // DMX input: Art-Net and sACN
      char b[700];
      int n = recv(artIn, b, sizeof b, 0);
      if (n > 0) input->packet((const uint8_t *)b, (size_t)n, true, now);
      n = recv(sacnIn, b, sizeof b, 0);
      if (n > 0) input->packet((const uint8_t *)b, (size_t)n, false, now);
    }
    for (auto it = conns.begin(); it != conns.end();) {
      if (it->second.closing) {
        if (it->second.ws && it->second.node) hub->closed(it->first);
        else if (it->second.ws) proto->closed(it->first);
        closesocket(it->second.s);
        it = conns.erase(it);
      } else {
        ++it;
      }
    }
  }
}
