// fixlib.cpp -- see fixlib.h.

#include "fixlib.h"

#include "zfile.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <string_view>

namespace wcue {

namespace {

const char *const kIndex = "_index";
const char *const kDirty = "_dirty";  // while an add or a clear writes (fixlib.h)
const int kBuckets = 64;

uint32_t fnv(const char *d, size_t n, uint32_t h = 2166136261u) {
  for (size_t i = 0; i < n; i++) h = (h ^ (uint8_t)d[i]) * 16777619u;
  return h;
}

std::string hex8(uint32_t v) {
  char b[9];
  std::snprintf(b, sizeof b, "%08x", (unsigned)v);
  return b;
}

std::string quoted(const std::string &s) {
  JsonDocument d;
  d.set(s);
  std::string out;
  serializeJson(d, out);
  return out;
}

std::string summaryFile(const std::string &file) { return "m-" + file; }

}  // namespace

std::string FixLib::fileFor(const std::string &maker) {
  std::string slug;
  for (char ch : maker) {
    char c = (char)std::tolower((unsigned char)ch);
    bool alnum = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
    if (alnum) slug += c;
    else if (!slug.empty() && slug.back() != '-') slug += '-';
    if (slug.size() >= 20) break;
  }
  while (!slug.empty() && slug.back() == '-') slug.pop_back();
  if (slug.empty()) slug = "maker";
  return slug + "-" + hex8(fnv(maker.data(), maker.size())).substr(0, 6);
}

std::string FixLib::hashOf(JsonVariantConst type) {
  std::string s;
  serializeJson(type, s);
  return hex8(fnv(s.data(), s.size()));
}

int FixLib::rank(JsonVariantConst type) {
  std::string src = type["source"] | "";
  if (src == "classic") return 0;
  if (src == "converted") return 1;
  if (src == "qlcplus" || src == "ofl") return 2;  // the open library: every channel's ranges
  return 3;
}

uint32_t FixLib::ver(JsonVariantConst type) { return type["ver"] | 0u; }

bool FixLib::isGone(JsonVariantConst type) { return type["gone"].is<bool>() && type["gone"].as<bool>(); }

bool FixLib::checkGone(JsonVariantConst type) {
  // {"maker","model"?,"source"?,"ver"?,"gone":true}: nothing else
  for (JsonPairConst p : type.as<JsonObjectConst>()) {
    std::string k = p.key().c_str();
    if (k == "maker" || k == "gone") continue;
    if ((k == "model" || k == "source") && p.value().is<const char *>() &&
        std::strlen(p.value().as<const char *>()) <= 128)
      continue;
    if (k == "ver" && p.value().is<uint32_t>()) continue;
    return false;
  }
  return isGone(type);
}

int FixLib::bucketOf(const std::string &file) { return (int)(fnv(file.data(), file.size()) % kBuckets); }

namespace {

// Every "<key> TAB <rest>" line of [text]: [f](key, rest), views into it.
template <typename F>
void forLines(std::string_view text, F f) {
  size_t at = 0;
  while (at < text.size()) {
    size_t e = text.find('\n', at);
    if (e == std::string_view::npos) e = text.size();
    size_t t = text.find('\t', at);
    if (t != std::string_view::npos && t < e) f(text.substr(at, t - at), text.substr(t + 1, e - t - 1));
    at = e + 1;
  }
}

// a rest's [n]th TAB-separated field (the last one takes the rest)
std::string_view field(std::string_view rest, int n, int of) {
  for (int i = 0; i < n; i++) {
    size_t t = rest.find('\t');
    if (t == std::string_view::npos) return {};
    rest.remove_prefix(t + 1);
  }
  if (n + 1 < of) rest = rest.substr(0, rest.find('\t'));
  return rest;
}

void line(std::string &out, std::string_view key, std::string_view rest) {
  out.append(key.data(), key.size());
  out += '\t';
  out.append(rest.data(), rest.size());
  out += '\n';
}

std::string bucketName(const char *what, int b) {
  char n[12];
  std::snprintf(n, sizeof n, "%s-%02d", what, b);
  return n;
}

// "<file>/<id>" -> <file>, <id>
bool keyParts(std::string_view key, std::string_view &file, std::string_view &id) {
  size_t s = key.find('/');
  if (s == std::string_view::npos) return false;
  file = key.substr(0, s);
  id = key.substr(s + 1);
  return true;
}

// a models line's rank field: "<rank>[.<ver>]", a removal's ends in 'g'
bool goneField(std::string_view rv) { return !rv.empty() && rv.back() == 'g'; }

struct Rec {
  std::string_view id, hash;
  bool gone;
  bool operator<(const Rec &o) const { return id < o.id; }
};

uint32_t digestOf(const std::vector<Rec> &v, bool withGone) {
  uint32_t h = 2166136261u;
  for (const Rec &p : v) {
    if (p.gone && !withGone) continue;
    h = fnv(p.id.data(), p.id.size(), h);
    h = fnv("\t", 1, h);
    h = fnv(p.hash.data(), p.hash.size(), h);
    h = fnv("\n", 1, h);
  }
  return h;
}

// a maker's index entry: its count and its digest, FNV-1a over
// "<id> TAB <hash> LF" of its types, ids sorted (the apps work out the same
// from their own library, so they see which makers differ without reading
// them all). With removals (fixlib.h): how many ("gone") and the digest
// over the types and the removals together ("all"); without any, the entry
// is as it was before removals.
std::string entryOf(const std::string &maker, std::vector<Rec> v) {
  std::sort(v.begin(), v.end());
  size_t gone = 0;
  for (const Rec &p : v) gone += p.gone;
  JsonDocument e;
  e["maker"] = maker;
  e["n"] = v.size() - gone;
  e["digest"] = hex8(digestOf(v, false));
  if (gone) {
    e["gone"] = gone;
    e["all"] = hex8(digestOf(v, true));
  }
  std::string es;
  serializeJson(e, es);
  return es;
}

// the index entries of [files]' makers from a shared models file's lines
bool entries(std::string_view models, const std::map<std::string, std::string> &makerOf,
             std::vector<FixLib::Line> &index) {
  bool changed = false;
  std::map<std::string_view, std::vector<Rec>> per;
  forLines(models, [&](std::string_view key, std::string_view rest) {
    std::string_view f, id;
    if (keyParts(key, f, id)) per[f].push_back({id, field(rest, 0, 3), goneField(field(rest, 1, 3))});
  });
  for (auto &m : makerOf) {
    auto p = per.find(m.first);
    std::string es = entryOf(m.second, p == per.end() ? decltype(p->second)() : p->second);
    bool found = false;
    for (FixLib::Line &l : index)
      if (l.key == m.first) {
        found = true;
        if (l.rest != es) l.rest = es, changed = true;
      }
    if (!found) index.push_back({m.first, es}), changed = true;
  }
  return changed;
}

// [old]'s lines with [put]'s rests in place, then the keys of [order] it did not have
std::string merged(std::string_view old, const std::map<std::string, std::string, std::less<>> &put,
                   const std::vector<std::string> &order) {
  std::string out;
  out.reserve(old.size() + 4096);
  std::set<std::string_view> done;
  forLines(old, [&](std::string_view key, std::string_view rest) {
    auto p = put.find(key);
    if (p == put.end()) return line(out, key, rest);
    line(out, key, p->second);
    done.insert(p->first);
  });
  for (const std::string &k : order)
    if (!done.count(k)) line(out, k, put.find(k)->second);
  return out;
}

}  // namespace

// The files are read whole into one string: one allocation, in PSRAM on
// the S3 (a string per line put a big file into the 320 kB of internal RAM,
// which small allocations use, and the box ran out).
bool FixLib::readText(const std::string &name, std::string &text, size_t *bytes) {
  text.clear();
  if (bytes) *bytes = 0;
  std::string f;
  if (!files_.read(name, f)) return true;  // none: no lines
  if (bytes) *bytes = f.size();
  return zunpack(f, text);
}

bool FixLib::writeText(const std::string &name, const std::string &text, size_t *bytes) {
  if (bytes) *bytes = 0;
  if (text.empty()) return files_.remove(name), true;
  std::string packed;
  if (!zpack(text, packed, idle)) return false;
  if (bytes) *bytes = packed.size();
  return files_.write(name, packed);
}

bool FixLib::writeIndex(std::vector<Line> makers, uint32_t rev) {
  std::sort(makers.begin(), makers.end(), [](const Line &a, const Line &b) { return a.key < b.key; });
  std::string s = "rev\t" + std::to_string(rev) + "\nfmt\t2\n";
  for (const Line &l : makers) line(s, l.key, l.rest);
  return files_.write(kIndex, s);
}

void FixLib::readIndex(std::vector<Line> &makers, bool *current) {
  makers.clear();
  rev_ = 0;
  types_ = 0;
  makers_ = 0;
  if (current) *current = false;
  std::string text;
  files_.read(kIndex, text);
  forLines(text, [&](std::string_view key, std::string_view rest) {
    if (key == "rev") {
      rev_ = (uint32_t)std::strtoul(std::string(rest).c_str(), nullptr, 10);
      return;
    }
    if (key == "fmt") {
      if (current) *current = rest == "2";
      return;
    }
    JsonDocument d;  // small: {"maker","n","digest"}
    if (!deserializeJson(d, rest.data(), rest.size())) {
      int n = d["n"] | 0;
      types_ += n;
      makers_ += n > 0;  // a maker with removals only is none
    }
    makers.push_back({std::string(key), std::string(rest)});
  });
}

void FixLib::moveOld(std::vector<Line> &makers) {
  // the makers by shared file; each shared file once: what it has already
  // (a move cut short before) less what the makers' own files have, then
  // theirs, then the makers' own files go
  std::map<int, std::vector<size_t>> byBucket;
  for (size_t i = 0; i < makers.size(); i++) byBucket[bucketOf(makers[i].key)].push_back(i);
  for (auto &b : byBucket) {
    std::string dn = bucketName("z", b.first), mn = bucketName("zm", b.first);
    std::map<std::string, std::string> makerOf;  // file -> maker
    for (size_t i : b.second) {
      JsonDocument d;
      deserializeJson(d, makers[i].rest);
      makerOf[makers[i].key] = d["maker"] | "";
    }
    std::string out[2];  // types, models
    for (int w = 0; w < 2; w++) {
      std::string had;
      if (!readText(w ? mn : dn, had)) return;  // broken: the rest stays as it was
      std::vector<std::string> own;
      for (size_t i : b.second) {
        own.emplace_back();
        files_.read(w ? summaryFile(makers[i].key) : makers[i].key, own.back());
        if (idle) idle();
      }
      std::set<std::string> ownKeys;
      if (!had.empty())
        for (size_t j = 0; j < own.size(); j++)
          forLines(own[j], [&](std::string_view key, std::string_view) {
            ownKeys.insert(makers[b.second[j]].key + "/" + std::string(key));
          });
      out[w].reserve(had.size());
      forLines(had, [&](std::string_view key, std::string_view rest) {
        if (!ownKeys.count(std::string(key))) line(out[w], key, rest);
      });
      std::string().swap(had);
      for (size_t j = 0; j < own.size(); j++) {
        const std::string &f = makers[b.second[j]].key;
        forLines(own[j], [&](std::string_view key, std::string_view rest) {
          out[w] += f;
          out[w] += '/';
          line(out[w], key, rest);
        });
        std::string().swap(own[j]);
      }
    }
    entries(out[1], makerOf, makers);
    if (!writeText(dn, out[0]) || !writeText(mn, out[1])) return;  // full: the rest stays as it was
    for (size_t i : b.second) {
      files_.remove(makers[i].key);
      files_.remove(summaryFile(makers[i].key));
    }
    if (idle) idle();
  }
  writeIndex(makers, rev_);
}

bool FixLib::rebuildIndex() {
  std::vector<Line> old;
  readIndex(old);
  std::map<std::string, std::string, std::less<>> nameOf;  // file -> maker
  for (const Line &l : old) {
    JsonDocument d;
    if (!deserializeJson(d, l.rest)) nameOf[l.key] = d["maker"] | "";
  }
  std::vector<Line> index;
  for (int b = 0; b < kBuckets; b++) {
    std::string models;
    if (!readText(bucketName("zm", b), models)) return false;  // broken: left as it is
    std::map<std::string, std::string> these;  // file -> maker
    std::set<std::string, std::less<>> lacking;
    forLines(models, [&](std::string_view key, std::string_view) {
      std::string_view f, id;
      if (!keyParts(key, f, id)) return;
      auto it = nameOf.find(f);
      if (it != nameOf.end()) these[std::string(f)] = it->second;
      else lacking.insert(std::string(f));
    });
    if (!lacking.empty()) {  // a maker the index lacks: its name from one of its types
      std::string types;
      if (!readText(bucketName("z", b), types)) return false;
      forLines(types, [&](std::string_view key, std::string_view rest) {
        std::string_view f, id;
        if (!keyParts(key, f, id) || !lacking.count(f)) return;
        JsonDocument d;
        if (deserializeJson(d, rest.data(), rest.size())) return;
        std::string m = d["maker"] | "";
        if (m.empty() || fileFor(m) != f) return;
        these[std::string(f)] = m;
        lacking.erase(lacking.find(f));
      });
    }
    entries(models, these, index);
    if (idle) idle();
  }
  return writeIndex(index, rev_ + 1);
}

void FixLib::begin() {
  std::vector<Line> makers;
  bool current = false;
  readIndex(makers, &current);
  std::string dirty;
  bool cut = files_.read(kDirty, dirty);
  try {
    if (!current && !makers.empty()) moveOld(makers);
    else if (cut && rebuildIndex()) files_.remove(kDirty);
  } catch (const std::bad_alloc &) {
    // out of memory: what was moved stays moved, the next start goes on
  }
  readIndex(makers);
}

bool FixLib::room(int64_t grow, size_t writing) {
  if (!freeSpace) return true;
  if (free_ < 0 || ++freeAge_ >= 16) {  // the flash walk now and then; between, what this wrote
    free_ = freeSpace();
    freeAge_ = 0;
  }
  if (free_ < 0 || grow <= 0) return true;
  // the new file is beside the old one until the rename
  return free_ - (int64_t)writing - grow >= reserve;
}

std::string FixLib::add(JsonVariantConst types, LibReply &r) {
  if (!types.is<JsonObjectConst>()) return "value";
  // the types by shared file, then by maker file, all checked first: all or nothing
  std::map<int, std::map<std::string, std::vector<JsonPairConst>>> byBucket;
  std::map<std::string, std::string> makerOf;
  for (JsonPairConst p : types.as<JsonObjectConst>()) {
    std::string id = p.key().c_str();
    std::string maker = p.value()["maker"] | "";
    if (!validLibraryId(id) || id.find('\t') != std::string::npos || maker.empty() || maker.size() > 64 ||
        !(isGone(p.value()) ? checkGone(p.value()) : checkLibraryType(p.value()).empty()))
      return "value";
    std::string f = fileFor(maker);
    byBucket[bucketOf(f)][f].push_back(p);
    makerOf[f] = maker;
  }
  std::vector<Line> index;
  readIndex(index);
  int added = 0, same = 0, replaced = 0, kept = 0, removed = 0;
  std::string err;  // a shared file could not be written: the ones before stay, the index says so
  bool marked = false;
  for (auto &b : byBucket) {
    std::string dn = bucketName("z", b.first), mn = bucketName("zm", b.first);
    std::string models;
    size_t mBytes = 0;
    if (!readText(mn, models, &mBytes)) {
      err = "broken";  // never written over
      break;
    }
    std::map<std::string_view, std::string_view> had;  // key -> its models line's rest
    forLines(models, [&](std::string_view key, std::string_view rest) { had[key] = rest; });
    std::map<std::string, std::string, std::less<>> dPut, mPut;  // key -> the new rest
    std::vector<std::string> order;                               // the new keys
    int a = 0, rp = 0, rm = 0;
    for (auto &f : b.second) {
      for (JsonPairConst p : f.second) {
        std::string key = f.first + "/" + p.key().c_str(), hash = hashOf(p.value());
        int rk = rank(p.value());
        uint32_t v = ver(p.value());
        bool gone = isGone(p.value());
        auto it = had.find(key);
        if (it != had.end()) {
          if (field(it->second, 0, 3) == hash) {  // hash, rank[.ver], json
            same++;
            continue;
          }
          std::string rv(field(it->second, 1, 3));
          char *end = nullptr;
          int oldRank = (int)std::strtol(rv.c_str(), &end, 10);
          uint32_t oldVer = *end == '.' ? (uint32_t)std::strtoul(end + 1, nullptr, 10) : 0;
          if (!rv.empty() && !better(rk, v, gone, oldRank, oldVer, goneField(rv))) {
            kept++;
            continue;
          }
          rp++;
          rm += gone && !goneField(rv);
        } else {
          a++;
          order.push_back(key);
        }
        std::string json;
        serializeJson(p.value(), json);
        dPut[key] = json;
        JsonDocument m;
        m["id"] = p.key();
        m["model"] = p.value()["model"];
        m["modes"] = p.value()["modes"].size();
        m["hash"] = hash;
        if (gone) m["gone"] = true;
        std::string ms;
        serializeJson(m, ms);
        mPut[key] = hash + "\t" + std::to_string(rk) + (v ? "." + std::to_string(v) : "") + (gone ? "g" : "") + "\t" + ms;
      }
    }
    if (dPut.empty()) {
      // nothing new; but the index may lack these makers or count them
      // wrong (an add cut short by a reset): put right as it goes
      std::map<std::string, std::string> these;
      for (auto &f : b.second) these[f.first] = makerOf[f.first];
      if (entries(models, these, index))
        for (auto &t : these) r.changed.push_back(t.second);
      continue;
    }
    std::string mText = merged(models, mPut, order);
    had.clear();
    std::string().swap(models);
    // the shared types file again: its lines, the new ones in place or at the end
    std::string data;
    size_t dBytes = 0;
    if (!readText(dn, data, &dBytes)) {
      err = "broken";
      break;
    }
    std::string dText = merged(data, dPut, order);
    std::string().swap(data);
    dPut.clear();
    // packed first, so the reserve is checked with the real sizes
    std::string dPacked, mPacked;
    bool packed = zpack(dText, dPacked, idle) && zpack(mText, mPacked, idle);
    std::string().swap(dText);
    int64_t grow = (int64_t)(dPacked.size() + mPacked.size()) - (int64_t)(dBytes + mBytes);
    if (!marked) marked = true, files_.write(kDirty, "1");  // a reset from here: the next start rebuilds the index
    if (!packed || !room(grow, std::max(dPacked.size(), mPacked.size())) || !files_.write(dn, dPacked) ||
        !files_.write(mn, mPacked)) {
      err = "full";
      break;
    }
    if (free_ >= 0) free_ -= grow;
    added += a, replaced += rp, removed += rm;
    // each maker of this shared file that got types: its count and digest in the index
    std::map<std::string, std::string> these;
    for (auto &f : b.second) these[f.first] = makerOf[f.first], r.changed.push_back(makerOf[f.first]);
    entries(mText, these, index);
  }
  if (!r.changed.empty()) {
    if (!writeIndex(index, rev_ + 1)) return "full";
    readIndex(index);
  }
  if (marked) files_.remove(kDirty);
  if (!err.empty()) return err;
  JsonDocument d;
  d["do"] = "add";
  d["added"] = added;
  d["same"] = same;
  d["replaced"] = replaced;
  d["kept"] = kept;
  d["removed"] = removed;
  d["rev"] = rev_;
  JsonArray ch = d["changed"].to<JsonArray>();
  for (const std::string &m : r.changed) ch.add(m);
  r.body.clear();
  serializeJson(d, r.body);
  r.rev = rev_;
  return "";
}

std::string FixLib::clear(LibReply &r) {
  std::vector<Line> index;
  readIndex(index);
  files_.write(kDirty, "1");  // a reset from here: the next start rebuilds the index
  for (const std::string &n : files_.list())
    if (n != kIndex && n != kDirty) {
      files_.remove(n);
      if (idle) idle();
    }
  for (const Line &l : index) {
    JsonDocument d;
    if (!deserializeJson(d, l.rest)) r.changed.push_back(d["maker"] | "");
  }
  if (!writeIndex({}, rev_ + 1)) return "full";
  files_.remove(kDirty);
  readIndex(index);
  free_ = -1;
  r.body = "{\"do\":\"clear\",\"rev\":" + std::to_string(rev_) + "}";
  r.rev = rev_;
  return "";
}

void LibFeed::note(const std::string &id, JsonVariantConst type) {
  std::string maker = type["maker"] | "";
  if (!validLibraryId(id) || id.find('\t') != std::string::npos || maker.empty() || maker.size() > 64 ||
      !checkLibraryType(type).empty())
    return;  // not one the library takes
  std::string hash = FixLib::hashOf(type);
  if (known_[id] == hash) return;  // handed on already
  known_[id] = hash;
  std::string json;
  serializeJson(type, json);
  pending_[id] = json;
}

void LibFeed::seen(StateStore &st, const std::string &path) {
  if (path.empty()) {
    for (JsonPairConst p : st.get("library").as<JsonObjectConst>()) note(p.key().c_str(), p.value());
    return;
  }
  if (path.compare(0, 8, "library/") != 0) return;
  std::string id = path.substr(8, path.find('/', 8) == std::string::npos ? std::string::npos : path.find('/', 8) - 8);
  JsonVariantConst t = st.get("library/" + id);
  if (t.is<JsonObjectConst>()) note(id, t);
}

bool LibFeed::take(std::string &types) {
  if (pending_.empty()) return false;
  types = "{";
  bool first = true;
  for (auto &p : pending_) {
    JsonDocument k;
    k.set(p.first);
    std::string key;
    serializeJson(k, key);
    types += (first ? "" : ",") + key + ":" + p.second;
    first = false;
  }
  types += "}";
  pending_.clear();
  return true;
}

std::string FixLib::command(JsonVariantConst c, LibReply &r) {
  std::string what = c["do"] | "";
  if (what == "add") return add(c["types"], r);
  // "gone": true: the removals too (an app that knows them); else the types only, as before
  bool withGone = c["gone"] | false;
  std::string head = "{\"do\":" + quoted(what) + ",\"rev\":" + std::to_string(rev_);
  if (withGone) head += ",\"gone\":true";
  if (what == "makers") {
    std::vector<Line> index;
    readIndex(index);
    r.body = head + ",\"makers\":[";
    int n = 0;
    for (const Line &l : index)  // a maker with removals only has "n":0 (entryOf: maker, n, digest)
      if (withGone || l.rest.find("\"n\":0,") == std::string::npos) r.body += (n++ ? "," : "") + l.rest;
    r.body += "]}";
    return "";
  }
  if (what != "models" && what != "get") return "value";
  std::string maker = c["maker"] | "";
  if (maker.empty()) return "value";
  std::string file = fileFor(maker);
  head += ",\"maker\":" + quoted(maker);
  std::string prefix = file + "/";
  std::string text;
  if (!readText(bucketName(what == "models" ? "zm" : "z", bucketOf(file)), text)) return "broken";
  int n = 0;
  if (what == "models") {  // the list PERSONALITY shows: id, model, how many modes, the hash
    r.body = head + ",\"models\":[";
    forLines(text, [&](std::string_view key, std::string_view rest) {
      if (key.substr(0, prefix.size()) != prefix) return;
      if (!withGone && goneField(field(rest, 1, 3))) return;
      if (n++) r.body += ',';
      std::string_view m = field(rest, 2, 3);
      r.body.append(m.data(), m.size());
    });
    r.body += "]}";
    return n ? "" : "missing";
  }
  // get: "ids" (not "id": that is the command's own, for its reply)
  std::set<std::string, std::less<>> ids;
  for (JsonVariantConst i : c["ids"].as<JsonArrayConst>())
    if (i.is<const char *>()) ids.insert(prefix + i.as<const char *>());
  if (ids.empty()) return "value";
  r.body = head + ",\"types\":{";
  forLines(text, [&](std::string_view key, std::string_view rest) {
    if (!ids.count(key)) return;
    r.body += (n++ ? "," : "") + quoted(std::string(key.substr(prefix.size()))) + ":";
    r.body.append(rest.data(), rest.size());
  });
  r.body += "}}";
  return n ? "" : "missing";
}

}  // namespace wcue
