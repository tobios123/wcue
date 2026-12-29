// fx.cpp -- see fx.h. WCUE LED's own code.

#include "fx.h"

#include <cmath>
#include <cstring>

namespace wcue {

const char *const kIntensityFx[] = {"sine", "ramp", "invramp", "square", "random", "pulse", "flicker", "chase", nullptr};
const char *const kColourFx[] = {"rainbow", "random", "sines", "twinkle", "steps", "fade", "steps2", "steps3", "steps4", "fade2", "fade3",
                                 "paletterun", "flicker", "whiteflick", "pulse", "snap", nullptr};
const char *const kPositionFx[] = {"circle", "eight", "eightv", "square", "diamond", "cross", "zigzag", "pan", "tilt",
                                   "random", "steps2", "steps3", "steps4", "lift", "burst", "ballyhoo", nullptr};
const char *const kBeamFx[] = {"steps2", "steps3", "steps4", "ramp", "zoomchase", "focuschase", "irischase", nullptr};

namespace {

constexpr float kTau = 6.2831853f;

float frac(float x) { return x - std::floor(x); }

uint32_t hash(uint32_t a, uint32_t b, uint32_t c) {
  uint32_t h = a * 0x9E3779B1u ^ (b + 0x7F4A7C15u) * 0x85EBCA77u ^ (c + 0x165667B1u) * 0xC2B2AE3Du;
  h ^= h >> 15;
  h *= 0x2C1B3C6Du;
  h ^= h >> 12;
  return h;
}
float rnd01(uint32_t a, uint32_t b, uint32_t c) { return (hash(a, b, c) & 0xffff) / 65535.f; }

bool inList(const char *const *l, const std::string &s) {
  for (; *l; l++)
    if (s == *l) return true;
  return false;
}

// Smooth random 0..1 that moves to a new target every cycle.
float smoothRandom(float cyc, uint32_t seed, int i) {
  int k = (int)std::floor(cyc);
  float t = cyc - k;
  float a = rnd01(seed, i, k), b = rnd01(seed, i, k + 1);
  t = t * t * (3 - 2 * t);
  return a + (b - a) * t;
}

}  // namespace

bool knownFx(const std::string &kind, const std::string &fx) {
  if (kind == "intensity") return inList(kIntensityFx, fx);
  if (kind == "colour") return inList(kColourFx, fx);
  if (kind == "position") return inList(kPositionFx, fx);
  if (kind == "beam") return inList(kBeamFx, fx);
  return false;
}

float fxHz(uint16_t speed) { return 0.05f * std::pow(80.f, speed / 65535.f); }

float intensityFx(const std::string &fx, const FxAt &a, float size) {
  float c = a.cyc, w = 1;
  float p = frac(c);
  if (fx == "sine") w = 0.5f + 0.5f * std::sin(c * kTau);
  else if (fx == "ramp") w = p;
  else if (fx == "invramp") w = 1 - p;
  else if (fx == "square") w = p < 0.5f ? 1 : 0;
  else if (fx == "random") w = rnd01(a.seed, a.i, (uint32_t)std::floor(c));
  else if (fx == "pulse") w = p < 0.15f ? 1 - p / 0.15f * 0.2f : std::exp(-(p - 0.15f) * 6);
  else if (fx == "flicker") w = rnd01(a.seed, a.i, (uint32_t)std::floor(c * 8)) < 0.25f ? 0.3f : 1;
  else if (fx == "chase") {  // one on at a time, walking through the selection (phase: 0)
    int n = a.n < 1 ? 1 : a.n;
    w = (int)std::floor(p * n) % n == a.i % n ? 1 : 0;
  }
  return 1 - size * (1 - w);
}

void positionFx(const std::string &fx, const FxAt &a, float size, bool smooth, float &dx, float &dy) {
  float c = a.cyc, s = c * kTau;
  dx = dy = 0;
  if (fx == "circle") dx = std::sin(s), dy = std::cos(s);
  else if (fx == "eight") dx = std::sin(s), dy = std::sin(2 * s);
  else if (fx == "eightv") dx = std::sin(2 * s), dy = std::sin(s);
  else if (fx == "pan") dx = std::sin(s);
  else if (fx == "tilt") dy = std::sin(s);
  else if (fx == "square" || fx == "diamond") {
    float p = frac(c) * 4;
    int side = (int)p;
    float t = p - side;
    static const float sq[5][2] = {{-1, -1}, {1, -1}, {1, 1}, {-1, 1}, {-1, -1}};
    static const float di[5][2] = {{0, -1}, {1, 0}, {0, 1}, {-1, 0}, {0, -1}};
    const float(*pts)[2] = fx == "square" ? sq : di;
    dx = pts[side][0] + (pts[side + 1][0] - pts[side][0]) * t;
    dy = pts[side][1] + (pts[side + 1][1] - pts[side][1]) * t;
  } else if (fx == "cross") {
    float p = frac(c) * 2;
    if (p < 1) dx = std::sin(p * kTau);
    else dy = std::sin((p - 1) * kTau);
  } else if (fx == "zigzag") {
    dx = std::sin(s);
    dy = 4 * std::fabs(frac(c * 4) - 0.5f) - 1;
  } else if (fx == "random") {
    dx = smoothRandom(c, a.seed, a.i * 2) * 2 - 1;
    dy = smoothRandom(c, a.seed, a.i * 2 + 1) * 2 - 1;
  } else if (fx == "steps2" || fx == "steps3" || fx == "steps4") {
    int n = fx[5] - '0';
    float p = frac(c) * n;
    int k = (int)p;
    float t = p - k;
    float t2 = smooth ? t * t * (3 - 2 * t) : 0;  // smooth: the "damped" variants
    float a0 = (float)k / n * kTau, a1 = (float)(k + 1) / n * kTau;
    float ang = a0 + (a1 - a0) * t2;
    dx = std::sin(ang), dy = std::cos(ang);
  } else if (fx == "lift") {  // tilt up slowly, drop back
    dy = 1 - 2 * frac(c);
  } else if (fx == "burst") {  // heads fan out from the centre and back
    float spread = a.n > 1 ? (2.f * a.i / (a.n - 1) - 1) : 0;
    float w = 0.5f - 0.5f * std::cos(s);
    dx = spread * w;
    dy = -w;
  } else if (fx == "ballyhoo") {
    dx = std::sin(s) * std::cos(s * 0.5f);
    dy = std::sin(s * 1.5f + a.i);
  }
  dx *= size;
  dy *= size;
}

Colour colourFx(const std::string &fx, const FxAt &a, float size, const Colour &base, const std::vector<Colour> &cols,
                Palettes &pal, int palId, uint32_t now, float fade) {
  float c = a.cyc;
  Colour out = base;
  auto col = [&](int k) { return cols.empty() ? Colour::hsv(k / 3.f, 1, 1) : cols[k % cols.size()]; };
  if (fx == "rainbow") out = Colour::hsv(frac(c), 1, 1);
  else if (fx == "random") out = Colour::hsv(rnd01(a.seed, a.i, (uint32_t)std::floor(c)), 1, 1);
  else if (fx == "sines") {
    out.r = 0.5f + 0.5f * std::sin(c * kTau);
    out.g = 0.5f + 0.5f * std::sin(c * kTau + kTau / 3);
    out.b = 0.5f + 0.5f * std::sin(c * kTau + 2 * kTau / 3);
  } else if (fx == "twinkle") {
    int k = (int)std::floor(c * 4);
    out = rnd01(a.seed, a.i, k) < 0.3f ? Colour::hsv(rnd01(a.seed + 1, a.i, k), 0.6f, 1) : base;
  } else if (fx.compare(0, 5, "steps") == 0 || fx.compare(0, 4, "fade") == 0) {
    int n = fx.back() - '0';
    float p = frac(c) * n;
    int k = (int)p;
    float t = p - k;
    if (fx[0] == 's') out = fade > 0 && t > 1 - fade ? lerp(col(k), col((k + 1) % n), (t - (1 - fade)) / fade) : col(k);
    else out = lerp(col(k), col((k + 1) % n), t);
  } else if (fx == "paletterun") {
    out = pal.at(palId, frac(c), now);
  } else if (fx == "flicker") {
    float k = rnd01(a.seed, a.i, (uint32_t)std::floor(c * 10));
    out = lerp(base, Colour(), k < 0.3f ? 0.7f : 0);
  } else if (fx == "whiteflick") {
    if (rnd01(a.seed, a.i, (uint32_t)std::floor(c * 6)) < 0.15f) {
      out.r = out.g = out.b = 1;
      out.w = 1;
    }
  } else if (fx == "pulse") {
    float p = frac(c);
    out = lerp(Colour(), base, p < 0.1f ? p / 0.1f : 1 - (p - 0.1f) / 0.9f);
  } else if (fx == "snap") {
    int k = (int)std::floor(c * 3) % 3;
    out = Colour();
    (k == 0 ? out.r : k == 1 ? out.g : out.b) = 1;
  }
  return lerp(base, out, size);
}

float beamFx(const std::string &fx, const FxAt &a, float size, float base, int steps, int &stepOut, float *stepFrac) {
  float c = a.cyc;
  stepOut = -1;
  if (fx.compare(0, 5, "steps") == 0) {
    int n = fx.back() - '0';
    if (steps > 0 && n > steps) n = steps;
    stepOut = n > 0 ? (int)std::floor(frac(c) * n) : 0;
    if (stepFrac) *stepFrac = n > 0 ? frac(c) * n - stepOut : 0;
    return base;
  }
  float w = 0;
  if (fx == "ramp") w = frac(c);
  else w = 0.5f + 0.5f * std::sin(c * kTau);  // the chases
  float v = base + (w - 0.5f) * size;
  return v < 0 ? 0 : v > 1 ? 1 : v;
}

}  // namespace wcue

namespace wcue {
// COLOUR page: these colour FX bring their own colours (the palette is off while
// they run); the others take the palette / C1-C3 (steps, fade, paletterun) or
// work on the colour underneath (pulse, flicker, twinkle, whiteflick).
bool colourFxOwnColours(const std::string &fx) {
  return fx == "rainbow" || fx == "random" || fx == "sines";  // snap: STEPS with hard changes
}
}  // namespace wcue
