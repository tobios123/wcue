// wled_segment.cpp -- WCUE LED's segment and strip for the ported WLED effects
// (see wled_compat.h). The fade / blur / palette functions follow WLED's
// FX_fcn.cpp so the effects look the same.

#include <cmath>

#include "wled_compat.h"

namespace wled {

Segment *Segment::_current = nullptr;
CRGBPalette16 Segment::_currentPalette;
unsigned Segment::_vLength = 0, Segment::_vWidth = 0, Segment::_vHeight = 1;
uint8_t paletteBlend = 0;
Strip strip;
uint32_t localTime = 0;
bool gammaCorrectCol = false;  // WCUE LED: gamma at the output (node), not in the effects
uint8_t errorFlag = 0;

CHSV rgb2hsv(const CRGB c) {
  CHSV32 h;
  rgb2hsv(CRGBW(c), h);
  return CHSV(h);
}

// One generator for everything random in the effects (deterministic).
static uint32_t rndState = 0x9E3779B9u;
uint32_t hw_random() {
  rndState ^= rndState << 13;
  rndState ^= rndState >> 17;
  rndState ^= rndState << 5;
  return rndState;
}

Segment::Segment(unsigned length) { setLength(length); }
Segment::~Segment() { deallocateData(); }

void Segment::setSize(unsigned w, unsigned h) {
  if (h < 1) h = 1;
  if (w == _w && h == _h && pixels.size() == (size_t)w * h) return;
  _w = w, _h = h;
  pixels.assign((size_t)w * h, 0);
  stop = (uint16_t)w;
  stopY = (uint16_t)h;
  resetState();
}

void Segment::setPixelColorXY(int x, int y, uint32_t c) const {
  if ((unsigned)x >= _w || (unsigned)y >= _h) return;
  if (reverse) x = (int)_w - 1 - x;
  pixels[(size_t)y * _w + x] = c;
}

uint32_t Segment::getPixelColorXY(int x, int y) const {
  if ((unsigned)x >= _w || (unsigned)y >= _h) return 0;
  if (reverse) x = (int)_w - 1 - x;
  return pixels[(size_t)y * _w + x];
}

void Segment::setPixelColorXY(float x, float y, uint32_t col, bool aa) const {
  if (x < 0.0f || x > 1.0f || y < 0.0f || y > 1.0f) return;
  float fX = x * (_w - 1), fY = y * (_h - 1);
  if (!aa) {
    setPixelColorXY(int(std::lround(fX)), int(std::lround(fY)), col);
    return;
  }
  int xL = (int)std::lround(fX - 0.49f), xR = (int)std::lround(fX + 0.49f);
  int yT = (int)std::lround(fY - 0.49f), yB = (int)std::lround(fY + 0.49f);
  float dL = (fX - xL) * (fX - xL), dR = (xR - fX) * (xR - fX), dT = (fY - yT) * (fY - yT), dB = (yB - fY) * (yB - fY);
  setPixelColorXY(xL, yT, color_blend(col, getPixelColorXY(xL, yT), uint8_t(std::sqrt(dL * dT) * 255.0f)));
  if (xR != xL) setPixelColorXY(xR, yT, color_blend(col, getPixelColorXY(xR, yT), uint8_t(std::sqrt(dR * dT) * 255.0f)));
  if (yB != yT) setPixelColorXY(xL, yB, color_blend(col, getPixelColorXY(xL, yB), uint8_t(std::sqrt(dL * dB) * 255.0f)));
  if (xR != xL && yB != yT)
    setPixelColorXY(xR, yB, color_blend(col, getPixelColorXY(xR, yB), uint8_t(std::sqrt(dR * dB) * 255.0f)));
}

void Segment::resetState() {
  call = step = 0;
  aux0 = aux1 = 0;
  next_time = 0;
  deallocateData();
  std::fill(pixels.begin(), pixels.end(), 0);
}

bool Segment::allocateData(size_t len) {
  if (len == 0 || len > MAX_SEGMENT_DATA) return false;
  if (data && _dataLen >= len) {
    if (call == 0) std::memset(data, 0, len);
    return true;
  }
  deallocateData();
  data = (uint8_t *)std::calloc(len, 1);
  if (!data) return false;
  _dataLen = len;
  return true;
}

void Segment::deallocateData() {
  std::free(data);
  data = nullptr;
  _dataLen = 0;
}

void Segment::makeCurrent(const CRGBPalette16 &pal) const {
  _current = const_cast<Segment *>(this);
  _currentPalette = pal;
  _vLength = (unsigned)pixels.size();
  _vWidth = _w;
  _vHeight = _h;
  strip.isMatrix = _h > 1;
}

void Segment::setPixelColor(int n, uint32_t c) const {
  n &= 0xFFFF;  // the virtual strip bits (2D expansion) don't apply on a line
  if (n < 0 || n >= (int)pixels.size()) return;
  if (reverse) n = (int)pixels.size() - 1 - n;
  pixels[n] = c;
}

uint32_t Segment::getPixelColor(int i) const {
  i &= 0xFFFF;
  if (i < 0 || i >= (int)pixels.size()) return 0;
  if (reverse) i = (int)pixels.size() - 1 - i;
  return pixels[i];
}

void Segment::setPixelColor(float i, uint32_t col, bool aa) const {
  if (!isActive()) return;
  i -= int(i);
  if (i < 0.0f || i > 1.0f) return;
  float fC = i * (virtualLength() - 1);
  if (aa) {
    unsigned iL = (unsigned)std::lround(fC - 0.49f), iR = (unsigned)std::lround(fC + 0.49f);
    float dL = (fC - iL) * (fC - iL), dR = (iR - fC) * (iR - fC);
    uint32_t cIL = getPixelColor(iL), cIR = getPixelColor(iR);
    if (iR != iL) {
      setPixelColor(int(iL), color_blend(col, cIL, uint8_t(dL * 255.0f)));
      setPixelColor(int(iR), color_blend(col, cIR, uint8_t(dR * 255.0f)));
    } else {
      setPixelColor(int(iL), col);
    }
  } else {
    setPixelColor(int(std::lround(fC)), col);
  }
}

void Segment::fill(uint32_t c) const { std::fill(pixels.begin(), pixels.end(), c); }

void Segment::fade_out(uint8_t rate) const {
  rate = (256 - rate) >> 1;
  const int mappedRate = 256 / (rate + 1);
  for (auto &color : pixels) {
    if (color == colors[1]) continue;
    for (int i = 0; i < 32; i += 8) {
      uint8_t c2 = (colors[1] >> i), c1 = (color >> i);
      int delta = (c2 - c1) * mappedRate / 256;
      if (delta == 0) delta += (c2 == c1) ? 0 : (c2 > c1) ? 1 : -1;
      color &= ~(0xFFu << i);
      color |= ((c1 + delta) & 0xFFu) << i;
    }
  }
}

void Segment::fadeToSecondaryBy(uint8_t fadeBy) const {
  if (!fadeBy) return;
  for (auto &c : pixels) c = color_blend(c, colors[1], fadeBy);
}

void Segment::fadeToBlackBy(uint8_t fadeBy) const {
  if (!fadeBy) return;
  for (auto &c : pixels) c = fast_color_scale(c, 255 - fadeBy);
}

void Segment::blur(uint8_t blur_amount, bool smear) const {
  if (!blur_amount || pixels.empty()) return;
  uint8_t keep = smear ? 255 : 255 - blur_amount, seep = blur_amount >> 1;
  uint32_t cur = pixels[0], carryover = fast_color_scale(cur, seep);
  pixels[0] = fast_color_scale(cur, keep);
  for (size_t i = 1; i < pixels.size(); i++) {
    cur = pixels[i];
    uint32_t part = fast_color_scale(cur, seep);
    cur = color_add(fast_color_scale(cur, keep), carryover);
    pixels[i - 1] = color_add(pixels[i - 1], part);
    pixels[i] = cur;
    carryover = part;
  }
}

uint32_t Segment::color_wheel(uint8_t pos) const {
  if (palette) return color_from_palette(pos, false, true, 0);
  CRGBW rgb;
  rgb = CHSV32(static_cast<uint16_t>(pos << 8), 255, 255);
  rgb.w = W(getCurrentColor(0));
  return rgb.color32;
}

uint32_t Segment::color_from_palette(uint16_t i, bool mapping, bool moving, uint8_t mcol, uint8_t pbri) const {
  uint32_t color = getCurrentColor(mcol);
  if (palette == 0 && mcol < NUM_COLORS) return color_fade(color, pbri, true);
  unsigned paletteIndex = i;
  if (mapping && vLength()) paletteIndex = min((i * 255u) / vLength(), 255u);
  TBlendType blend = NOBLEND;
  switch (paletteBlend) {
    case 0: blend = moving ? LINEARBLEND : LINEARBLEND_NOWRAP; break;
    case 1: blend = LINEARBLEND; break;
    case 2: blend = LINEARBLEND_NOWRAP; break;
  }
  CRGBW palcol = ColorFromPalette(_currentPalette, paletteIndex, pbri, blend);
  palcol.w = W(color);
  return palcol.color32;
}

// HSV <-> RGB as WLED's colors.cpp (spectrum conversion)
void rgb2hsv(const CRGBW &rgb, CHSV32 &hsv) {
  int32_t r = rgb.r, g = rgb.g, b = rgb.b;
  int32_t maxv = std::max(r, std::max(g, b)), minv = std::min(r, std::min(g, b)), delta = maxv - minv;
  hsv.v = (uint8_t)maxv;
  if (delta == 0) {
    hsv.h = 0;
    hsv.s = 0;
    return;
  }
  hsv.s = (uint8_t)((delta * 255) / maxv);
  int32_t h;
  if (maxv == r) h = (10923 * (g - b)) / delta;
  else if (maxv == g) h = 21845 + (10923 * (b - r)) / delta;
  else h = 43690 + (10923 * (r - g)) / delta;
  hsv.h = (uint16_t)(h & 0xFFFF);
}

void hsv2rgb_spectrum(const CHSV32 &hsv, CRGBW &rgb) {
  float h = hsv.h / 65536.f * 6.f, s = hsv.s / 255.f, v = hsv.v / 255.f;
  int i = (int)h % 6;
  float f = h - std::floor(h), p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f));
  float r, g, b;
  switch (i) {
    case 0: r = v, g = t, b = p; break;
    case 1: r = q, g = v, b = p; break;
    case 2: r = p, g = v, b = t; break;
    case 3: r = p, g = q, b = v; break;
    case 4: r = t, g = p, b = v; break;
    default: r = v, g = p, b = q; break;
  }
  rgb.r = (uint8_t)(r * 255.f + .5f);
  rgb.g = (uint8_t)(g * 255.f + .5f);
  rgb.b = (uint8_t)(b * 255.f + .5f);
}

// The box's audio (R74): set by wcue::setAudio, used while it is fresh.
static um_data_t realAudio;
static float rVolumeSmth = 0, rMajorPeak = 1, rMagnitude = 0, rFftBin[16] = {};
static int16_t rVolumeRaw = 0;
static uint8_t rSamplePeak = 0, rFft[16] = {}, rMaxVol = 31, rBinNum = 8;
static void *rPtrs[9] = {&rVolumeSmth, &rVolumeRaw, rFft, &rSamplePeak, &rMajorPeak, &rMagnitude, &rMaxVol, &rBinNum, rFftBin};
static uint32_t rAt = 0;
static bool rSet = false;

um_data_t *audioData() {
  if (rSet && strip.now - rAt < 1000) {
    realAudio.u_size = 9;
    realAudio.u_data = rPtrs;
    return &realAudio;
  }
  return simulateSound(Segment::_current ? Segment::_current->soundSim : 0);
}

void setAudioData(float volume, int16_t raw, const uint8_t bands[16], bool peak, float majorPeak, float magnitude) {
  rVolumeSmth = volume;
  rVolumeRaw = raw;
  std::memcpy(rFft, bands, 16);
  rSamplePeak = peak;
  rMajorPeak = majorPeak;
  rMagnitude = magnitude;
  rAt = strip.now;
  rSet = true;
}

}  // namespace wled
