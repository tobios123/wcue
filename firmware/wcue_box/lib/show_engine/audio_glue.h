// audio_glue.h -- one audio frame to everything that uses it on the box: the
// engine (sound triggers, sound effects), the app's meters (0x05, 20 / s),
// and the packet for the nodes (UDP 21332, sent by the caller). The audio
// settings come from the state (OPTIONS > AUDIO).

#pragma once

#include "audio.h"
#include "proto.h"
#include "show_engine.h"

namespace wcue {

inline void audioSettingsFrom(Protocol &p, AudioSettings &s) {
  JsonVariantConst a = p.state().get("audio");
  s.squelch = a["squelch"] | 10;
  s.gain = a["gain"] | 40;
  std::string agc = a["agc"] | "normal", scale = a["scale"] | "sqrt";
  s.agc = agc == "off" ? 0 : agc == "vivid" ? 2 : agc == "lazy" ? 3 : 1;
  s.scale = scale == "none" ? 0 : scale == "linear" ? 1 : scale == "log" ? 3 : 2;
  s.limiter = a["limiter"] | true;
  s.riseMs = a["rise"] | 80;
  s.fallMs = a["fall"] | 1400;
}

// OPTIONS > AUDIO > Source: "mic" (an I2S MEMS mic), "off" (nothing: no
// sound to effects or nodes). "line" is for later (a 3.5 mm jack on its own
// I2S ADC); the app greys it out, and the box still reads the mic for it.
inline bool audioOff(Protocol &p) { return std::string(p.state().get("audio/source") | "mic") == "off"; }

// Returns true when the nodes should get this frame (OPTIONS > AUDIO > TO NODES).
inline bool feedAudio(Protocol &p, Engine &e, const AudioFrame &f, uint32_t now, float agcGain = 1) {
  Engine::Audio a;
  a.level = f.level;
  a.beat = f.beat;
  a.peakHz = f.majorPeakHz;
  for (int i = 0; i < 16; i++) a.bands[i] = f.bands[i];
  e.audio(a, now);
  static uint32_t lastMeters = 0;
  static bool beatSince = false;
  beatSince = beatSince || f.beat;
  if ((int32_t)(now - lastMeters) >= 50) {  // the meters, 20 / s
    lastMeters = now;
    uint8_t b[16];
    for (int i = 0; i < 16; i++) b[i] = (uint8_t)(f.bands[i] * 255);
    p.sendAudio((uint8_t)(f.level * 255), (uint8_t)(f.raw * 255), beatSince ? 255 : 0, b, (uint16_t)f.majorPeakHz,
                agcGain);
    beatSince = false;
  }
  static bool micOn = false;  // live/mic: PLAYBACK's MIC dot (a change at most 4 times a second)
  static uint32_t micAt = 0;
  bool on = f.level > (micOn ? 0.03f : 0.06f);
  if (on != micOn && (int32_t)(now - micAt) >= 250) {
    micOn = on;
    micAt = now;
    JsonDocument d;
    d.set(on);
    p.change("live/mic", d.as<JsonVariantConst>());
  }
  return p.state().get("audio/toNodes") | true;
}

}  // namespace wcue
