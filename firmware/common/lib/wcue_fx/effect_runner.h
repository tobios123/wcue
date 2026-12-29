// effect_runner.h -- runs one of WLED's ported effects (wled_effects.cpp) on
// N pixels, frame after frame, with WCUE LED's palettes and colours (R66, R67).
// One runner per place an effect runs: a look layer on the box (the heads
// and cells of a selection), a segment on a node. It keeps the effect's
// state (WLED's SEGENV) between frames and starts over when the effect or
// the pixel count changes.

#pragma once

#include <stdint.h>

#include <memory>
#include <string>
#include <vector>

#include "palette.h"

namespace wled {
class Segment;
}

namespace wcue {

// An effect's protocol id: WLED's name in lower case, other characters as
// '_' ("Chase Rainbow" -> "chase_rainbow", "Fire 2012" -> "fire_2012").
std::string effectId(const char *wledName);

// The ported effects: count, id and WLED's metadata string by index.
int effectCount();
const char *effectIdAt(int i);
const char *effectDataAt(int i);
int effectIndex(const std::string &id);  // -1: not there
// WLED's labels: works on a line (1D), needs a matrix (2D), uses sound.
bool effectIs1D(int i);
bool effectIs2D(int i);
bool effectUsesPalette(int i);  // false: colour 1 only (Solid ...)
bool effectIsSound(int i);

// The box's sound for the sound effects (R74): volume 0-255 (smoothed),
// 16 bands 0-255, a beat; [now] box clock. Without it (or when it is more
// than a second old) the effects get WLED's simulated sound.
void setAudio(float volume, const uint8_t bands[16], bool beat, float majorPeakHz, uint32_t now);

struct EffectLook {
  std::string fx;               // effect id
  uint8_t sx = 128, ix = 128;   // speed, intensity
  uint8_t c1 = 128, c2 = 128, c3 = 16;
  bool o1 = false, o2 = false, o3 = false;
  int pal = 0;                  // WCUE LED / WLED palette id
  Colour cols[3];               // C1-C3 (W carried, A / UV ignored by the effects)
  std::string text;             // Scrolling Text (R116); "" = date and time
  // R110: a 2D effect over the show layout. The effect is drawn on a canvas
  // of cw x ch pixels (the same on the box and every node); this look shows
  // the part at ox, oy of ow x oh canvas pixels. cw 0: its own size.
  int cw = 0, ch = 0, ox = 0, oy = 0, ow = 0, oh = 0;
};

class EffectRunner {
 public:
  EffectRunner();
  ~EffectRunner();
  EffectRunner(EffectRunner &&) noexcept;
  EffectRunner &operator=(EffectRunner &&) noexcept;

  // Renders [out.size()] pixels of [look] for time [ms] (since the effect
  // started; box and node use the same start, R64). False when the effect
  // isn't known (out is left as it was).
  // [width] > 0: a 2D picture, [width] x out.size() / [width], row by row.
  bool render(const EffectLook &look, uint32_t ms, Palettes &pal, uint32_t clock, std::vector<Colour> &out,
              int width = 0);
  // The same for [n] pixels, WLED's own 0xWWRRGGBB: the effect's buffer of
  // [len] pixels (len >= n; pixel i is at i * len / n), valid until the next
  // call; nullptr when the effect isn't known. For the node (4 bytes a pixel).
  const uint32_t *render8(const EffectLook &look, uint32_t ms, Palettes &pal, uint32_t clock, size_t n, int width,
                          size_t &len);

 private:
  std::unique_ptr<wled::Segment> seg_;
  int fx_ = -1;
  uint32_t lastMs_ = 0;
};

}  // namespace wcue
