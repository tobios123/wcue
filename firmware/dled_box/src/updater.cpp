#include "updater.h"

#include <Arduino.h>

#if defined(DLED_RELEASE_URL) && defined(DLED_RELEASE_KEY)

#include <LittleFS.h>
#include <Preferences.h>
#include <Update.h>
#include <esp_crt_bundle.h>
#include <esp_http_client.h>
#include <esp_ota_ops.h>
#include <mbedtls/sha256.h>

#include <atomic>
#include <functional>
#include <set>
#include <string>
#include <vector>

#include "release.h"
#include "signature.h"

namespace updater {

static constexpr char kKey[] = "-----BEGIN PUBLIC KEY-----\n" DLED_RELEASE_KEY "\n-----END PUBLIC KEY-----\n";
static constexpr size_t kPiece = 4096;     // a flash sector
static constexpr uint32_t kPauseMs = 400;  // after each piece written: the flash stalls both cores, the lights go first
static constexpr char kPart[] = "/www.part";        // a web app file on its way in
static constexpr char kDone[] = "/www.release";     // the version /www is at
static constexpr int kTries = 2;  // starts of one version that didn't last (one may be a power cut)

static std::string running;
static bool (*up)();
static std::atomic<bool> writing{false};
static TaskHandle_t self;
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
// release's files on to another host. "" when all of it came, else why not.
static std::string get(const std::string &url, uint32_t max, uint8_t *buf, const Sink &sink) {
  esp_http_client_config_t cfg = {};
  cfg.url = url.c_str();
  cfg.crt_bundle_attach = esp_crt_bundle_attach;
  cfg.timeout_ms = 15000;
  cfg.buffer_size = 2048;
  cfg.buffer_size_tx = 2048;  // the other host's address is ~900 characters
  cfg.user_agent = "box-updater";
  esp_http_client_handle_t h = esp_http_client_init(&cfg);
  if (!h) return "memory";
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
    if (code != 200) {
      err = "http " + std::to_string(code);
      break;
    }
    if (len > (int64_t)max) {
      err = "too big";
      break;
    }
    uint32_t total = 0;
    size_t have = 0;
    err = "";
    for (;;) {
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

// The firmware into the other slot; it runs from the next start on.
static std::string firmware(const dled::Release &r, uint8_t *buf) {
  const esp_partition_t *p = esp_ota_get_next_update_partition(nullptr);
  if (!p || r.fw.size > p->size) return "no slot";
  writing = true;  // before the look at Update: /update looks at busy() before it begins
  struct Done {
    ~Done() { writing = false; }
  } done;
  if (Update.isRunning()) return "another update";
  esp_ota_handle_t h = 0;
  if (esp_ota_begin(p, OTA_WITH_SEQUENTIAL_WRITES, &h) != ESP_OK) return "slot";
  Sha sha;
  uint32_t got = 0;
  std::string err = get(assetUrl(r, r.fw.name), r.fw.size, buf, [&](const uint8_t *d, size_t n) {
    sha.add(d, n);
    got += n;
    bool ok = esp_ota_write(h, d, n) == ESP_OK;
    vTaskDelay(pdMS_TO_TICKS(kPauseMs));
    return ok;
  });
  if (err.empty() && (got != r.fw.size || sha.hex() != r.fw.sha256)) err = "hash";
  if (!err.empty()) {
    esp_ota_abort(h);
    return err;
  }
  if (esp_ota_end(h) != ESP_OK) return "image";  // checks the image itself too
  // counted before it can start: a version that never lasts is not fetched for ever
  Preferences pr;
  if (!pr.begin("updater", false)) return "nvs";
  std::string v = pr.getString("tried", "").c_str();
  int n = v == r.versionText ? pr.getInt("tries", 0) + 1 : 1;
  bool kept = pr.putInt("tries", n) && pr.putString("tried", r.versionText.c_str());
  pr.end();
  if (!kept) return "nvs";
  return esp_ota_set_boot_partition(p) == ESP_OK ? "" : "boot";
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
    vTaskDelay(pdMS_TO_TICKS(5));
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

static constexpr uint32_t kLarge = 256 << 10;    // smaller ones always fit twice
static constexpr uint32_t kReserve = 256 << 10;  // left for the shows

static std::string slotHash(const esp_partition_t *p, uint32_t size, uint8_t *buf) {
  Sha sha;
  for (uint32_t at = 0; at < size; at += kPiece) {
    uint32_t n = std::min<uint32_t>(kPiece, size - at);
    if (esp_partition_read(p, at, buf, n) != ESP_OK) return "";
    sha.add(buf, n);
    vTaskDelay(pdMS_TO_TICKS(5));
  }
  return sha.hex();
}

// A file too large to stand next to its old copy (CanvasKit, 2.9 MB): first
// into the other app slot and checked there, then the old copy goes and this
// one is written from the slot. Only those 2 minutes the box is without the
// file; a power cut in them costs no second download.
static std::string viaSlot(const dled::Release &r, const dled::ReleaseFile &w, const std::string &to, uint8_t *buf) {
  const esp_partition_t *p = esp_ota_get_next_update_partition(nullptr);
  if (!p || w.size > p->size) return "no slot";
  if (esp_ota_get_boot_partition() != esp_ota_get_running_partition()) return "slot in use";  // the next start's
  writing = true;
  struct Done {
    ~Done() { writing = false; }
  } done;
  if (Update.isRunning()) return "another update";
  if (slotHash(p, w.size, buf) != w.sha256) {
    uint32_t at = 0;
    std::string err = get(assetUrl(r, w.name), w.size, buf, [&](const uint8_t *d, size_t n) {
      bool ok = esp_partition_erase_range(p, at, kPiece) == ESP_OK && esp_partition_write(p, at, d, n) == ESP_OK;
      at += n;
      vTaskDelay(pdMS_TO_TICKS(kPauseMs));
      return ok;
    });
    if (!err.empty()) return err;
    if (at != w.size || slotHash(p, w.size, buf) != w.sha256) return "hash";
  }
  uint32_t old = 0;
  if (LittleFS.exists(to.c_str())) {
    File f = LittleFS.open(to.c_str(), "r");
    old = f ? f.size() : 0;
  }
  if (LittleFS.totalBytes() - LittleFS.usedBytes() + old < w.size + kReserve) return "no room";
  if (old && !LittleFS.remove(to.c_str())) return "remove";
  File f = LittleFS.open(kPart, "w", true);
  if (!f) return "file";
  for (uint32_t at = 0; at < w.size; at += kPiece) {
    uint32_t n = std::min<uint32_t>(kPiece, w.size - at);
    if (esp_partition_read(p, at, buf, n) != ESP_OK || f.write(buf, n) != n) return "write";
    vTaskDelay(pdMS_TO_TICKS(150));
  }
  return "";
}

// The web app to the release's: each file next to the old one, checked, then
// in its place, so a power cut leaves every file whole, old or new.
static std::string webApp(const dled::Release &r, uint8_t *buf) {
  {
    File f = LittleFS.exists(kDone) ? LittleFS.open(kDone, "r") : File();
    if (f && f.readString() == r.versionText.c_str()) return "";
  }
  say("web app");
  for (const dled::ReleaseFile &w : dled::changedFiles(r, [&](const std::string &p) { return fileHash("/www" + p, buf); })) {
    std::string to = "/www" + w.path, err;
    LittleFS.remove(kPart);  // one that a power cut left
    if (w.size > kLarge && LittleFS.totalBytes() - LittleFS.usedBytes() < w.size + kReserve) {
      err = viaSlot(r, w, to, buf);
    } else {
      File f = LittleFS.open(kPart, "w", true);
      if (!f) return "file";
      err = get(assetUrl(r, w.name), w.size, buf, [&](const uint8_t *d, size_t n) {
        bool ok = f.write(d, n) == n;
        vTaskDelay(pdMS_TO_TICKS(kPauseMs));
        return ok;
      });
    }
    if (err.empty() && fileHash(kPart, buf) != w.sha256) err = "hash";  // as it is on the flash
    if (err.empty()) {
      for (size_t i = 1; (i = to.find('/', i)) != std::string::npos; i++) LittleFS.mkdir(to.substr(0, i).c_str());
      if (!LittleFS.rename(kPart, to.c_str())) err = "rename";
    }
    if (!err.empty()) {
      LittleFS.remove(kPart);
      return err;
    }
  }
  std::set<std::string> keep;
  for (const dled::ReleaseFile &w : r.www) keep.insert("/www" + w.path);
  std::vector<std::string> all;
  listFiles("/www", all);
  for (const std::string &p : all)
    if (!keep.count(p)) LittleFS.remove(p.c_str());  // an older version's
  File f = LittleFS.open(kDone, "w", true);
  if (!f || f.print(r.versionText.c_str()) != r.versionText.size()) return "file";
  f.close();
  return "";
}

// The release file under [where] of the releases, read and checked.
static std::string release(const char *where, dled::Release &r, uint8_t *buf) {
  std::string file;
  std::string err = get(std::string(DLED_RELEASE_URL) + where + "/" + dled::kProduct + ".release", dled::kMaxRelease,
                        buf, [&](const uint8_t *d, size_t n) {
                          file.append((const char *)d, n);
                          return true;
                        });
  if (err.empty())
    err = dled::readRelease(file, "esp32-s3-eth",
                            [](const uint8_t *d, size_t n, const uint8_t *s, size_t sn) {
                              return dled::verifySignature(kKey, d, n, s, sn);
                            },
                            r);
  return err;
}

// One look. True: done (nothing to do, or done it); false: again soon.
static bool look(uint8_t *buf) {
  static std::string ready;  // in the other slot, waiting for the next start
  bool test = channel == 2;
  say("checking");
  dled::Release r;
  std::string err = release("latest/download", r, buf);
  if (test) {  // the newer of the two
    dled::Release t;
    std::string e = release("download/test", t, buf);
    if (e.empty() && (!err.empty() || dled::compareVersions(t.version, r.version) > 0)) {
      r = t;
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
    if (ready == r.versionText) {
      say("ready");
      return true;
    }
    if (triedEnough(r.versionText)) {
      say("refused", "didn't last");  // went back to the old version each time
      return true;
    }
    say("loading");
    err = firmware(r, buf);
    if (err.empty()) ready = r.versionText;
    say(err.empty() ? "ready" : "failed", err.empty() ? "" : "firmware: " + err);
    return err.empty();
  }
  // the web app follows its own firmware only
  if (dled::parseVersion(running, now) && dled::compareVersions(r.version, now) == 0) {
    err = webApp(r, buf);
    if (!err.empty()) {
      say("failed", "web app: " + err);
      return false;
    }
  }
  say("current");
  return true;
}

static void task(void *) {
  uint8_t *buf = (uint8_t *)heap_caps_malloc(kPiece, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
  int fails = 0;
  vTaskDelay(pdMS_TO_TICKS(60000));  // the start has work of its own; a router may start with the box
  while (buf) {
    if (channel == 0) {
      say("off");
      ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
      continue;
    }
    if (!up()) {
      vTaskDelay(pdMS_TO_TICKS(10000));
      continue;
    }
    bool ok = false;
    try {
      ok = look(buf);
    } catch (const std::bad_alloc &) {
      say("failed", "memory");
    }
    fails = ok ? 0 : fails + 1;
    uint32_t minutes = ok ? 24 * 60 : fails == 1 ? 5 : fails == 2 ? 30 : 6 * 60;
    for (uint32_t i = 0; i < minutes; i++)
      if (ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(60000))) break;  // the channel was set: look now
  }
  say("failed", "memory");
  vTaskDelete(nullptr);
}

void begin(const char *version, bool (*netUp)()) {
  running = version;
  up = netUp;
  Preferences pr;
  if (pr.begin("updater", true)) {
    int c = pr.getInt("channel", 0);
    channel = c >= 0 && c <= 2 ? c : 0;
    pr.end();
  }
  if (!channel) say("off");
  xTaskCreatePinnedToCore(task, "updater", 10240, nullptr, 1, &self, 0);  // TLS needs the stack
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
    channel = i;
    if (self) xTaskNotifyGive(self);
    return true;
  }
  return false;
}

}  // namespace updater

#else

namespace updater {
void begin(const char *, bool (*)()) {}
bool busy() { return false; }
bool setChannel(const char *) { return false; }
void status(JsonObject o) { o["state"] = "off"; }
}  // namespace updater

#endif
