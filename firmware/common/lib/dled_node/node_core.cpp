// node_core.cpp -- see node_core.h.

#include "node_core.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

namespace dled {

namespace {

uint8_t c8(float v) { return (uint8_t)(v <= 0 ? 0 : v >= 1 ? 255 : v * 255.f + .5f); }

uint32_t wrgb(const Colour &c) {
  return (uint32_t)c8(c.w) << 24 | (uint32_t)c8(c.r) << 16 | (uint32_t)c8(c.g) << 8 | c8(c.b);
}

// Each byte of [c] times [k] / 256 (k 0..256).
uint32_t scaled(uint32_t c, uint32_t k) {
  if (k >= 256) return c;
  auto m = [k](uint32_t v) { return (v * k + 128) >> 8; };  // rounded
  return m(c >> 24) << 24 | m((c >> 16) & 255) << 16 | m((c >> 8) & 255) << 8 | m(c & 255);
}

uint8_t sat(int v) { return (uint8_t)(v > 255 ? 255 : v); }

// WLED's default gamma (2.2: its palettes are made for it).
const uint8_t *gammaTable() {
  static uint8_t t[256];
  static bool done = false;
  if (!done) {
    for (int i = 0; i < 256; i++) t[i] = (uint8_t)(std::pow(i / 255.0, 2.2) * 255.0 + 0.5);
    done = true;
  }
  return t;
}

}  // namespace

bool NodeCore::setup(JsonVariantConst m) {
  if (!m.is<JsonObjectConst>()) return false;
  JsonVariantConst p = m["panels"];
  pw_ = std::max(1, p["w"] | 16);
  ph_ = std::max(1, p["h"] | 16);
  cols_ = std::max(1, p["cols"] | 1);
  rows_ = std::max(1, p["rows"] | 1);
  corner_ = p["corner"] | "tl";
  vertical_ = p["vertical"] | false;
  serpentine_ = p["serpentine"] | false;
  w_ = pw_ * cols_;
  h_ = ph_ * rows_;
  ledmap_.clear();
  for (JsonVariantConst v : m["ledmap"].as<JsonArrayConst>()) ledmap_.push_back(v | -1);
  // R104: WLED's 2d-gaps.json, one value per place in wiring order: -1 no
  // LED there (the next LEDs move up), 0 an LED that stays dark, 1 normal
  gapMap_.clear();
  if (m["gaps"].is<JsonArrayConst>()) {
    int led = 0;
    for (JsonVariantConst v : m["gaps"].as<JsonArrayConst>()) {
      int g = v | 1;
      if (g < 0) {
        gapMap_.push_back(-1);  // no LED in this place
      } else {
        gapMap_.push_back(g == 0 ? -1 : led);  // a dark one still takes its LED
        led++;
      }
    }
  }
  white_ = m["white"] | "accurate";
  streamUniverse_ = m["streamIn"].is<JsonObjectConst>() ? (m["streamIn"]["universe"] | 0) : -1;
  maPerLed_ = m["mA"] | 55;
  bri_ = (m["bri"] | 255) / 255.f;  // the matrix's own brightness (MATRIX > OUTPUTS)
  maxMa_ = m["maxmA"] | 5000;
  gamma_ = m["gamma"] | true;
  outputs_.clear();
  int start = 0;
  for (JsonVariantConst o : m["outputs"].as<JsonArrayConst>()) {
    NodeOutput x;
    x.gpio = o["gpio"] | 0;
    x.clock = o["clock"] | -1;
    x.count = std::max(0, o["count"] | 0);
    x.type = o["type"] | "WS2812B";
    x.order = o["order"] | "GRB";
    x.start = start;
    start += x.count;
    outputs_.push_back(x);
  }
  total_ = start > 0 ? start : w_ * h_;
  std::vector<NodeSegment> want;
  for (JsonVariantConst s : m["segments"].as<JsonArrayConst>()) {
    NodeSegment g;
    g.x0 = std::max(0, s["x0"] | 0);
    g.y0 = std::max(0, s["y0"] | 0);
    g.x1 = std::min(w_, s["x1"] | w_);
    g.y1 = std::min(h_, s["y1"] | h_);
    g.grouping = std::max(1, s["grouping"] | 1);
    g.spacing = std::max(0, s["spacing"] | 0);
    g.offset = s["offset"] | 0;
    g.bri = s["bri"] | 100;
    g.on = s["on"] | true;
    g.reverse = s["reverse"] | false;
    g.reverseY = s["reverseY"] | false;
    g.mirror = s["mirror"] | false;
    g.mirrorY = s["mirrorY"] | false;
    g.transpose = s["transpose"] | false;
    g.freeze = s["freeze"] | false;
    g.map1d = s["map1d"] | "pixels";
    if (g.x1 > g.x0 && g.y1 > g.y0) want.push_back(g);
  }
  if (want.empty()) {  // the whole matrix is segment 1
    NodeSegment g;
    g.x1 = w_, g.y1 = h_;
    want.push_back(g);
  }
  // keep the looks of segments that are still there
  std::vector<Seg> next(want.size());
  for (size_t i = 0; i < want.size(); i++) {
    if (i < segs_.size()) next[i] = std::move(segs_[i]);
    next[i].s = want[i];
  }
  segs_ = std::move(next);
  canvas_.assign((size_t)w_ * h_, 0);
  out_.assign((size_t)total_, 0);
  // per pixel and per LED once here, not every frame (3,000 px at 40 fps)
  wire_.clear();
  wire_.reserve((size_t)w_ * h_);
  for (int y = 0; y < h_; y++)
    for (int x = 0; x < w_; x++) wire_.push_back(wiringOf(x, y));
  rgbw_.assign((size_t)total_, 0);
  for (const NodeOutput &o : outputs_)
    if (o.rgbw())
      for (int i = o.start; i < o.start + o.count && i < total_; i++) rgbw_[(size_t)i] = 1;
  whiteMode_ = white_ == "accurate" ? 0 : white_ == "brighter" || white_ == "dual" ? 1 : white_ == "max" ? 2 : 3;
  return true;
}

void NodeCore::clear() {
  w_ = h_ = total_ = 0;
  outputs_.clear();
  segs_.clear();
  canvas_.clear();
  out_.clear();
  wire_.clear();
  rgbw_.clear();
  stream_.clear();
  ma_ = 0;
  limited_ = false;
}

void NodeCore::look(int seg, const EffectLook &l, float bri, uint32_t start) {
  for (size_t i = 0; i < segs_.size(); i++) {
    if (seg != 0 && (int)i != seg - 1) continue;
    Seg &g = segs_[i];
    g.look = l;
    g.bri = bri;
    g.start = start;
    g.hasLook = true;
  }
}

void NodeCore::ownPalettes(JsonVariantConst palettes) {
  pal_.own.clear();
  for (JsonPairConst kv : palettes.as<JsonObjectConst>()) {
    std::vector<OwnStop> stops;
    for (JsonVariantConst s : kv.value()["stops"].as<JsonArrayConst>()) {
      OwnStop o;
      o.pos = s[0] | 0;
      const char *hex = s[1] | "000000";
      unsigned long v = std::strtoul(hex, nullptr, 16);
      o.c = Colour::rgb8((uint32_t)v);
      o.c.uv = (s[2]["UV"] | 0) / 65535.f;
      stops.push_back(o);
    }
    pal_.own.push_back({std::atoi(kv.key().c_str()), stops});
  }
}

int NodeCore::wiring(int x, int y) const {
  if (x < 0 || y < 0 || x >= w_ || y >= h_) return -1;
  size_t i = (size_t)y * w_ + x;
  return i < wire_.size() ? wire_[i] : wiringOf(x, y);
}

int NodeCore::wiringOf(int x, int y) const {
  if (x < 0 || y < 0 || x >= w_ || y >= h_) return -1;
  if (!ledmap_.empty()) {
    size_t i = (size_t)y * w_ + x;
    return i < ledmap_.size() ? ledmap_[i] : -1;
  }
  auto order = [&](int cx, int cy, int cw, int chh) {
    if (corner_.find('r') != std::string::npos) cx = cw - 1 - cx;
    if (corner_.find('b') != std::string::npos) cy = chh - 1 - cy;
    int major = vertical_ ? cx : cy, minor = vertical_ ? cy : cx, len = vertical_ ? chh : cw;
    int m2 = serpentine_ && (major & 1) ? len - 1 - minor : minor;
    return major * len + m2;
  };
  int panel = order(x / pw_, y / ph_, cols_, rows_);
  int idx = panel * pw_ * ph_ + order(x % pw_, y % ph_, pw_, ph_);
  if (!gapMap_.empty()) return (size_t)idx < gapMap_.size() ? gapMap_[(size_t)idx] : -1;
  return idx;
}

bool NodeCore::twoD(const Seg &g) const {
  int fx = effectIndex(g.look.fx);
  return fx >= 0 && effectIs2D(fx) && g.s.x1 - g.s.x0 > 1 && g.s.y1 - g.s.y0 > 1;
}

// The effect's length for a segment (WLED's virtualLength with 1D-on-2D).
int NodeCore::virtualLength(const Seg &g) const {
  int sw = g.s.x1 - g.s.x0, sh = g.s.y1 - g.s.y0;
  if (g.is2d) return sw * sh;
  if (g.s.transpose) std::swap(sw, sh);
  int len;
  if (g.map == 1) len = sw;
  else if (g.map == 2) len = (int)std::ceil(std::sqrt((float)(sw * sw + sh * sh)));
  else if (g.map == 3) len = std::max(sw, sh);
  else if (g.map == 4) len = 2 * (sw + sh);
  else len = sw * sh;
  int group = g.s.grouping + g.s.spacing;
  len = (len + group - 1) / group;
  if (g.s.mirror) len = (len + 1) / 2;
  return std::max(1, len);
}

void NodeCore::place(const Seg &g, std::vector<uint32_t> &canvas) const {
  int sw = g.s.x1 - g.s.x0, sh = g.s.y1 - g.s.y0;
  int tw = g.s.transpose ? sh : sw, th = g.s.transpose ? sw : sh;
  int vlen = (int)g.px.size();
  int group = g.s.grouping + g.s.spacing;
  float scale = g.bri * g.s.bri / 100.f * bri_;  // the look, the segment, the matrix
  uint32_t k = scale <= 0 ? 0 : scale >= 1 ? 256 : (uint32_t)(scale * 256.f + .5f);
  int full = g.s.mirror ? vlen * 2 : vlen;  // virtual length before mirroring
  for (int y = 0; y < sh; y++)
    for (int x = 0; x < sw; x++) {
      int lx = g.s.reverse ? sw - 1 - x : x, ly = g.s.reverseY ? sh - 1 - y : y;
      if (g.s.transpose) std::swap(lx, ly);
      if (g.s.mirrorY && ly >= (th + 1) / 2) ly = th - 1 - ly;  // the lower half mirrors the upper one
      int i;
      if (g.is2d) {  // a picture: no 1D mapping or grouping; mirror X folds it
        if (g.s.mirror && lx >= (tw + 1) / 2) lx = tw - 1 - lx;
        canvas[(size_t)(y + g.s.y0) * w_ + x + g.s.x0] = scaled(g.px[(size_t)ly * tw + lx], k);
        continue;
      }
      if (g.map == 1) i = lx;
      else if (g.map == 2) i = (int)std::sqrt((float)(lx * lx + ly * ly));
      else if (g.map == 3) i = std::max(lx, ly);
      else if (g.map == 4) {
        float a = std::atan2((float)ly - th / 2.f, (float)lx - tw / 2.f);
        i = (int)((a + 3.14159265f) / 6.2831853f * 2 * (tw + th));
      } else {
        i = ly * tw + lx;
      }
      if (g.s.offset) i = ((i + g.s.offset) % (tw * th) + tw * th) % (tw * th);
      uint32_t c = 0;
      if (i % group < g.s.grouping) {  // spacing pixels stay dark
        int vi = i / group;
        if (g.s.mirror && vi >= vlen) vi = full - 1 - vi;
        if (vi >= 0 && vi < vlen) c = g.px[vi];
      }
      canvas[(size_t)(y + g.s.y0) * w_ + x + g.s.x0] = scaled(c, k);
    }
}

void NodeCore::streamPixels(int byteOffset, const uint8_t *rgb, int len, uint32_t now) {
  if (stream_.size() != (size_t)total_ * 3) stream_.assign((size_t)total_ * 3, 0);
  if (byteOffset < 0 || byteOffset >= (int)stream_.size()) return;
  if (byteOffset + len > (int)stream_.size()) len = (int)stream_.size() - byteOffset;
  std::memcpy(&stream_[(size_t)byteOffset], rgb, (size_t)len);
  streamAt_ = now ? now : 1;
}

void NodeCore::render(uint32_t boxNow, uint32_t localNow) {
  if (!ready()) return;
  if (localNow && streaming(localNow)) {  // R121: the stream as it comes (no gamma, no white mode)
    // a setup with more LEDs may come before the next stream packet sizes it again
    if (stream_.size() != (size_t)total_ * 3) stream_.assign((size_t)total_ * 3, 0);
    for (int i = 0; i < total_; i++)
      out_[(size_t)i] = (uint32_t)stream_[i * 3] << 16 | (uint32_t)stream_[i * 3 + 1] << 8 | stream_[i * 3 + 2];
    for (int y = 0; y < h_; y++)
      for (int x = 0; x < w_; x++) {
        int idx = wiring(x, y);
        canvas_[(size_t)y * w_ + x] = idx >= 0 && idx < total_ ? out_[(size_t)idx] : 0;
      }
    return;
  }
  std::fill(canvas_.begin(), canvas_.end(), 0);
  for (Seg &g : segs_) {
    if (!g.s.on || !g.hasLook) continue;
    g.is2d = twoD(g);
    const std::string &m1 = g.s.map1d;
    g.map = m1 == "bar" ? 1 : m1 == "arc" ? 2 : m1 == "corner" ? 3 : m1 == "pinwheel" ? 4 : 0;
    int vlen = virtualLength(g);
    if (!g.s.freeze || (int)g.px.size() != vlen) {
      g.px.resize((size_t)vlen);
      int tw = g.s.transpose ? g.s.y1 - g.s.y0 : g.s.x1 - g.s.x0;
      const EffectLook &k = g.look;
      if (k.cw > 0 && k.ch > 0 && k.ow > 0 && k.oh > 0 && twoD(g) && tw > 0) {
        // R110: the same canvas as the box and the other screens, then this
        // segment's part of it, scaled to its pixels
        size_t n = (size_t)k.cw * k.ch, len = 0;
        const uint32_t *big = g.runner.render8(k, boxNow - g.start, pal_, boxNow, n, k.cw, len);
        uint32_t c1 = wrgb(k.cols[0]);
        int th = vlen / tw;
        for (int y = 0; y < th; y++)
          for (int x = 0; x < tw; x++) {
            int cx = std::min(k.cw - 1, k.ox + x * k.ow / tw), cy = std::min(k.ch - 1, k.oy + y * k.oh / th);
            g.px[(size_t)y * tw + x] = big ? big[((size_t)cy * k.cw + cx) * len / n] : c1;
          }
      } else {
        size_t len = 0;
        const uint32_t *fx =
            g.look.fx == "solid" ? nullptr
                                 : g.runner.render8(g.look, boxNow - g.start, pal_, boxNow, g.px.size(), g.is2d ? tw : 0, len);
        if (!fx)
          std::fill(g.px.begin(), g.px.end(), wrgb(g.look.cols[0]));
        else if (len == g.px.size())
          std::copy(fx, fx + len, g.px.begin());
        else
          for (size_t i = 0; i < g.px.size(); i++) g.px[i] = fx[i * len / g.px.size()];
      }
    }
    place(g, canvas_);  // later segments draw on top (they may overlap, as WLED)
  }
  // canvas -> wiring order, per output's white channel
  std::fill(out_.begin(), out_.end(), 0);
  const size_t npx = canvas_.size();
  for (size_t p = 0; p < npx && p < wire_.size(); p++) {
    int idx = wire_[p];
    if (idx < 0 || idx >= total_) continue;
    uint32_t c = canvas_[p];
    int w = c >> 24, r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
    if (rgbw_[(size_t)idx]) {
      int m = std::min(r, std::min(g, b));
      if (whiteMode_ == 0) w += m, r -= m, g -= m, b -= m;
      else if (whiteMode_ == 1) w += m;
      else if (whiteMode_ == 2) w += std::max(r, std::max(g, b));
    } else {  // RGB chips: white goes into the three colours
      r += w, g += w, b += w, w = 0;
    }
    out_[(size_t)idx] = (uint32_t)sat(w) << 24 | (uint32_t)sat(r) << 16 | (uint32_t)sat(g) << 8 | sat(b);
  }
  if (gamma_) {
    const uint8_t *t = gammaTable();
    for (uint32_t &p : out_)
      p = (uint32_t)t[p >> 24] << 24 | (uint32_t)t[(p >> 16) & 255] << 16 | (uint32_t)t[(p >> 8) & 255] << 8 | t[p & 255];
  }
  // power limit (WLED's ABL): mA per LED is one LED at full white
  uint64_t sum = 0;  // integers: the ESP32 has no double-precision FPU
  for (uint32_t p : out_) sum += (p >> 24) + ((p >> 16) & 255) + ((p >> 8) & 255) + (p & 255);
  ma_ = (int)(sum * (uint64_t)maPerLed_ / 765 + total_);  // + about 1 mA idle per LED
  limited_ = maxMa_ > 0 && ma_ > maxMa_;
  if (limited_) {
    float f = (float)(maxMa_ - total_) / std::max(1, ma_ - total_);
    if (f < 0) f = 0;
    uint32_t k = (uint32_t)(f * 256.f);
    for (uint32_t &p : out_) p = scaled(p, k);
  }
}

void NodeCore::view(std::vector<uint8_t> &rgb, int &vw, int &vh) const {
  int f = 1;
  while ((w_ / f) * (h_ / f) > 1024) f++;
  vw = std::max(1, w_ / f), vh = std::max(1, h_ / f);
  rgb.resize((size_t)vw * vh * 3);
  for (int y = 0; y < vh; y++)
    for (int x = 0; x < vw; x++) {
      uint32_t c = canvas_.empty() ? 0 : canvas_[(size_t)(y * f) * w_ + x * f];
      int w = c >> 24;
      uint8_t *p = &rgb[((size_t)y * vw + x) * 3];
      p[0] = sat(((c >> 16) & 255) + w), p[1] = sat(((c >> 8) & 255) + w), p[2] = sat((c & 255) + w);
    }
}

bool NodeCore::test(uint32_t ms, const std::string &mode) {
  if (!ready()) return false;
  std::fill(out_.begin(), out_.end(), 0);
  std::fill(canvas_.begin(), canvas_.end(), 0);
  if (mode == "panels") {  // each panel in turn, 1 s, in data order
    int panels = cols_ * rows_, per = pw_ * ph_;
    int k = (int)(ms / 1000);
    if (k >= panels) return false;
    static const uint32_t cols[6] = {0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0x00FFFF, 0xFF00FF};
    uint32_t c = cols[k % 6];
    for (int y = 0; y < h_; y++)
      for (int x = 0; x < w_; x++) {
        int idx = wiring(x, y);
        if (idx < k * per || idx >= (k + 1) * per) continue;
        if (idx < total_) out_[(size_t)idx] = c;
        canvas_[(size_t)y * w_ + x] = c;
      }
    return true;
  }
  uint32_t walk = mode == "corners" ? 0 : (uint32_t)total_ * 20;  // 20 ms a pixel, in wiring order
  if (ms < walk) {
    out_[ms / 20] = 0x00FFFFFF;
    for (int y = 0; y < h_; y++)
      for (int x = 0; x < w_; x++)
        if (wiring(x, y) == (int)(ms / 20)) canvas_[(size_t)y * w_ + x] = 0xffffff;
    return true;
  }
  ms -= walk;
  if (mode == "order" || ms >= 2000) return false;
  static const uint32_t cols[4] = {0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF};
  const int cx[4] = {0, w_ - 1, 0, w_ - 1}, cy[4] = {0, 0, h_ - 1, h_ - 1};
  int k = (int)(ms / 500);  // the 4 corners: red, green, blue, white
  int idx = wiring(cx[k], cy[k]);
  if (idx >= 0 && idx < total_) out_[(size_t)idx] = cols[k];
  canvas_[(size_t)cy[k] * w_ + cx[k]] = cols[k];
  return true;
}

}  // namespace dled
