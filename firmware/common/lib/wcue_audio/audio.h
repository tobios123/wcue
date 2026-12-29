// audio.h -- the box's sound (WCUE_REQUIREMENTS.md R70-R74, 4.14): from mic
// samples to what the playbacks, the effects, the app's meters and the
// nodes use. WCUE LED's own code, after WLED's AudioReactive steps: DC removal,
// squelch, gain, AGC, 16 frequency bands from an FFT, the major peak, a
// beat from the bass, smoothing. Portable C++17 (the S3 box feeds it from
// its I2S mic; the tests and the PC feed it samples or a simulation).

#pragma once

#include <stdint.h>

#include <vector>

namespace wcue {

struct AudioSettings {
  int squelch = 10;   // 0-255: below this the level is silence
  int gain = 40;      // 1-255: input gain (40 = x1)
  int agc = 1;        // 0 off, 1 normal, 2 vivid, 3 lazy
  int scale = 2;      // band scaling: 0 none, 1 linear, 2 square root, 3 log
  bool limiter = true;
  int riseMs = 80, fallMs = 1400;  // how fast the level goes up and down (WLED AudioReactive)
};

struct AudioFrame {
  float level = 0;       // 0..1, smoothed
  float raw = 0;         // 0..1, this block
  float input = 0;       // 0..1, the mic before squelch and AGC (to check the wiring)
  float bands[16] = {};  // 0..1
  bool beat = false;     // a beat in this block
  float majorPeakHz = 0, magnitude = 0;
};

class AudioProcessor {
 public:
  explicit AudioProcessor(int sampleRate = 22050) : rate_(sampleRate) {}
  AudioSettings settings;
  // One block of samples (512 is good: 23 ms at 22050 Hz), any scale; the
  // processor normalises by the 24-bit range of an I2S mic.
  const AudioFrame &process(const int32_t *samples, int n, uint32_t now);
  const AudioFrame &frame() const { return f_; }
  float agcGain() const { return agcGain_; }

 private:
  int rate_;
  AudioFrame f_;
  float dc_ = 0, agcGain_ = 1, bassAvg_ = 0, peakHold_[16] = {};
  uint32_t lastBeat_ = 0;
  std::vector<float> re_, im_;
};

// The audio for the nodes (UDP 21332, R74): WLED's 44-byte audio sync
// packet (version 2), so WLED devices can listen too.
constexpr int kAudioPort = 21332;
constexpr int kAudioPacketSize = 44;
void audioPacket(const AudioFrame &f, uint8_t out[kAudioPacketSize]);
bool readAudioPacket(const uint8_t *d, int n, AudioFrame &f);

// A stand-in when there is no mic (the PC box): 120 BPM with some bass and
// highs, for trying the sound triggers and effects.
void simulatedAudio(uint32_t now, AudioFrame &f);

}  // namespace wcue
