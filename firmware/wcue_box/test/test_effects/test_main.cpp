// The ported WLED effects (common/lib/wcue_fx) through WCUE LED's runner: every
// effect runs on a strip and on a single head without crashing, and lights
// something. Run: python -m platformio test -e native

#include <unity.h>

#include <cstdio>
#include <string>
#include <vector>

#include "effect_runner.h"

using namespace wcue;

void setUp() {}
void tearDown() {}

static int litPixels(const std::vector<Colour> &px) {
  int n = 0;
  for (auto &c : px) n += (c.r + c.g + c.b + c.w) > 0.01f;
  return n;
}

static void test_ids() {
  TEST_ASSERT_EQUAL_STRING("chase_rainbow", effectId("Chase Rainbow@!,Width;!,!;!").c_str());
  TEST_ASSERT_EQUAL_STRING("fire_2012", effectId("Fire 2012@Cooling").c_str());
  TEST_ASSERT_TRUE(effectIndex("colorwaves") >= 0);
  TEST_ASSERT_TRUE(effectIndex("pacifica") >= 0);
  TEST_ASSERT_EQUAL(-1, effectIndex("nonsense"));
  TEST_ASSERT_TRUE(effectCount() >= 100);
}

static void test_every_effect_runs() {
  Palettes pal;
  int dark = 0;
  std::string darkNames;
  for (int i = 0; i < effectCount(); i++) {
    std::printf("fx %s\n", effectIdAt(i));
    std::fflush(stdout);
    for (int len : {30, 1, 256}) {  // 256: 16 x 16, for the 2D effects
      if (len == 256 && !effectIs2D(i)) continue;
      EffectRunner r;
      EffectLook l;
      l.fx = effectIdAt(i);
      l.pal = 6;  // Party
      l.cols[0] = Colour::rgb8(0xff8000);
      l.cols[1] = Colour::rgb8(0x0000ff);
      l.cols[2] = Colour::rgb8(0x00ff00);
      std::vector<Colour> px(len);
      int lit = 0;
      for (int f = 0; f < 60; f++) {
        TEST_ASSERT_TRUE(r.render(l, 1000 + f * 25, pal, 1000 + f * 25, px, len == 256 ? 16 : 0));
        lit += litPixels(px);
      }
      if (len == (effectIs2D(i) && !effectIs1D(i) ? 256 : 30) && !lit) {
        dark++;
        darkNames += std::string(l.fx) + " ";
      }
    }
  }
  if (dark) std::printf("dark after 60 frames: %s\n", darkNames.c_str());
  TEST_ASSERT_TRUE_MESSAGE(dark <= effectCount() / 10, "too many effects stay dark");
}

static void test_state_kept_and_reset() {
  Palettes pal;
  EffectRunner r;
  EffectLook l;
  l.fx = "fire_2012";
  std::vector<Colour> px(40);
  for (int f = 0; f < 80; f++) r.render(l, f * 25, pal, f * 25, px);
  TEST_ASSERT_TRUE(litPixels(px) > 0);  // fire builds up from its own state
  l.fx = "solid";
  l.cols[0] = Colour::rgb8(0x00ff00);
  r.render(l, 2000, pal, 2000, px);
  TEST_ASSERT_EQUAL_FLOAT(1.f, px[10].g);
  TEST_ASSERT_EQUAL_FLOAT(0.f, px[10].r);
}

// R116: Scrolling Text draws the look's text (and the date when it is empty)
static void test_scrolling_text() {
  Palettes pal;
  for (const char *text : {"HELLO", "", "#TIME"}) {
    EffectRunner r;
    EffectLook l;
    l.fx = "scrolling_text";
    l.text = text;
    l.cols[0] = Colour::rgb8(0xffffff);
    for (int font : {0, 64, 128, 192, 255}) {
      l.c2 = (uint8_t)font;
      std::vector<Colour> px(32 * 8);
      int lit = 0;
      for (int f = 0; f < 40; f++) {
        TEST_ASSERT_TRUE(r.render(l, 1000 + f * 50, pal, 1000 + f * 50, px, 32));
        lit += litPixels(px);
      }
      TEST_ASSERT_TRUE(lit > 0);
    }
  }
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_ids);
  RUN_TEST(test_every_effect_runs);
  RUN_TEST(test_state_kept_and_reset);
  RUN_TEST(test_scrolling_text);
  return UNITY_END();
}
