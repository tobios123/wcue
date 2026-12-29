// state.cpp -- see state.h.

#include "state.h"
#include "shows.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>

#if defined(ESP_PLATFORM)
#include <esp_heap_caps.h>
#include <sdkconfig.h>
#endif

namespace wcue {

#if defined(ESP_PLATFORM) && CONFIG_SPIRAM_USE_MALLOC
namespace {
struct PsramAllocator : ArduinoJson::Allocator {
  void *allocate(size_t n) override {
    void *p = heap_caps_malloc(n, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    return p ? p : malloc(n);  // no PSRAM (or full): the normal heap
  }
  void deallocate(void *p) override { free(p); }
  void *reallocate(void *p, size_t n) override {
    void *q = heap_caps_realloc(p, n, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    return q ? q : realloc(p, n);
  }
};
}  // namespace
ArduinoJson::Allocator *showAllocator() {
  static PsramAllocator a;
  return heap_caps_get_total_size(MALLOC_CAP_SPIRAM) ? (ArduinoJson::Allocator *)&a
                                                      : ArduinoJson::detail::DefaultAllocator::instance();
}
#else
ArduinoJson::Allocator *showAllocator() { return ArduinoJson::detail::DefaultAllocator::instance(); }
#endif

namespace {

// The parts of the state that belong to the show file.
const char *const kShowRoots[] = {"outputs", "library", "fixtures", "groups", "layout", "matrices",
                                  "playbacks", "positions", "palettes", "audio"};
// What a client may edit with set / del (the rest changes through
// commands: programmer, live, show, nodes, library by import).
const char *const kClientRoots[] = {"outputs", "fixtures", "groups", "layout", "matrices", "playbacks",
                                    "positions", "palettes", "audio", "box", "library", "input"};
constexpr int kUniverses = 4;
constexpr int kMaxLabel = 32;

bool inList(const std::string &s, const char *const *list, size_t n) {
  for (size_t i = 0; i < n; i++)
    if (s == list[i]) return true;
  return false;
}

bool isIndex(const std::string &s, int &out) {
  if (s.empty() || s.size() > 6) return false;
  for (char c : s)
    if (c < '0' || c > '9') return false;
  out = std::atoi(s.c_str());
  return out >= 1;
}

int footprint(JsonVariantConst lib, JsonVariantConst fx) {
  // channels of the fixture's mode, from the library summary; 1 when unknown
  JsonVariantConst type = lib[fx["type"].as<const char *>() ? fx["type"].as<const char *>() : ""];
  const char *mode = fx["mode"] | "";
  for (JsonVariantConst m : type["modes"].as<JsonArrayConst>())
    if (std::strcmp(m["name"] | "", mode) == 0) return m["channels"] | 1;
  return fx["channels"] | 1;
}

}  // namespace

std::vector<std::string> splitPath(const std::string &path) {
  std::vector<std::string> out;
  size_t a = 0;
  while (a <= path.size()) {
    size_t b = path.find('/', a);
    if (b == std::string::npos) b = path.size();
    if (b > a) out.push_back(path.substr(a, b - a));
    a = b + 1;
  }
  return out;
}

StateStore::StateStore() {
  doc_["box"].to<JsonObject>();
  for (const char *r : kShowRoots) doc_[r].to<JsonObject>();
  doc_["programmer"]["selection"]["fixtures"].to<JsonArray>();
  doc_["programmer"]["selection"]["groups"].to<JsonArray>();
  doc_["programmer"]["values"].to<JsonObject>();
  doc_["programmer"]["fx"].to<JsonArray>();
  doc_["programmer"]["loaded"] = nullptr;
  doc_["live"]["blackout"] = false;
  doc_["live"]["master"] = 65535;
  doc_["live"]["locked"] = false;
  doc_["live"]["clashes"].to<JsonArray>();
  doc_["live"]["playbacks"].to<JsonObject>();
  doc_["show"]["name"] = "Untitled";
  doc_["show"]["dirty"] = false;
}

void StateStore::bump() { rev_++; }

JsonVariantConst StateStore::get(const std::string &path) const {
  JsonVariantConst v = doc_.as<JsonVariantConst>();
  for (const std::string &k : splitPath(path)) {
    int i;
    if (v.is<JsonArrayConst>() && isIndex(k, i))
      v = v[i - 1];
    else
      v = v[k];
    if (v.isNull()) return v;
  }
  return v;
}

JsonVariant StateStore::walk(const std::string &path, bool create) {
  JsonVariant v = doc_.as<JsonVariant>();
  std::vector<std::string> keys = splitPath(path);
  for (size_t n = 0; n < keys.size(); n++) {
    const std::string &k = keys[n];
    int i;
    if (v.is<JsonArray>() && isIndex(k, i)) {
      JsonArray a = v.as<JsonArray>();
      if (i == (int)a.size() + 1 && create) a.add<JsonObject>();
      if (i > (int)a.size()) return JsonVariant();
      v = a[i - 1];
      continue;
    }
    if (!v.is<JsonObject>()) return JsonVariant();
    JsonVariant next = v[k];
    if (next.isNull()) {
      if (!create) return JsonVariant();
      bool arr = k == "cues" || (k == "fixtures" && n > 0);  // lists inside objects
      if (arr)
        v[k].to<JsonArray>();
      else
        v[k].to<JsonObject>();
      next = v[k];
    }
    v = next;
  }
  return v;
}

bool validLibraryId(const std::string &id) {
  if (id.empty() || id.size() > 64 || id.find('/') != std::string::npos) return false;
  for (unsigned char ch : id)
    if (ch < 0x20 || ch == 0x7f) return false;  // a line break would split the library's files
  return true;
}

std::string checkLibraryType(JsonVariantConst v) {
  if (!v.is<JsonObjectConst>()) return "path";
  JsonVariantConst modes = v["modes"];
  if (modes.isNull()) return "";
  if (!modes.is<JsonArrayConst>()) return "modes";
  for (JsonVariantConst m : modes.as<JsonArrayConst>()) {
    if (!m["name"].is<const char *>()) return "modes";
    int ch = m["channels"] | 0;
    if (ch < 1 || ch > 512) return "channels";
    if (!m["attrs"].isNull() && !m["attrs"].is<JsonArrayConst>()) return "attrs";
  }
  return "";
}

bool StateStore::check(const std::string &path, JsonVariantConst v) {
  std::vector<std::string> k = splitPath(path);
  field_.clear();
  if (k.empty() || !inList(k[0], kClientRoots, sizeof kClientRoots / sizeof *kClientRoots)) {
    field_ = "path";
    return false;
  }
  int idx = 0;
  const std::string &root = k[0];
  if ((root == "fixtures" || root == "outputs" || root == "groups" || root == "playbacks" ||
       root == "positions" || root == "layout") &&
      (k.size() < 2 || !isIndex(k[1], idx))) {
    field_ = "path";
    return false;
  }
  if (root == "outputs" && idx > kUniverses) return field_ = "path", false;
  if (root == "library") {  // a fixture type the app read from a GDTF file (R34f)
    if (k.size() != 2 || !validLibraryId(k[1])) return field_ = "path", false;
    std::string f = checkLibraryType(v);
    if (!f.empty()) return field_ = f, false;
  }
  if (root == "box") {  // only these box fields from a client
    if (k.size() != 1 || !v.is<JsonObjectConst>()) return field_ = "path", false;
    for (JsonPairConst p : v.as<JsonObjectConst>()) {
      std::string f = p.key().c_str();
      if (f != "name" && f != "dhcp" && f != "ip" && f != "mask" && f != "randomSecs" && f != "fps" &&
          f != "nodeNames" && f != "rdmLinks")
        return field_ = f, false;
      if (f == "rdmLinks" && !p.value().is<JsonObjectConst>()) return field_ = f, false;
    }
  }
  if (root == "fixtures" && k.size() == 2 && v.is<JsonObjectConst>()) {
    JsonObjectConst o = v.as<JsonObjectConst>();
    if (!o["univ"].isNull() && (!o["univ"].is<int>() || o["univ"].as<int>() < 1 || o["univ"].as<int>() > kUniverses))
      return field_ = "univ", false;
    if (!o["addr"].isNull() && (!o["addr"].is<int>() || o["addr"].as<int>() < 1 || o["addr"].as<int>() > 512))
      return field_ = "addr", false;
    if (!o["label"].isNull() && (!o["label"].is<const char *>() || std::strlen(o["label"]) > kMaxLabel))
      return field_ = "label", false;
  }
  if (root == "groups" && k.size() == 2 && v.is<JsonObjectConst>()) {
    JsonVariantConst f = v["fixtures"];
    if (!f.isNull()) {
      if (!f.is<JsonArrayConst>()) return field_ = "fixtures", false;
      for (JsonVariantConst s : f.as<JsonArrayConst>())
        if (!s.is<int>() || s.as<int>() < 1) return field_ = "fixtures", false;
    }
  }
  if (root == "playbacks" && v.is<JsonObjectConst>()) {
    for (const char *t : {"fade", "delay"}) {
      JsonVariantConst x = v[t];
      if (!x.isNull() && (!x.is<long>() || x.as<long>() < 0)) return field_ = t, false;
    }
    JsonVariantConst lvl = v["intensity"];
    if (!lvl.isNull() && (!lvl.is<long>() || lvl.as<long>() < 0 || lvl.as<long>() > 65535))
      return field_ = "intensity", false;
  }
  return true;
}

std::string StateStore::set(const std::string &path, JsonVariantConst v, bool fromClient) {
  changed_.clear();
  if (fromClient && !check(path, v)) return field_ == "path" ? "path" : "value";
  JsonVariant target = walk(path, true);
  if (target.isUnbound()) {
    field_ = "path";
    return "path";
  }
  if (v.is<JsonObjectConst>() && target.is<JsonObject>()) {
    for (JsonPairConst p : v.as<JsonObjectConst>()) {
      if (p.value().isNull())
        target.as<JsonObject>().remove(p.key());
      else
        target[p.key()].set(p.value());
    }
  } else {
    target.set(v);
  }
  changed_.push_back(path);
  std::vector<std::string> k = splitPath(path);
  if (!k.empty() && inList(k[0], kShowRoots, sizeof kShowRoots / sizeof *kShowRoots)) {
    markEdited();
    if (k[0] == "fixtures" || k[0] == "library") updateLock();
  }
  return "";
}

std::string StateStore::del(const std::string &path, bool fromClient) {
  changed_.clear();
  std::vector<std::string> k = splitPath(path);
  if (k.size() < 2 || (fromClient && !inList(k[0], kClientRoots, sizeof kClientRoots / sizeof *kClientRoots))) {
    field_ = "path";
    return "path";
  }
  std::string parentPath = path.substr(0, path.size() - k.back().size() - 1);
  JsonVariant parent = walk(parentPath, false);
  int i;
  if (parent.is<JsonArray>() && isIndex(k.back(), i) && i <= (int)parent.size()) {
    parent.as<JsonArray>().remove(i - 1);
  } else if (parent.is<JsonObject>() && !parent[k.back()].isNull()) {
    parent.as<JsonObject>().remove(k.back());
  } else {
    field_ = "path";
    return "path";
  }
  changed_.push_back(path);
  markEdited();
  if (k[0] == "fixtures") updateLock();
  return "";
}

std::vector<int> StateStore::fixtureSlots() const {
  std::vector<int> out;
  for (JsonPairConst p : doc_["fixtures"].as<JsonObjectConst>()) {
    int i;
    if (isIndex(p.key().c_str(), i)) out.push_back(i);
  }
  std::sort(out.begin(), out.end());
  return out;
}

std::vector<int> StateStore::clashes() const {
  struct R {
    int slot, univ, a, b;
  };
  std::vector<R> rs;
  JsonVariantConst lib = doc_["library"];
  for (JsonPairConst p : doc_["fixtures"].as<JsonObjectConst>()) {
    JsonVariantConst f = p.value();
    if (f["type"].isNull() || !f["matrix"].isNull()) continue;  // only a name, or a matrix tile (no DMX)
    int addr = f["addr"] | 1, univ = f["univ"] | 1, n = footprint(lib, f);
    rs.push_back({std::atoi(p.key().c_str()), univ, addr, addr + n - 1});
  }
  std::vector<int> out;
  for (size_t i = 0; i < rs.size(); i++)
    for (size_t j = i + 1; j < rs.size(); j++)
      if (rs[i].univ == rs[j].univ && rs[i].a <= rs[j].b && rs[j].a <= rs[i].b) {
        out.push_back(rs[i].slot);
        out.push_back(rs[j].slot);
      }
  std::sort(out.begin(), out.end());
  out.erase(std::unique(out.begin(), out.end()), out.end());
  return out;
}

void StateStore::updateLock() {
  std::vector<int> c = clashes();
  bool locked = !c.empty();
  // the clashing slots, so PATCH can show their addresses in red
  JsonArrayConst old = doc_["live"]["clashes"].as<JsonArrayConst>();
  bool same = old.size() == c.size();
  for (size_t i = 0; same && i < c.size(); i++) same = old[i].as<int>() == c[i];
  if (!same) {
    JsonArray a = doc_["live"]["clashes"].to<JsonArray>();
    for (int x : c) a.add(x);
    changed_.push_back("live/clashes");
  }
  if (doc_["live"]["locked"].as<bool>() != locked) {
    doc_["live"]["locked"] = locked;
    changed_.push_back("live/locked");
  }
}

void StateStore::loadShow(JsonVariantConst show) {
  for (const char *r : kShowRoots) {
    if (show[r].is<JsonObjectConst>())
      doc_[r].set(show[r]);
    else
      doc_[r].to<JsonObject>();
  }
  {  // a name that can't be a file name (or garbage from an old firmware): Untitled
    std::string n = show["name"] | "";
    doc_["show"]["name"] = validShowName(n) ? n : std::string("Untitled");
  }
  doc_["show"]["dirty"] = false;
  doc_["live"]["playbacks"].to<JsonObject>();
  bump();
  changed_.clear();
  updateLock();
}

namespace {
struct BufferedOut {  // ArduinoJson writes byte by byte: 512 at a time to [out]
  const StateStore::ByteOut &out;
  uint8_t buf[512];
  size_t n = 0;
  bool ok = true;
  explicit BufferedOut(const StateStore::ByteOut &o) : out(o) {}
  size_t write(uint8_t c) { return write(&c, 1); }
  size_t write(const uint8_t *s, size_t len) {
    for (size_t i = 0; i < len && ok; i++) {
      buf[n++] = s[i];
      if (n == sizeof buf) flush();
    }
    return ok ? len : 0;
  }
  void flush() {
    if (n && ok) ok = out(buf, n);
    n = 0;
  }
};
}  // namespace

bool StateStore::writeShow(const ByteOut &out, const std::string &name) const {
  BufferedOut w(out);
  auto raw = [&](const char *s) { w.write((const uint8_t *)s, std::strlen(s)); };
  raw("{\"name\":");
  if (name.empty())
    serializeJson(doc_["show"]["name"], w);
  else {
    JsonDocument n;
    n.set(name);
    serializeJson(n, w);
  }
  for (const char *r : kShowRoots) {
    raw(",\"");
    raw(r);
    raw("\":");
    serializeJson(doc_[r], w);
  }
  raw("}");
  w.flush();
  return w.ok;
}

void StateStore::showJson(JsonDocument &out) const {
  out.clear();
  out["name"] = doc_["show"]["name"];
  for (const char *r : kShowRoots) out[r].set(doc_[r]);
}

}  // namespace wcue
