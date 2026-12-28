// The box's sound (common/lib/dled_audio): bands, squelch, beat, the
// packet for the nodes. Run: python -m platformio test -e native

#include <unity.h>

#include <cmath>
#include <vector>

#include "audio.h"

using namespace dled;

void setUp() {}
void tearDown() {}

static std::vector<int32_t> tone(float hz, float amp, int n = 512, int rate = 22050) {
  std::vector<int32_t> s(n);
  for (int i = 0; i < n; i++) s[i] = (int32_t)(amp * 8388607 * std::sin(2 * 3.14159265 * hz * i / rate));
  return s;
}

static void test_bands_follow_the_pitch() {
  AudioProcessor a;
  a.settings.agc = 0;
  for (int k = 0; k < 10; k++) a.process(tone(100, 0.3f).data(), 512, k * 23);
  const AudioFrame &lo = a.frame();
  TEST_ASSERT_TRUE(lo.level > 0.1f);
  TEST_ASSERT_TRUE(lo.bands[1] > lo.bands[12]);  // bass, not highs
  TEST_ASSERT_FLOAT_WITHIN(25, 100, lo.majorPeakHz);
  AudioProcessor b;
  b.settings.agc = 0;
  for (int k = 0; k < 10; k++) b.process(tone(5000, 0.3f).data(), 512, k * 23);
  TEST_ASSERT_TRUE(b.frame().bands[13] > b.frame().bands[1]);
}

static void test_squelch_and_beat() {
  AudioProcessor a;
  a.settings.agc = 0;
  a.settings.squelch = 50;
  a.process(tone(100, 0.001f).data(), 512, 0);
  TEST_ASSERT_EQUAL_FLOAT(0, a.frame().raw);  // under the squelch
  // quiet, then a kick
  AudioProcessor b;
  b.settings.agc = 0;
  for (int k = 0; k < 20; k++) b.process(tone(60, 0.02f).data(), 512, k * 23);
  b.process(tone(60, 0.8f).data(), 512, 1000);
  TEST_ASSERT_TRUE(b.frame().beat);
}

static void test_packet_round_trip() {
  AudioFrame f;
  f.level = 0.5f, f.raw = 0.25f, f.beat = true, f.majorPeakHz = 440;
  for (int i = 0; i < 16; i++) f.bands[i] = i / 15.f;
  uint8_t p[kAudioPacketSize];
  audioPacket(f, p);
  AudioFrame g;
  TEST_ASSERT_TRUE(readAudioPacket(p, sizeof p, g));
  TEST_ASSERT_FLOAT_WITHIN(0.01f, 0.5f, g.level);
  TEST_ASSERT_TRUE(g.beat);
  TEST_ASSERT_FLOAT_WITHIN(0.01f, 1.f, g.bands[15]);
  TEST_ASSERT_EQUAL_FLOAT(440, g.majorPeakHz);
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_bands_follow_the_pitch);
  RUN_TEST(test_squelch_and_beat);
  RUN_TEST(test_packet_round_trip);
  return UNITY_END();
}
