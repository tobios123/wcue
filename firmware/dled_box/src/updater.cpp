#include "updater.h"

#include <Arduino.h>

#if defined(DLED_RELEASE_URL) && defined(DLED_RELEASE_KEY)

#include <LittleFS.h>
#include <Preferences.h>
#include <Update.h>
#include <esp_crt_bundle.h>
#include <esp_http_client.h>
#include <esp_ota_ops.h>
#include <esp_timer.h>
#include <mbedtls/sha256.h>

#include <atomic>
#include <functional>
#include <string>
#include <vector>

#include "flash_pace.h"
#include "release.h"
#include "signature.h"

namespace updater {

static constexpr char kKey[] = "-----BEGIN PUBLIC KEY-----\n" DLED_RELEASE_KEY "\n-----END PUBLIC KEY-----\n";
static constexpr size_t kPiece = 4096;     // a flash sector
static constexpr uint32_t kBlock = 65536;  // erased in one go
static constexpr uint32_t kLookMs = 5 * 60000;    // after the start: no new try later than this
static constexpr uint32_t kGiveUpMs = 15 * 60000;  // after the start: a slow download ends here, the lights go first again
static constexpr char kPart[] = "/www.part";        // a web app file on its way in
static constexpr char kDone[] = "/www.release";     // the version /www is at
static constexpr int kTries = 2;  // starts of one version that didn't last (one may be a power cut)

static std::string running;
static bool (*up)();
static void (*restartBox)();
static std::atomic<bool> writing{false};
static constexpr const char *kChannels[] = {"off", "stable", "test"};
static std::atomic<int> channel{0};

static portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;
static char sState[16] = "waiting", sVersion[24], sError[48];

static void say(const char *state, const std::string &error = "") {
  portENTER_CRITICAL(&mux);
  strlcpy(sState, state, sizeof sState);
  strlcpy(sError, error.c_str(), sizeof sError);
  portEXIT_CRITICAL(&mux);
}

bool busy() { return writing; }

// While it installs: no other update, and no pauses for the lights in the
// storage's work (flash_pace.h). Made before a look at Update.isRunning():
// /update looks at busy() before it begins.
struct Installing {
  Installing() { writing = true; }
  ~Installing() { writing = false; }
  FlashUrgent fast;
};

static bool late(uint32_t ms) { return esp_timer_get_time() / 1000 > ms; }  // since the start

void status(JsonObject o) {
  char st[sizeof sState], v[sizeof sVersion], e[sizeof sError];
  portENTER_CRITICAL(&mux);
  memcpy(st, sState, sizeof st);
  memcpy(v, sVersion, sizeof v);
  memcpy(e, sError, sizeof e);
  portEXIT_CRITICAL(&mux);
  o["channel"] = kChannels[channel];
  o["state"] = std::string(st);
  if (v[0]) o["version"] = std::string(v);
  if (e[0]) o["error"] = std::string(e);
}

class Sha {
 public:
  Sha() {
    mbedtls_sha256_init(&c_);
    mbedtls_sha256_starts(&c_, 0);
  }
  ~Sha() { mbedtls_sha256_free(&c_); }
  void add(const uint8_t *d, size_t n) { mbedtls_sha256_update(&c_, d, n); }
  std::string hex() {
    uint8_t h[32];
    char t[65];
    mbedtls_sha256_finish(&c_, h);
    for (int i = 0; i < 32; i++) snprintf(t + 2 * i, 3, "%02x", h[i]);
    return t;
  }

 private:
  mbedtls_sha256_context c_;
};

using Sink = std::function<bool(const uint8_t *, size_t)>;

// GET [url] in pieces of kPiece (the last one shorter). GitHub sends a
// release's files on to another host. With [range] ("bytes=0-99") only that
// part, [max] bytes long. "" when all of it came, else why not.
static std::string get(const std::string &url, uint32_t max, uint8_t *buf, const Sink &sink,
                       const std::string &range = "") {
  esp_http_client_config_t cfg = {};
  cfg.url = url.c_str();
  cfg.crt_bundle_attach = esp_crt_bundle_attach;
  cfg.timeout_ms = 15000;
  cfg.buffer_size = 2048;
  cfg.buffer_size_tx = 2048;  // the other host's address is ~900 characters
  cfg.user_agent = "box-updater";
  esp_http_client_handle_t h = esp_http_client_init(&cfg);
  if (!h) return "memory";
  if (!range.empty() && esp_http_client_set_header(h, "Range", range.c_str()) != ESP_OK) {  // stays for the next host
    esp_http_client_cleanup(h);
    return "memory";
  }
  std::string err = "redirects";
  for (int hop = 0; hop < 5; hop++) {
    if (esp_http_client_open(h, 0) != ESP_OK) {
      err = "connect";
      break;
    }
    int64_t len = esp_http_client_fetch_headers(h);
    int code = esp_http_client_get_status_code(h);
    if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
      bool ok = esp_http_client_set_redirection(h) == ESP_OK;
      esp_http_client_close(h);
      if (ok) continue;
      break;
    }
    if (code != (range.empty() ? 200 : 206)) {  // 200 to a range: the whole file, from its start
      err = "http " + std::to_string(code);
      break;
    }
    if (len > (int64_t)max) {
      err = "too big";
      break;
    }
    if (!range.empty() && len != (int64_t)max) {
      err = "range";
      break;
    }
    uint32_t total = 0;
    size_t have = 0;
    err = "";
    for (;;) {
      if (late(kGiveUpMs)) {
        err = "too slow";
        break;
      }
      int n = esp_http_client_read(h, (char *)buf + have, kPiece - have);
      if (n < 0) err = "read";
      if (n <= 0) break;
      have += n;
      total += n;
      if (total > max) {
        err = "too big";
        break;
      }
      if (have == kPiece) {
        if (!sink(buf, have)) {
          err = "write";
          break;
        }
        have = 0;
      }
    }
    if (err.empty() && !esp_http_client_is_complete_data_received(h)) err = "cut off";
    if (err.empty() && have && !sink(buf, have)) err = "write";
    break;
  }
  esp_http_client_cleanup(h);
  return err;
}

static std::string assetUrl(const dled::Release &r, const std::string &name) {
  // a test release's files are always under the tag "test" (one, made again
  // for every branch build), a stable one's under its own
  return std::string(DLED_RELEASE_URL "download/") + (r.channel == "test" ? "test" : "v" + r.versionText) + "/" + name;
}

// One file of the release: its own, or its part of the one they are all in.
static std::string fetch(const dled::Release &r, const dled::ReleaseFile &f, uint8_t *buf, const Sink &sink) {
  std::string range;
  if (f.packed) range = "bytes=" + std::to_string(f.at) + "-" + std::to_string(f.at + f.size - 1);
  return get(assetUrl(r, f.name), f.size, buf, sink, range);
}

// The firmware into the other slot; it runs from the next start on.
// The next piece of a slot, erased a 64 KB block at a time: a sector at a time
// is far slower, and the whole slot at once (esp_ota_begin with the size)
// stops the box for 7 s, half of its watchdog's patience.
static bool writeSlot(const esp_partition_t *p, uint32_t at, const uint8_t *d, size_t n) {
  if (at % kBlock == 0 && esp_partition_erase_range(p, at, std::min(kBlock, p->size - at)) != ESP_OK) return false;
  return esp_partition_write(p, at, d, n) == ESP_OK;
}

static std::string firmware(const dled::Release &r, uint8_t *buf) {
  Installing now;
  const esp_partition_t *p = esp_ota_get_next_update_partition(nullptr);
  if (!p || r.fw.size > p->size) return "no slot";
  if (Update.isRunning()) return "another update";
  if (esp_ota_get_boot_partition() != esp_ota_get_running_partition()) return "slot in use";  // the next start's
  Sha sha;
  uint32_t got = 0;
  std::string err = fetch(r, r.fw, buf, [&](const uint8_t *d, size_t n) {
    sha.add(d, n);
    bool ok = writeSlot(p, got, d, n);
    got += n;
    vTaskDelay(1);
    return ok;
  });
  if (err.empty() && (got != r.fw.size || sha.hex() != r.fw.sha256)) err = "hash";
  if (!err.empty()) return err;
  // counted before it can start: a version that never lasts is not fetched for ever
  Preferences pr;
  if (!pr.begin("updater", false)) return "nvs";
  std::string v = pr.getString("tried", "").c_str();
  int n = v == r.versionText ? pr.getInt("tries", 0) + 1 : 1;
  bool kept = pr.putInt("tries", n) && pr.putString("tried", r.versionText.c_str());
  pr.end();
  if (!kept) return "nvs";
  return esp_ota_set_boot_partition(p) == ESP_OK ? "" : "boot";  // checks the image itself too
}

static bool triedEnough(const std::string &version) {
  Preferences pr;
  if (!pr.begin("updater", true)) return false;  // nothing kept yet
  bool enough = version == pr.getString("tried", "").c_str() && pr.getInt("tries", 0) >= kTries;
  pr.end();
  return enough;
}

static std::string fileHash(const std::string &path, uint8_t *buf) {
  if (!LittleFS.exists(path.c_str())) return "";
  File f = LittleFS.open(path.c_str(), "r");
  if (!f || f.isDirectory()) return "";
  Sha sha;
  size_t n;
  while ((n = f.read(buf, kPiece)) > 0) {
    sha.add(buf, n);
    vTaskDelay(1);
  }
  f.close();
  return sha.hex();
}

static void listFiles(const std::string &dir, std::vector<std::string> &out) {
  File d = LittleFS.open(dir.c_str(), "r");
  if (!d || !d.isDirectory()) return;
  for (File f = d.openNextFile(); f; f = d.openNextFile()) {
    std::string p = f.path();
    bool sub = f.isDirectory();
    f.close();
    if (sub) listFiles(p, out);
    else out.push_back(p);
  }
}

static constexpr uint32_t kReserve = 256 << 10;  // left for the shows

static std::string slotHash(const esp_partition_t *p, uint32_t size, uint8_t *buf) {
  Sha sha;
  for (uint32_t at = 0; at < size; at += kPiece) {
    uint32_t n = std::min<uint32_t>(kPiece, size - at);
    if (esp_partition_read(p, at, buf, n) != ESP_OK) return "";
    sha.add(buf, n);
    vTaskDelay(1);
  }
  return sha.hex();
}

// The web app to the release's, in two halves, so that a power cut never
// leaves an app of old and new files for longer than the next start:
//   1. fetch: every changed file next to the old app (kNew, by its place in
//      the release) or, one too large for that (CanvasKit, 2.9 MB), in the
//      other app slot; checked; then the signed release itself as kPlan.
//   2. commit: the files into their places. It needs no network and can be
//      done again: a start that finds kPlan goes on with it first.
static constexpr char kNew[] = "/www.new";
static constexpr char kPlan[] = "/www.plan";

static std::string staged(size_t i) { return std::string(kNew) + "/" + std::to_string(i); }

static void dropPlan() {
  LittleFS.remove(kPlan);
  std::vector<std::string> left;
  if (LittleFS.exists(kNew)) listFiles(kNew, left);
  for (const std::string &p : left) LittleFS.remove(p.c_str());
  LittleFS.rmdir(kNew);
}

static uint32_t fsFree() { return LittleFS.totalBytes() - LittleFS.usedBytes(); }

static size_t indexOf(const dled::Release &r, const std::string &path) {
  size_t i = 0;
  while (i < r.www.size() && r.www[i].path != path) i++;
  return i;
}

static std::string toSlot(const dled::Release &r, const dled::ReleaseFile &w, uint8_t *buf) {
  const esp_partition_t *p = esp_ota_get_next_update_partition(nullptr);
  if (!p || w.size > p->size) return "no slot";
  if (esp_ota_get_boot_partition() != esp_ota_get_running_partition()) return "slot in use";  // the next start's
  if (Update.isRunning()) return "another update";
  if (slotHash(p, w.size, buf) == w.sha256) return "";
  uint32_t at = 0;
  std::string err = fetch(r, w, buf, [&](const uint8_t *d, size_t n) {
    bool ok = writeSlot(p, at, d, n);
    at += n;
    vTaskDelay(1);
    return ok;
  });
  if (!err.empty()) return err;
  return at == w.size && slotHash(p, w.size, buf) == w.sha256 ? "" : "hash";
}

// From the slot into its place: the old copy goes first, there is no room for both.
static std::string fromSlot(const dled::ReleaseFile &w, const std::string &to, uint8_t *buf) {
  const esp_partition_t *p = esp_ota_get_next_update_partition(nullptr);
  if (!p || w.size > p->size || slotHash(p, w.size, buf) != w.sha256) return "slot";
  LittleFS.remove(kPart);
  uint32_t old = 0;
  if (LittleFS.exists(to.c_str())) {
    File f = LittleFS.open(to.c_str(), "r");
    old = f ? f.size() : 0;
  }
  if (fsFree() + old < w.size + kReserve) return "no room";
  if (old && !LittleFS.remove(to.c_str())) return "remove";
  File f = LittleFS.open(kPart, "w", true);
  if (!f) return "file";
  for (uint32_t at = 0; at < w.size; at += kPiece) {
    uint32_t n = std::min<uint32_t>(kPiece, w.size - at);
    if (esp_partition_read(p, at, buf, n) != ESP_OK || f.write(buf, n) != n) return "write";
    vTaskDelay(1);
  }
  f.close();
  return fileHash(kPart, buf) == w.sha256 ? "" : "hash";
}

static bool place(const std::string &from, const std::string &to) {
  for (size_t i = 1; (i = to.find('/', i)) != std::string::npos; i++) LittleFS.mkdir(to.substr(0, i).c_str());
  return LittleFS.rename(from.c_str(), to.c_str());
}

static std::string commit(const dled::Release &r, uint8_t *buf) {
  std::vector<dled::ReleaseFile> large;
  auto have = [&](const std::string &p) { return fileHash("/www" + p, buf); };
  for (const dled::ReleaseFile &w : dled::changedFiles(r, have)) {
    std::string from = staged(indexOf(r, w.path));
    if (!LittleFS.exists(from.c_str())) large.push_back(w);
    else if (fileHash(from, buf) != w.sha256) return "hash";
    else if (!place(from, "/www" + w.path)) return "rename";
  }
  for (const dled::ReleaseFile &w : large) {  // after the renames: their old copies made room
    std::string err = fromSlot(w, "/www" + w.path, buf);
    if (err.empty() && !place(kPart, "/www" + w.path)) err = "rename";
    if (!err.empty()) return err;
  }
  std::vector<std::string> all;
  listFiles("/www", all);
  for (std::string &p : all) p.erase(0, 4);  // "/www"
  for (const std::string &p : dled::leftFiles(r, all)) LittleFS.remove(("/www" + p).c_str());
  File f = LittleFS.open(kDone, "w", true);
  if (!f || f.print(r.versionText.c_str()) != r.versionText.size()) return "file";
  f.close();
  dropPlan();
  return "";
}

// The program itself, whose files belong together; the others (fonts, the
// open library, icons, texts) work with an older or a newer one too.
static bool program(const std::string &path) {
  return path.compare(0, 8, "/assets/") != 0 || path.find("Manifest") != std::string::npos;
}

static bool isStaged(const dled::Release &r, const dled::ReleaseFile &w, uint8_t *buf) {
  std::string p = staged(indexOf(r, w.path));
  return LittleFS.exists(p.c_str()) && fileHash(p, buf) == w.sha256;
}

static std::string stage(const dled::Release &r, const dled::ReleaseFile &w, uint8_t *buf) {
  if (isStaged(r, w, buf)) return "";
  std::string to = staged(indexOf(r, w.path));
  File f = LittleFS.open(to.c_str(), "w", true);
  if (!f) return "file";
  std::string err = fetch(r, w, buf, [&](const uint8_t *d, size_t n) {
    bool ok = f.write(d, n) == n;
    vTaskDelay(1);
    return ok;
  });
  f.close();
  if (err.empty() && !isStaged(r, w, buf)) err = "hash";  // as it is on the flash
  return err;
}

static std::string webApp(const dled::Release &r, const std::string &text, uint8_t *buf) {
  {
    File f = LittleFS.exists(kDone) ? LittleFS.open(kDone, "r") : File();
    if (f && f.readString() == r.versionText.c_str()) return "";
  }
  Installing now;
  say("web app");
  LittleFS.remove(kPart);
  LittleFS.remove(kPlan);  // (the files a cut-off fetch left are used again)
  LittleFS.mkdir(kNew);
  std::vector<dled::ReleaseFile> todo;
  std::string slot;  // the one that goes through the slot: the largest, when they don't all fit
  for (bool apart = false;; apart = true) {
    todo = dled::changedFiles(r, [&](const std::string &p) { return fileHash("/www" + p, buf); });
    uint32_t need = 0, room = fsFree();
    const dled::ReleaseFile *big = nullptr;
    for (const dled::ReleaseFile &w : todo) {
      if (isStaged(r, w, buf)) continue;
      need += w.size;
      if (!big || w.size > big->size) big = &w;
    }
    if (need + kReserve <= room) break;
    if (big && need - big->size + kReserve <= room) {
      slot = big->path;
      break;
    }
    if (apart) return "no room";
    // too much at once: the files that aren't the program go in place one by
    // one, the program after that in one go
    for (const dled::ReleaseFile &w : todo) {
      if (program(w.path)) continue;
      if (!isStaged(r, w, buf) && w.size + kReserve > fsFree()) return "no room";
      std::string err = stage(r, w, buf);
      if (err.empty() && !place(staged(indexOf(r, w.path)), "/www" + w.path)) err = "rename";
      if (!err.empty()) return err;
    }
  }
  for (const dled::ReleaseFile &w : todo) {
    std::string err;
    if (w.path == slot) {
      LittleFS.remove(staged(indexOf(r, w.path)).c_str());
      err = toSlot(r, w, buf);
    } else {
      err = stage(r, w, buf);
    }
    if (!err.empty()) return err;
  }
  File f = LittleFS.open(kPart, "w", true);
  if (!f || f.write((const uint8_t *)text.data(), text.size()) != text.size()) return "file";
  f.close();
  if (!LittleFS.rename(kPart, kPlan)) return "rename";
  return commit(r, buf);
}

static std::string readChecked(const std::string &text, dled::Release &r) {
  return dled::readRelease(text, "esp32-s3-eth",
                           [](const uint8_t *d, size_t n, const uint8_t *s, size_t sn) {
                             return dled::verifySignature(kKey, d, n, s, sn);
                           },
                           r);
}

// A web app whose files were all here when the power went: finished, without
// the network. One of another version than runs now is thrown away.
static void finishPlan(uint8_t *buf) {
  if (!LittleFS.exists(kPlan)) return;
  Installing busyNow;
  std::string text;
  {
    File f = LittleFS.open(kPlan, "r");
    size_t n;
    while (f && text.size() <= dled::kMaxRelease && (n = f.read(buf, kPiece)) > 0) text.append((const char *)buf, n);
  }
  dled::Release r;
  dled::Version now;
  if (!readChecked(text, r).empty() || !dled::parseVersion(running, now) || dled::compareVersions(r.version, now) != 0) {
    dropPlan();
    return;
  }
  say("web app");
  std::string err = commit(r, buf);
  if (!err.empty()) LittleFS.remove(kPlan);  // the look fetches what is missing
  say(err.empty() ? "current" : "failed", err.empty() ? "" : "web app: " + err);
}

// The release file under [where] of the releases, read and checked.
static std::string release(const char *where, dled::Release &r, std::string &file, uint8_t *buf) {
  file.clear();
  std::string err = get(std::string(DLED_RELEASE_URL) + where + "/" + dled::kProduct + ".release", dled::kMaxRelease,
                        buf, [&](const uint8_t *d, size_t n) {
                          file.append((const char *)d, n);
                          return true;
                        });
  return err.empty() ? readChecked(file, r) : err;
}

// One look. True: done (nothing to do, or done it); false: again soon.
static bool look(uint8_t *buf) {
  bool test = channel == 2;
  say("checking");
  dled::Release r;
  std::string text, err = release("latest/download", r, text, buf);
  if (test) {  // the newer of the two
    dled::Release t;
    std::string other, e = release("download/test", t, other, buf);
    if (e.empty() && (!err.empty() || dled::compareVersions(t.version, r.version) > 0)) {
      r = t;
      text = other;
      err = "";
    }
  }
  if (!err.empty()) {
    say("failed", "release: " + err);
    return false;
  }
  portENTER_CRITICAL(&mux);
  strlcpy(sVersion, r.versionText.c_str(), sizeof sVersion);
  portEXIT_CRITICAL(&mux);
  dled::Version now;
  if (dled::wanted(r, running, test)) {
    if (triedEnough(r.versionText)) {
      say("refused", "didn't last");  // went back to the old version each time
      return true;
    }
    say("loading");
    err = firmware(r, buf);
    say(err.empty() ? "ready" : "failed", err.empty() ? "" : "firmware: " + err);
    if (err.empty()) restartBox();  // into it; its web app follows after that start
    return err.empty();
  }
  // the web app follows its own firmware only
  if (dled::parseVersion(running, now) && dled::compareVersions(r.version, now) == 0) {
    err = webApp(r, text, buf);
    if (!err.empty()) {
      say("failed", "web app: " + err);
      return false;
    }
  }
  say("current");
  return true;
}

// Only at the start, and at full speed: the lights may wait here (decided
// 2026-12-28: new versions come out before the bar opens). The show runs from
// the first second all the same; only a real download holds the lights up.
static void work(uint8_t *buf) {
  finishPlan(buf);
  if (channel == 0) return say("off");
  while (!late(kLookMs)) {
    // the router may start together with the box
    if (up() && look(buf)) return;
    vTaskDelay(pdMS_TO_TICKS(up() ? 15000 : 1000));
  }
  if (!up()) say("failed", "no network");
}

static void task(void *) {
  uint8_t *buf = (uint8_t *)heap_caps_malloc(kPiece, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
  try {
    if (buf) work(buf);
    else say("failed", "memory");
  } catch (const std::bad_alloc &) {
    say("failed", "memory");
  }
  free(buf);
  vTaskDelete(nullptr);
}

void begin(const char *version, bool (*netUp)(), void (*restart)()) {
  running = version;
  up = netUp;
  restartBox = restart;
  Preferences pr;
  if (pr.begin("updater", true)) {
    int c = pr.getInt("channel", 0);
    channel = c >= 0 && c <= 2 ? c : 0;
    pr.end();
  }
  xTaskCreatePinnedToCore(task, "updater", 10240, nullptr, 1, nullptr, 0);  // TLS needs the stack
}

bool setChannel(const char *name) {
  for (int i = 0; i < 3; i++) {
    if (strcmp(name, kChannels[i])) continue;
    Preferences pr;
    if (!pr.begin("updater", false)) return false;
    pr.remove("tried");  // set by hand: a version that didn't last may be tried again
    bool ok = pr.putInt("channel", i) > 0;
    pr.end();
    if (!ok) return false;
    channel = i;  // counts from the next start on: nothing is fetched while a show runs
    say(i ? "next start" : "off");
    return true;
  }
  return false;
}

}  // namespace updater

#else

namespace updater {
void begin(const char *, bool (*)(), void (*)()) {}
bool busy() { return false; }
bool setChannel(const char *) { return false; }
void status(JsonObject o) { o["state"] = "off"; }
}  // namespace updater

#endif
