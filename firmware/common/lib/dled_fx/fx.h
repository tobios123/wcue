// fx.h -- the FX set of DLED2_REQUIREMENTS.md 4.13: intensity, colour,
// position and beam FX, each with size / speed / phase spread over the
// selection, and the EFFECTS (WLED-style effects, R66-R67) that run on the
// selection's heads / cells as pixels. Pure functions of time: the same
// inputs give the same picture on the box and on a node.

#pragma once

#include <stdint.h>

#include <string>
#include <vector>

#include "palette.h"

namespace dled {

// The names the protocol uses (`fx` command, `fx` field of a cue).
extern const char *const kIntensityFx[];  // null-terminated lists
extern const char *const kColourFx[];
extern const char *const kPositionFx[];
extern const char *const kBeamFx[];
bool knownFx(const std::string &kind, const std::string &fx);

// Speed 0-65535 to cycles per second (0.05 .. 4 Hz, exponential).
float fxHz(uint16_t speed);

// The FX state shared by one element (a fixture or a cell) of the selection.
struct FxAt {
  float cyc;      // cycles since the FX started, with this element's phase
  int i, n;       // element index and count (phase spread)
  uint32_t seed;  // per FX, so two FX don't flicker alike
};

// Intensity FX: a multiplier 0..1 for the level (size 0 = no change).
float intensityFx(const std::string &fx, const FxAt &a, float size);

// Position FX: the offset in -1..1 (times size) for pan (dx) and tilt (dy).
void positionFx(const std::string &fx, const FxAt &a, float size, bool smooth, float &dx, float &dy);

// Colour FX: the colour for [a], from [base] (the colour underneath) and the
// FX colours ([cols]: palette samples or the slots C1-C3).
bool colourFxOwnColours(const std::string &fx);

// [fade] 0..1: steps / fade FX crossfade into the next colour over that end
// part of each step (0: a hard step).
Colour colourFx(const std::string &fx, const FxAt &a, float size, const Colour &base, const std::vector<Colour> &cols,
                Palettes &pal, int palId, uint32_t now, float fade = 0);

// Beam FX: the level 0..1 of the attribute, or for the steps FX the index of
// the slot to show ([steps] slots).
float beamFx(const std::string &fx, const FxAt &a, float size, float base, int steps, int &stepOut, float *stepFrac = nullptr);

// EFFECTS (R66, R67): WLED's ported effects, effect_runner.h.

}  // namespace dled
