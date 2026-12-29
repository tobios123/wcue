// local_box.cpp -- the WCUE LED Box inside the WCUE LED app (local_box.h): the same
// Protocol, show files, box settings and Engine as the box and its PC build
// (src/pc/main_pc.cpp), with the app's messages in place of a WebSocket.

#include "local_box.h"

#include <ArduinoJson.h>
#include <sys/stat.h>

#include <chrono>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <memory>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "box_settings.h"
#include "node_hub.h"
#include "proto.h"
#include "show_engine.h"
#include "shows.h"

namespace fs = std::filesystem;

namespace {

constexpr int kApp = 1;  // the app's session

uint32_t nowMs() {
  using namespace std::chrono;
  return (uint32_t)duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

fs::path utf8(const std::string &s) {
#if defined(_WIN32)
  return fs::u8path(s);
#else
  return fs::path(s);
#endif
}

bool readFile(const fs::path &p, std::string &out) {
  std::ifstream f(p, std::ios::binary);
  if (!f) return false;
  std::stringstream b;
  b << f.rdbuf();
  out = b.str();
  return true;
}

// written to a .tmp first and moved over: a crash never leaves half a show
bool writeFile(const fs::path &p, const std::string &data) {
  std::error_code e;
  fs::create_directories(p.parent_path(), e);
  fs::path tmp = p;
  tmp += ".tmp";
  {
    std::ofstream f(tmp, std::ios::binary);
    f << data;
    if (!f) return false;
  }
  fs::rename(tmp, p, e);
  return !e;
}

// Show files in a folder (OPTIONS > SHOW FILES), as the PC build.
struct FolderShows : wcue::ShowFiles {
  fs::path dir;
  fs::path file(const std::string &n) { return dir / utf8(n + ".json"); }
  std::vector<std::string> list() override {
    std::vector<std::string> out;
    std::error_code e;
    for (auto &f : fs::directory_iterator(dir, e))
      if (f.path().extension() == ".json") out.push_back(f.path().stem().u8string());
    return out;
  }
  bool read(const std::string &n, std::string &out) override { return readFile(file(n), out); }
  bool write(const std::string &n, const std::string &data) override { return writeFile(file(n), data); }
  bool remove(const std::string &n) override {
    std::error_code e;
    return fs::remove(file(n), e);
  }
  bool rename(const std::string &a, const std::string &b) override {
    std::error_code e;
    if (fs::exists(file(b), e)) return false;
    fs::rename(file(a), file(b), e);
    return !e;
  }
  uint32_t saved(const std::string &n) override {
    struct stat s;
    return ::stat(file(n).u8string().c_str(), &s) == 0 ? (uint32_t)s.st_mtime : 0;
  }
  size_t size(const std::string &n) override {
    std::error_code e;
    auto s = fs::file_size(file(n), e);
    return e ? 0 : (size_t)s;
  }
};

struct Box;

// what the box sends, kept for the app to take (wcue_local_next)
struct QueueSink : wcue::Sink {
  std::deque<std::pair<int, std::string>> out;
  void text(int c, const std::string &m) override {
    if (c == kApp) out.emplace_back(1, m);
  }
  void binary(int c, const uint8_t *d, size_t n) override {
    if (c == kApp) out.emplace_back(2, std::string((const char *)d, n));
  }
  void close(int c) override {
    if (c == kApp) out.emplace_back(8, std::string());
  }
};

struct Box {
  fs::path dir;
  QueueSink sink;
  FolderShows shows;
  std::unique_ptr<wcue::Protocol> proto;
  std::unique_ptr<wcue::Engine> engine;
  std::unique_ptr<wcue::NodeHub> hub;
  bool settingsDirty = false;
  uint32_t nextFrame = 0, frames = 0;
  uint32_t seenEdits = 0, changedAt = 0, savedEdits = 0;
  uint8_t dmx[wcue::kUniverses][512] = {};
  std::pair<int, std::string> current;  // the message wcue_local_next handed out
  std::string reply;                    // wcue_local_api's body

  fs::path showFile() const { return dir / "show.json"; }
  fs::path settingsFile() const { return dir / "wcue_box.json"; }
  fs::path oldSettingsFile() const { return dir / "dled_box.json"; }  // until 2.1.6

  void saveShow() {
    wcue::StateStore &st = proto->state();
    JsonDocument d;
    st.showJson(d);
    std::string out;
    serializeJson(d, out);
    if (writeFile(showFile(), out)) savedEdits = st.edits();
  }

  // 2 s after the last change, as the box (not the dirty flag: SAVE to a show file clears that)
  void saveWhenQuiet(uint32_t now) {
    wcue::StateStore &st = proto->state();
    if (st.edits() == savedEdits) return;
    if (st.edits() != seenEdits) {
      seenEdits = st.edits();
      changedAt = now;
      return;
    }
    if (now - changedAt >= 2000) saveShow();
  }

  void saveSettings() {
    settingsDirty = false;
    JsonDocument d;
    wcue::boxSettingsJson(*proto, d);
    std::string out;
    serializeJson(d, out);
    writeFile(settingsFile(), out);
  }
};

Box *box = nullptr;

}  // namespace

WCUE_LOCAL_API int wcue_local_open(const char *dir) {
  if (box) wcue_local_close();
  box = new Box();
  Box &b = *box;
  b.dir = utf8(dir ? dir : ".");
  b.shows.dir = b.dir / "shows";
  std::error_code e;
  fs::create_directories(b.shows.dir, e);

  wcue::BoxInfo info;
  info.name = "This device";
  info.fw = "2.0.0";
  info.board = "app";
  // no "lib": PERSONALITY uses the app's own library; "local": no box, no output
  info.caps = {"dmx", "universes:4", "gdtf", "effects", "matrix", "local"};
  b.proto.reset(new wcue::Protocol(b.sink, info));
  b.engine.reset(new wcue::Engine(b.proto->state(), [](const std::string &p, JsonVariantConst v) {
    box->proto->change(p, v);
  }));
  b.engine->attach(*b.proto);
  b.proto->onShow = [](JsonVariantConst c) { return wcue::showCommand(*box->proto, box->shows, c); };
  b.hub.reset(new wcue::NodeHub(*b.proto, *b.engine, b.sink));
  b.proto->onBox = [](JsonVariantConst c) {
    std::string err;
    return box->hub->command(c, err) ? err : std::string();
  };
  b.proto->onSettings = [] { box->settingsDirty = true; };

  std::string s;
  if (readFile(b.settingsFile(), s) || readFile(b.oldSettingsFile(), s)) {
    JsonDocument d;
    if (!deserializeJson(d, s)) wcue::loadBoxSettings(*b.proto, d.as<JsonVariantConst>());
  }
  b.settingsDirty = false;
  if (readFile(b.showFile(), s)) {
    JsonDocument d;
    if (!deserializeJson(d, s)) b.proto->state().loadShow(d.as<JsonVariantConst>());
  }
  b.savedEdits = b.seenEdits = b.proto->state().edits();
  wcue::publishShows(*b.proto, b.shows);
  b.proto->opened(kApp, nowMs());
  return 0;
}

WCUE_LOCAL_API void wcue_local_close(void) {
  if (!box) return;
  if (box->proto->state().edits() != box->savedEdits) box->saveShow();
  if (box->settingsDirty) box->saveSettings();
  box->proto->closed(kApp);
  Box *b = box;
  box = nullptr;  // (the engine's change callback looks at it)
  b->hub.reset();
  b->engine.reset();
  b->proto.reset();
  delete b;
}

WCUE_LOCAL_API void wcue_local_text(const char *data, int n) {
  if (box && data && n > 0) box->proto->onText(kApp, data, (size_t)n, nowMs());
}

WCUE_LOCAL_API void wcue_local_binary(const uint8_t *data, int n) {
  if (box && data && n > 0) box->proto->onBinary(kApp, data, (size_t)n, nowMs());
}

WCUE_LOCAL_API void wcue_local_tick(void) {
  if (!box) return;
  Box &b = *box;
  uint32_t now = nowMs();
  b.proto->tick(now);
  if ((int32_t)(now - b.nextFrame) >= 0) {  // 40 frames / s, as the box
    b.nextFrame = now + 25;
    b.engine->tick(now);
    b.engine->render(now, b.dmx);
    b.hub->tick(now);
    if (b.frames++ % 4 == 0) {  // the DMX monitor and the live levels, 10 / s
      for (int u = 0; u < wcue::kUniverses; u++) b.proto->sendDmx((uint8_t)(u + 1), b.dmx[u]);
      b.proto->sendLive(b.engine->live(now));
    }
  }
  b.saveWhenQuiet(now);
  if (b.settingsDirty) b.saveSettings();
}

WCUE_LOCAL_API int wcue_local_next(int *kind, const uint8_t **data) {
  if (!box || box->sink.out.empty()) return -1;
  box->current = std::move(box->sink.out.front());
  box->sink.out.pop_front();
  if (kind) *kind = box->current.first;
  if (data) *data = (const uint8_t *)box->current.second.data();
  return (int)box->current.second.size();
}

WCUE_LOCAL_API int wcue_local_api(const char *method, const char *path, const char *body, int n, const char **out,
                                  int *outLen) {
  static std::string none;
  if (out) *out = none.c_str();
  if (outLen) *outLen = 0;
  if (!box || !method || !path) return 503;
  Box &b = *box;
  std::string m = method, p = path, in = body && n > 0 ? std::string(body, (size_t)n) : std::string();
  p = p.substr(0, p.find('?'));
  int code = 200;
  b.reply = "{\"t\":\"ok\"}";
  if (m == "GET" && p == "/api/show") {
    JsonDocument d;
    b.proto->state().showJson(d);
    b.reply.clear();
    serializeJson(d, b.reply);
  } else if (m == "PUT" && p == "/api/show") {  // a whole show (OPTIONS > IMPORT)
    JsonDocument d;
    if (in.empty() || deserializeJson(d, in)) {
      code = 400;
      b.reply = "{\"t\":\"err\",\"code\":\"value\",\"field\":\"json\"}";
    } else {
      b.proto->state().loadShow(d.as<JsonVariantConst>());
      b.proto->state().markEdited();
      b.proto->resync();
    }
  } else if (m == "GET" && p == "/api/backup") {  // R119: settings + show + show files
    JsonDocument d;
    wcue::backupJson(*b.proto, b.shows, d);
    b.reply.clear();
    serializeJson(d, b.reply);
  } else if (m == "PUT" && p == "/api/backup") {
    JsonDocument d;
    if (in.empty() || deserializeJson(d, in) || !wcue::restoreBackup(*b.proto, b.shows, d.as<JsonVariantConst>()).empty()) {
      code = 400;
      b.reply = "{\"t\":\"err\",\"code\":\"value\"}";
    }
  } else {
    code = 404;
    b.reply = "{\"t\":\"err\",\"code\":\"missing\"}";
  }
  if (out) *out = b.reply.c_str();
  if (outLen) *outLen = (int)b.reply.size();
  return code;
}
