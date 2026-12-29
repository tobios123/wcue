// dmx_input.cpp -- see dmx_input.h.

#include "dmx_input.h"

#include <cstring>

namespace wcue {

bool parseArtnet(const uint8_t *d, size_t n, int &universe, const uint8_t *&dmx, int &count) {
  if (n < 18 || std::memcmp(d, "Art-Net\0", 8) != 0) return false;
  if ((d[8] | d[9] << 8) != 0x5000) return false;  // OpDmx
  universe = d[14] | (d[15] & 0x7f) << 8;
  count = d[16] << 8 | d[17];
  if (count > 512 || n < 18 + (size_t)count) return false;
  dmx = d + 18;
  return true;
}

bool parseSacn(const uint8_t *d, size_t n, int &universe, const uint8_t *&dmx, int &count) {
  // root layer "ASC-E1.17", framing layer universe at 113, DMP property values at 125 (start code first)
  if (n < 126 || std::memcmp(d + 4, "ASC-E1.17", 9) != 0) return false;
  universe = d[113] << 8 | d[114];
  int props = d[123] << 8 | d[124];
  if (props < 1 || d[125] != 0) return false;  // start code 0 only
  count = props - 1;
  if (count > 512 || n < 126 + (size_t)count) return false;
  dmx = d + 126;
  return true;
}

bool DmxInput::packet(const uint8_t *d, size_t n, bool artnet, uint32_t now) {
  JsonVariantConst in = p_.state().get("input");
  std::string source = in["source"] | "off";
  if (source != (artnet ? "artnet" : "sacn")) return false;
  int u, count;
  const uint8_t *dmx;
  if (!(artnet ? parseArtnet(d, n, u, dmx, count) : parseSacn(d, n, u, dmx, count))) return false;
  if (u != (in["universe"] | (artnet ? 0 : 1))) return false;
  uint8_t full[512] = {};
  std::memcpy(full, dmx, (size_t)count);
  apply(full, now);
  return true;
}

void DmxInput::apply(const uint8_t dmx[512], uint32_t now) {
  lastAt_ = now;
  for (JsonVariantConst m : p_.state().get("input/map").as<JsonArrayConst>()) {
    int ch = m["ch"] | 0;
    if (ch < 1 || ch > 512) continue;
    uint8_t v = dmx[ch - 1];
    std::string what = m["do"] | "";
    int pb = m["pb"] | 0;
    if (what == "fader") {
      auto l = last_.find(ch);
      if (l == last_.end() || l->second != v) e_.fader(pb, 0, (uint16_t)(v * 257));
      last_[ch] = v;
      continue;
    }
    if (what == "speed") {
      e_.fader(pb, 1, (uint16_t)(v * 257));
      continue;
    }
    bool &down = held_[ch];
    bool press = !down && v > 127, letGo = down && v < 64;
    if (press) down = true;
    if (letGo) down = false;
    if (!press && !letGo) continue;
    JsonDocument c;
    std::string err;
    if (what == "blackout") {
      if (!press) continue;
      c["t"] = "blackout";
      c["on"] = !(p_.state().get("live/blackout") | false);
      e_.command("blackout", c.as<JsonVariantConst>(), now, err);
    } else if (what == "flash") {
      c["t"] = "pb", c["pb"] = pb, c["do"] = "flash", c["on"] = press;
      e_.command("pb", c.as<JsonVariantConst>(), now, err);
    } else if ((what == "go" || what == "release" || what == "back") && press) {
      c["t"] = "pb", c["pb"] = pb, c["do"] = what;
      e_.command("pb", c.as<JsonVariantConst>(), now, err);
    }
  }
}

}  // namespace wcue
