// wled_compat.h -- the part of WLED that its effects run on: a segment with
// its pixel buffer, colours, palette, sliders and state; the strip clock;
// WLED's colour types and macros; and the Arduino names the effects use.
// WCUE LED's own small version, so WLED's 1D effects (wled_effects.cpp) port
// almost unchanged. The colour types and macros below are copied from
// WLED's wled00/colors.h and FX.h (EUPL-1.2 or later; FastLED-derived parts
// MIT); the segment and strip are WCUE LED's (GPL-3.0).

#pragma once

#include <stdint.h>

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#include <type_traits>
#include <vector>

// A stack array whose size is known at run time: GCC's variable-length
// array; MSVC (the box built into the WCUE LED app on Windows) has none, so
// _alloca there (stack too, freed when the function returns).
#ifdef _MSC_VER
#include <malloc.h>
#define WCUE_STACK_ARRAY(type, name, n) type *name = (type *)_alloca(sizeof(type) * (size_t)(n))
#else
#define WCUE_STACK_ARRAY(type, name, n) type name[n]
#endif

#include "fastled_slim.h"

namespace wled {

typedef uint8_t byte;
typedef unsigned int uint;
extern bool gammaCorrectCol;
extern uint8_t errorFlag;
#define ERR_NONE 0
#define ERR_NORAM 8
#define ERR_NOT_IMPL 9

// --- Arduino names ------------------------------------------------------------

#ifndef PI
#define PI 3.1415926535897932384626433832795
#endif
#ifndef HALF_PI
#define HALF_PI 1.5707963267948966192313216916398
#endif
#ifndef TWO_PI
#define TWO_PI 6.283185307179586476925286766559
#endif
#ifndef DEG_TO_RAD
#define DEG_TO_RAD 0.017453292519943295769236907684886
#endif
#ifndef RAD_TO_DEG
#define RAD_TO_DEG 57.295779513082320876798154814105
#endif
#ifndef M_TWOPI
#define M_TWOPI 6.283185307179586476925286766559
#endif
#define MIN(a, b) ((a) < (b) ? (a) : (b))
#define MAX(a, b) ((a) > (b) ? (a) : (b))
#define F(x) x
#define IRAM_ATTR
#define WLED_O2_ATTR
uint32_t sqrt32_bw(uint32_t x);
#define PSTR(x) x
#define FPSTR(x) x
#define DEBUG_PRINT(x)
#define DEBUG_PRINTLN(x)
#define DEBUG_PRINTF(...)
#define DEBUG_PRINTF_P(...)
#define DEBUGFX_PRINTF_P(...)
#define DEBUGFX_PRINTLN(x)

template <class A, class B> inline typename std::common_type<A, B>::type min(A a, B b) { return a < b ? a : b; }
template <class A, class B> inline typename std::common_type<A, B>::type max(A a, B b) { return a > b ? a : b; }
template <class T, class L, class H> inline T constrain(T x, L lo, H hi) { return x < lo ? lo : x > hi ? hi : x; }
inline long map(long x, long in_min, long in_max, long out_min, long out_max) {
  if (in_max == in_min) return out_min;
  return (x - in_min) * (out_max - out_min) / (in_max - in_min) + out_min;
}
using std::abs;
inline float sq(float x) { return x * x; }

// --- WLED's colour macros and types (wled00/colors.h, FX.h) -----------------

#define RGBW32(r, g, b, w) (uint32_t((byte(w) << 24) | (byte(r) << 16) | (byte(g) << 8) | (byte(b))))
#define R(c) (byte((c) >> 16))
#define G(c) (byte((c) >> 8))
#define B(c) (byte(c))
#define W(c) (byte((c) >> 24))

#define RED (uint32_t)0xFF0000
#define GREEN (uint32_t)0x00FF00
#define BLUE (uint32_t)0x0000FF
#define WHITE (uint32_t)0xFFFFFF
#define BLACK (uint32_t)0x000000
#define YELLOW (uint32_t)0xFFFF00
#define CYAN (uint32_t)0x00FFFF
#define MAGENTA (uint32_t)0xFF00FF
#define PURPLE (uint32_t)0x400080
#define ORANGE (uint32_t)0xFF3000
#define PINK (uint32_t)0xFF1493
#define GREY (uint32_t)0x808080
#define GRAY GREY
#define DARKGREY (uint32_t)0x333333
#define DARKGRAY DARKGREY
#define ULTRAWHITE (uint32_t)0xFFFFFFFF
#define DARKSLATEGRAY (uint32_t)0x2F4F4F
#define DARKSLATEGREY DARKSLATEGRAY

#define DEFAULT_BRIGHTNESS (uint8_t)127
#define DEFAULT_MODE (uint8_t)0
#define DEFAULT_SPEED (uint8_t)128
#define DEFAULT_INTENSITY (uint8_t)128
#define DEFAULT_COLOR (uint32_t)0xFFA000
#define DEFAULT_C1 (uint8_t)128
#define DEFAULT_C2 (uint8_t)128
#define DEFAULT_C3 (uint8_t)16
#define NUM_COLORS 3
#define WLED_FPS 40
#define FRAMETIME_FIXED (1000 / WLED_FPS)
#define FRAMETIME strip.getFrameTime()
#define MIN_FRAME_DELAY 2
#define MIN_SHOW_DELAY 2
#define MAX_SEGMENT_DATA 32768
#define MAX_NUM_SEGMENTS 32
#define FAIR_DATA_PER_SEG (MAX_SEGMENT_DATA / MAX_NUM_SEGMENTS)
#define SPEED_FORMULA_L (5U + (50U * (255U - SEGMENT.speed)) / SEGLEN)
#define bitRead(value, bit) (((value) >> (bit)) & 0x01)
#define bitSet(value, bit) ((value) |= (1UL << (bit)))
#define bitClear(value, bit) ((value) &= ~(1UL << (bit)))
#define bitWrite(value, bit, bitvalue) ((bitvalue) ? bitSet(value, bit) : bitClear(value, bit))
#define IBN 5100
#define PALETTE_SOLID_WRAP (paletteBlend == 1 || paletteBlend == 3)
#define PALETTE_MOVING_WRAP !(paletteBlend == 2 || (paletteBlend == 0 && SEGMENT.speed == 0))
#define indexToVStrip(index, stripNr) ((index) | (int((stripNr) + 1) << 16))
#define MAX_FREQUENCY 11025
#define MAX_FREQ_LOG10 4.04238f
#define FX_FALLBACK_STATIC \
  {                        \
    mode_static();         \
    return;                \
  }

struct CHSV32;
struct CRGBW;
void rgb2hsv(const CRGBW &rgb, CHSV32 &hsv);
CHSV rgb2hsv(const CRGB c);
void hsv2rgb_spectrum(const CHSV32 &hsv, CRGBW &rgb);

uint32_t color_blend(uint32_t c1, uint32_t c2, uint8_t blend);
inline uint32_t color_blend16(uint32_t c1, uint32_t c2, uint16_t b) { return color_blend(c1, c2, b >> 8); }
uint32_t color_add(uint32_t, uint32_t, bool preserveCR = false);
uint32_t color_fade(uint32_t c1, uint8_t amount, bool video = false);
uint32_t ColorFromPalette(const CRGBPalette16 &pal, unsigned index, uint8_t brightness = (uint8_t)255U,
                          TBlendType blendType = LINEARBLEND);

static inline uint32_t fast_color_scale(const uint32_t c, const uint8_t scale) {
  uint32_t rb = (((c & 0x00FF00FF) * scale) >> 8) & 0x00FF00FF;
  uint32_t wg = (((c >> 8) & 0x00FF00FF) * scale) & ~0x00FF00FF;
  return rb | wg;
}

struct CHSV32 {
  union {
    struct {
      uint16_t h;
      uint8_t s;
      uint8_t v;
    };
    uint32_t hsv32;
  };
  inline CHSV32() = default;
  inline CHSV32(uint16_t ih, uint8_t is, uint8_t iv) : h(ih), s(is), v(iv) {}
  inline CHSV32(uint8_t ih, uint8_t is, uint8_t iv) : h((uint16_t)ih << 8), s(is), v(iv) {}
  inline CHSV32(const CHSV &chsv) : h((uint16_t)chsv.h << 8), s(chsv.s), v(chsv.v) {}
  inline operator CHSV() const { return CHSV((uint8_t)(h >> 8), s, v); }
  inline CHSV32(const CRGBW &rgb);
  inline CHSV32 &operator=(const CRGBW &rgb);
};

struct CRGBW {
  union {
    uint32_t color32;
    struct {
      uint8_t b;
      uint8_t g;
      uint8_t r;
      uint8_t w;
    };
    uint8_t raw[4];
  };
  inline CRGBW() = default;
  constexpr CRGBW(uint32_t color) : color32(color) {}
  constexpr CRGBW(uint8_t red, uint8_t green, uint8_t blue, uint8_t white = 0) : b(blue), g(green), r(red), w(white) {}
  constexpr CRGBW(CRGB rgb) : b(rgb.b), g(rgb.g), r(rgb.r), w(0) {}
  inline CRGBW(CHSV32 hsv) { hsv2rgb_rainbow(hsv.h, hsv.s, hsv.v, raw, true); }
  inline CRGBW(CHSV hsv) { hsv2rgb_rainbow(hsv.h << 8, hsv.s, hsv.v, raw, true); }
  inline const uint8_t &operator[](uint8_t x) const { return raw[x]; }
  inline CRGBW &operator=(uint32_t color) {
    color32 = color;
    return *this;
  }
  inline CRGBW &operator=(CHSV32 hsv) {
    hsv2rgb_rainbow(hsv.h, hsv.s, hsv.v, raw, true);
    return *this;
  }
  inline CRGBW &operator=(CHSV hsv) {
    hsv2rgb_rainbow(hsv.h << 8, hsv.s, hsv.v, raw, true);
    return *this;
  }
  inline CRGBW &operator=(const CRGB &rgb) {
    b = rgb.b, g = rgb.g, r = rgb.r, w = 0;
    return *this;
  }
  inline operator uint32_t() const { return color32; }
  inline void adjust_hue(int hueshift) {
    CHSV32 hsv = *this;
    hsv.h += hueshift << 8;
    hsv2rgb_spectrum(hsv, *this);
  }
  uint8_t getAverageLight() const { return (r + g + b + w) >> 2; }
  uint8_t getRGBaverage() const { return ((r + g + b) * 21846) >> 16; }
};
inline CHSV32::CHSV32(const CRGBW &rgb) { rgb2hsv(rgb, *this); }
inline CHSV32 &CHSV32::operator=(const CRGBW &rgb) {
  rgb2hsv(rgb, *this);
  return *this;
}
inline CRGBW hsv2rgb(const CHSV32 &hsv) { return CRGBW(hsv); }
inline void hsv2rgb(const CHSV32 &hsv, CRGBW &rgb) { rgb = CRGBW(hsv); }
inline void hsv2rgb(const CHSV32 &hsv, uint32_t &rgb) { rgb = CRGBW(hsv).color32; }
inline uint32_t gamma32(uint32_t c) { return c; }  // WCUE LED: gamma is applied at the output, not here
inline uint8_t gamma8(uint8_t c) { return c; }
inline uint32_t gamma32inv(uint32_t c) { return c; }
inline uint8_t gamma8inv(uint8_t c) { return c; }

// --- maths (wled_util.cpp, ported from WLED's util.cpp / wled_math.cpp) -----

uint16_t beat88(uint16_t beats_per_minute_88, uint32_t timebase = 0);
uint16_t beat16(uint16_t beats_per_minute, uint32_t timebase = 0);
uint8_t beat8(uint16_t beats_per_minute, uint32_t timebase = 0);
uint16_t beatsin88_t(uint16_t beats_per_minute_88, uint16_t lowest = 0, uint16_t highest = 65535, uint32_t timebase = 0,
                     uint16_t phase_offset = 0);
uint16_t beatsin16_t(uint16_t beats_per_minute, uint16_t lowest = 0, uint16_t highest = 65535, uint32_t timebase = 0,
                     uint16_t phase_offset = 0);
uint8_t beatsin8_t(uint16_t beats_per_minute, uint8_t lowest = 0, uint8_t highest = 255, uint32_t timebase = 0,
                   uint8_t phase_offset = 0);
uint8_t get_random_wheel_index(uint8_t pos);
float mapf(float x, float in_min, float in_max, float out_min, float out_max);
uint32_t hashInt(uint32_t s);
int32_t perlin1D_raw(uint32_t x, bool is16bit = false);
int32_t perlin2D_raw(uint32_t x, uint32_t y, bool is16bit = false);
int32_t perlin3D_raw(uint32_t x, uint32_t y, uint32_t z, bool is16bit = false);
uint16_t perlin16(uint32_t x);
uint16_t perlin16(uint32_t x, uint32_t y);
uint16_t perlin16(uint32_t x, uint32_t y, uint32_t z);
uint8_t perlin8(uint16_t x);
uint8_t perlin8(uint16_t x, uint16_t y);
uint8_t perlin8(uint16_t x, uint16_t y, uint16_t z);
#define inoise8 perlin8
#define inoise16 perlin16
int16_t sin16_t(uint16_t theta);
int16_t cos16_t(uint16_t theta);
uint8_t sin8_t(uint8_t theta);
uint8_t cos8_t(uint8_t theta);
#define sin_t sin_approx  // as WLED (fcn_declare.h)
#define cos_t cos_approx
#define tan_t tan_approx
float sin_approx(float theta);
float cos_approx(float theta);
float tan_approx(float x);
float atan2_t(float y, float x);
float acos_t(float x);
float asin_t(float x);
float atan_t(float x);
float floor_t(float x);
float fmod_t(float num, float denom);

// Random numbers: one deterministic generator per render (box and node see
// the same sequence for the same seed).
uint32_t hw_random();
uint32_t hw_random(uint32_t upperlimit);
int32_t hw_random(int32_t lowerlimit, int32_t upperlimit);
inline uint16_t hw_random16() { return (uint16_t)hw_random(); }
inline uint16_t hw_random16(uint32_t upperlimit) { return (hw_random16() * upperlimit) >> 16; }
inline int16_t hw_random16(int32_t lowerlimit, int32_t upperlimit) {
  return lowerlimit + hw_random16((uint32_t)(upperlimit - lowerlimit));
}
inline uint8_t hw_random8() { return (uint8_t)hw_random(); }
inline uint8_t hw_random8(uint32_t upperlimit) { return (hw_random8() * upperlimit) >> 8; }
inline uint8_t hw_random8(uint32_t lowerlimit, uint32_t upperlimit) {
  return lowerlimit + hw_random8(upperlimit - lowerlimit);
}
#define random hw_random
#define random8 hw_random8
#define random16 hw_random16

class PRNG {
  uint16_t seed;

 public:
  PRNG(uint16_t s = 0x1234) : seed(s) {}
  void setSeed(uint16_t s) { seed = s; }
  uint16_t getSeed() const { return seed; }
  uint16_t random16() {
    seed = seed * 3001 + 31683;
    seed ^= seed >> 7;
    return seed;
  }
  uint16_t random16(uint16_t lim) { return ((uint32_t)random16() * lim) >> 16; }
  int16_t random16(int16_t min, int16_t max) { return min + random16(uint16_t(max - min)); }
  uint8_t random8() { return random16() >> 8; }
  uint8_t random8(uint8_t lim) { return ((uint32_t)random8() * lim) >> 8; }
  uint8_t random8(uint8_t min, uint8_t max) { return min + random8(uint8_t(max - min)); }
};

// --- the segment ------------------------------------------------------------------

extern uint8_t paletteBlend;

class Segment {
 public:
  // what the look sets
  uint8_t speed = DEFAULT_SPEED, intensity = DEFAULT_INTENSITY, palette = 0;
  uint8_t custom1 = DEFAULT_C1, custom2 = DEFAULT_C2, custom3 = DEFAULT_C3;
  bool check1 = false, check2 = false, check3 = false;
  const char *name = nullptr;  // Scrolling Text's text (the look's)
  uint32_t colors[NUM_COLORS] = {DEFAULT_COLOR, BLACK, BLACK};
  uint8_t mode = 0, opacity = 255, cct = 127;
  bool reverse = false, mirror = false, freeze = false;
  // the effect's own state, kept between frames
  uint32_t call = 0, step = 0;
  uint16_t aux0 = 0, aux1 = 0;
  uint8_t *data = nullptr;
  uint16_t start = 0, stop = 0, startY = 0, stopY = 1, offset = 0;
  uint8_t grouping = 1, spacing = 0;
  uint32_t next_time = 0;
  bool reset = true;

  explicit Segment(unsigned length = 0);
  ~Segment();
  Segment(const Segment &) = delete;
  Segment &operator=(const Segment &) = delete;

  void setLength(unsigned length) { setSize(length, 1); }
  // a 2D segment: width x height, row by row
  void setSize(unsigned w, unsigned h);
  // a new effect: the state starts over
  void resetState();

  bool allocateData(size_t len);
  void deallocateData();
  inline uint16_t dataSize() const { return (uint16_t)_dataLen; }

  inline bool isActive() const { return !pixels.empty(); }
  inline bool is2D() const { return _h > 1; }
  inline bool hasRGB() const { return true; }
  inline bool hasWhite() const { return true; }
  inline bool isCCT() const { return false; }
  inline bool getOption(uint8_t) const { return false; }
  inline uint16_t width() const { return (uint16_t)_w; }
  inline uint16_t height() const { return (uint16_t)_h; }
  inline uint16_t length() const { return (uint16_t)pixels.size(); }
  inline uint16_t virtualLength() const { return (uint16_t)pixels.size(); }
  inline unsigned virtualWidth() const { return _w; }
  inline unsigned virtualHeight() const { return _h; }
  inline unsigned nrOfVStrips() const { return 1; }
  inline unsigned rawLength() const { return (unsigned)pixels.size(); }
  inline uint16_t groupLength() const { return grouping + spacing; }
  inline uint8_t currentBri() const { return opacity; }
  inline uint8_t currentCCT() const { return cct; }
  inline bool isInTransition() const { return false; }
  inline uint16_t progress() const { return 0xFFFF; }

  static unsigned vLength() { return _vLength; }
  static unsigned vWidth() { return _vWidth; }
  static unsigned vHeight() { return _vHeight; }
  static uint32_t getCurrentColor(unsigned i) { return _current->colors[i < NUM_COLORS ? i : 0]; }
  static const CRGBPalette16 &getCurrentPalette() { return _currentPalette; }

  void setPixelColor(int n, uint32_t c) const;
  inline void setPixelColor(unsigned n, uint32_t c) const { setPixelColor(int(n), c); }
  inline void setPixelColor(int n, int r, int g, int b, int w = 0) const { setPixelColor(n, RGBW32(r, g, b, w)); }
  inline void setPixelColor(int n, CRGB c) const { setPixelColor(n, RGBW32(c.r, c.g, c.b, 0)); }
  inline void setPixelColor(unsigned n, CRGB c) const { setPixelColor(int(n), RGBW32(c.r, c.g, c.b, 0)); }
  void setPixelColor(float i, uint32_t c, bool aa = true) const;
  inline void setPixelColor(float i, uint8_t r, uint8_t g, uint8_t b, uint8_t w = 0, bool aa = true) const {
    setPixelColor(i, RGBW32(r, g, b, w), aa);
  }
  inline void setPixelColor(float i, CRGB c, bool aa = true) const { setPixelColor(i, RGBW32(c.r, c.g, c.b, 0), aa); }
  uint32_t getPixelColor(int i) const;
  inline uint32_t getPixelColorRaw(unsigned i) const { return i < pixels.size() ? pixels[i] : 0; }
  inline void setPixelColorRaw(unsigned i, uint32_t c) const {
    if (i < pixels.size()) pixels[i] = c;
  }
  void fill(uint32_t c) const;
  inline void clear() const { fill(BLACK); }
  inline void fill_solid(CRGB c) const { fill(RGBW32(c.r, c.g, c.b, 0)); }
  void fade_out(uint8_t r) const;
  void fadeToSecondaryBy(uint8_t fadeBy) const;
  void fadeToBlackBy(uint8_t fadeBy) const;
  void blur(uint8_t, bool smear = false) const;
  inline void blendPixelColor(int n, uint32_t color, uint8_t blend) const {
    setPixelColor(n, color_blend(getPixelColor(n), color, blend));
  }
  inline void blendPixelColor(int n, CRGB c, uint8_t blend) const { blendPixelColor(n, RGBW32(c.r, c.g, c.b, 0), blend); }
  inline void addPixelColor(int n, uint32_t color, bool preserveCR = true) const {
    setPixelColor(n, color_add(getPixelColor(n), color, preserveCR));
  }
  inline void addPixelColor(int n, byte r, byte g, byte b, byte w = 0, bool preserveCR = true) const {
    addPixelColor(n, RGBW32(r, g, b, w), preserveCR);
  }
  inline void addPixelColor(int n, CRGB c, bool preserveCR = true) const {
    addPixelColor(n, RGBW32(c.r, c.g, c.b, 0), preserveCR);
  }
  inline void fadePixelColor(uint16_t n, uint8_t fade) const { setPixelColor(n, color_fade(getPixelColor(n), fade, true)); }
  uint32_t color_from_palette(uint16_t i, bool mapping, bool moving, uint8_t mcol, uint8_t pbri = 255) const;
  uint32_t color_wheel(uint8_t pos) const;
  // 1D: the XY forms land on the line
  // 2D (a 1D segment is one row)
  inline uint32_t getPixelColorXYRaw(unsigned x, unsigned y) const { return getPixelColorRaw(x + y * _w); }
  inline void setPixelColorXYRaw(unsigned x, unsigned y, uint32_t c) const { setPixelColorRaw(x + y * _w, c); }
  inline bool isPixelXYClipped(int, int, uint8_t = 0) const { return false; }
  inline bool isPixelClipped(int, uint8_t = 0) const { return false; }
  void setPixelColorXY(int x, int y, uint32_t c) const;
  uint32_t getPixelColorXY(int x, int y) const;
  inline void setPixelColorXY(unsigned x, unsigned y, uint32_t c) const { setPixelColorXY(int(x), int(y), c); }
  inline void setPixelColorXY(int x, int y, CRGB c) const { setPixelColorXY(x, y, RGBW32(c.r, c.g, c.b, 0)); }
  inline void setPixelColorXY(unsigned x, unsigned y, CRGB c) const { setPixelColorXY(int(x), int(y), RGBW32(c.r, c.g, c.b, 0)); }
  inline void setPixelColorXY(int x, int y, byte r, byte g, byte b, byte w = 0) const { setPixelColorXY(x, y, RGBW32(r, g, b, w)); }
  void setPixelColorXY(float x, float y, uint32_t c, bool aa = true) const;
  inline void setPixelColorXY(float x, float y, CRGB c, bool aa = true) const { setPixelColorXY(x, y, RGBW32(c.r, c.g, c.b, 0), aa); }
  inline void setPixelColorXY(float x, float y, byte r, byte g, byte b, byte w = 0, bool aa = true) const {
    setPixelColorXY(x, y, RGBW32(r, g, b, w), aa);
  }
  inline void addPixelColorXY(int x, int y, uint32_t c, bool p = true) const { setPixelColorXY(x, y, color_add(getPixelColorXY(x, y), c, p)); }
  inline void addPixelColorXY(int x, int y, byte r, byte g, byte b, byte w = 0, bool p = true) const { addPixelColorXY(x, y, RGBW32(r, g, b, w), p); }
  inline void addPixelColorXY(int x, int y, CRGB c, bool p = true) const { addPixelColorXY(x, y, RGBW32(c.r, c.g, c.b, 0), p); }
  inline void blendPixelColorXY(uint16_t x, uint16_t y, uint32_t c, uint8_t b) const { setPixelColorXY(int(x), int(y), color_blend(getPixelColorXY(x, y), c, b)); }
  inline void blendPixelColorXY(uint16_t x, uint16_t y, CRGB c, uint8_t b) const { blendPixelColorXY(x, y, RGBW32(c.r, c.g, c.b, 0), b); }
  inline void fadePixelColorXY(uint16_t x, uint16_t y, uint8_t f) const { setPixelColorXY(int(x), int(y), color_fade(getPixelColorXY(x, y), f, true)); }
  void blur2D(uint8_t blur_x, uint8_t blur_y, bool smear = false) const;
  inline void blurCols(uint8_t a, bool smear = false) const { blur2D(0, a, smear); }
  inline void blurRows(uint8_t a, bool smear = false) const { blur2D(a, 0, smear); }
  void box_blur(unsigned radius, bool smear = false);
  void moveX(int delta, bool wrap = false) const;
  void moveY(int delta, bool wrap = false) const;
  void move(unsigned dir, unsigned delta, bool wrap = false) const;
  void drawCircle(uint16_t cx, uint16_t cy, uint8_t radius, uint32_t c, bool soft = false) const;
  void fillCircle(uint16_t cx, uint16_t cy, uint8_t radius, uint32_t c, bool soft = false) const;
  void drawLine(uint16_t x0, uint16_t y0, uint16_t x1, uint16_t y1, uint32_t c, bool soft = false) const;
  void wu_pixel(uint32_t x, uint32_t y, CRGB c) const;
  inline void drawCircle(uint16_t cx, uint16_t cy, uint8_t r, CRGB c, bool soft = false) const { drawCircle(cx, cy, r, RGBW32(c.r, c.g, c.b, 0), soft); }
  inline void fillCircle(uint16_t cx, uint16_t cy, uint8_t r, CRGB c, bool soft = false) const { fillCircle(cx, cy, r, RGBW32(c.r, c.g, c.b, 0), soft); }
  inline void drawLine(uint16_t x0, uint16_t y0, uint16_t x1, uint16_t y1, CRGB c, bool soft = false) const { drawLine(x0, y0, x1, y1, RGBW32(c.r, c.g, c.b, 0), soft); }
  uint8_t soundSim = 0;
  uint8_t map1D2D = 0;
  inline uint16_t maxMappingLength() const { return (uint16_t)pixels.size(); }
  inline uint32_t *getPixels() const { return pixels.data(); }

  // WCUE LED: makes this the segment the effect functions draw on
  void makeCurrent(const CRGBPalette16 &pal) const;
  const std::vector<uint32_t> &pixelData() const { return pixels; }

  static Segment *_current;
  static CRGBPalette16 _currentPalette;
  static unsigned _vLength, _vWidth, _vHeight;

 private:
  mutable std::vector<uint32_t> pixels;
  unsigned _w = 0, _h = 1;
  size_t _dataLen = 0;
};

#define SEGMENT (*Segment::_current)
#define SEGENV (*Segment::_current)
#define SEGCOLOR(x) Segment::getCurrentColor(x)
#define SEGPALETTE Segment::getCurrentPalette()
#define SEGLEN Segment::vLength()
#define SEG_W Segment::vWidth()
#define SEG_H Segment::vHeight()

// --- the strip: the clock ---------------------------------------------------------

struct Strip {
  uint32_t now = 0, timebase = 0;
  bool isMatrix = false;
  inline uint16_t getFrameTime() const { return FRAMETIME_FIXED; }
  inline uint8_t getMaxSegments() const { return MAX_NUM_SEGMENTS; }
  inline uint8_t getCurrSegmentId() const { return 0; }
  inline uint8_t getActiveSegmentsNum() const { return 1; }
  inline uint16_t getLengthTotal() const { return (uint16_t)Segment::vLength(); }
  inline uint8_t getBrightness() const { return 255; }
};
extern Strip strip;
inline uint32_t millis() { return strip.now; }
inline uint32_t micros() { return strip.now * 1000u; }
#define radians(deg) ((deg) * DEG_TO_RAD)
#define degrees(rad) ((rad) * RAD_TO_DEG)
// the clock for the 2D clock effect: the box's time of day when it knows it
extern uint32_t localTime;  // seconds
inline int hour(uint32_t t) { return (int)(t / 3600 % 24); }
inline int minute(uint32_t t) { return (int)(t / 60 % 60); }
inline int second(uint32_t t) { return (int)(t % 60); }
// the date (Scrolling Text's #DATE tokens): localTime counts from 1970
inline void civil(uint32_t t, int &y, int &m, int &d) {
  int z = (int)(t / 86400) + 719468, era = z / 146097, doe = z - era * 146097;
  int yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  int mp = (5 * doy + 2) / 153;
  d = doy - (153 * mp + 2) / 5 + 1;
  m = mp < 10 ? mp + 3 : mp - 9;
  y = yoe + era * 400 + (m <= 2);
}
inline int day(uint32_t t) { int y, m, d; civil(t, y, m, d); return d; }
inline int month(uint32_t t) { int y, m, d; civil(t, y, m, d); return m; }
inline int year(uint32_t t) { int y, m, d; civil(t, y, m, d); return y; }
inline int weekday(uint32_t t) { return (int)((t / 86400 + 4) % 7) + 1; }  // 1 = Sunday
inline const char *monthStr(int m) {
  static const char *n[] = {"", "January", "February", "March", "April", "May", "June", "July", "August",
                            "September", "October", "November", "December"};
  return n[m >= 1 && m <= 12 ? m : 0];
}
inline const char *monthShortStr(int m) {
  static const char *n[] = {"", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
  return n[m >= 1 && m <= 12 ? m : 0];
}
inline const char *dayStr(int d) {
  static const char *n[] = {"", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
  return n[d >= 1 && d <= 7 ? d : 0];
}
inline const char *dayShortStr(int d) {
  static const char *n[] = {"", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
  return n[d >= 1 && d <= 7 ? d : 0];
}
static constexpr bool useAMPM = false;
#define WLED_MAX_SEGNAME_LEN 64
uint32_t utf8_decode(const char *s, uint8_t *len);
size_t utf8_strlen(const char *s);

// --- audio (no mic yet: all zeros) --------------------------------------------------

typedef enum UM_Data_Types { UMT_BYTE = 0, UMT_UINT16, UMT_INT16, UMT_UINT32, UMT_INT32, UMT_FLOAT, UMT_DOUBLE,
  UMT_BYTE_ARR, UMT_UINT16_ARR, UMT_INT16_ARR, UMT_UINT32_ARR, UMT_INT32_ARR, UMT_FLOAT_ARR, UMT_DOUBLE_ARR } um_types_t;
struct um_data_t {
  uint8_t u_size = 0;
  um_types_t *u_type = nullptr;
  void **u_data = nullptr;
};
// The sound for the effects: the box's audio (wcue::setAudio) while it
// is fresh, else WLED's simulated sound (so they show something).
um_data_t *simulateSound(uint8_t simulationId);
um_data_t *audioData();
void setAudioData(float volume, int16_t raw, const uint8_t bands[16], bool peak, float majorPeak, float magnitude);
enum { UMS_BeatSin = 0, UMS_WeWillRockYou, UMS_10_13, UMS_14_3 };
#define USERMOD_ID_AUDIOREACTIVE 32
struct UsermodManager {  // only the audio: true while the box's audio is fresh
  static bool getUMData(um_data_t **d, int) {
    um_data_t *a = audioData();
    if (a->u_size != 9) return false;  // simulated
    *d = a;
    return true;
  }
};

// --- the registry -------------------------------------------------------------------

struct EffectEntry {
  void (*fn)();
  const char *data;  // WLED's metadata: "Name@sliders;colours;palette;flags;defaults"
};
extern const EffectEntry kWledEffects[];
extern const int kWledEffectCount;

}  // namespace wled
