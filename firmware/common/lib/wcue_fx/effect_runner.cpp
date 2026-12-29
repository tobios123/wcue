// effect_runner.cpp -- see effect_runner.h.

#include "effect_runner.h"

#include <cctype>
#include <cstring>

#include "wled_compat.h"

namespace wcue {

using wled::byte;  // for WLED's colour macros

std::string effectId(const char *data) {
  std::string out;
  for (const char *p = data; *p && *p != '@'; p++) {
    char c = (char)std::tolower((unsigned char)*p);
    if (std::isalnum((unsigned char)c)) out += c;
    else if (!out.empty() && out.back() != '_') out += '_';
  }
  while (!out.empty() && out.back() == '_') out.pop_back();
  return out;
}

static std::vector<std::string> &ids() {
  static std::vector<std::string> v;
  if (v.empty())
    for (int i = 0; i < wled::kWledEffectCount; i++) v.push_back(effectId(wled::kWledEffects[i].data));
  return v;
}

int effectCount() { return wled::kWledEffectCount; }
const char *effectIdAt(int i) { return ids()[i].c_str(); }
const char *effectDataAt(int i) { return wled::kWledEffects[i].data; }
int effectIndex(const std::string &id) {
  auto &v = ids();
  for (size_t i = 0; i < v.size(); i++)
    if (v[i] == id) return (int)i;
  return -1;
}

// WLED's flags (4th field of the metadata): '0' = works on one pixel.
static std::string flags(int fx) {
  std::string out;
  int semis = 0;
  for (const char *d = wled::kWledEffects[fx].data; *d; d++) {
    if (*d == ';') semis++;
    else if (semis == 3) out += *d;
    else if (semis > 3) break;
  }
  return out;
}
// (the particle system, "PS ...", needs more than one pixel)
static bool onePixel(int fx) {
  return flags(fx).find('0') != std::string::npos && std::strncmp(wled::kWledEffects[fx].data, "PS ", 3) != 0;
}
// WLED's palette field (3rd of the metadata): empty = the effect does not use
// the palette (its UI hides the palette picker then, "not used"). Solid has
// no metadata and uses colour 1 only; other effects without metadata do.
bool effectUsesPalette(int fx) {
  const char *data = wled::kWledEffects[fx].data;
  if (!std::strchr(data, '@') && !std::strchr(data, ';')) return std::strcmp(data, "Solid") != 0;
  std::string field;
  int semis = 0;
  for (const char *d = data; *d; d++) {
    if (*d == ';') semis++;
    else if (semis == 2) field += *d;
    else if (semis > 2) break;
  }
  return !field.empty() && !(field[0] >= '0' && field[0] <= '9');
}
bool effectIs2D(int i) { return flags(i).find('2') != std::string::npos; }
bool effectIs1D(int i) {
  std::string f = flags(i);
  return f.find('1') != std::string::npos || f.find_first_of("012") == std::string::npos;
}
bool effectIsSound(int i) {
  std::string f = flags(i);
  return f.find('v') != std::string::npos || f.find('f') != std::string::npos;
}

void setAudio(float volume, const uint8_t bands[16], bool beat, float majorPeakHz, uint32_t now) {
  Palettes::soundLevel = volume / 255.f;  // the sound palettes
  Palettes::soundPeakHz = majorPeakHz;
  for (int i = 0; i < 16; i++) Palettes::soundBands[i] = bands[i];
  wled::strip.now = now;
  wled::setAudioData(volume, (int16_t)(volume * 4), bands, beat, majorPeakHz, volume * 64);
}

EffectRunner::EffectRunner() : seg_(new wled::Segment()) {}
EffectRunner::~EffectRunner() = default;
EffectRunner::EffectRunner(EffectRunner &&) noexcept = default;
EffectRunner &EffectRunner::operator=(EffectRunner &&) noexcept = default;

static uint8_t c8(float v) { return (uint8_t)(v <= 0 ? 0 : v >= 1 ? 255 : v * 255.f + .5f); }

const uint32_t *EffectRunner::render8(const EffectLook &look, uint32_t ms, Palettes &pal, uint32_t clock, size_t n,
                                      int width, size_t &len) {
  int fx = effectIndex(look.fx);
  if (fx < 0 || n == 0) return nullptr;
  wled::Segment &s = *seg_;
  // a 1D effect not marked "1 pixel" by WLED runs on at least 8 pixels (some divide by
  // the length); a single head then shows a sample of that strip
  len = n < 8 && !onePixel(fx) && width <= 0 ? 8 : n;
  unsigned w = width > 0 ? (unsigned)width : (unsigned)len, h = width > 0 ? (unsigned)(n / width) : 1;
  if (fx != fx_ || s.width() != w || s.height() != h || ms < lastMs_) {  // a new effect, size, or time went back
    s.setSize(w, h);
    s.resetState();
    fx_ = fx;
  }
  lastMs_ = ms;
  s.speed = look.sx;
  s.intensity = look.ix;
  s.custom1 = look.c1;
  s.custom2 = look.c2;
  s.custom3 = look.c3;
  s.check1 = look.o1;
  s.check2 = look.o2;
  s.check3 = look.o3;
  s.name = look.text.c_str();
  s.palette = (uint8_t)(look.pal < 0 ? 0 : look.pal > 255 ? 255 : look.pal);
  for (int i = 0; i < 3; i++)
    s.colors[i] = RGBW32(c8(look.cols[i].r), c8(look.cols[i].g), c8(look.cols[i].b), c8(look.cols[i].w));
  // the palette as WLED's 16 entries
  CRGBPalette16 p;
  pal.slot[0] = look.cols[0], pal.slot[1] = look.cols[1], pal.slot[2] = look.cols[2];
  for (int k = 0; k < 16; k++) {
    Colour c = pal.at(look.pal, k / 16.f, clock);
    p.entries[k] = CRGB(c8(c.r), c8(c.g), c8(c.b));
  }
  wled::strip.now = ms;
  s.makeCurrent(p);
  wled::kWledEffects[fx].fn();
  s.call++;
  return s.pixelData().data();
}

bool EffectRunner::render(const EffectLook &look, uint32_t ms, Palettes &pal, uint32_t clock,
                          std::vector<Colour> &out, int width) {
  size_t len;
  const uint32_t *px = render8(look, ms, pal, clock, out.size(), width, len);
  if (!px) return false;
  for (size_t i = 0; i < out.size(); i++) {
    uint32_t c = px[i * len / out.size()];
    Colour o;
    o.r = ((c >> 16) & 255) / 255.f;
    o.g = ((c >> 8) & 255) / 255.f;
    o.b = (c & 255) / 255.f;
    o.w = (c >> 24) / 255.f;
    out[i] = o;
  }
  return true;
}

}  // namespace wcue
