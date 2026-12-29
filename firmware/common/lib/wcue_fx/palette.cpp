// palette.cpp -- see palette.h. The slot palettes and the random palette
// follow WLED's behaviour (FX_fcn.cpp, colors.cpp); the code is WCUE LED's own.

#include "palette.h"

#include <cmath>

#include "palettes_data.h"

namespace wcue {

namespace {

float frac(float x) { return x - std::floor(x); }

Colour fromStops(const PaletteStop *s, int n, float pos) {
  float p = pos * 255.f;
  if (p <= s[0].pos) return Colour::rgb8(s[0].r << 16 | s[0].g << 8 | s[0].b);
  for (int i = 1; i < n; i++) {
    if (p <= s[i].pos) {
      float span = (float)(s[i].pos - s[i - 1].pos);
      float t = span <= 0 ? 1 : (p - s[i - 1].pos) / span;
      Colour a = Colour::rgb8(s[i - 1].r << 16 | s[i - 1].g << 8 | s[i - 1].b);
      Colour b = Colour::rgb8(s[i].r << 16 | s[i].g << 8 | s[i].b);
      return lerp(a, b, t);
    }
  }
  return Colour::rgb8(s[n - 1].r << 16 | s[n - 1].g << 8 | s[n - 1].b);
}

// FastLED's 16-entry palettes wrap: entry 15 blends back into entry 0.
Colour from16(const PaletteStop *s, float pos) {
  float p = frac(pos) * 16.f;
  int i = (int)p;
  float t = p - i;
  const PaletteStop &a = s[i % 16], &b = s[(i + 1) % 16];
  return lerp(Colour::rgb8(a.r << 16 | a.g << 8 | a.b), Colour::rgb8(b.r << 16 | b.g << 8 | b.b), t);
}

Colour steps(const Colour *c, const int *idx, int n, float pos) {  // 16 blended entries
  float p = frac(pos) * n;
  int i = (int)p;
  return lerp(c[idx[i % n]], c[idx[(i + 1) % n]], p - i);
}

}  // namespace

Colour Colour::hsv(float h, float s, float v) {
  h = frac(h) * 6.f;
  int i = (int)h;
  float f = h - i, p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f));
  Colour c;
  switch (i) {
    case 0: c.r = v, c.g = t, c.b = p; break;
    case 1: c.r = q, c.g = v, c.b = p; break;
    case 2: c.r = p, c.g = v, c.b = t; break;
    case 3: c.r = p, c.g = q, c.b = v; break;
    case 4: c.r = t, c.g = p, c.b = v; break;
    default: c.r = v, c.g = p, c.b = q; break;
  }
  return c;
}

Colour lerp(const Colour &x, const Colour &y, float t) {
  Colour c;
  c.r = x.r + (y.r - x.r) * t;
  c.g = x.g + (y.g - x.g) * t;
  c.b = x.b + (y.b - x.b) * t;
  c.w = x.w + (y.w - x.w) * t;
  c.a = x.a + (y.a - x.a) * t;
  c.uv = x.uv + (y.uv - x.uv) * t;
  return c;
}

const char *Palettes::name(int id) {
  static const char *const slots[] = {"Default", "* Random Cycle", "* Color 1", "* Colors 1&2", "* Color Gradient",
                                      "* Colors Only"};
  if (id >= 0 && id < 6) return slots[id];
  if (id == 190) return "Sound Ratio";
  if (id == 191) return "Sound Hue";
  if (id == 192) return "Sound Spectrum";
  for (const PaletteDef &p : kPalettes)
    if (p.id == id) return p.name;
  return "";
}

bool Palettes::exists(int id) { return *name(id) != 0; }

float Palettes::soundLevel = 0, Palettes::soundPeakHz = 0;
uint8_t Palettes::soundBands[16] = {};

uint32_t Palettes::rand() {
  rndSeed_ = rndSeed_ * 1664525u + 1013904223u;
  return rndSeed_ >> 8;
}

// WLED's harmonic random palette (colors.cpp generateHarmonicRandomPalette):
// keep one colour, add hues by a harmony rule, mostly bright, sometimes
// pastel. Blends into the new one over a second.
void Palettes::randomStep(uint32_t now) {
  bool fresh = !rndInit_ || now - rndAt_ >= (uint32_t)randomSecs * 1000u;
  if (fresh) {
    for (int i = 0; i < 4; i++) rndFrom_[i] = rndInit_ ? rnd_[i] : Colour::hsv((rand() % 256) / 256.f, 1, 1);
    float base = (rand() % 256) / 256.f;
    static const float rules[5][3] = {{0.083f, 0.166f, 0.25f},   // analogous
                                       {0.333f, 0.666f, 0.0f},   // triadic
                                       {0.416f, 0.583f, 0.0f},   // split complementary
                                       {0.25f, 0.5f, 0.75f},     // square
                                       {0.166f, 0.5f, 0.666f}};  // tetradic
    const float *rule = rules[rand() % 5];
    bool pastel = rand() % 10 == 0;
    float sat = pastel ? 0.45f : 0.85f + (rand() % 16) / 100.f;
    rndTo_[0] = Colour::hsv(base, sat, 1);
    for (int i = 1; i < 4; i++)
      rndTo_[i] = Colour::hsv(base + rule[i - 1], sat, 0.55f + (rand() % 46) / 100.f);
    for (int i = 0; i < 4; i++) rnd_[i] = rndFrom_[i];
    rndAt_ = now;
    if (!rndInit_) {  // the first palette shows at once
      for (int i = 0; i < 4; i++) rndFrom_[i] = rndTo_[i];
      rndInit_ = true;
    }
  }
  float t = (now - rndAt_) / 1000.f;
  if (t > 1) t = 1;
  for (int i = 0; i < 4; i++) rnd_[i] = lerp(rndFrom_[i], rndTo_[i], t);
}

Colour Palettes::at(int id, float pos, uint32_t now) {
  pos = frac(pos);
  switch (id) {
    case 0: id = 11; break;  // Default: rainbow (most effects' own palette)
    case 1: {
      randomStep(now);
      static const int idx[4] = {0, 1, 2, 3};
      return steps(rnd_, idx, 4, pos);
    }
    case 2: return slot[0];
    case 3: return pos < 0.5f ? slot[0] : slot[1];
    case 4: {  // WLED: C3 -> C2 -> C1
      if (pos < 0.5f) return lerp(slot[2], slot[1], pos * 2);
      return lerp(slot[1], slot[0], (pos - 0.5f) * 2);
    }
    case 5: {
      static const int idx[16] = {0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 0};
      int i = (int)(pos * 16) % 16;
      return slot[idx[i]];
    }
    case 190: {  // Ratio: each band a colour, as bright as the band
      float b = soundBands[std::min(15, (int)(pos * 16))] / 255.f;
      return Colour::hsv(pos * 0.8f, 1, 0.15f + 0.85f * b);
    }
    case 191: {  // Hue: the colour of the main pitch, as bright as the level
      float h = soundPeakHz > 43 ? std::log(soundPeakHz / 43.f) / std::log(9000.f / 43.f) : 0;
      return Colour::hsv(h * 0.8f + pos * 0.25f, 1, 0.2f + 0.8f * soundLevel);
    }
    case 192: {  // Spectrum: dark to the pitch's colour, up the palette, with the level
      float h = soundPeakHz > 43 ? std::log(soundPeakHz / 43.f) / std::log(9000.f / 43.f) : 0;
      return lerp(Colour(), Colour::hsv(h * 0.8f, 1, 1), pos * (0.3f + 0.7f * soundLevel));
    }
    default: break;
  }
  if (id >= 200) {
    for (auto &o : own) {
      if (o.first != id || o.second.empty()) continue;
      const std::vector<OwnStop> &s = o.second;
      float p = pos * 255.f;
      if (p <= s.front().pos) return s.front().c;
      for (size_t i = 1; i < s.size(); i++)
        if (p <= s[i].pos) {
          float span = (float)(s[i].pos - s[i - 1].pos);
          return lerp(s[i - 1].c, s[i].c, span <= 0 ? 1 : (p - s[i - 1].pos) / span);
        }
      return s.back().c;
    }
    id = 11;
  }
  for (const PaletteDef &p : kPalettes) {
    if (p.id != id) continue;
    if (id >= 6 && id <= 12) return from16(p.stops, pos);
    return fromStops(p.stops, p.count, pos);
  }
  return Colour::hsv(pos, 1, 1);
}

}  // namespace wcue
