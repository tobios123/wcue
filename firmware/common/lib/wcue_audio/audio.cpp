// audio.cpp -- see audio.h.

#include "audio.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace wcue {

namespace {

constexpr float kPi = 3.14159265f;

// in-place radix-2 FFT
void fft(std::vector<float> &re, std::vector<float> &im) {
  size_t n = re.size();
  for (size_t i = 1, j = 0; i < n; i++) {
    size_t bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(re[i], re[j]), std::swap(im[i], im[j]);
  }
  for (size_t len = 2; len <= n; len <<= 1) {
    float a = -2 * kPi / len;
    float wr = std::cos(a), wi = std::sin(a);
    for (size_t i = 0; i < n; i += len) {
      float cr = 1, ci = 0;
      for (size_t k = 0; k < len / 2; k++) {
        float ur = re[i + k], ui = im[i + k];
        float vr = re[i + k + len / 2] * cr - im[i + k + len / 2] * ci;
        float vi = re[i + k + len / 2] * ci + im[i + k + len / 2] * cr;
        re[i + k] = ur + vr, im[i + k] = ui + vi;
        re[i + k + len / 2] = ur - vr, im[i + k + len / 2] = ui - vi;
        float t = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = t;
      }
    }
  }
}

// the 16 bands' upper edges in Hz (about WLED's GEQ channels)
const float kBandTop[16] = {86,  129, 216, 301,  430,  560,  818,  1120,
                            1421, 1895, 2412, 3015, 3704, 5900, 7600, 9259};

float clamp01(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

}  // namespace

// A level in dB: -70 dBFS (a quiet room on an INMP441 is about -60) is 0,
// -10 dBFS is 1, as WLED's meters; a linear scale left speech near 0.
static float dbScale(float rms) {
  if (rms <= 1e-9f) return 0;
  return clamp01((20 * std::log10(rms) + 70) / 60);
}

const AudioFrame &AudioProcessor::process(const int32_t *s, int n, uint32_t now) {
  if (n <= 0) return f_;
  // level: DC out, RMS, squelch, gain
  size_t m = 1;
  while (m < (size_t)n) m <<= 1;
  re_.assign(m, 0);
  im_.assign(m, 0);
  double sum = 0;
  for (int i = 0; i < n; i++) {
    float x = s[i] / 8388608.f;  // 24-bit full scale
    dc_ += (x - dc_) * 0.001f;
    x -= dc_;
    float w = 0.5f - 0.5f * std::cos(2 * kPi * i / (n - 1));  // Hann window
    re_[i] = x * w;
    sum += (double)x * x;
  }
  float gain = settings.gain / 40.f;
  // squelch on the input (manual gain only), not after the AGC: else a quiet
  // room is squelched, the AGC never sees a level and never turns it up
  float in = dbScale((float)std::sqrt(sum / n) * gain);
  f_.input = in;
  float raw = in * 255 < settings.squelch ? 0 : in * agcGain_;
  f_.raw = clamp01(raw);
  // AGC: towards a target level, at the preset's speed
  if (settings.agc > 0 && raw > 0.001f) {
    static const float speed[4] = {0, 0.002f, 0.01f, 0.0005f};
    agcGain_ += (0.5f / std::max(raw, 0.01f) - agcGain_) * speed[settings.agc];
    agcGain_ = std::min(std::max(agcGain_, 0.25f), 4.f);
  }
  // Rise / Fall: the time to get most of the way there, per block of samples
  float blockMs = 1000.f * n / rate_;
  float rise = 1 - std::exp(-blockMs / std::max(10, settings.riseMs) * 2.3f);
  float fall = 1 - std::exp(-blockMs / std::max(10, settings.fallMs) * 2.3f);
  f_.level += (f_.raw - f_.level) * (f_.raw > f_.level ? rise : fall);
  // bands
  fft(re_, im_);
  float hzPerBin = (float)rate_ / m;
  float best = 0;
  int bestBin = 0;
  float bands[16] = {};
  int counts[16] = {};
  for (size_t k = 1; k < m / 2; k++) {
    float mag = std::sqrt(re_[k] * re_[k] + im_[k] * im_[k]) / (m / 4.f);
    if (mag > best) best = mag, bestBin = (int)k;
    float hz = k * hzPerBin;
    int b = 0;
    while (b < 15 && hz > kBandTop[b]) b++;
    bands[b] += mag;
    counts[b]++;
  }
  f_.majorPeakHz = bestBin * hzPerBin;
  f_.magnitude = best;
  for (int b = 0; b < 16; b++) {
    float v = counts[b] ? clamp01(dbScale(bands[b] / counts[b] * gain * 4) * agcGain_) : 0;
    switch (settings.scale) {
      case 1: break;
      case 2: v = std::sqrt(v); break;
      case 3: v = std::log10(1 + 9 * v); break;
      default: v = v * 0.5f; break;
    }
    if (f_.raw == 0) v = 0;  // squelched
    if (settings.limiter) v = std::min(v, peakHold_[b] + 0.25f);  // no jumps
    peakHold_[b] = clamp01(v);
    f_.bands[b] += (peakHold_[b] - f_.bands[b]) * (peakHold_[b] > f_.bands[b] ? 0.7f : 0.15f);
  }
  // beat: the bass well over its own average, at most ~5 a second
  float bass = (f_.bands[0] + f_.bands[1] + f_.bands[2]) / 3;
  f_.beat = bass > bassAvg_ * 1.5f + 0.05f && now - lastBeat_ > 200;
  if (f_.beat) lastBeat_ = now;
  bassAvg_ += (bass - bassAvg_) * 0.05f;
  return f_;
}

// WLED's audioSyncPacket (version 2): header "00002", sampleRaw, sampleSmth,
// samplePeak, reserved, fftResult[16], reserved, FFT_Magnitude, FFT_MajorPeak.
void audioPacket(const AudioFrame &f, uint8_t out[kAudioPacketSize]) {
  std::memset(out, 0, kAudioPacketSize);
  std::memcpy(out, "00002", 6);
  float raw = f.raw * 255, smth = f.level * 255;
  std::memcpy(out + 8, &raw, 4);
  std::memcpy(out + 12, &smth, 4);
  out[16] = f.beat ? 1 : 0;
  for (int i = 0; i < 16; i++) out[18 + i] = (uint8_t)(clamp01(f.bands[i]) * 255);
  float mag = f.magnitude, peak = f.majorPeakHz;
  std::memcpy(out + 36, &mag, 4);
  std::memcpy(out + 40, &peak, 4);
}

bool readAudioPacket(const uint8_t *d, int n, AudioFrame &f) {
  if (n < kAudioPacketSize || std::memcmp(d, "00002", 5) != 0) return false;
  float raw, smth;
  std::memcpy(&raw, d + 8, 4);
  std::memcpy(&smth, d + 12, 4);
  f.raw = clamp01(raw / 255), f.level = clamp01(smth / 255);
  f.beat = d[16] != 0;
  for (int i = 0; i < 16; i++) f.bands[i] = d[18 + i] / 255.f;
  std::memcpy(&f.magnitude, d + 36, 4);
  std::memcpy(&f.majorPeakHz, d + 40, 4);
  return true;
}

void simulatedAudio(uint32_t now, AudioFrame &f) {
  uint32_t beatMs = now % 500;  // 120 BPM
  f.beat = beatMs < 25;
  float kick = std::exp(-(beatMs / 80.f));
  float t = now / 1000.f;
  for (int b = 0; b < 16; b++) {
    float hi = 0.3f + 0.3f * std::sin(t * 3 + b);
    f.bands[b] = clamp01(b < 4 ? kick * (1 - b * 0.15f) : hi * (b / 16.f) + 0.1f);
  }
  f.raw = clamp01(0.3f + kick * 0.6f);
  f.level += (f.raw - f.level) * 0.3f;
  f.majorPeakHz = 60 + kick * 40;
  f.magnitude = kick;
}

}  // namespace wcue
