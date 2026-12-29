// proto.cpp -- see proto.h.

#include "proto.h"

#include <chrono>

#include "fx.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>

namespace dled {

namespace {

void put16(std::vector<uint8_t> &b, uint16_t v) {
  b.push_back(v & 0xff);
  b.push_back(v >> 8);
}
void put32(std::vector<uint8_t> &b, uint32_t v) {
  for (int i = 0; i < 4; i++) b.push_back((v >> (8 * i)) & 0xff);
}
uint16_t get16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

std::vector<int> ints(JsonVariantConst a) {
  std::vector<int> out;
  for (JsonVariantConst v : a.as<JsonArrayConst>())
    if (v.is<int>()) out.push_back(v.as<int>());
  return out;
}

bool isLevel(JsonVariantConst v) { return v.is<long>() && v.as<long>() >= 0 && v.as<long>() <= 65535; }

// Commands that change looks are refused while addresses clash (R35).
bool lockable(const std::string &t) {
  return t == "pb" || t == "sel" || t == "prog" || t == "colour" || t == "palette" || t == "wheel" ||
         t == "fx" || t == "effect" || t == "cue" || t == "pos";
}

}  // namespace

Protocol::Protocol(Sink &sink, BoxInfo info) : sink_(sink), info_(std::move(info)) {
  epoch_ = info_.epoch ? info_.epoch
                       : (uint32_t)std::chrono::steady_clock::now().time_since_epoch().count() ^ 0x9E3779B9u;
  if (!epoch_) epoch_ = 1;
  JsonObject box = state_.doc()["box"].to<JsonObject>();
  box["name"] = info_.name;
  box["fw"] = info_.fw;
  box["board"] = info_.board;
  box["mac"] = info_.mac;
}

// --- transport ----------------------------------------------------------------

void Protocol::opened(int client, uint32_t now) {
  Session s;
  s.lastSeen = s.lastPing = now;
  sessions_[client] = s;
}

void Protocol::closed(int client) {
  sessions_.erase(client);
  editingChanged();
}

void Protocol::editingChanged() {
  bool any = false;
  for (auto &s : sessions_) any = any || s.second.editing;
  if (any == editing_) return;
  editing_ = any;
  if (onEditing) onEditing(any);
}

// A message is made as one string of exactly its size (measured first), and
// only when the box has room for it and the web server's copy of it.
bool Protocol::room(size_t bytes) const { return !canSend || canSend(bytes); }

void Protocol::sendJson(int client, const JsonDocument &d) {
  size_t n = measureJson(d);
  if (!room(n)) return;
  std::string out;
  out.reserve(n);
  serializeJson(d, out);
  sink_.text(client, out);
}

void Protocol::broadcast(const JsonDocument &d) {
  size_t n = measureJson(d);
  if (!room(n)) {
    for (auto &s : sessions_) s.second.missed = true;  // they get a snapshot when there is room again
    return;
  }
  std::string out;
  out.reserve(n);
  serializeJson(d, out);
  for (auto &s : sessions_)
    if (s.second.welcomed) sink_.text(s.first, out);
}

// {"t":...,"rev":...,<more>} followed by [v] as the last member, without a
// copy of [v] (the whole state, a playback)
std::string Protocol::withValue(const JsonDocument &head, const char *key, JsonVariantConst v, size_t &n) const {
  std::string h;
  serializeJson(head, h);
  h.pop_back();  // the closing brace
  h += ",\"";
  h += key;
  h += "\":";
  // written once, not measured first: walking the whole state twice held the
  // lights ~35 ms longer at every app connect
  struct Append {  // serializeJson into a std::string replaces it: this appends
    std::string &s;
    size_t write(uint8_t c) { return s.push_back((char)c), 1; }
    size_t write(const uint8_t *d, size_t len) { return s.append((const char *)d, len), len; }
  };
  std::string out;
  out.reserve(h.size() + 256);
  out = h;
  Append w{out};
  serializeJson(v, w);
  out += '}';
  n = out.size();
  if (!room(n)) return std::string();
  return out;
}

size_t Protocol::stateBytes() const { return measureJson(state_.doc()); }

void Protocol::reply(int client, JsonVariantConst id, const std::string &err, const std::string &field) {
  if (err.empty() && id.isNull()) return;
  JsonDocument d;
  if (err.empty()) {
    d["t"] = "ok";
    d["id"] = id;
  } else {
    d["t"] = "err";
    if (!id.isNull()) d["id"] = id;
    d["code"] = err;
    if (!field.empty()) d["field"] = field;
  }
  sendJson(client, d);
}

void Protocol::snapshot(int client, const char *type) {
  JsonDocument d;
  d["t"] = type;
  d["rev"] = state_.rev();
  size_t n;
  std::string out = withValue(d, "state", state_.doc().as<JsonVariantConst>(), n);
  if (out.empty()) {  // too big for the memory left: the client is told
    sink_.text(client, "{\"t\":\"err\",\"code\":\"full\",\"msg\":\"snapshot\"}");
    auto it = sessions_.find(client);
    if (it != sessions_.end()) it->second.missed = true;
    return;
  }
  auto it = sessions_.find(client);
  if (it != sessions_.end()) it->second.missed = false;
  sink_.text(client, out);
}

// A push for clients that come back (hello "resume"): kept while the
// pushes follow on without a gap and within the limits.
void Protocol::remember(uint32_t rev, const std::string &msg) {
  if (msg.size() > kHistoryOne || (!history_.empty() && history_.back().first + 1 != rev)) forget();
  if (msg.size() > kHistoryOne) return;
  history_.emplace_back(rev, msg);
  historyBytes_ += msg.size();
  while (!history_.empty() && (historyBytes_ > kHistoryBytes || history_.size() > kHistoryEntries)) {
    historyBytes_ -= history_.front().second.size();
    history_.pop_front();
  }
}

void Protocol::forget() {
  history_.clear();
  historyBytes_ = 0;
}

void Protocol::push(const std::string &path) {
  if (onPushed) onPushed(path);
  state_.bump();  // one revision per change sent
  JsonDocument d;
  d["t"] = "changed";
  d["rev"] = state_.rev();
  d["path"] = path;
  size_t n;
  std::string out = withValue(d, "v", state_.get(path), n);  // null when removed
  if (out.empty()) {
    for (auto &s : sessions_) s.second.missed = true;
    forget();  // a revision no client got: nobody resumes over it
    return;
  }
  remember(state_.rev(), out);
  for (auto &s : sessions_)
    if (s.second.welcomed) sink_.text(s.first, out);
  if (onChange) onChange(path);
  std::string root = path.substr(0, path.find('/'));
  if ((root == "box" || root == "input") && onSettings && path != "box/shows") onSettings();
}

void Protocol::pushAll(const std::vector<std::string> &paths) {
  for (const std::string &p : paths) push(p);
}

void Protocol::resync() {
  forget();  // a whole new state: nobody resumes into it
  epoch_++;
  if (!epoch_) epoch_ = 1;
  if (onChange) onChange("");
  if (onPushed) onPushed("");
  for (auto &s : sessions_)
    if (s.second.welcomed) snapshot(s.first);
}

void Protocol::remove(const std::string &path) {
  if (state_.del(path, false).empty()) pushAll(state_.changed());
}

void Protocol::change(const std::string &path, JsonVariantConst v) {
  if (state_.set(path, v, false).empty()) pushAll(state_.changed());
}

// --- incoming -------------------------------------------------------------------

void Protocol::onText(int client, const char *data, size_t n, uint32_t now) {
  auto it = sessions_.find(client);
  if (it == sessions_.end()) return;
  Session &s = it->second;
  s.lastSeen = now;
  JsonDocument msg(dled::showAllocator());  // big: PSRAM where there is
  if (deserializeJson(msg, data, n)) {
    reply(client, JsonVariantConst(), "value", "json");
    return;
  }
  JsonVariantConst c = msg.as<JsonVariantConst>();
  JsonVariantConst id = c["id"];
  std::string t = c["t"] | "";

  if (!s.welcomed && t != "hello") {
    reply(client, id, "hello");
    return;
  }
  if (t == "hello") {
    int proto = c["proto"] | 1;
    if (proto > kProtoVersion) {
      reply(client, id, "proto");
      return;
    }
    s.welcomed = true;
    if (onClock && c["time"].is<uint32_t>()) onClock(c["time"].as<uint32_t>(), c["tz"] | 0);
    JsonDocument w;
    w["t"] = "welcome";
    w["proto"] = kProtoVersion;
    w["rev"] = state_.rev();
    w["epoch"] = epoch_;
    // a client back after a drop (same box start, a revision the kept
    // pushes still reach): only what it missed, not the whole state
    JsonVariantConst r = c["resume"];
    uint32_t from = r["rev"] | 0u;
    bool resume = (r["epoch"] | 0u) == epoch_ && from > 0 && from <= state_.rev() &&
                  (from == state_.rev() ||
                   (!history_.empty() && history_.front().first <= from + 1 && history_.back().first == state_.rev()));
    if (resume) w["resume"] = true;
    w["box"].set(state_.doc()["box"]);
    JsonArray caps = w["caps"].to<JsonArray>();
    for (const std::string &cap : info_.caps) caps.add(cap);
    w["clients"] = (int)sessions_.size();
    sendJson(client, w);
    if (!resume) {
      snapshot(client);
      return;
    }
    for (const auto &h : history_)
      if (h.first > from) sink_.text(client, h.second);
    return;
  }
  if (t == "pong") return;
  if (t == "get") {
    std::string what = c["what"] | "snapshot";
    if (what == "snapshot") {
      snapshot(client);
    } else {
      JsonDocument d;
      d["t"] = "value";
      d["rev"] = state_.rev();
      d["path"] = what;
      d["v"].set(state_.get(what));
      sendJson(client, d);
    }
    return;
  }
  if (t == "sub") {
    if (!c["live"].isNull()) s.live = c["live"].as<bool>();
    if (!c["audio"].isNull()) s.audio = c["audio"].as<bool>();
    s.dmx = ints(c["dmx"]);
    s.view = c["view"] | "";
    reply(client, id, "");
    return;
  }

  if (t == "pin") {  // unlock PATCH / OPTIONS on this client (R118)
    s.unlocked = pinOk(c["pin"] | "", now);
    reply(client, id, s.unlocked ? "" : "pin");
    return;
  }
  if (!pin_.empty() && !s.unlocked && guarded(t, c)) {
    reply(client, id, "pin");
    return;
  }
  if (t == "box" && std::string(c["do"] | "") == "pin") {
    std::string p = c["pin"] | "";
    if (p.size() > 12) {
      reply(client, id, "value", "pin");
      return;
    }
    setPin(p);
    s.unlocked = true;
    reply(client, id, "");
    return;
  }
  if (t == "edit") {  // EDIT opened / closed on this client
    s.editing = c["on"] | false;
    editingChanged();
    reply(client, id, "");
    return;
  }
  std::string err;
  if (lockable(t) && state_.doc()["live"]["locked"].as<bool>()) {
    reply(client, id, "locked");
    return;
  }
  if (t == "set" || t == "del") {
    std::string path = c["path"] | "";
    if (t == "set" && roomFor && !roomFor(n)) {  // the show would not fit in memory
      reply(client, id, "full");
      return;
    }
    err = t == "set" ? state_.set(path, c["v"], true) : state_.del(path, true);
    reply(client, id, err, err.empty() ? "" : state_.errorField());
    if (err.empty()) pushAll(state_.changed());
    return;
  }
  if (onCommand && onCommand(t, c, now, err)) {
    reply(client, id, err, err == "value" ? state_.errorField() : "");
    return;
  }
  if (t == "pb" || t == "blackout" || t == "master") err = cmdPlayback(c);
  else if (t == "sel") err = cmdSel(c);
  else if (t == "prog") err = cmdProg(c);
  else if (t == "colour") err = cmdProgrammer("colour", c);
  else if (t == "palette") err = cmdProgrammer("palette", c);
  else if (t == "wheel") err = cmdProgrammer("wheelMatch", c["match"]);
  else if (t == "effect") err = cmdProgrammer("effect", c);
  else if (t == "fx") err = cmdFx(c);
  else if (t == "cue") err = cmdCue(c);
  else if (t == "pos") err = cmdPos(c);
  else if (t == "show") err = onShow ? onShow(c) : "busy";
  else if (t == "box") err = onBox ? onBox(c) : "busy";
  else if (t == "lib") {
    LibReply r;
    err = onLib ? onLib(c, r) : "busy";
    return libReply(client, id, err, r);
  }
  else if (t == "rdm") {
    std::string body;
    err = onRdm ? onRdm(c, body) : "busy";
    return typedReply(client, id, err, "rdm", body.empty() ? "{}" : body);
  }
  else return;  // unknown: ignored (forward compatible)
  reply(client, id, err, err == "value" ? state_.errorField() : "");
}

void Protocol::onBinary(int client, const uint8_t *d, size_t n, uint32_t now) {
  auto it = sessions_.find(client);
  if (it == sessions_.end() || !it->second.welcomed || n < 3) return;
  it->second.lastSeen = now;
  if (d[0] != kFaders) return;
  size_t count = get16(d + 1);
  if (n < 3 + count * 5) return;
  for (size_t i = 0; i < count; i++) {
    const uint8_t *e = d + 3 + i * 5;
    int pb = get16(e);
    uint8_t kind = e[2];
    uint16_t v = get16(e + 3);
    // a fader may move before its playback has cues (the level is kept);
    // a client's numbers grow each map to 4,096 at most (65,536 before)
    auto &m = kind == 0 ? faders_ : speeds_;
    if (!m.count(pb) && m.size() >= 4096) continue;
    m[pb] = v;
    if (onFader) onFader(pb, kind, v);
  }
}

void Protocol::tick(uint32_t now) {
  std::vector<int> drop;
  for (auto &s : sessions_) {
    if ((int32_t)(now - s.second.lastSeen) > (int32_t)kDropAfterMs) {
      drop.push_back(s.first);
      continue;
    }
    if (s.second.welcomed && (int32_t)(now - s.second.lastPing) >= (int32_t)kPingEveryMs) {
      s.second.lastPing = now;
      sink_.text(s.first, "{\"t\":\"ping\"}");
    }
  }
  for (int c : drop) {
    sessions_.erase(c);
    sink_.close(c);
  }
  if (!drop.empty()) editingChanged();  // a dropped client's EDIT ends too
}

uint16_t Protocol::fader(int pb) const {
  auto it = faders_.find(pb);
  return it == faders_.end() ? 0 : it->second;
}

uint16_t Protocol::speedKnob(int pb) const {
  auto it = speeds_.find(pb);
  return it == speeds_.end() ? 32768 : it->second;
}

// --- outgoing fast data ---------------------------------------------------------

void Protocol::sendLive(const std::vector<LiveLevel> &levels) {
  std::vector<uint8_t> b;
  b.push_back(kLive);
  put32(b, state_.rev());
  put16(b, (uint16_t)levels.size());
  for (const LiveLevel &l : levels) {
    put16(b, l.pb);
    put16(b, l.level);
    put16(b, (uint16_t)l.speed);
    put16(b, l.cue);
    b.push_back(l.flags);
  }
  // every playback once a second (and to a new client); between those
  // only the playbacks that moved, nothing when none did
  auto same = [](const LiveLevel &a, const LiveLevel &o) {
    return a.level == o.level && a.speed == o.speed && a.cue == o.cue && a.flags == o.flags;
  };
  std::vector<uint8_t> d;
  uint16_t moved = 0;
  for (const LiveLevel &l : levels) {
    auto it = lastLive_.find(l.pb);
    if (it != lastLive_.end() && same(l, it->second)) continue;
    if (!moved) {
      d.push_back(kLive);
      put32(d, state_.rev());
      put16(d, 0);
    }
    moved++;
    put16(d, l.pb);
    put16(d, l.level);
    put16(d, (uint16_t)l.speed);
    put16(d, l.cue);
    d.push_back(l.flags);
  }
  if (moved) d[5] = (uint8_t)(moved & 0xff), d[6] = (uint8_t)(moved >> 8);
  bool all = ++liveRepeat_ >= 10;
  if (all) liveRepeat_ = 0;
  lastLive_.clear();
  for (const LiveLevel &l : levels) lastLive_[l.pb] = l;
  for (auto &s : sessions_) {
    if (!s.second.welcomed || !s.second.live) continue;
    if (all || !s.second.gotLive) {
      s.second.gotLive = true;
      sink_.binary(s.first, b.data(), b.size());
    } else if (moved) {
      sink_.binary(s.first, d.data(), d.size());
    }
  }
}

void Protocol::sendDmx(uint8_t universe, const uint8_t dmx[512]) {
  uint8_t b[514];
  b[0] = kDmx;
  b[1] = universe;
  std::memcpy(b + 2, dmx, 512);
  for (auto &s : sessions_)
    if (s.second.welcomed && std::find(s.second.dmx.begin(), s.second.dmx.end(), universe) != s.second.dmx.end())
      sink_.binary(s.first, b, sizeof b);
}

void Protocol::sendAudio(uint8_t volume, uint8_t peak, uint8_t beat, const uint8_t bands[16], uint16_t peakHz,
                         float agcGain) {
  uint8_t b[23] = {kAudio, volume, peak, beat};  // + the main pitch (Hz, u16) and the AGC gain x 10
  std::memcpy(b + 4, bands, 16);
  b[20] = (uint8_t)(peakHz & 255), b[21] = (uint8_t)(peakHz >> 8);
  b[22] = (uint8_t)std::min(255.f, agcGain * 10);
  for (auto &s : sessions_)
    if (s.second.welcomed && s.second.audio) sink_.binary(s.first, b, sizeof b);
}

bool Protocol::pinOk(const std::string &p, uint32_t now) {
  if (pin_.empty()) return true;
  if (pinMisses_ >= 5 && (int32_t)(now - pinBlockedUntil_) < 0) return false;
  if (p == pin_) {
    pinMisses_ = 0;
    return true;
  }
  if (++pinMisses_ >= 5) pinBlockedUntil_ = now + 30000;
  return false;
}

void Protocol::setPin(const std::string &pin) {
  bool changed = pin != pin_;
  pin_ = pin;
  if ((state_.get("box/pinSet") | false) != !pin.empty()) {
    JsonDocument d;
    d["pinSet"] = !pin.empty();
    change("box", d.as<JsonVariantConst>());
  }
  if (changed && onSettings) onSettings();
}

// What the PIN guards: setup and OPTIONS, not PLAYBACK / EDIT.
bool Protocol::guarded(const std::string &t, JsonVariantConst c) const {
  if (t == "show" || t == "box") return true;
  if (t == "lib") return std::string(c["do"] | "") == "add";
  if (t == "rdm") return std::string(c["do"] | "") != "get";  // RDM changes the fixtures' own settings
  if (t != "set" && t != "del") return false;
  std::string path = c["path"] | "";
  std::string root = path.substr(0, path.find('/'));
  return root == "fixtures" || root == "library" || root == "outputs" || root == "matrices" || root == "groups" ||
         root == "layout" || root == "box" || root == "audio" || root == "input";
}

void Protocol::libChanged(uint32_t rev, const std::vector<std::string> &makers) {
  JsonDocument d;
  d["t"] = "libChanged";
  d["rev"] = rev;
  JsonArray a = d["makers"].to<JsonArray>();
  for (const std::string &m : makers) a.add(m);
  broadcast(d);
}

std::string Protocol::libAllowed(int client, JsonVariantConst c, uint32_t now) {
  auto it = sessions_.find(client);
  if (it == sessions_.end() || !it->second.welcomed) return "hello";
  it->second.lastSeen = now;
  if (!pin_.empty() && !it->second.unlocked && guarded("lib", c)) return "pin";
  return onLib ? "" : "busy";
}

std::string Protocol::showAllowed(int client, JsonVariantConst c, uint32_t now) {
  auto it = sessions_.find(client);
  if (it == sessions_.end() || !it->second.welcomed) return "hello";
  it->second.lastSeen = now;
  if (!pin_.empty() && !it->second.unlocked && guarded("show", c)) return "pin";
  return "";
}

void Protocol::showReply(int client, JsonVariantConst id, const std::string &err) {
  reply(client, id, err, err == "value" ? state_.errorField() : "");
}

void Protocol::libReply(int client, JsonVariantConst id, const std::string &err, const LibReply &r) {
  typedReply(client, id, err, "lib", r.body);
  if (err.empty() && r.body.size() >= 2 && r.body[0] == '{' && !r.changed.empty()) libChanged(r.rev, r.changed);
}

void Protocol::typedReply(int client, JsonVariantConst id, const std::string &err, const char *type,
                          const std::string &body) {
  if (!err.empty() || body.size() < 2 || body[0] != '{') return reply(client, id, err.empty() ? "busy" : err);
  std::string out = std::string("{\"t\":\"") + type + "\"";
  if (!id.isNull()) {
    std::string i;
    serializeJson(id, i);
    out += ",\"id\":" + i;
  }
  if (body != "{}") out += "," + body.substr(1);
  else out += "}";
  if (canSend && !canSend(out.size())) return reply(client, id, "full");
  sink_.text(client, out);
}

void Protocol::rdmChanged(const std::string &body) {
  if (body.size() < 2 || body[0] != '{') return;
  std::string out = "{\"t\":\"rdm\"" + (body == "{}" ? std::string("}") : "," + body.substr(1));
  for (auto &s : sessions_)
    if (s.second.welcomed && (!canSend || canSend(out.size()))) sink_.text(s.first, out);
}

bool Protocol::wantsView(const std::string &path) const {
  for (auto &s : sessions_)
    if (s.second.welcomed && s.second.view == path) return true;
  return false;
}

void Protocol::sendView(const std::string &path, const uint8_t *frame, size_t n) {
  for (auto &s : sessions_)
    if (s.second.welcomed && s.second.view == path) sink_.binary(s.first, frame, n);
}

// --- programmer -----------------------------------------------------------------

std::string Protocol::cmdSel(JsonVariantConst c) {
  JsonDocument sel;
  std::vector<int> all = state_.fixtureSlots();
  std::vector<int> cur = ints(state_.get("programmer/selection/fixtures"));
  std::vector<int> out;
  std::string what = c["do"] | "";
  if (what.empty()) {
    out = ints(c["fixtures"]);
    for (int g : ints(c["groups"]))  // a group adds its fixtures, in its order
      for (int f : ints(state_.get("groups/" + std::to_string(g) + "/fixtures")))
        if (std::find(out.begin(), out.end(), f) == out.end()) out.push_back(f);
  } else if (what == "all") {
    out = all;
  } else if (what == "none") {
  } else if (what == "odd" || what == "even") {  // 1st, 3rd ... / 2nd, 4th ... of the selection
    const std::vector<int> &base = cur.empty() ? all : cur;
    for (size_t i = what == "odd" ? 0 : 1; i < base.size(); i += 2) out.push_back(base[i]);
  } else if (what == "invert") {
    for (int f : all)
      if (std::find(cur.begin(), cur.end(), f) == cur.end()) out.push_back(f);
  } else if (what == "next" || what == "prev") {  // one at a time through the patched slots
    if (all.empty()) return "";
    int at = cur.size() == 1 ? (int)(std::find(all.begin(), all.end(), cur[0]) - all.begin()) : -1;
    int n = (int)all.size();
    if (at < 0 || at >= n) at = what == "next" ? -1 : 0;
    out.push_back(all[(at + (what == "next" ? 1 : n - 1)) % n]);
  } else {
    return "value";
  }
  JsonArray f = sel["fixtures"].to<JsonArray>();
  for (int x : out) f.add(x);
  JsonArray g = sel["groups"].to<JsonArray>();
  for (int x : ints(c["groups"])) g.add(x);
  change("programmer/selection", sel.as<JsonVariantConst>());
  return "";
}

// True only when fixture [slot]'s mode is known and has neither [a] nor [b].
bool Protocol::knownWithout(int slot, const char *a, const char *b) const {
  JsonVariantConst f = state_.get("fixtures/" + std::to_string(slot));
  for (JsonVariantConst m : state_.get(std::string("library/") + (f["type"] | "")).operator[]("modes").as<JsonArrayConst>())
    if (std::strcmp(m["name"] | "", f["mode"] | "") == 0) return !hasAttr(slot, a) && !hasAttr(slot, b);
  return false;  // not known: it may well have them
}

// Whether fixture [slot]'s mode has attribute [attr] (from the library).
bool Protocol::hasAttr(int slot, const char *attr) const {
  JsonVariantConst f = state_.get("fixtures/" + std::to_string(slot));
  for (JsonVariantConst m : state_.get(std::string("library/") + (f["type"] | "")).operator[]("modes").as<JsonArrayConst>()) {
    if (std::strcmp(m["name"] | "", f["mode"] | "") != 0) continue;
    for (JsonVariantConst a : m["attrs"].as<JsonArrayConst>())
      if (std::strcmp(a | "", attr) == 0) return true;
  }
  return false;
}

std::string Protocol::cmdProg(JsonVariantConst c) {
  std::string what = c["do"] | "";
  if (what == "clear" || what == "clear_all") {
    JsonDocument p;
    p["values"].to<JsonObject>();
    p["fx"].to<JsonArray>();
    p["colour"] = nullptr;
    p["palette"] = nullptr;
    p["effect"] = nullptr;
    p["colours"] = nullptr;
    if (what == "clear_all") {
      p["selection"]["fixtures"].to<JsonArray>();
      p["selection"]["groups"].to<JsonArray>();
      p["loaded"] = nullptr;
    }
    change("programmer", p.as<JsonVariantConst>());
    return "";
  }
  if (what == "home") {  // EDIT > HOME: the selection's Pan and Tilt to the middle
    JsonDocument h;
    JsonObject set = h["set"].to<JsonObject>();
    for (JsonVariantConst f : state_.get("programmer/selection/fixtures").as<JsonArrayConst>()) {
      if (!hasAttr(f.as<int>(), "Pan") && !hasAttr(f.as<int>(), "Tilt")) continue;  // a par has nothing to home
      JsonObject v = set[std::to_string(f.as<int>())].to<JsonObject>();
      v["Pan"] = 32768;
      v["Tilt"] = 32768;
    }
    return set.size() ? cmdProg(h.as<JsonVariantConst>()) : std::string();
  }
  JsonVariantConst set = c["set"];
  if (!set.is<JsonObjectConst>()) return "value";
  for (JsonPairConst f : set.as<JsonObjectConst>()) {
    if (!f.value().is<JsonObjectConst>()) return "value";
    for (JsonPairConst a : f.value().as<JsonObjectConst>())
      if (!isLevel(a.value()) && !a.value().isNull()) return "value";
  }
  // one change for every fixture (one message to each client: a fader over 9
  // fixtures was 9 messages, each waiting for the ACK of the one before)
  JsonDocument all;
  JsonObject out = all.to<JsonObject>();
  for (JsonPairConst f : set.as<JsonObjectConst>()) {
    JsonObject v = out[f.key()].to<JsonObject>();
    for (JsonPairConst a : state_.get(std::string("programmer/values/") + f.key().c_str()).as<JsonObjectConst>())
      v[a.key()] = a.value();
    for (JsonPairConst a : f.value().as<JsonObjectConst>()) {
      if (a.value().isNull()) v.remove(a.key());
      else v[a.key()] = a.value();
    }
  }
  if (out.size() == 1) change(std::string("programmer/values/") + out.begin()->key().c_str(), set[out.begin()->key()]);
  else change("programmer/values", all.as<JsonVariantConst>());
  return "";
}

std::string Protocol::cmdProgrammer(const char *field, JsonVariantConst v) {
  JsonDocument d;
  if (v.is<JsonObjectConst>()) {
    for (JsonPairConst p : v.as<JsonObjectConst>()) {
      std::string k = p.key().c_str();
      if (k != "t" && k != "id") d[k].set(p.value());
    }
  } else {
    d.set(v);
  }
  JsonDocument wrap;
  wrap[field].set(d.as<JsonVariantConst>());
  change("programmer", wrap.as<JsonVariantConst>());
  return "";
}

std::string Protocol::cmdFx(JsonVariantConst c) {
  std::string kind = c["kind"] | "";
  if (kind != "intensity" && kind != "colour" && kind != "position" && kind != "beam") return "value";
  JsonDocument d;
  JsonArray list = d.to<JsonArray>();
  for (JsonVariantConst f : state_.get("programmer/fx").as<JsonArrayConst>())
    if (std::string(f["kind"] | "") != kind) list.add(f);
  if (std::string(c["fx"] | "none") != "none") {
    JsonObject f = list.add<JsonObject>();
    for (JsonPairConst p : c.as<JsonObjectConst>()) {
      std::string k = p.key().c_str();
      if (k != "t" && k != "id") f[k].set(p.value());
    }
    f["fixtures"].set(state_.get("programmer/selection/fixtures"));
  }
  JsonDocument wrap;
  wrap["fx"].set(d.as<JsonVariantConst>());
  std::string fx = c["fx"] | "none";
  if (kind == "colour" && fx != "none") {
    wrap["effect"] = nullptr;  // one thing moves the colours at a time
    if (colourFxOwnColours(fx)) wrap["palette"] = nullptr;  // rainbow ... bring their own colours
  }
  change("programmer", wrap.as<JsonVariantConst>());
  return "";
}

std::string Protocol::cmdCue(JsonVariantConst c) {
  int pb = c["pb"] | 0;
  if (pb < 1) return "value";
  std::string pbPath = "playbacks/" + std::to_string(pb);
  std::string what = c["do"] | "";
  JsonArrayConst cues = state_.get(pbPath + "/cues").as<JsonArrayConst>();
  int number = c["cue"] | 0;
  int index = 0;  // 1-based position of cue [number]
  int i = 0;
  for (JsonVariantConst q : cues) {
    i++;
    if ((q["n"] | 0) == number) index = i;
  }
  if (what == "add") {  // ADD: a new, empty cue (RECORD fills it)
    if (number < 1) number = (int)cues.size() + 1;
    JsonDocument cue;
    cue["n"] = number;
    cue["values"].to<JsonObject>();
    cue["fx"].to<JsonArray>();
    cue["fixtures"].to<JsonArray>();
    cue["groups"].to<JsonArray>();
    if (index) return "value";
    JsonDocument list;
    JsonArray l = list.to<JsonArray>();
    bool placed = false;
    for (JsonVariantConst q : cues) {
      if (!placed && (q["n"] | 0) > number) {
        l.add(cue.as<JsonVariantConst>());
        placed = true;
      }
      l.add(q);
    }
    if (!placed) l.add(cue.as<JsonVariantConst>());
    JsonDocument wrap;
    wrap["cues"].set(list.as<JsonVariantConst>());
    change(pbPath, wrap.as<JsonVariantConst>());
    return "";
  }
  if (what == "record" || what == "insert") {
    if (number < 1) number = (int)cues.size() + 1;
    JsonDocument cue;
    cue["n"] = number;
    JsonVariantConst p = state_.get("programmer");
    cue["values"].set(p["values"]);
    cue["fx"].set(p["fx"]);
    cue["colour"].set(p["colour"]);
    cue["palette"].set(p["palette"]);
    cue["effect"].set(p["effect"]);
    cue["colours"].set(p["colours"]);
    cue["wheelMatch"].set(p["wheelMatch"]);
    cue["fixtures"].set(p["selection"]["fixtures"]);
    cue["groups"].set(p["selection"]["groups"]);
    {  // the recorded cue is the loaded one now (EDIT: its fixtures and groups red, as Classic)
      JsonDocument l;
      l["pb"] = pb;
      l["cue"] = number;
      change("programmer/loaded", l.as<JsonVariantConst>());
    }
    if (index && what == "record") {
      change(pbPath + "/cues/" + std::to_string(index), cue.as<JsonVariantConst>());
      return "";
    }
    if (index) return "value";  // insert onto an existing number
    // keep the list ordered by number
    JsonDocument list;
    JsonArray l = list.to<JsonArray>();
    bool placed = false;
    for (JsonVariantConst q : cues) {
      if (!placed && (q["n"] | 0) > number) {
        l.add(cue.as<JsonVariantConst>());
        placed = true;
      }
      l.add(q);
    }
    if (!placed) l.add(cue.as<JsonVariantConst>());
    JsonDocument wrap;
    wrap["cues"].set(list.as<JsonVariantConst>());
    change(pbPath, wrap.as<JsonVariantConst>());
    return "";
  }
  if (!index) return "path";
  std::string cuePath = pbPath + "/cues/" + std::to_string(index);
  if (what == "delete") {
    if (state_.del(cuePath, false).empty()) pushAll(state_.changed());
    return "";
  }
  if (what == "load") {
    JsonVariantConst q = state_.get(cuePath);
    JsonDocument p;
    p["values"].set(q["values"]);
    p["fx"].set(q["fx"]);
    p["colour"].set(q["colour"]);
    p["palette"].set(q["palette"]);
    p["effect"].set(q["effect"]);
    p["colours"].set(q["colours"]);
    p["wheelMatch"].set(q["wheelMatch"]);
    p["selection"]["fixtures"].set(q["fixtures"]);
    if (q["groups"].is<JsonArrayConst>()) p["selection"]["groups"].set(q["groups"]);
    else p["selection"]["groups"].to<JsonArray>();
    p["loaded"]["pb"] = pb;
    p["loaded"]["cue"] = number;
    change("programmer", p.as<JsonVariantConst>());
    return "";
  }
  return "value";
}

std::string Protocol::cmdPos(JsonVariantConst c) {
  int n = c["n"] | 0;
  if (n < 1) return "value";
  std::string path = "positions/" + std::to_string(n);
  std::string what = c["do"] | "";
  if (what == "store") {  // every selected head's own aim, and the order they were selected in
    JsonDocument pos;
    if (!c["name"].isNull()) pos["name"] = c["name"];
    JsonObject pan = pos["pan"].to<JsonObject>(), tilt = pos["tilt"].to<JsonObject>();
    JsonArray order = pos["order"].to<JsonArray>();
    for (int f : ints(state_.get("programmer/selection/fixtures"))) {
      JsonVariantConst v = state_.get("programmer/values/" + std::to_string(f));
      if (v["Pan"].isNull() && v["Tilt"].isNull()) continue;
      if (!v["Pan"].isNull()) pan[std::to_string(f)] = v["Pan"];
      if (!v["Tilt"].isNull()) tilt[std::to_string(f)] = v["Tilt"];
      order.add(f);
    }
    change(path, pos.as<JsonVariantConst>());
    return "";
  }
  JsonVariantConst p = state_.get(path);
  if (p.isNull()) return "path";
  if (what == "delete") {
    if (state_.del(path, false).empty()) pushAll(state_.changed());
    return "";
  }
  if (what == "swap") {
    int with = c["with"] | 0;
    if (with < 1) return "value";
    std::string other = "positions/" + std::to_string(with);
    JsonDocument a, b;
    a.set(p);
    b.set(state_.get(other));
    state_.del(path, false);
    if (!b.isNull()) change(path, b.as<JsonVariantConst>()); else push(path);
    state_.del(other, false);
    change(other, a.as<JsonVariantConst>());
    return "";
  }
  if (what == "recall") {
    // POSITIONS > recall: "fixtures" (WITH FIXTURES): the stored heads, each its own aim, and
    // they become the selection; "value" (VALUE): every selected head the first stored aim;
    // "order" (BY ORDER): the stored aims to the selected heads in selection order, repeating
    std::string mode = c["mode"] | "value";
    std::vector<int> stored;  // the stored heads, in the order they were selected
    for (JsonVariantConst f : p["order"].as<JsonArrayConst>()) stored.push_back(f.as<int>());
    if (stored.empty()) {  // stored by an older box: by number
      for (JsonPairConst kv : p["pan"].as<JsonObjectConst>()) stored.push_back(std::atoi(kv.key().c_str()));
      for (JsonPairConst kv : p["tilt"].as<JsonObjectConst>()) {
        int f = std::atoi(kv.key().c_str());
        if (std::find(stored.begin(), stored.end(), f) == stored.end()) stored.push_back(f);
      }
      std::sort(stored.begin(), stored.end());
    }
    if (stored.empty()) return "";
    auto aim = [&](int to, int from) {  // head [to] gets the aim stored for head [from]
      JsonDocument v;
      std::string k = std::to_string(from);
      if (!p["pan"][k].isNull()) v["Pan"] = p["pan"][k];
      if (!p["tilt"][k].isNull()) v["Tilt"] = p["tilt"][k];
      change("programmer/values/" + std::to_string(to), v.as<JsonVariantConst>());
    };
    if (mode == "fixtures") {
      for (int f : stored) aim(f, f);
      JsonDocument s;
      JsonArray fs = s["fixtures"].to<JsonArray>();
      for (int f : stored) fs.add(f);
      s["groups"].to<JsonArray>();
      change("programmer/selection", s.as<JsonVariantConst>());
      return "";
    }
    // VALUE and BY ORDER: on the selection; a fixture that has no Pan / Tilt is left out
    std::vector<int> heads;
    for (int f : ints(state_.get("programmer/selection/fixtures")))
      if (!knownWithout(f, "Pan", "Tilt")) heads.push_back(f);
    for (size_t i = 0; i < heads.size(); i++)
      aim(heads[i], mode == "order" ? stored[i % stored.size()] : stored.front());
    return "";
  }
  return "value";
}

// The stand-in engine for playbacks: keeps "live" up to date so the apps
// and the tests see GO / FLASH / RELEASE work. The real engine replaces it
// through onPlayback.
std::string Protocol::cmdPlayback(JsonVariantConst c) {
  std::string t = c["t"] | "";
  if (t == "blackout") {
    JsonDocument d;
    d["blackout"] = c["on"] | false;
    change("live", d.as<JsonVariantConst>());
    return "";
  }
  if (t == "master") {
    if (!c["v"].is<int>()) return "value";
    JsonDocument d;
    d["master"] = std::min(65535, std::max(0, c["v"].as<int>()));
    change("live", d.as<JsonVariantConst>());
    return "";
  }
  std::string what = c["do"] | "";
  if (what == "release_all") {
    for (JsonPairConst p : state_.get("live/playbacks").as<JsonObjectConst>()) {
      JsonDocument d;
      d["running"] = false;
      d["cue"] = 0;
      d["flashing"] = false;
      change(std::string("live/playbacks/") + p.key().c_str(), d.as<JsonVariantConst>());
    }
    return "";
  }
  int pb = c["pb"] | 0;
  if (pb < 1) return "value";
  std::string k = std::to_string(pb);
  JsonArrayConst cues = state_.get("playbacks/" + k + "/cues").as<JsonArrayConst>();
  int count = (int)cues.size();
  JsonVariantConst live = state_.get("live/playbacks/" + k);
  int cue = live["cue"] | 0;
  JsonDocument d;
  if (what == "go" || what == "back") {
    if (!count) return "path";
    int next = what == "go" ? (cue >= count ? 1 : cue + 1) : (cue <= 1 ? count : cue - 1);
    d["cue"] = next;
    d["running"] = true;
  } else if (what == "flash") {
    d["flashing"] = c["on"] | false;
  } else if (what == "release") {
    d["running"] = false;
    d["cue"] = 0;
    d["flashing"] = false;
  } else if (what == "swap") {
    int with = c["with"] | 0;
    if (with < 1 || with == pb) return "value";
    std::string a = "playbacks/" + k, b = "playbacks/" + std::to_string(with);
    JsonDocument va, vb;
    va.set(state_.get(a));
    vb.set(state_.get(b));
    state_.del(a, false);
    state_.del(b, false);
    if (!vb.isNull()) state_.set(a, vb.as<JsonVariantConst>(), false);
    if (!va.isNull()) state_.set(b, va.as<JsonVariantConst>(), false);
    push(a);
    push(b);
    return "";
  } else {
    return "value";
  }
  change("live/playbacks/" + k, d.as<JsonVariantConst>());
  return "";
}

}  // namespace dled
