// palette.h -- colours and WLED's palettes for the engine (DLED2_REQUIREMENTS.md
// R45, R48, R48b): sampling a palette at a position, the slot palettes 0-5
// made from C1 / C2 / C3, and the Random Cycle palette. Portable C++17.

#pragma once

#include <stdint.h>

#include <string>
#include <vector>

namespace dled {

// A colour as the engine mixes it: RGB plus the extra emitters a palette
// entry or colour pick may carry (R45), all 0..1.
struct Colour {
  float r = 0, g = 0, b = 0, w = 0, a = 0, uv = 0;
  static Colour rgb8(uint32_t hex) {
    Colour c;
    c.r = (hex >> 16 & 255) / 255.f;
    c.g = (hex >> 8 & 255) / 255.f;
    c.b = (hex & 255) / 255.f;
    return c;
  }
  static Colour hsv(float h, float s, float v);  // h in turns (0..1)
};

Colour lerp(const Colour &x, const Colour &y, float t);

// One own palette's stop (palettes/<n> in the show).
struct OwnStop {
  uint8_t pos;
  Colour c;
};

class Palettes {
 public:
  // The colour slots C1 / C2 / C3.
  Colour slot[3];
  // Own palettes by id (201 ...), from the show.
  std::vector<std::pair<int, std::vector<OwnStop>>> own;
  // Seconds between new random palettes (WLED: 1-255, default 5).
  int randomSecs = 5;

  // The colour of palette [id] at [pos] (0..1, wraps) at time [now] (ms).
  Colour at(int id, float pos, uint32_t now);

  // The sound palettes (190 Ratio, 191 Hue, 192 Spectrum) follow the audio:
  // set by setAudio (effect_runner.h) on the box and on every node.
  static float soundLevel, soundPeakHz;
  static uint8_t soundBands[16];

  // Ids and names of the built-in palettes (for tests and the box's list).
  static const char *name(int id);
  static bool exists(int id);

 private:
  void randomStep(uint32_t now);
  Colour rnd_[4], rndFrom_[4], rndTo_[4];
  uint32_t rndAt_ = 0, rndSeed_ = 12345;
  bool rndInit_ = false;
  uint32_t rand();
};

}  // namespace dled
