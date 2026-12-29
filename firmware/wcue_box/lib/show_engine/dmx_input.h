// dmx_input.h -- a lighting desk or a PC drives the box (R114): Art-Net or
// sACN packets of one universe come in, and a small channel map turns
// channels into playback faders, GO / FLASH / RELEASE, or BLACKOUT. The map
// is box setting `input` (not part of the show):
//   {"source":"artnet","universe":0,"map":[{"ch":1,"do":"fader","pb":1},
//    {"ch":2,"do":"go","pb":1},{"ch":3,"do":"flash","pb":2},{"ch":10,"do":"blackout"}]}
// Buttons fire when their channel goes above half (and reset below a
// quarter). XLR input needs a second RS-485 receiver (not on the boards yet).

#pragma once

#include <stdint.h>

#include <map>
#include <string>

#include "proto.h"
#include "show_engine.h"

namespace wcue {

class DmxInput {
 public:
  DmxInput(Protocol &p, Engine &e) : p_(p), e_(e) {}

  // A UDP packet on the Art-Net (6454) or sACN (5568) port. Returns true
  // when it was the input universe and was applied.
  bool packet(const uint8_t *d, size_t n, bool artnet, uint32_t now);
  // Applies 512 channels (for the tests, and a future XLR input).
  void apply(const uint8_t dmx[512], uint32_t now);

  uint32_t lastAt() const { return lastAt_; }

 private:
  Protocol &p_;
  Engine &e_;
  std::map<int, bool> held_;  // per channel: button down
  std::map<int, uint8_t> last_;
  uint32_t lastAt_ = 0;
};

// Art-Net ArtDmx / sACN data packet: the universe and the channels.
bool parseArtnet(const uint8_t *d, size_t n, int &universe, const uint8_t *&dmx, int &count);
bool parseSacn(const uint8_t *d, size_t n, int &universe, const uint8_t *&dmx, int &count);

}  // namespace wcue
