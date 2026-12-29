// show_engine.cpp -- see show_engine.h.

#include "show_engine.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

namespace dled {

namespace {

float clamp01(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }
float clamp16(float v) { return v < 0 ? 0 : v > 65535 ? 65535 : v; }

std::vector<int> ints(JsonVariantConst a) {
  std::vector<int> out;
  for (JsonVariantConst v : a.as<JsonArrayConst>())
    if (v.is<int>()) out.push_back(v.as<int>());
  return out;
}

bool isColourAttr(const std::string &a) { return a.compare(0, 8, "ColorAdd") == 0 || a.compare(0, 8, "ColorSub") == 0; }

float hexChan(const char *s, int i) {
  char b[3] = {s[i], s[i + 1], 0};
  return std::strtol(b, nullptr, 16) / 255.f;
}

// An attribute with named slots (sets): Color1, Gobo2, Prism1, Shutter1, Frost1, Effects1
bool slotAttr(const std::string &a) {
  for (const char *p : {"Color", "Gobo", "Prism", "Shutter", "Frost", "Effects"}) {
    size_t n = std::strlen(p);
    if (a.size() == n + 1 && a.compare(0, n, p) == 0 && a[n] >= '0' && a[n] <= '9') return true;
  }
  return false;
}

}  // namespace

bool Engine::Fix::has(const std::string &a) const {
  for (auto &c : chans)
    if (c.first == a) return true;
  return false;
}

void Engine::Fix::cellAt(int c, int &x, int &y) const {
  int k = flip ? cells - 1 - c : c;
  switch (((rot % 360) + 360) % 360) {
    case 90: x = lx, y = ly + k; break;
    case 180: x = lx + cells - 1 - k, y = ly; break;
    case 270: x = lx, y = ly + cells - 1 - k; break;
    default: x = lx + k, y = ly; break;
  }
}

bool Engine::Look::touches(int slot) const {
  if (values.count(slot)) return true;
  if (palette)
    for (auto &p : parts)
      if (std::find(p.begin(), p.end(), slot) != p.end()) return true;
  if (effect && std::find(effFixtures.begin(), effFixtures.end(), slot) != effFixtures.end()) return true;
  for (auto &f : fx)
    if (f.kind == "colour" && std::find(f.fixtures.begin(), f.fixtures.end(), slot) != f.fixtures.end()) return true;
  return false;
}

Engine::Engine(StateStore &state, ChangeFn change) : st_(state), change_(std::move(change)) {}

void Engine::attach(Protocol &p) {
  p.onCommand = [this](const std::string &t, JsonVariantConst c, uint32_t now, std::string &err) {
    return command(t, c, now, err);
  };
  p.onFader = [this](int pb, uint8_t kind, uint16_t v) { fader(pb, kind, v); };
  p.onEditing = [this](bool on) { setEditing(on); };
  p.onChange = [this](const std::string &path) { dirty(path); };
}

void Engine::dirty(const std::string &path) {
  if (path.empty()) {  // the whole state replaced (a show opened, imported, restored)
    dirtyFix_ = dirtyProg_ = dirtyPb_ = dirtyPal_ = dirtyPbAll_ = true;
    stopAll_ = true;
    return;
  }
  std::string root = path.substr(0, path.find('/'));
  if (root == "fixtures" || root == "library" || root == "layout" || root == "matrices") dirtyFix_ = true;
  else if (root == "programmer") dirtyProg_ = true;
  else if (root == "playbacks") {
    // only the playback that changed is compiled again (a big show takes
    // about 0.4 s for all of them on the S3: GO while editing stuttered)
    size_t a = path.find('/');
    if (a == std::string::npos) dirtyPbAll_ = true;
    else dirtyPbIds_.insert(std::atoi(path.c_str() + a + 1));
    dirtyPb_ = true;
  }
  else if (root == "palettes" || root == "box") dirtyPal_ = true;
}

// --- compile the show into the engine's structures --------------------------------

Colour Engine::colourOf(JsonVariantConst j) const {
  Colour c;
  JsonArrayConst rgb = j["rgb"].as<JsonArrayConst>();
  if (rgb.size() >= 3) {
    c.r = rgb[0].as<float>() / 65535.f;
    c.g = rgb[1].as<float>() / 65535.f;
    c.b = rgb[2].as<float>() / 65535.f;
  }
  JsonVariantConst x = j["extra"];
  c.w = (x["W"] | 0) / 65535.f;
  c.a = (x["A"] | 0) / 65535.f;
  c.uv = (x["UV"] | 0) / 65535.f;
  return c;
}

void Engine::compileFixtures() {
  fix_.clear();
  JsonVariantConst lib = st_.get("library");
  for (JsonPairConst kv : st_.get("fixtures").as<JsonObjectConst>()) {
    JsonVariantConst f = kv.value();
    const char *type = f["type"] | "";
    if (!*type) continue;
    if (!f["matrix"].isNull()) {  // a matrix tile: colour and intensity, no DMX (its node draws it)
      Fix x;
      x.slot = std::atoi(kv.key().c_str());
      x.univ = 0;
      x.matrix = f["matrix"] | 0;
      x.seg = f["seg"] | 0;
      {  // its size in pixels: the whole matrix, or its segment
        JsonVariantConst m = st_.get("matrices/" + std::to_string(x.matrix));
        JsonVariantConst p = m["panels"];
        x.pw = (p["w"] | 16) * (p["cols"] | 1);
        x.ph = (p["h"] | 16) * (p["rows"] | 1);
        JsonVariantConst sg = m["segments"][x.seg - 1];
        if (x.seg > 0 && !sg.isNull()) {
          x.pw = (sg["x1"] | x.pw) - (sg["x0"] | 0);
          x.ph = (sg["y1"] | x.ph) - (sg["y0"] | 0);
        }
        if (x.pw < 1) x.pw = 1;
        if (x.ph < 1) x.ph = 1;
      }
      x.chans = {{"ColorAdd_R", 0}, {"ColorAdd_G", 0}, {"ColorAdd_B", 0}, {"ColorAdd_W", 0}};
      x.virt = x.rgb = x.w = true;
      x.whiteMode = "none";
      x.amberFromColour = false;
      fix_[x.slot] = x;
      continue;
    }
    JsonVariantConst mode;
    for (JsonVariantConst m : lib[type]["modes"].as<JsonArrayConst>())
      if (std::strcmp(m["name"] | "", f["mode"] | "") == 0) mode = m;
    if (mode.isNull()) continue;
    Fix x;
    x.slot = std::atoi(kv.key().c_str());
    x.univ = f["univ"] | 1;
    x.addr = f["addr"] | 1;
    if (x.univ < 1 || x.univ > kUniverses || x.addr < 1) continue;
    std::map<std::string, int> seen;
    int cells = 1;
    for (JsonVariantConst a : mode["attrs"].as<JsonArrayConst>()) {
      std::string s = a | "";
      std::string base = s.size() > 5 && s.compare(s.size() - 5, 5, ".fine") == 0 ? s.substr(0, s.size() - 5) : s;
      int cell = 0;
      // cells: repeated emitters / dimmers (pixels); another attribute twice
      // (an LPU custom 2 on two channels) is one value on both channels
      bool pixel = base.rfind("ColorAdd_", 0) == 0 || base.rfind("ColorSub_", 0) == 0 || base == "Dimmer";
      if (!s.empty() && pixel) {
        if (s == base) cell = seen[base]++;
        else cell = seen[base] > 0 ? seen[base] - 1 : 0;
      }
      if (cell + 1 > cells) cells = cell + 1;
      x.chans.push_back({s, cell});
    }
    x.cells = cells;
    x.hasDimmer = x.has("Dimmer");
    // virtual dimmer: as set; not set, a fixture without a dimmer has one (an LPU
    // show sets it as the .show does: there the fader leaves such a fixture alone)
    x.virt = f["virtDim"].is<bool>() ? f["virtDim"].as<bool>() : !x.hasDimmer;
    x.invPan = f["invPan"] | false;
    x.invTilt = f["invTilt"] | false;
    x.swapPT = f["swapPT"] | false;
    x.whiteMode = f["whiteMode"] | "accurate";
    x.amberFromColour = f["amberMix"] | true;
    for (JsonPairConst c : f["cal"].as<JsonObjectConst>()) x.cal[c.key().c_str()] = (c.value() | 100) / 100.f;
    x.rgb = x.has("ColorAdd_R") || x.has("ColorAdd_G") || x.has("ColorAdd_B");
    x.cmy = x.has("ColorSub_C") || x.has("ColorSub_M") || x.has("ColorSub_Y");
    x.w = x.has("ColorAdd_W");
    x.wwcw = x.has("ColorAdd_WW") || x.has("ColorAdd_CW");
    x.amber = x.has("ColorAdd_RY");
    x.uv = x.has("ColorAdd_UV");
    for (JsonPairConst d : mode["defaults"].as<JsonObjectConst>()) x.defaults[d.key().c_str()] = d.value().as<float>();
    for (auto &c : x.chans) {  // every attribute present from the start: 0 is what an absent one gave
      if (c.first.empty()) continue;
      bool fine = c.first.size() > 5 && c.first.compare(c.first.size() - 5, 5, ".fine") == 0;
      x.idle[fine ? c.first.substr(0, c.first.size() - 5) : c.first] = 0;
    }
    x.idle["Pan"] = x.idle["Tilt"] = 32767;  // idle: the centre as the LPU (127 / 255)
    for (auto &d : x.defaults) x.idle[d.first] = d.second;
    for (JsonPairConst s : mode["sets"].as<JsonObjectConst>()) {
      std::vector<WheelSet> list;
      for (JsonVariantConst e : s.value().as<JsonArrayConst>()) {
        WheelSet w;
        w.name = e["name"] | "";
        w.v = e["v"] | 0;
        const char *rgb = e["rgb"] | "";
        if (std::strlen(rgb) == 6) {
          w.hasRgb = true;
          w.c.r = hexChan(rgb, 0), w.c.g = hexChan(rgb, 2), w.c.b = hexChan(rgb, 4);
        }
        list.push_back(w);
      }
      x.sets[s.key().c_str()] = list;
    }
    {  // channels that switch the lamp or reset the fixture, by their named ranges
      JsonArrayConst table = lib[type]["ranges"].as<JsonArrayConst>();
      JsonArrayConst refs = mode["ranges"].as<JsonArrayConst>();
      JsonArrayConst attrs = mode["attrs"].as<JsonArrayConst>();
      for (size_t i = 0; i < attrs.size() && i < refs.size(); i++) {
        std::string a = attrs[i] | "";
        if (a.empty() || !refs[i].is<int>()) continue;
        bool wheel = a.compare(0, 5, "Color") == 0 || a.compare(0, 4, "Gobo") == 0;
        bool jump = a.compare(0, 7, "Control") == 0;
        for (JsonArrayConst r : table[refs[i].as<int>()].as<JsonArrayConst>()) {
          if (jump) break;
          std::string k = r[3]["k"] | "";
          jump = k == "lampon" || k == "lampoff" || (k == "reset" && !wheel);
        }
        if (jump) x.jump.insert(a);
      }
    }
    if (mode["sets"].isNull()) {  // an open-library type: the slots from its ranges (DLED2_PROTOCOL.md 4)
      JsonArrayConst table = lib[type]["ranges"].as<JsonArrayConst>();
      JsonArrayConst refs = mode["ranges"].as<JsonArrayConst>();
      JsonArrayConst attrs = mode["attrs"].as<JsonArrayConst>();
      for (size_t i = 0; i < attrs.size() && i < refs.size(); i++) {
        std::string a = attrs[i] | "";
        if (!slotAttr(a) || x.sets.count(a) || !refs[i].is<int>()) continue;
        std::vector<WheelSet> list;
        for (JsonArrayConst r : table[refs[i].as<int>()].as<JsonArrayConst>()) {
          WheelSet w;
          w.name = r[2] | "";
          // a colour / gobo wheel keeps its slots only, not its rotation, shake or random ranges
          std::string k = r[3]["k"] | "";
          bool wheel = a.compare(0, 5, "Color") == 0 || a.compare(0, 4, "Gobo") == 0;
          if (w.name.empty() || k == "none" || (wheel && !k.empty() && k != "slot" && k != "open")) continue;
          if (std::any_of(list.begin(), list.end(), [&](const WheelSet &o) { return o.name == w.name; })) continue;
          w.v = (r[0] | 0) << 8;
          const char *rgb = r[3]["rgb"] | "";
          if (a.compare(0, 5, "Color") == 0 && std::strlen(rgb) == 6) {
            w.hasRgb = true;
            w.c.r = hexChan(rgb, 0), w.c.g = hexChan(rgb, 2), w.c.b = hexChan(rgb, 4);
          }
          list.push_back(w);
        }
        if (!list.empty()) x.sets[a] = list;
      }
    }
    fix_[x.slot] = x;
  }
  for (JsonPairConst kv : st_.get("layout").as<JsonObjectConst>()) {
    auto f = fix_.find(std::atoi(kv.key().c_str()));
    if (f == fix_.end()) continue;
    f->second.placed = true;
    f->second.lx = kv.value()["x"] | 0;
    f->second.ly = kv.value()["y"] | 0;
    f->second.rot = kv.value()["rot"] | 0;
    f->second.flip = kv.value()["flip"] | false;
    if (f->second.matrix) {  // R110: a screen covers w x h layout cells (default: 4 pixels a cell)
      f->second.lw = std::max(1, (int)(kv.value()["w"] | std::max(1, f->second.pw / 4)));
      f->second.lh = std::max(1, (int)(kv.value()["h"] | std::max(1, f->second.ph / 4)));
    }
  }
}

void Engine::compileLook(JsonVariantConst j, Look &l) {
  l = Look();
  for (JsonPairConst f : j["values"].as<JsonObjectConst>()) {
    Vals v;
    for (JsonPairConst a : f.value().as<JsonObjectConst>())
      if (!a.value().isNull()) v[a.key().c_str()] = a.value().as<float>();
    if (!v.empty()) l.values[std::atoi(f.key().c_str())] = v;
  }
  for (JsonVariantConst f : j["fx"].as<JsonArrayConst>()) {
    FxLayer x;
    x.kind = f["kind"] | "";
    x.fx = f["fx"] | "";
    if (!knownFx(x.kind, x.fx)) continue;
    x.size = (f["size"] | 65535) / 65535.f;
    x.speed = f["speed"] | 32768;
    x.phase = (f["phase"] | 0) / 65535.f;
    x.from = f["from"] | "palette";
    x.pal = f["pal"] | 0;
    x.attr = f["attr"] | "";
    x.smooth = f["smooth"] | false;
    x.ccw = std::string(f["dir"] | "cw") == "ccw";
    x.dir = f["dir"] | "fwd";
    x.fade = (f["fade"] | 0) / 65535.f;
    x.depth = (f["depth"] | 65535) / 65535.f;
    x.width = (f["width"] | 65535) / 65535.f;
    x.count = std::max(2, std::min(8, (int)(f["count"] | 3)));
    if (x.kind == "colour" && x.fx == "snap") x.fx = "steps", x.fade = 0;  // SNAP: STEPS with hard changes
    if (x.kind == "colour" && (x.fx == "steps" || x.fx == "fade")) x.fx += std::to_string(x.count);  // steps3 ...
    x.height = (f["height"] | 65535) / 65535.f;
    x.fixtures = ints(f["fixtures"]);
    for (JsonPairConst o : f["offsets"].as<JsonObjectConst>()) x.offsets[std::atoi(o.key().c_str())] = (o.value() | 0) / 65536.f;
    if (f["lpu"].is<JsonObjectConst>()) {
      x.lpuWave = f["lpu"]["wave"] | 0;
      x.lpuSpeed = (int8_t)(uint8_t)(f["lpu"]["speed"] | 0);  // the signed speed byte
      x.lpuSize = f["lpu"]["size"] | 0;
    }
    for (JsonVariantConst s : f["slots"].as<JsonArrayConst>()) x.slots.push_back(s.as<float>());
    l.fx.push_back(x);
  }
  JsonVariantConst p = j["palette"];
  if (p.is<JsonObjectConst>()) {
    l.palette = true;
    l.palId = p["id"] | 0;
    l.spread = p["spread"] | "group";
    for (JsonVariantConst part : p["parts"].as<JsonArrayConst>()) l.parts.push_back(ints(part));
    if (l.parts.empty()) l.parts.push_back(ints(p["fixtures"]));
  }
  JsonVariantConst e = j["effect"];
  if (e.is<JsonObjectConst>() && effectIndex(e["fx"] | "") >= 0) {
    l.effect = true;
    l.eff.fx = e["fx"] | "";
    l.eff.sx = e["sx"] | 128;
    l.eff.ix = e["ix"] | 128;
    l.eff.c1 = e["c1"] | 128;
    l.eff.c2 = e["c2"] | 128;
    l.eff.c3 = e["c3"] | 16;
    l.eff.o1 = e["o1"] | false;
    l.eff.o2 = e["o2"] | false;
    l.eff.o3 = e["o3"] | false;
    l.eff.text = e["text"] | "";
    l.effLayout = e["layout"] | true;
    l.eff.pal = e["pal"] | 0;
    l.effFixtures = ints(e["fixtures"]);
  }
  static const char *const names[3] = {"C1", "C2", "C3"};
  static const uint32_t defaults[3] = {0xffaa00, 0x000000, 0x000000};  // WLED's
  for (int i = 0; i < 3; i++) {
    JsonVariantConst c = j["colours"][names[i]];
    l.slotEmpty[i] = c["empty"] | false;
    l.slots[i] = c.isNull() ? Colour::rgb8(defaults[i]) : l.slotEmpty[i] ? Colour::rgb8(0) : colourOf(c);
  }
  l.wheelMatch = j["wheelMatch"] | false;
}

void Engine::compileProgrammer() {
  JsonVariantConst p = st_.get("programmer");
  compileLook(p, prog_);
  std::string key;
  serializeJson(p["fx"], key);
  serializeJson(p["effect"], key);
  if (key != progFxKey_) {
    progFxKey_ = key;
    progFxT0_ = 0;  // set at the next frame
  }
}

void Engine::compilePlaybacks() {
  if (dirtyPbAll_ || dirtyFix_) {
    pbs_.clear();
    for (JsonPairConst kv : st_.get("playbacks").as<JsonObjectConst>()) compilePb(std::atoi(kv.key().c_str()));
  } else {
    for (int n : dirtyPbIds_) compilePb(n);
  }
  dirtyPbAll_ = false;
  dirtyPbIds_.clear();
  // a playback on a cue that is gone stops
  for (auto &r : run_) {
    auto it = pbs_.find(r.first);
    if (r.second.running && (it == pbs_.end() || r.second.cue > (int)it->second.cues.size())) {
      liveEdits_++;  // stopped by an edit: what plays is saved again (R82)
      r.second.running = r.second.releasing = false;
      r.second.cue = 0;
      pushLive(r.first);
    }
  }
}

// Playback [n] from the state again (gone from the state: gone here too).
void Engine::compilePb(int n) {
  JsonVariantConst j = st_.get("playbacks/" + std::to_string(n));
  if (!j.is<JsonObjectConst>()) {
    pbs_.erase(n);
    return;
  }
  {
    Pb p;
    p.go = j["go"] | "go";
    p.repeat = j["repeat"] | "loop";
    p.background = j["background"] | false;
    p.exclusive = j["exclusive"] | false;
    p.start = j["start"] | false;
    p.group = j["group"] | 0;
    p.intensity = (j["intensity"] | 65535) / 65535.f;
    p.speed = (j["speed"] | 0) / 32767.f;
    p.listen = j["sound"]["listen"] | "off";
    p.band = j["sound"]["band"] | "all";
    p.drives = j["sound"]["drives"] | "go";
    p.htp = std::string(j["merge"] | "ltp") == "htp";
    p.sens = (j["sound"]["sens"] | 60) / 100.f;
    for (JsonVariantConst q : j["cues"].as<JsonArrayConst>()) {
      Cue c;
      compileLook(q, c.look);
      c.number = q["n"] | 0;
      c.fade = q["fade"] | 0;
      c.delay = q["delay"] | 0;
      c.wait = q["wait"] | 0;
      c.cond = q["cond"] | "halt";
      for (JsonPairConst g : q["fades"].as<JsonObjectConst>()) c.look.fades[g.key().c_str()] = g.value() | 0;
      for (JsonPairConst g : q["delays"].as<JsonObjectConst>()) c.look.delays[g.key().c_str()] = g.value() | 0;
      p.cues.push_back(std::move(c));
    }
    pbs_[n] = std::move(p);
  }
}

void Engine::compile() {
  if (stopAll_) {  // another show: every playback stops, background ones too (the intensity memory stays, as the LPU)
    stopAll_ = false;
    liveEdits_++;
    for (auto &r : run_) {
      if (!r.second.running) continue;
      r.second.running = r.second.releasing = r.second.flashing = r.second.flashStarted = false;
      r.second.cue = 0;
      r.second.dimNow.clear();
      pushLive(r.first);
    }
  }
  if (dirtyFix_) compileFixtures();
  if (dirtyProg_) compileProgrammer();
  if (dirtyPb_) compilePlaybacks();
  if (dirtyPal_) {
    pal_.own.clear();
    for (JsonPairConst kv : st_.get("palettes").as<JsonObjectConst>()) {
      std::vector<OwnStop> stops;
      for (JsonVariantConst s : kv.value()["stops"].as<JsonArrayConst>()) {
        OwnStop o;
        o.pos = s[0] | 0;
        const char *hex = s[1] | "000000";
        if (std::strlen(hex) == 6) o.c.r = hexChan(hex, 0), o.c.g = hexChan(hex, 2), o.c.b = hexChan(hex, 4);
        JsonVariantConst x = s[2];
        o.c.w = (x["W"] | 0) / 65535.f;
        o.c.a = (x["A"] | 0) / 65535.f;
        o.c.uv = (x["UV"] | 0) / 65535.f;
        stops.push_back(o);
      }
      pal_.own.push_back({std::atoi(kv.key().c_str()), stops});
    }
    int secs = st_.get("box/randomSecs") | 5;
    pal_.randomSecs = secs < 1 ? 1 : secs > 255 ? 255 : secs;
  }
  dirtyFix_ = dirtyProg_ = dirtyPb_ = dirtyPal_ = false;
}

// --- commands -----------------------------------------------------------------------

bool Engine::command(const std::string &t, JsonVariantConst c, uint32_t now, std::string &err) {
  compile();
  if (t == "pb" || t == "blackout") liveEdits_++, err = cmdPlayback(c, now);
  else if (t == "master") err = cmdPlayback(c, now);  // not kept: a restart is back at full
  else if (t == "colour") err = cmdColour(c);
  else if (t == "palette") err = cmdPalette(c);
  else if (t == "effect") err = cmdEffect(c);
  else return false;
  return true;
}

void Engine::audio(const Audio &a, uint32_t now) {
  compile();
  audioAt_ = now;
  uint8_t b8[16];
  for (int i = 0; i < 16; i++) b8[i] = (uint8_t)(clamp01(a.bands[i]) * 255);
  setAudio(clamp01(a.level) * 255, b8, a.beat, a.peakHz, now);  // for the sound effects and palettes
  for (auto &kv : pbs_) {
    const Pb &p = kv.second;
    int pb = kv.first;
    if (p.listen == "off") {
      soundFader_.erase(pb), soundKnob_.erase(pb);
      continue;
    }
    // the band: all, bass (bands 0-3), mid (4-10), high (11-15)
    float lv = a.level;
    int b0 = 0, b1 = -1;
    if (p.band == "bass") b0 = 0, b1 = 3;
    else if (p.band == "mid") b0 = 4, b1 = 10;
    else if (p.band == "high") b0 = 11, b1 = 15;
    if (b1 >= 0) {
      lv = 0;
      for (int i = b0; i <= b1; i++) lv = std::max(lv, a.bands[i]);
    }
    lv = clamp01(lv * (0.2f + p.sens * 1.6f));  // sensitivity
    if (p.drives == "go") {
      bool hit = p.listen == "beat" ? a.beat : lv > 0.8f;
      auto lb = lastBeatGo_.find(pb);
      if (hit && (lb == lastBeatGo_.end() || now - lb->second > 150) && !p.cues.empty()) {  // at most ~6 a second
        lastBeatGo_[pb] = now;
        next(pb, 1, now);
      }
    } else if (p.drives == "fader") {
      soundFader_[pb] = p.listen == "beat" ? (a.beat ? 1.f : soundFader_[pb] * 0.85f) : lv;
    } else if (p.drives == "speed") {
      soundKnob_[pb] = lv;
    }
  }
}

void Engine::fader(int pb, uint8_t kind, uint16_t v) {
  auto &m = kind == 0 ? faders_ : knobs_;
  auto it = m.find(pb);
  if (it != m.end() && it->second == v) return;
  m[pb] = v;
  liveEdits_++;
}

Engine::Resume Engine::resumeState() const {
  Resume r;
  std::vector<std::pair<uint32_t, std::pair<int, int>>> on;  // GO order, playback, cue
  for (auto &kv : run_)
    if (kv.second.running && !kv.second.releasing && !kv.second.flashing && kv.second.cue >= 1)
      on.push_back({kv.second.order, {kv.first, kv.second.cue}});
  std::sort(on.begin(), on.end());
  for (auto &o : on) r.cues.push_back(o.second);
  r.faders = faders_;
  r.knobs = knobs_;
  r.blackout = st_.get("live/blackout") | false;
  return r;
}

Engine::Resume Engine::startLook(Resume last) {
  compile();
  std::vector<std::pair<int, int>> on;
  for (auto &p : pbs_)
    if (p.second.start && !p.second.cues.empty() && p.second.go != "flash" && p.second.go != "solo")
      on.push_back({p.first, 1});
  if (on.empty()) return last;
  last.cues = on;
  last.blackout = false;
  for (auto &c : on) last.faders.erase(c.first), last.knobs.erase(c.first);
  return last;
}

void Engine::resume(const Resume &r, uint32_t now) {
  compile();  // the show first (a new show stops every playback)
  faders_ = r.faders;
  knobs_ = r.knobs;
  for (auto &c : r.cues) {
    auto it = pbs_.find(c.first);
    if (it != pbs_.end() && c.second <= (int)it->second.cues.size()) startCue(c.first, c.second, now);
  }
  if (r.blackout) {
    JsonDocument d;
    d["blackout"] = true;
    change_("live", d.as<JsonVariantConst>());
  }
}

float Engine::fader01(int pb) const {
  auto s = soundFader_.find(pb);
  if (s != soundFader_.end()) return s->second;
  auto it = faders_.find(pb);
  return it == faders_.end() ? 1.f : it->second / 65535.f;  // untouched: full, as the LPU
}

float Engine::speedFactor(int pb) const {
  auto s = soundKnob_.find(pb);
  auto it = knobs_.find(pb);
  float k = s != soundKnob_.end() ? s->second * 2 - 1 : it == knobs_.end() ? 0 : (it->second - 32768) / 32768.f;
  auto p = pbs_.find(pb);
  float own = p == pbs_.end() ? 0 : p->second.speed;  // PROPS > Speed
  return std::pow(4.f, k) * std::pow(4.f, own);  // 1/4 .. 4 x each
}

// The cue clock of follow / wait cues (the chase speed), as the LPU measured
// (lpd/DMX_ENGINE.md 10a): knob k > 0: 1 + 9k (x10 at full); k < 0: about
// 0.48 (1 + k), standing still from -0.9; centre x1. PROPS > Speed on top.
float Engine::cueFactor(int pb) const {
  auto s = soundKnob_.find(pb);
  auto it = knobs_.find(pb);
  float k = s != soundKnob_.end() ? s->second * 2 - 1 : it == knobs_.end() ? 0 : (it->second - 32768) / 32768.f;
  float f = k >= 0 ? 1 + 9 * k : k <= -0.9f ? 0 : 0.48f * (1 + k);
  if (k > -0.02f && k < 0.02f) f = 1;  // the knob's centre
  auto p = pbs_.find(pb);
  return f * std::pow(4.f, p == pbs_.end() ? 0 : p->second.speed);
}

void Engine::pushLive(int pb) {
  Run &r = run_[pb];
  bool running = r.running;
  bool releasing = running && r.releasing;
  if (running == r.pushedRunning && r.cue == r.pushedCue && r.flashing == r.pushedFlash && releasing == r.pushedReleasing)
    return;
  r.pushedRunning = running;
  r.pushedCue = r.cue;
  r.pushedFlash = r.flashing;
  r.pushedReleasing = releasing;
  JsonDocument d;
  d["running"] = running;
  d["cue"] = running ? r.cue : 0;
  d["flashing"] = r.flashing;
  d["releasing"] = releasing;  // fading out after RELEASE (the tile shows it, as Classic)
  change_("live/playbacks/" + std::to_string(pb), d.as<JsonVariantConst>());
}

// The attribute group of a GDTF attribute (R14).
static const char *groupOf(const std::string &a) {
  if (a == "Dimmer") return "intensity";
  if (a == "Pan" || a == "Tilt") return "position";
  if (a.compare(0, 5, "Color") == 0) return "colour";
  return "beam";
}

// Progress of one attribute group of a cue (its own fade / delay, R14).
float Engine::fadeOf(const Run &r, const Cue &q, const std::string &group, uint32_t now) const {
  auto f = q.look.fades.find(group), d = q.look.delays.find(group);
  uint32_t fade = f != q.look.fades.end() ? f->second : q.fade;
  uint32_t delay = d != q.look.delays.end() ? d->second : q.delay;
  uint32_t t = now - r.start;
  if (t < delay) return 0;
  if (!fade) return 1;
  return clamp01((float)(t - delay) / fade);
}

float Engine::progress(const Run &r, const Cue &q, uint32_t now) const {
  uint32_t t = now - r.start;
  if (t < q.delay) return 0;
  if (!q.fade) return 1;
  return clamp01((float)(t - q.delay) / q.fade);
}

void Engine::startCue(int pb, int cue, uint32_t now, uint32_t fadeOverride) {
  Pb &p = pbs_[pb];
  if (cue < 1 || cue > (int)p.cues.size()) return;
  Run &r = run_[pb];
  if (!r.running) {
    r.fxT0 = now;
    r.fxClock = 0;
    r.fxLast = now;
    // an exclusive playback releases the other exclusive ones of its bank, a
    // row of 8 (as the LPU: pb 8 releases pb 1, not pb 9). One in a colour
    // group releases the rest of its group instead, on any row and page
    if (p.exclusive || p.group > 0)
      for (auto &o : pbs_) {
        if (o.first == pb || !run_[o.first].running) continue;
        const bool same = p.group > 0 ? o.second.group == p.group
                                      : o.second.group <= 0 && o.second.exclusive && (o.first - 1) / 8 == (pb - 1) / 8;
        if (same) release(o.first, now, false);
      }
  }
  // fade from where everything is now
  r.from.clear();
  r.dimFrom = r.releasing ? std::map<int, float>() : r.dimNow;
  const Look &l = p.cues[cue - 1].look;
  if (p.htp) {
    // an LPU show: intensity fades from the level the playback remembers (the
    // cue it was on, also after a RELEASE; the first GO from 0), not from the
    // output (lpd/DMX_ENGINE.md 8); Flash and Solo the same
    r.dimFrom = r.memory;
    if (r.releasing) {  // GO during a RELEASE: on from the level it has faded to
      float rp = r.relFade ? clamp01((float)(now - r.relStart) / r.relFade) : 1;
      r.dimFrom.clear();
      for (auto &d : r.dimNow) r.dimFrom[d.first] = d.second * (1 - rp);
    }
    for (auto &v : l.values) {
      auto d = v.second.find("Dimmer");
      if (d != v.second.end()) r.memory[v.first] = d->second;
    }
  }
  for (auto &v : l.values) r.from[v.first] = lastLtp_[v.first];
  r.fadeOut.clear();
  if (p.htp && r.running) {  // an LPU show: the old cue's attributes the new one lacks fade out
    for (auto &c : r.cur)
      for (auto &a : c.second) {
        auto nv = l.values.find(c.first);
        if (nv == l.values.end() || !nv->second.count(a.first)) r.fadeOut[c.first][a.first] = a.second;
      }
  }
  r.cur.clear();
  r.running = true;
  r.releasing = false;
  r.cue = cue;
  r.start = now;
  r.lastTick = now;
  r.shift = 0;
  r.order = ++orderCount_;
  r.doneFollow = false;
  if (fadeOverride != UINT32_MAX) {
    // flash: no fade (the cue keeps its times for GO)
    r.start = now - p.cues[cue - 1].delay - p.cues[cue - 1].fade;
  }
  pushLive(pb);
}

void Engine::next(int pb, int dir, uint32_t now) {
  Pb &p = pbs_[pb];
  Run &r = run_[pb];
  int n = (int)p.cues.size();
  if (!n) return;
  if (!r.running) {
    startCue(pb, dir > 0 ? 1 : n, now);
    return;
  }
  // GO during a release goes on with the next cue from where it was (as the
  // LPU, test release_go), fading from where the release is
  int c = r.cue;
  if (p.repeat == "bounce") {
    if (c + r.dir > n || c + r.dir < 1) r.dir = -r.dir;
    c += dir > 0 ? r.dir : -r.dir;
  } else if (p.repeat == "random") {  // any cue, the same one too (as the LPU)
    c = 1 + (int)(((now * 2654435761u) >> 7) + (uint32_t)c * 40503u) % n;
  } else {
    c += dir;
    if (c > n) c = p.repeat == "off" ? n : 1;
    if (c < 1) c = p.repeat == "off" ? 1 : n;
  }
  startCue(pb, c < 1 ? 1 : c > n ? n : c, now);
}

void Engine::release(int pb, uint32_t now, bool instant) {
  Run &r = run_[pb];
  if (!r.running) return;
  auto it = pbs_.find(pb);
  uint32_t fade = 0;
  if (!instant && it != pbs_.end() && r.cue >= 1 && r.cue <= (int)it->second.cues.size())
    fade = it->second.cues[r.cue - 1].fade;
  r.releasing = true;
  r.relStart = now;
  r.relFade = fade;
  r.dimFrom = r.dimNow;
  r.running = fade > 0;  // stays "running" while it fades out
  if (!r.running) {
    r.releasing = false;
    r.cue = 0;
    r.dimNow.clear();
  }
  pushLive(pb);
}

std::string Engine::cmdPlayback(JsonVariantConst c, uint32_t now) {
  std::string t = c["t"] | "";
  if (t == "blackout") {
    JsonDocument d;
    d["blackout"] = c["on"] | false;
    change_("live", d.as<JsonVariantConst>());
    return "";
  }
  if (t == "master") {
    if (!c["v"].is<int>()) return "value";
    JsonDocument d;
    d["master"] = std::min(65535, std::max(0, c["v"].as<int>()));
    change_("live", d.as<JsonVariantConst>());
    return "";
  }
  std::string what = c["do"] | "";
  if (what == "release_all") {
    for (auto &p : pbs_)
      if (!p.second.background) release(p.first, now, false);
    return "";
  }
  int pb = c["pb"] | 0;
  if (pb < 1) return "value";
  auto it = pbs_.find(pb);
  if (what == "swap") {
    int with = c["with"] | 0;
    if (with < 1 || with == pb) return "value";
    release(pb, now, true);
    release(with, now, true);
    std::string a = "playbacks/" + std::to_string(pb), b = "playbacks/" + std::to_string(with);
    JsonDocument va, vb;
    va.set(st_.get(a));
    vb.set(st_.get(b));
    st_.del(a, false);
    st_.del(b, false);
    change_(a, vb.as<JsonVariantConst>());  // null: an empty playback
    change_(b, va.as<JsonVariantConst>());
    return "";
  }
  if (what == "release") {
    release(pb, now, false);
    return "";
  }
  if (what == "memory") {  // an LPU show's intensity memory per slot (lpd/dled_replay.py sets the LPU's)
    Run &m = run_[pb];
    m.memory.clear();
    for (JsonPairConst v : c["levels"].as<JsonObjectConst>()) m.memory[std::atoi(v.key().c_str())] = v.value() | 0.f;
    return "";
  }
  if (it == pbs_.end() || it->second.cues.empty()) return what == "flash" ? "" : "path";
  Pb &p = it->second;
  Run &r = run_[pb];
  if (what == "go" && (p.go == "flash" || p.go == "solo")) {  // Go mode Flash / Solo: GO toggles the flash (the app holds it)
    JsonDocument d;
    d["t"] = "pb";
    d["pb"] = pb;
    d["do"] = "flash";
    d["on"] = !r.flashing;
    d["byGo"] = true;
    return cmdPlayback(d.as<JsonVariantConst>(), now);
  }
  if (what == "go" || what == "back") {
    if (p.go == "toggle" && r.running && !r.releasing && what == "go") {
      release(pb, now, false);
      return "";
    }
    next(pb, what == "go" ? 1 : -1, now);
    return "";
  }
  if (what == "flash") {
    bool on = c["on"] | false;
    r.flashing = on;
    if (on && (!r.running || r.releasing)) {
      // as the LPU: intensity at full at once, the rest fades in with the cue's fade
      startCue(pb, 1, now);
      // the Flash / Solo go modes fade intensity from the memory like GO (LPU)
      if (!(p.htp && (c["byGo"] | false))) {
        const Look &l = p.cues[0].look;
        for (auto &v : l.values) {
          auto d = v.second.find("Dimmer");
          if (d != v.second.end()) r.dimFrom[v.first] = d->second;
        }
      }
      r.flashStarted = true;
    } else if (!on && r.flashStarted) {
      r.flashStarted = false;
      // let go: an LPU show fades out with the cue's fade (Solo at once), Classic at once
      release(pb, now, !p.htp || p.go == "solo");
    }
    pushLive(pb);
    return "";
  }
  return "value";
}

// One colour for the whole selection (R22g): each fixture mixes it with its
// own emitters; the result lands in the programmer's values, so the faders
// show it and RECORD keeps it.
std::string Engine::cmdColour(JsonVariantConst c) {
  std::string slot = c["slot"] | "C1";
  if (slot != "C1" && slot != "C2" && slot != "C3") return "value";
  if (c["empty"] | false) {  // the slot holds no colour (the selection keeps what it has)
    JsonDocument e;
    e["empty"] = true;
    change_("programmer/colours/" + slot, e.as<JsonVariantConst>());
    return "";
  }
  if (c["rgb"].as<JsonArrayConst>().size() < 3) return "value";
  JsonDocument col;
  col["rgb"].set(c["rgb"]);
  if (!c["extra"].isNull()) col["extra"].set(c["extra"]);
  change_("programmer/colours/" + slot, col.as<JsonVariantConst>());
  JsonDocument last;
  last["rgb"].set(c["rgb"]);
  last["slot"] = slot;
  change_("programmer/colour", last.as<JsonVariantConst>());
  if (slot != "C1") return "";  // C2 / C3: for FX, palettes and EFFECTS
  Colour colour = colourOf(c);
  std::vector<int> sel = ints(st_.get("programmer/selection/fixtures"));
  bool match = st_.get("programmer/wheelMatch") | false;
  // As WLED: C1 colours what already uses the colour slots, a running effect
  // and the palettes made of C1-C3 (* Color 1 ... * Colors Only); the other
  // selected fixtures take C1 as their own colour and leave the palette
  std::vector<int> usesSlots = ints(st_.get("programmer/effect/fixtures"));
  int palId = st_.get("programmer/palette/id") | -1;
  if (palId >= 2 && palId <= 5)
    for (JsonVariantConst p : st_.get("programmer/palette/parts").as<JsonArrayConst>())
      for (int f : ints(p)) usesSlots.push_back(f);
  std::vector<int> own;
  for (int s : sel)
    if (std::find(usesSlots.begin(), usesSlots.end(), s) == usesSlots.end()) own.push_back(s);
  sel = own;
  for (int s : sel) {
    auto f = fix_.find(s);
    if (f == fix_.end()) continue;
    Vals v;
    mix(f->second, colour, v, match);
    JsonDocument d;
    for (auto &kv : v) d[kv.first] = (int)clamp16(kv.second);
    if (d.size()) change_("programmer/values/" + std::to_string(s), d.as<JsonVariantConst>());
  }
  if (sel.empty()) return "";
  // these fixtures leave the programmer's palette and effect
  for (const char *layer : {"palette", "effect"}) {
    JsonVariantConst l = st_.get(std::string("programmer/") + layer);
    if (!l.is<JsonObjectConst>()) continue;
    JsonDocument d;
    d.set(l);
    auto strip = [&](JsonArray a) {
      for (size_t i = a.size(); i-- > 0;)
        if (std::find(sel.begin(), sel.end(), a[i].as<int>()) != sel.end()) a.remove(i);
    };
    if (d["fixtures"].is<JsonArray>()) strip(d["fixtures"].as<JsonArray>());
    for (JsonVariant p : d["parts"].as<JsonArray>()) strip(p.as<JsonArray>());
    change_(std::string("programmer/") + layer, d.as<JsonVariantConst>());
  }
  return "";
}

// A palette over the selection (R22g): one part per selected group (the
// rest of the selection is one more part), or all as one, or solid.
std::string Engine::cmdPalette(JsonVariantConst c) {
  int id = c["id"] | -1;
  if (id >= 0 && !Palettes::exists(id) && !(id >= 200 && !st_.get("palettes/" + std::to_string(id)).isNull())) return "value";
  // as WLED: a running effect draws with the palette picked now (off: Default,
  // which for most effects is C1)
  if (st_.get("programmer/effect").is<JsonObjectConst>()) {
    int fx = effectIndex(st_.get("programmer/effect/fx") | "");
    if (id >= 0 && fx >= 0 && !effectUsesPalette(fx)) {
      // an effect that takes colour 1 only (Solid: WLED hides the palette
      // there): the palette picked now shows, the effect stops
      JsonDocument d;
      d["effect"] = nullptr;
      change_("programmer", d.as<JsonVariantConst>());
    } else {
      JsonDocument e;
      e["pal"] = id < 0 ? 0 : id;
      change_("programmer/effect", e.as<JsonVariantConst>());
    }
  }
  {  // a colour FX that takes its colours from the palette follows it (off: Default)
    JsonDocument fx;
    fx.set(st_.get("programmer/fx"));
    bool changed = false;
    for (JsonVariant f : fx.as<JsonArray>())
      if (std::string(f["kind"] | "") == "colour" && (f["pal"] | 0) != (id < 0 ? 0 : id)) f["pal"] = id < 0 ? 0 : id, changed = true;
    if (changed) change_("programmer/fx", fx.as<JsonVariantConst>());
  }
  if (id < 0) {  // the lit palette tapped again: off
    JsonDocument d;
    d["palette"] = nullptr;
    change_("programmer", d.as<JsonVariantConst>());
    return "";
  }
  {  // a colour FX with its own colours (rainbow ...) stops: the palette shows
    JsonDocument fx;
    JsonArray keep = fx.to<JsonArray>();
    bool had = false;
    for (JsonVariantConst f : st_.get("programmer/fx").as<JsonArrayConst>()) {
      if (std::string(f["kind"] | "") == "colour" && colourFxOwnColours(f["fx"] | "")) had = true;
      else keep.add(f);
    }
    if (had) change_("programmer/fx", fx.as<JsonVariantConst>());
  }
  if (!Palettes::exists(id) && !(id >= 200 && !st_.get("palettes/" + std::to_string(id)).isNull())) return "value";
  std::string spread = c["spread"] | "group";
  if (spread != "group" && spread != "all" && spread != "solid") return "value";
  std::vector<int> sel = ints(st_.get("programmer/selection/fixtures"));
  JsonDocument d;
  d["id"] = id;
  d["spread"] = spread;
  JsonArray parts = d["parts"].to<JsonArray>();
  std::vector<int> placed;
  if (spread == "group") {
    for (int g : ints(st_.get("programmer/selection/groups"))) {
      JsonArray part = parts.add<JsonArray>();
      for (int f : ints(st_.get("groups/" + std::to_string(g) + "/fixtures")))
        if (std::find(sel.begin(), sel.end(), f) != sel.end() &&
            std::find(placed.begin(), placed.end(), f) == placed.end()) {
          part.add(f);
          placed.push_back(f);
        }
    }
  }
  JsonArray rest = parts.add<JsonArray>();
  for (int f : sel)
    if (std::find(placed.begin(), placed.end(), f) == placed.end()) rest.add(f);
  change_("programmer/palette", d.as<JsonVariantConst>());
  // the palette shows instead of the fixtures' own colour values
  for (int s : sel) {
    JsonVariantConst v = st_.get("programmer/values/" + std::to_string(s));
    if (!v.is<JsonObjectConst>()) continue;
    JsonDocument drop;  // null removes the field
    for (JsonPairConst a : v.as<JsonObjectConst>())
      if (isColourAttr(a.key().c_str()) || std::string(a.key().c_str()) == "Color1") drop[a.key()] = nullptr;
    if (drop.size()) change_("programmer/values/" + std::to_string(s), drop.as<JsonVariantConst>());
  }
  return "";
}

std::string Engine::cmdEffect(JsonVariantConst c) {
  std::string fx = c["fx"] | "";
  if (fx == "none") {
    JsonDocument d;
    d["effect"] = nullptr;
    change_("programmer", d.as<JsonVariantConst>());
    return "";
  }
  if (effectIndex(fx) < 0) return "value";
  JsonDocument d;
  d["fx"] = fx;
  d["sx"] = c["sx"] | 128;
  d["ix"] = c["ix"] | 128;
  for (const char *k : {"c1", "c2", "c3", "o1", "o2", "o3", "text", "layout"})
    if (!c[k].isNull()) d[k] = c[k];
  d["pal"] = c["pal"] | 0;
  d["fixtures"].set(st_.get("programmer/selection/fixtures"));
  change_("programmer/effect", d.as<JsonVariantConst>());
  if (!effectUsesPalette(effectIndex(fx)) && !st_.get("programmer/palette").isNull()) {
    // an effect that takes colour 1 only (Solid): the palette is off, as it
    // would not show (WLED hides its palette picker there)
    JsonDocument off;
    off["palette"] = nullptr;
    change_("programmer", off.as<JsonVariantConst>());
  }
  // the effect shows instead of the fixtures' own colour values (as a palette)
  for (int s : ints(st_.get("programmer/selection/fixtures"))) {
    JsonVariantConst v = st_.get("programmer/values/" + std::to_string(s));
    if (!v.is<JsonObjectConst>()) continue;
    JsonDocument drop;
    for (JsonPairConst a : v.as<JsonObjectConst>())
      if (isColourAttr(a.key().c_str()) || std::string(a.key().c_str()) == "Color1") drop[a.key()] = nullptr;
    if (drop.size()) change_("programmer/values/" + std::to_string(s), drop.as<JsonVariantConst>());
  }
  // one thing moves the colours at a time: the effect replaces a colour FX
  JsonDocument layers;
  JsonArray keep = layers.to<JsonArray>();
  bool had = false;
  for (JsonVariantConst f : st_.get("programmer/fx").as<JsonArrayConst>()) {
    if (std::string(f["kind"] | "") == "colour") had = true;
    else keep.add(f);
  }
  if (had) change_("programmer/fx", layers.as<JsonVariantConst>());
  return "";
}

// --- colour mixing ---------------------------------------------------------------------

void Engine::mix(const Fix &f, const Colour &c0, Vals &v, bool wheelMatch) const {
  Colour c = c0;
  float w = c.w, a = c.a;
  if (f.rgb && (f.w || f.wwcw) && f.whiteMode != "none") {
    float m = std::min(c.r, std::min(c.g, c.b));
    w += m;
    if (f.whiteMode == "accurate") c.r -= m, c.g -= m, c.b -= m;
  } else if (!f.rgb && (f.w || f.wwcw)) {
    w += std::max(c.r, std::max(c.g, c.b));
  }
  if (f.rgb && f.amber && f.amberFromColour) {  // amber ~ (1, 0.6, 0)
    float am = std::min(c.r, c.g / 0.6f);
    if (c.b > 0.05f) am *= std::max(0.f, 1 - c.b * 2);  // no amber in pinks and blues
    a += am;
    c.r -= am;
    c.g -= am * 0.6f;
  }
  auto put = [&](const char *attr, float x) {
    if (f.has(attr)) v[attr] = clamp16(x * 65535.f);
  };
  put("ColorAdd_R", c.r);
  put("ColorAdd_G", c.g);
  put("ColorAdd_B", c.b);
  put("ColorAdd_W", w);
  put("ColorAdd_WW", w);
  put("ColorAdd_CW", w);
  put("ColorAdd_RY", a);
  put("ColorAdd_UV", c.uv);
  if (f.cmy) {
    Colour k = c0;
    put("ColorSub_C", 1 - k.r);
    put("ColorSub_M", 1 - k.g);
    put("ColorSub_Y", 1 - k.b);
  }
  // colour wheel: the nearest slot (R22f), or open when none is close
  auto it = f.sets.find("Color1");
  if (it != f.sets.end() && (wheelMatch || (!f.rgb && !f.cmy))) {
    float best = 1e9f;
    const WheelSet *pick = nullptr, *open = nullptr;
    for (const WheelSet &s : it->second) {
      std::string n = s.name;
      std::transform(n.begin(), n.end(), n.begin(), ::tolower);
      if (!open && n.find("open") != std::string::npos) open = &s;
      if (!s.hasRgb) continue;
      float d = (s.c.r - c0.r) * (s.c.r - c0.r) + (s.c.g - c0.g) * (s.c.g - c0.g) + (s.c.b - c0.b) * (s.c.b - c0.b);
      if (d < best) best = d, pick = &s;
    }
    bool white = c0.r > 0.9f && c0.g > 0.9f && c0.b > 0.9f;
    if (white && open) pick = open;
    else if (best > 0.35f) pick = open;
    v["Color1"] = pick ? pick->v : 0;
  }
}

void Engine::colourTo(const Fix &f, Out &o, int cell, const Colour &c, bool wheelMatch) {
  Vals v;
  mix(f, c, v, wheelMatch);
  Vals &dst = f.cells > 1 ? o.cell[cell] : o.v;
  for (auto &kv : v) dst[kv.first] = kv.second;
}

Colour Engine::colourNow(const Fix &f, const Out &o, int cell) const {
  auto get = [&](const char *a) {
    if (f.cells > 1) {
      auto it = o.cell[cell].find(a);
      if (it != o.cell[cell].end()) return it->second / 65535.f;
    }
    auto it = o.v.find(a);
    return it == o.v.end() ? 0.f : it->second / 65535.f;
  };
  Colour c;
  if (f.rgb) c.r = get("ColorAdd_R"), c.g = get("ColorAdd_G"), c.b = get("ColorAdd_B");
  else if (f.cmy) c.r = 1 - get("ColorSub_C"), c.g = 1 - get("ColorSub_M"), c.b = 1 - get("ColorSub_Y");
  c.w = get("ColorAdd_W");
  c.uv = get("ColorAdd_UV");
  if (f.rgb && f.w && f.whiteMode == "accurate") c.r += c.w, c.g += c.w, c.b += c.w, c.w = 0;
  return c;
}

// --- a frame ----------------------------------------------------------------------------

// Applies one look (a cue at progress [p], or the programmer: run = null).
void Engine::applyLook(const Look &l, std::map<int, Out> &outs, float p, Run *run, uint32_t now, float fxTime,
                       float master, const std::string &layer, bool htp) {
  // R14: a group's own progress when the cue has group times
  auto groupP = [&](const char *g) {
    if (!run) return p;
    auto f = l.fades.find(g), dl = l.delays.find(g);
    if (f == l.fades.end() && dl == l.delays.end()) return p;
    for (auto &pb : pbs_)
      for (auto &q : pb.second.cues)
        if (&q.look == &l) return fadeOf(*run, q, g, now);
    return p;
  };
  for (auto &fv : l.values) {
    auto f = fix_.find(fv.first);
    if (f == fix_.end()) continue;
    Out &o = outs[fv.first];
    bool colour = false;
    for (auto &a : fv.second) {
      if (a.first == "Dimmer") continue;
      float from = a.second;
      if (run) {
        auto fs = run->from.find(fv.first);
        if (fs != run->from.end()) {
          auto x = fs->second.find(a.first);
          from = x != fs->second.end() ? x->second : (a.first == "Pan" || a.first == "Tilt") ? 32767.f : 0.f;
        }
      }
      float pa = p;
      if (run && (!l.fades.empty() || !l.delays.empty())) pa = groupP(groupOf(a.first));
      bool jump = f->second.jump.count(a.first) > 0;
      if (jump) pa = pa > 0 ? 1 : 0;  // at the start of the fade, after its delay
      float v = from + (a.second - from) * pa;
      // an LPU show's RELEASE fades every attribute to idle, not only intensity
      if (htp && run && run->releasing) {
        float rp = run->relFade ? clamp01((float)(now - run->relStart) / run->relFade) : 1;
        float idle = (a.first == "Pan" || a.first == "Tilt") ? 32767.f : 0.f;
        v = jump ? idle : idle + (v - idle) * (1 - rp);
      }
      // HTP (an LPU show): the highest of the playbacks that set it this frame
      if (run && htp) run->cur[fv.first][a.first] = v;
      bool had = htp && o.from(a.first);
      float &slot = o.v[a.first];
      slot = had ? std::max(v, slot) : v;
      if (run && !had && !o.from(a.first)) o.fromPb.push_back(a.first);
      if (isColourAttr(a.first) || a.first == "Color1") colour = true;
    }
    if (colour) {  // explicit colours over palettes / effects underneath
      for (auto &c : o.cell) c.clear();
      if (f->second.matrix) mlooks_.erase(fv.first);  // a matrix shows that colour (solid)
    }
  }
  if (run && htp)
    for (auto &fo : run->fadeOut) {
      if (!fix_.count(fo.first)) continue;
      Out &o = outs[fo.first];
      float rp = run->releasing && run->relFade ? clamp01((float)(now - run->relStart) / run->relFade) : run->releasing ? 1 : 0;
      for (auto &a : fo.second) {
        float idle = (a.first == "Pan" || a.first == "Tilt") ? 32767.f : 0.f;
        float v = a.second + (idle - a.second) * p;
        v = idle + (v - idle) * (1 - rp);
        if (fix_[fo.first].jump.count(a.first)) v = idle;
        run->cur[fo.first][a.first] = v;
        bool had = o.from(a.first);
        float &slot = o.v[a.first];
        slot = had ? std::max(v, slot) : v;
        if (!had) o.fromPb.push_back(a.first);
      }
    }
  // intensity: HTP for playbacks, override for the programmer
  for (auto &f : fix_) {
    int s = f.first;
    if (!l.touches(s)) continue;
    auto fv = l.values.find(s);
    float to;
    if (fv != l.values.end() && fv->second.count("Dimmer")) to = fv->second.at("Dimmer");
    else if (f.second.virt) to = 65535;
    else continue;
    Out &o = outs[s];
    if (run) {
      float from = run->dimFrom.count(s) ? run->dimFrom[s] : 0;
      float d = from + (to - from) * (run && (!l.fades.empty() || !l.delays.empty()) ? groupP("intensity") : p);
      run->dimNow[s] = d;
      float lv = d * master;
      if (!o.dimSet || lv > o.dim) o.dim = lv;
      o.dimSet = true;
    } else {
      o.dim = to;
      o.dimSet = true;
    }
  }
  // palette spread over the parts
  if (l.palette) {
    pal_.slot[0] = l.slots[0], pal_.slot[1] = l.slots[1], pal_.slot[2] = l.slots[2];
    for (auto &part : l.parts) {
      int total = 0;
      for (int s : part)
        if (fix_.count(s)) total += fix_[s].cells;
      int k = 0;
      for (int s : part) {
        auto f = fix_.find(s);
        if (f == fix_.end()) continue;
        Out &o = outs[s];
        for (int c = 0; c < f->second.cells; c++, k++) {
          float pos = l.spread == "solid" || total <= 1 ? 0 : (float)k / total;
          colourTo(f->second, o, c, pal_.at(l.palId, pos, now), l.wheelMatch);
        }
        if (f->second.matrix) {  // a matrix without an effect shows the palette still (R22g)
          MatrixLook &m = mlooks_[s];
          m.look = EffectLook();
          m.look.fx = "palette";
          m.look.sx = 0;
          m.look.pal = l.palId;
          for (int i = 0; i < 3; i++) m.look.cols[i] = l.slots[i];
          m.start = now - (uint32_t)(fxTime * 1000);
        }
      }
    }
  }
  if (l.effect) {
    pal_.slot[0] = l.slots[0], pal_.slot[1] = l.slots[1], pal_.slot[2] = l.slots[2];
    int total = 0;
    for (int s : l.effFixtures)
      if (fix_.count(s)) total += fix_[s].cells;
    std::vector<Colour> px(total);
    EffectLook e = l.eff;
    for (int i = 0; i < 3; i++) e.cols[i] = l.slots[i];
    // a 2D effect with every head and screen placed in LAYOUT: drawn over
    // the layout on one canvas; each cell takes the colour at its place (R67),
    // each screen shows its part of the same canvas, drawn by its node on
    // the same clock (R110); else along the selection, a screen on its own
    int fxi = effectIndex(e.fx);
    bool all = !l.effFixtures.empty();
    int x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1;
    float density = 1;  // canvas pixels per layout cell: as fine as the finest screen
    for (int s : l.effFixtures) {
      auto f = fix_.find(s);
      if (f == fix_.end()) continue;
      if (!f->second.placed) {
        all = false;
        break;
      }
      if (f->second.matrix) {
        const Fix &m = f->second;
        x0 = std::min(x0, m.lx), y0 = std::min(y0, m.ly);
        x1 = std::max(x1, m.lx + m.lw - 1), y1 = std::max(y1, m.ly + m.lh - 1);
        density = std::max(density, std::max((float)m.pw / m.lw, (float)m.ph / m.lh));
        continue;
      }
      for (int c = 0; c < f->second.cells; c++) {
        int x, y;
        f->second.cellAt(c, x, y);
        x0 = std::min(x0, x), y0 = std::min(y0, y), x1 = std::max(x1, x), y1 = std::max(y1, y);
      }
    }
    if (fxi >= 0 && effectIs2D(fxi) && all && l.effLayout && x1 > x0 && y1 > y0) {
      float cells_w = (float)(x1 - x0 + 1), cells_h = (float)(y1 - y0 + 1);
      float sc = density;  // at most 64 x 64 canvas pixels (the box draws it too)
      if (cells_w * sc > 64) sc = 64 / cells_w;
      if (cells_h * sc > 64) sc = 64 / cells_h;
      int w = std::max(2, (int)(cells_w * sc + 0.5f)), h = std::max(2, (int)(cells_h * sc + 0.5f));
      std::vector<Colour> pic((size_t)w * h);
      runners_[layer].render(e, (uint32_t)(fxTime * 1000), pal_, now, pic, w);
      int k = 0;
      for (int s : l.effFixtures) {
        auto f = fix_.find(s);
        if (f == fix_.end()) continue;
        if (f->second.matrix) {
          const Fix &m = f->second;
          EffectLook v = e;
          v.cw = w, v.ch = h;
          v.ox = (int)((m.lx - x0) * sc), v.oy = (int)((m.ly - y0) * sc);
          v.ow = std::max(1, (int)(m.lw * sc + 0.5f)), v.oh = std::max(1, (int)(m.lh * sc + 0.5f));
          MatrixLook &ml = mlooks_[s];
          ml.look = v;
          ml.start = now - (uint32_t)(fxTime * 1000);
        }
        for (int c = 0; c < f->second.cells; c++, k++) {
          if (f->second.matrix) continue;
          int x, y;
          f->second.cellAt(c, x, y);
          int px_ = std::min(w - 1, (int)((x - x0 + 0.5f) * sc)), py_ = std::min(h - 1, (int)((y - y0 + 0.5f) * sc));
          px[k] = pic[(size_t)py_ * w + px_];
        }
      }
    } else {
      runners_[layer].render(e, (uint32_t)(fxTime * 1000), pal_, now, px);
      for (int s : l.effFixtures) {  // a matrix runs the effect itself, on its node
        auto f = fix_.find(s);
        if (f == fix_.end() || !f->second.matrix) continue;
        MatrixLook &m = mlooks_[s];
        m.look = e;
        m.start = now - (uint32_t)(fxTime * 1000);
      }
    }
    int k = 0;
    for (int s : l.effFixtures) {
      auto f = fix_.find(s);
      if (f == fix_.end()) continue;
      for (int c = 0; c < f->second.cells; c++) colourTo(f->second, outs[s], c, px[k++], l.wheelMatch);
    }
  }
}

// FX Direction: the order the elements take the phase in (fwd, back, out from the middle).
static int fxOrder(const std::string &dir, int i, int n) {
  if (n <= 1) return i;
  if (dir == "back") return n - 1 - i;
  if (dir == "out") return std::abs(2 * i - (n - 1));  // 0 in the middle, n-1 at both ends
  return i;
}

// The playback speed knob on an LPU show's FX (the LPD-1's knobFactor):
// turned right as the LPU, about 1 + 2k up to x2 from +0.5; turned left 1 + k,
// slower down to standing at -1, never backwards (the user, 2026-10-29).
float Engine::lpuKnob(int pb) const {
  auto it = knobs_.find(pb);
  float k = it == knobs_.end() ? 0 : (it->second - 32768) / 32768.f;
  static const float right[11] = {1.0f, 1.195f, 1.392f, 1.595f, 1.783f, 1.986f, 1.986f, 1.986f, 1.986f, 1.986f, 1.986f};
  if (k <= 0) return k < -1 ? 0 : 1 + k;
  float x = (k > 1 ? 1 : k) * 10;
  int i = x >= 10 ? 9 : (int)x;
  return right[i] + (right[i + 1] - right[i]) * (x - i);
}

// An FX from an LPU show, with the LPU's maths (lpd/DMX_ENGINE.md 4-7, as
// firmware/lpd1/lib/engine): periods intensity 49.8 / b s, colour 99.6 / b,
// position 142.5 / b (b the signed speed byte; negative runs backwards);
// added to the cue's value and clipped (intensity -1..1 x size; colour 0..1
// on R G B only; pan / tilt -1..1 x size x 32767), each fixture at its phase.
static uint32_t lpuRand(uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
  uint64_t z = (uint64_t)a * 0x9E3779B97F4A7C15ull ^ (uint64_t)b << 17 ^ (uint64_t)c << 33 ^ (uint64_t)d * 0xD1B54A32D192ED03ull;
  z ^= z >> 30;
  z *= 0xBF58476D1CE4E5B9ull;
  z ^= z >> 27;
  z *= 0x94D049BB133111EBull;
  z ^= z >> 31;
  return (uint32_t)z;
}

void Engine::applyLpuFx(const FxLayer &x, std::map<int, Out> &outs, float t, float master) {
  const double kPi2 = 6.283185307179586;
  auto fr = [](double v) { return v - std::floor(v); };
  double size = x.lpuSize / 255.0;
  for (int s : x.fixtures) {
    auto f = fix_.find(s);
    if (f == fix_.end()) continue;
    Out &o = outs[s];
    double ph = x.offsets.count(s) ? x.offsets.at(s) : 0;
    if (x.kind == "intensity") {
      double u = t * x.lpuSpeed / 49.8 + ph, p = fr(u), w = 0;
      switch (x.lpuWave) {
        case 1: w = std::sin(kPi2 * p); break;
        case 2: w = 2 * p - 1; break;
        case 3: w = 1 - 2 * p; break;
        case 4: w = p < 0.5 ? 1 : -1; break;
        case 5: {  // Random: now and then a dip that recovers
          double k = std::floor(2 * u), age = (2 * u - k) / 2;
          uint32_t r = lpuRand(s, 5, (uint32_t)x.lpuSpeed, (uint32_t)(int64_t)k);
          w = -((r % 100) < 11 ? ((r >> 8) % 1000) / 1000.0 : 0) * (1 - age);
          break;
        }
      }
      // (In + FX) clipped, then the playback's fader
      double base = master > 0 ? o.dim / master : 0;
      double v = base + size * 65535 * w;
      o.dim = (float)((v < 0 ? 0 : v > 65535 ? 65535 : v) * master);
      o.dimSet = true;
    } else if (x.kind == "colour") {
      double u = t * x.lpuSpeed / 99.6 + ph, p = fr(u), rgb[3] = {0, 0, 0};
      auto hue = [&rgb](double h) {
        auto c = [](double v) { return v < 0 ? 0 : (v > 1 ? 1 : v); };
        rgb[0] = c(std::fabs(6 * h - 3) - 1);
        rgb[1] = c(2 - std::fabs(6 * h - 2));
        rgb[2] = c(2 - std::fabs(6 * h - 4));
      };
      switch (x.lpuWave) {
        case 10: hue(p); break;                                                    // Rainbow
        case 11: rgb[0] = rgb[1] = rgb[2] = (1 + std::sin(kPi2 * p)) / 2; break;  // Full Sinus: white pulsing
        case 12: {                                                                 // Full Twinkle: white flashes
          double k = std::floor(2 * u), x2 = 2 * u - k;
          if (lpuRand(s, 12, (uint32_t)x.lpuSpeed, (uint32_t)(int64_t)k) % 100 < 60) rgb[0] = rgb[1] = rgb[2] = 1 - x2;
          break;
        }
        case 5: hue((lpuRand(s, 6, (uint32_t)x.lpuSpeed, (uint32_t)(int64_t)std::floor(u)) % 6) / 6.0); break;  // Random
      }
      static const char *const ch[3] = {"ColorAdd_R", "ColorAdd_G", "ColorAdd_B"};
      for (int i = 0; i < 3; i++) {
        if (!f->second.has(ch[i])) continue;
        double v = (o.v.count(ch[i]) ? o.v[ch[i]] : 0) + size * 65535 * rgb[i];
        o.v[ch[i]] = (float)(v > 65535 ? 65535 : v);
      }
    } else if (x.kind == "position") {
      double u = t * x.lpuSpeed / 142.5 + ph, p = fr(u), dp = 0, dq = 0;
      switch (x.lpuWave) {
        case 6: dp = std::sin(kPi2 * p), dq = std::cos(kPi2 * p); break;      // Circle
        case 7: dp = std::sin(2 * kPi2 * p), dq = std::cos(kPi2 * p); break;  // Eight
        case 4: {                                                             // Square
          int side = (int)(4 * p);
          double r = 4 * p - side;
          if (side == 0) dp = -1 + 2 * r, dq = 1;
          else if (side == 1) dp = 1, dq = 1 - 2 * r;
          else if (side == 2) dp = 1 - 2 * r, dq = -1;
          else dp = -1, dq = -1 + 2 * r;
          break;
        }
        case 8: dp = std::sin(kPi2 * p); break;  // Pan
        case 9: dq = std::sin(kPi2 * p); break;  // Tilt
        case 5: {                                // Random: a new place every period
          uint32_t k = (uint32_t)(int64_t)std::floor(u);
          dp = lpuRand(s, 7, (uint32_t)x.lpuSpeed, k) % 2001 / 1000.0 - 1;
          dq = lpuRand(s, 8, (uint32_t)x.lpuSpeed, k) % 2001 / 1000.0 - 1;
          break;
        }
      }
      double pan = (o.v.count("Pan") ? o.v["Pan"] : 32767) + size * 32767 * dp;
      double tilt = (o.v.count("Tilt") ? o.v["Tilt"] : 32767) + size * 32767 * dq;
      o.v["Pan"] = (float)(pan < 0 ? 0 : pan > 65535 ? 65535 : pan);
      o.v["Tilt"] = (float)(tilt < 0 ? 0 : tilt > 65535 ? 65535 : tilt);
    }
  }
}

void Engine::applyFx(const Look &l, std::map<int, Out> &outs, uint32_t now, float fxTime, float master) {
  for (const FxLayer &x : l.fx) {
    if (x.lpuWave) {
      applyLpuFx(x, outs, fxTime, master);
      continue;
    }
    float hz = fxHz(x.speed);
    uint32_t seed = (uint32_t)std::hash<std::string>()(x.kind + x.fx);
    int n = (int)x.fixtures.size();
    if (x.kind == "colour") {
      pal_.slot[0] = l.slots[0], pal_.slot[1] = l.slots[1], pal_.slot[2] = l.slots[2];
      // the colours STEPS / FADE move through: C1-C3, or as many as asked (2-8)
      // from the palette: the look's palette when one is on (a palette picked
      // after the FX reaches it), else the one the FX was started with
      int steps = x.fx.back() >= '2' && x.fx.back() <= '8' ? x.fx.back() - '0' : 4;
      int palId = l.palette ? l.palId : x.pal;
      std::vector<Colour> cols;
      if (x.from == "slots") {  // the slots that hold a colour
        for (int k = 0; k < 3; k++)
          if (!l.slotEmpty[k]) cols.push_back(l.slots[k]);
        if (cols.empty()) cols.push_back(l.slots[0]);
      }
      else
        for (int k = 0; k < steps; k++) cols.push_back(pal_.at(palId, (float)k / steps, now));
      int total = 0;
      for (int s : x.fixtures)
        if (fix_.count(s)) total += fix_[s].cells;
      int k = 0;
      for (int s : x.fixtures) {
        auto f = fix_.find(s);
        if (f == fix_.end()) continue;
        Out &o = outs[s];
        for (int c = 0; c < f->second.cells; c++, k++) {
          int at = fxOrder(x.dir, k, total);
          float own = x.offsets.empty() ? 0 : (x.offsets.count(s) ? x.offsets.at(s) : 0);
          FxAt a{fxTime * hz + x.phase * at / (total ? total : 1) + own, at, total, seed};
          Colour fc = colourFx(x.fx, a, x.size, colourNow(f->second, o, c), cols, pal_, palId, now, x.fade);
          if (x.depth < 1) {  // Depth: how deep the colours are (0: towards white)
            float m = std::max(fc.r, std::max(fc.g, fc.b));
            fc.r += (m - fc.r) * (1 - x.depth), fc.g += (m - fc.g) * (1 - x.depth), fc.b += (m - fc.b) * (1 - x.depth);
          }
          colourTo(f->second, o, c, fc, l.wheelMatch);
        }
      }
      continue;
    }
    for (int i = 0; i < n; i++) {
      int s = x.fixtures[i];
      auto f = fix_.find(s);
      if (f == fix_.end()) continue;
      Out &o = outs[s];
      int at = x.kind == "position" ? i : fxOrder(x.dir, i, n);
      float own = x.offsets.empty() ? 0 : (x.offsets.count(s) ? x.offsets.at(s) : 0);
      FxAt a{fxTime * hz + x.phase * at / (n ? n : 1) + own, at, n, seed};
      if (x.kind == "intensity") {
        o.dim *= intensityFx(x.fx, a, x.size);
      } else if (x.kind == "position") {
        float dx, dy;
        positionFx(x.fx, a, x.size, x.smooth, dx, dy);
        if (x.ccw) dx = -dx;  // mirrored: the same figure, the other way round
        dx *= x.width, dy *= x.height;
        float pan = o.v.count("Pan") ? o.v["Pan"] : 32768, tilt = o.v.count("Tilt") ? o.v["Tilt"] : 32768;
        o.v["Pan"] = clamp16(pan + dx * 32767);
        o.v["Tilt"] = clamp16(tilt + dy * 32767);
      } else if (x.kind == "beam") {
        std::string attr = x.attr.empty() ? (x.fx == "zoomchase" ? "Zoom" : x.fx == "focuschase" ? "Focus1"
                                                                             : x.fx == "irischase" ? "Iris" : "Gobo1")
                                          : x.attr;
        if (!f->second.has(attr)) continue;
        std::vector<float> levels = x.slots;
        auto sets = f->second.sets.find(attr);
        if (levels.empty() && sets != f->second.sets.end())
          for (auto &w : sets->second) levels.push_back(w.v);
        int step;
        float base = (o.v.count(attr) ? o.v[attr] : 0) / 65535.f;
        float frac = 0;
        float lv = beamFx(x.fx, a, x.size, base, (int)levels.size(), step, &frac);
        if (step >= 0) {
          float v = step < (int)levels.size() ? levels[step] : 0;
          // Fade: at the end of each step the value runs on to the next one (a wheel turns
          // through to the next slot, zoom / iris glide); 0: it snaps
          if (x.fade > 0 && !levels.empty() && frac > 1 - x.fade) {
            float nx = levels[(step + 1) % levels.size()];
            v += (nx - v) * (frac - (1 - x.fade)) / x.fade;
          }
          o.v[attr] = v;
        } else {
          o.v[attr] = lv * 65535;
        }
      }
    }
  }
}

void Engine::tick(uint32_t now) {
  compile();
  for (auto &p : pbs_) {
    Run &r = run_[p.first];
    if (r.releasing && now - r.relStart >= r.relFade) {
      r.running = r.releasing = false;
      r.cue = 0;
      r.dimNow.clear();
      pushLive(p.first);
      continue;
    }
    if (!r.running || r.releasing || r.doneFollow || r.cue < 1 || r.cue > (int)p.second.cues.size()) continue;
    const Cue &q = p.second.cues[r.cue - 1];
    if (q.cond == "halt") continue;
    {  // as the LPU: the speed knob scales a follow / wait cue's fade and wait
       // (a cue that halts fades in real time); a change acts on what is left
      uint32_t dt = now - r.lastTick;
      r.lastTick = now;
      if (dt < 1000) {
        r.shift += dt * (1 - cueFactor(p.first));
        int32_t whole = (int32_t)r.shift;
        r.start += (uint32_t)whole;
        r.shift -= whole;
        if ((int32_t)(now - r.start) < 0) r.start = now;  // never before the cue began
      }
    }
    uint32_t due = q.delay + q.fade;
    for (const char *g : {"intensity", "colour", "position", "beam"}) {
      auto f = q.look.fades.find(g), d = q.look.delays.find(g);
      due = std::max(due, (d != q.look.delays.end() ? d->second : q.delay) + (f != q.look.fades.end() ? f->second : q.fade));
    }
    due += q.cond == "wait" ? q.wait : 0;
    if (now - r.start < due) continue;
    r.doneFollow = true;
    if (p.second.repeat == "off" && r.cue == (int)p.second.cues.size()) {
      release(p.first, now, false);  // repeat Off: the last follow cue done, released (as the LPU)
      continue;
    }
    // the next cue starts when this one was due, not at this tick (no drift
    // over a fast follow chain, as the LPU)
    uint32_t over = now - r.start - due;
    next(p.first, 1, now);
    if (r.running && r.start == now && over < 200) r.start = now - over;
  }
}

void Engine::render(uint32_t now, uint8_t dmx[kUniverses][512]) {
  compile();
  std::map<int, Out> &outs = frame_;
  for (auto it = outs.begin(); it != outs.end();)  // fixtures gone
    it = fix_.count(it->first) ? std::next(it) : outs.erase(it);
  for (auto &f : fix_) resetOut(f.second, outs[f.first]);
  // playbacks in start order: later ones win (LTP), intensity HTP
  std::vector<std::pair<uint32_t, int>> order;
  for (auto &r : run_)
    if (r.second.running && pbs_.count(r.first)) order.push_back({r.second.order, r.first});
  std::sort(order.begin(), order.end());
  struct FxRun {
    const Look *look;
    float time, master;
  };
  std::vector<FxRun> fxLooks;
  mlooks_.clear();
  bool solo = false;
  for (auto &o : order) {
    const Pb &p = pbs_[o.second];
    const Run &r = run_[o.second];
    if (r.flashing && p.go == "solo") solo = true;
  }
  for (auto &o : order) {
    int pb = o.second;
    Pb &p = pbs_[pb];
    Run &r = run_[pb];
    if (r.cue < 1 || r.cue > (int)p.cues.size()) continue;
    const Cue &q = p.cues[r.cue - 1];
    float prog = progress(r, q, now);
    // FLASH: at the cue's level, the fader and the playback's intensity ignored (as the LPU)
    float master = r.flashing ? 1.f : fader01(pb) * p.intensity;
    if (solo && !(r.flashing && p.go == "solo")) master = 0;
    if (r.releasing) {
      float rp = r.relFade ? clamp01((float)(now - r.relStart) / r.relFade) : 1;
      master *= 1 - rp;
    }
    {  // the FX clock runs at the knob's speed; a knob change does not make the wave jump
      uint32_t dt = now - r.fxLast;
      r.fxLast = now;
      if (dt < 1000) r.fxClock += dt / 1000.0 * (p.htp ? lpuKnob(pb) : speedFactor(pb));
    }
    float fxTime = (float)r.fxClock;
    applyLook(q.look, outs, prog, &r, now, fxTime, master, "pb" + std::to_string(pb), p.htp);
    fxLooks.push_back({&q.look, fxTime, master});
  }
  // the merged values before FX: the next GO fades from here
  for (auto &o : outs) lastLtp_[o.first] = o.second.v;
  for (auto &l : fxLooks) applyFx(*l.look, outs, now, l.time, l.master);
  if (editing_) {
    // EDIT open: only the programmer, the playbacks give nothing (as Classic /
    // the LPU, lpd/DMX_ENGINE.md 12); they run on underneath and come back
    for (auto &f : fix_) {
      resetOut(f.second, outs[f.first]);
    }
    mlooks_.clear();
    if (!progFxT0_) progFxT0_ = now ? now : 1;
    float t = (now - progFxT0_) / 1000.f;
    applyLook(prog_, outs, 1, nullptr, now, t, 1, "prog");
    applyFx(prog_, outs, now, t);
  }
  bool blackout = st_.get("live/blackout") | false;
  float grand = (st_.get("live/master") | 65535) / 65535.f;  // the master: every intensity, as BLACKOUT
  for (int u = 0; u < kUniverses; u++) std::memset(dmx[u], 0, 512);
  for (auto &f : fix_) {
    const Fix &x = f.second;
    Out &o = outs[f.first];
    float dim = blackout ? 0 : o.dim;
    if (dim > 65535) dim = 65535;
    dim *= grand;
    o.dim = dim;
    if (x.matrix) {  // no DMX: what its node is to show
      MatrixLook &m = mlooks_[f.first];
      m.matrix = x.matrix;
      m.seg = x.seg;
      m.bri = dim / 65535.f;
      if (m.look.fx.empty()) {
        m.look.fx = "solid";
        m.look.cols[0] = colourNow(x, o, 0);
        m.start = 0;
      }
      continue;
    }
    float pan = o.v["Pan"], tilt = o.v["Tilt"];
    if (x.invPan) pan = 65535 - pan;
    if (x.invTilt) tilt = 65535 - tilt;
    if (x.swapPT) std::swap(pan, tilt);
    for (size_t ch = 0; ch < x.chans.size(); ch++) {
      int addr = x.addr - 1 + (int)ch;
      if (addr >= 512) break;
      const std::string &a = x.chans[ch].first;
      if (a.empty()) continue;
      bool fine = a.size() > 5 && a.compare(a.size() - 5, 5, ".fine") == 0;
      std::string base = fine ? a.substr(0, a.size() - 5) : a;
      float v;
      if (base == "Dimmer") v = x.virt ? 65535 : dim;  // virtual dimmer: the emitters dim instead
      else if (base == "Pan") v = pan;
      else if (base == "Tilt") v = tilt;
      else {
        int cell = x.chans[ch].second;
        v = 0;
        if (x.cells > 1 && cell < (int)o.cell.size() && o.cell[cell].count(base)) v = o.cell[cell][base];
        else if (o.v.count(base)) v = o.v[base];
        if (x.virt && base.compare(0, 8, "ColorAdd") == 0) v = v * dim / 65535.f;
        if (!x.cal.empty()) {  // R46: this fixture's emitter strength
          auto c = x.cal.find(base);
          if (c != x.cal.end()) v *= c->second;
        }
      }
      uint16_t v16 = (uint16_t)clamp16(v + 0.5f);
      dmx[x.univ - 1][addr] = fine ? (v16 & 0xff) : (v16 >> 8);
    }
  }
  lastOut_.swap(frame_);  // no copy; the older frame's maps are reused next frame
}

// A fixture's Out at the start of a frame. Assigning a map reuses its nodes:
// no allocation per attribute each frame (the S3 spent ~2 ms a playback on them).
void Engine::resetOut(const Fix &f, Out &o) {
  o.v = f.idle;
  size_t n = f.cells > 1 ? f.cells : 0;
  o.cell.resize(n);
  for (auto &c : o.cell) c.clear();
  o.dim = 0;
  o.dimSet = false;
  o.fromPb.clear();
}

int Engine::valueOf(int slot, const std::string &attr) const {
  auto it = lastOut_.find(slot);
  if (it == lastOut_.end()) return -1;
  if (attr == "Dimmer") return (int)it->second.dim;
  auto v = it->second.v.find(attr);
  if (v != it->second.v.end()) return (int)v->second;
  if (!it->second.cell.empty()) {
    auto c = it->second.cell[0].find(attr);
    if (c != it->second.cell[0].end()) return (int)c->second;
  }
  return -1;
}

std::vector<LiveLevel> Engine::live(uint32_t now) const {
  std::vector<LiveLevel> out;
  std::map<int, bool> seen;
  for (auto &r : run_) seen[r.first] = true;
  for (auto &f : faders_) seen[f.first] = true;
  for (auto &k : knobs_) seen[k.first] = true;
  for (auto &s : seen) {
    int pb = s.first;
    auto r = run_.find(pb);
    LiveLevel l;
    l.pb = (uint16_t)pb;
    l.level = (uint16_t)(fader01(pb) * 65535);
    auto k = knobs_.find(pb);
    l.speed = (int16_t)((k == knobs_.end() ? 32768 : k->second) - 32768);
    l.cue = 0;
    l.flags = 0;
    if (r != run_.end() && r->second.running) {
      l.cue = (uint16_t)r->second.cue;
      l.flags |= 1;
      if (r->second.flashing) l.flags |= 2;
      auto p = pbs_.find(pb);
      if (r->second.releasing) l.flags |= 4;
      else if (p != pbs_.end() && r->second.cue >= 1 && r->second.cue <= (int)p->second.cues.size() &&
               progress(r->second, p->second.cues[r->second.cue - 1], now) < 1)
        l.flags |= 4;
    } else if (r != run_.end() && r->second.flashing) {
      l.flags |= 2;
    }
    out.push_back(l);
  }
  return out;
}

}  // namespace dled
