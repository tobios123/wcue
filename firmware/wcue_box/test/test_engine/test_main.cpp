// The WCUE LED engine (lib/engine) through the protocol, as the box runs it:
// patch, programmer, colour mixing, palettes, cues, fades, follows, FX.
// Run: python -m platformio test -e native

#include <unity.h>

#include <set>

#include <ArduinoJson.h>

#include <cstring>
#include <string>

#include "show_engine.h"
#include "proto.h"

using namespace wcue;

struct NullSink : Sink {
  void text(int, const std::string &) override {}
  void binary(int, const uint8_t *, size_t) override {}
  void close(int) override {}
};

static NullSink *sink;
static Protocol *proto;
static Engine *engine;
static uint8_t dmx[kUniverses][512];

static void send(const char *json, uint32_t now = 0) { proto->onText(1, json, strlen(json), now); }
static void frame(uint32_t now) {
  engine->tick(now);
  engine->render(now, dmx);
}

void setUp() {
  sink = new NullSink();
  proto = new Protocol(*sink, BoxInfo());
  engine = new Engine(proto->state(), [](const std::string &p, JsonVariantConst v) { proto->change(p, v); });
  engine->attach(*proto);
  proto->opened(1, 0);
  send("{\"t\":\"hello\",\"proto\":1}");
  // a dimmer + RGBW par, an RGB bar of 3 cells (no dimmer), a moving head with a colour wheel
  send("{\"t\":\"set\",\"path\":\"library/par\",\"v\":{\"maker\":\"T\",\"model\":\"Par\",\"modes\":[{\"name\":\"5 ch\","
       "\"channels\":5,\"attrs\":[\"Dimmer\",\"ColorAdd_R\",\"ColorAdd_G\",\"ColorAdd_B\",\"ColorAdd_W\"]}]}}");
  send("{\"t\":\"set\",\"path\":\"library/bar\",\"v\":{\"maker\":\"T\",\"model\":\"Bar\",\"modes\":[{\"name\":\"9 ch\","
       "\"channels\":9,\"attrs\":[\"ColorAdd_R\",\"ColorAdd_G\",\"ColorAdd_B\",\"ColorAdd_R\",\"ColorAdd_G\","
       "\"ColorAdd_B\",\"ColorAdd_R\",\"ColorAdd_G\",\"ColorAdd_B\"],\"cells\":3}]}}");
  send("{\"t\":\"set\",\"path\":\"library/head\",\"v\":{\"maker\":\"T\",\"model\":\"Head\",\"modes\":[{\"name\":\"6 ch\","
       "\"channels\":6,\"attrs\":[\"Pan\",\"Pan.fine\",\"Tilt\",\"Tilt.fine\",\"Color1\",\"Dimmer\"],"
       "\"sets\":{\"Color1\":[{\"name\":\"Open\",\"v\":0},{\"name\":\"Red\",\"v\":2560,\"rgb\":\"ff0000\"},"
       "{\"name\":\"Blue\",\"v\":5120,\"rgb\":\"0000ff\"}]}}]}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"type\":\"par\",\"mode\":\"5 ch\",\"univ\":1,\"addr\":1}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/2\",\"v\":{\"type\":\"bar\",\"mode\":\"9 ch\",\"univ\":1,\"addr\":11}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/3\",\"v\":{\"type\":\"head\",\"mode\":\"6 ch\",\"univ\":2,\"addr\":1}}");
}
void tearDown() {
  delete engine;
  delete proto;
  delete sink;
}

static void test_programmer_only_while_editing() {
  send("{\"t\":\"sel\",\"fixtures\":[1]}");
  send("{\"t\":\"prog\",\"set\":{\"1\":{\"Dimmer\":65535,\"ColorAdd_R\":65535}}}");
  frame(10);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);  // EDIT not open: nothing
  send("{\"t\":\"edit\",\"on\":true}");
  frame(20);
  TEST_ASSERT_EQUAL(255, dmx[0][0]);
  TEST_ASSERT_EQUAL(255, dmx[0][1]);
  send("{\"t\":\"edit\",\"on\":false}");
  frame(30);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
}

static void test_colour_mixes_per_fixture() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[1,2,3]}");
  // orange-ish: the par takes white from the common part, the head its nearest wheel slot
  send("{\"t\":\"colour\",\"rgb\":[65535,13107,13107],\"slot\":\"C1\"}");
  frame(10);
  TEST_ASSERT_EQUAL(204, dmx[0][1]);        // R: "accurate" white takes the common 0.2 out
  TEST_ASSERT_EQUAL(0, dmx[0][2]);          // G: 0.2 went to white
  TEST_ASSERT_EQUAL(51, dmx[0][4]);         // W
  TEST_ASSERT_EQUAL(255, dmx[0][10]);       // bar cell 1 R: virtual dimmer, full when coloured
  TEST_ASSERT_EQUAL(51, dmx[0][11]);
  TEST_ASSERT_EQUAL(10, dmx[1][4]);         // head: Red slot (2560 >> 8)
  TEST_ASSERT_EQUAL(52428, proto->state().get("programmer/values/1/ColorAdd_R").as<int>());
}

static void test_palette_spreads_over_cells() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[2]}");
  send("{\"t\":\"palette\",\"id\":11,\"spread\":\"all\"}");  // Rainbow
  frame(10);
  // three cells, three different colours
  bool same = dmx[0][10] == dmx[0][13] && dmx[0][11] == dmx[0][14] && dmx[0][12] == dmx[0][15];
  TEST_ASSERT_FALSE(same);
  TEST_ASSERT_EQUAL(255, dmx[0][10]);  // rainbow starts red
}

static void test_cue_fade_and_fader() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[1]}");
  send("{\"t\":\"prog\",\"set\":{\"1\":{\"Dimmer\":65535,\"ColorAdd_B\":65535}}}");
  send("{\"t\":\"cue\",\"pb\":1,\"do\":\"record\"}");
  send("{\"t\":\"set\",\"path\":\"playbacks/1/cues/1\",\"v\":{\"fade\":1000}}");
  send("{\"t\":\"prog\",\"do\":\"clear_all\"}");
  send("{\"t\":\"edit\",\"on\":false}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 1000);
  frame(1000);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  frame(1500);
  TEST_ASSERT_INT_WITHIN(2, 127, dmx[0][0]);  // half way
  frame(2000);
  TEST_ASSERT_EQUAL(255, dmx[0][0]);
  TEST_ASSERT_EQUAL(255, dmx[0][3]);
  uint8_t f[8] = {kFaders, 1, 0, 1, 0, 0, 0x00, 0x80};  // fader of playback 1 to half
  proto->onBinary(1, f, 8, 2000);
  frame(2100);
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[0][0]);
  TEST_ASSERT_TRUE(proto->state().get("live/playbacks/1/running").as<bool>());
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"release\"}", 3000);
  frame(4100);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  TEST_ASSERT_FALSE(proto->state().get("live/playbacks/1/running").as<bool>());
}

static void test_htp_and_ltp() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":30000,"
       "\"ColorAdd_R\":65535}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":20000,"
       "\"ColorAdd_G\":65535,\"ColorAdd_R\":0}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 10);
  send("{\"t\":\"pb\",\"pb\":2,\"do\":\"go\"}", 20);
  frame(30);
  TEST_ASSERT_EQUAL(30000 >> 8, dmx[0][0]);  // HTP: the higher intensity
  TEST_ASSERT_EQUAL(0, dmx[0][1]);           // LTP: the later playback's red
  TEST_ASSERT_EQUAL(255, dmx[0][2]);
}

static void test_follow_and_loop() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"cond\":\"follow\",\"fade\":100,"
       "\"values\":{\"1\":{\"Dimmer\":65535}}},{\"n\":2,\"cond\":\"follow\",\"delay\":200,\"values\":{\"1\":{\"Dimmer\":0}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 0);
  frame(50);
  frame(100);
  TEST_ASSERT_EQUAL(2, proto->state().get("live/playbacks/1/cue").as<int>());
  frame(200);
  frame(300);
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());  // looped
}

static void test_position_fx_moves() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[3]}");
  send("{\"t\":\"fx\",\"kind\":\"position\",\"fx\":\"circle\",\"size\":32768,\"speed\":32768}");
  frame(1000);
  int a = engine->valueOf(3, "Pan");
  frame(1300);
  int b = engine->valueOf(3, "Pan");
  TEST_ASSERT_NOT_EQUAL(a, b);
  TEST_ASSERT_INT_WITHIN(16384, 32768, a);
}


// EDIT > HOME: the selection's Pan / Tilt to the middle
static void test_home() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[3]}");
  send("{\"t\":\"prog\",\"set\":{\"3\":{\"Pan\":1000,\"Tilt\":60000}}}");
  send("{\"t\":\"prog\",\"do\":\"home\"}");
  frame(100);
  TEST_ASSERT_EQUAL(32768, engine->valueOf(3, "Pan"));
  TEST_ASSERT_EQUAL(32768, engine->valueOf(3, "Tilt"));
}

// PROPS > Go mode Flash: a GO turns the flash on, the next one off
static void test_go_mode_flash() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"go\":\"flash\",\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 10);
  frame(20);
  TEST_ASSERT_EQUAL(255, dmx[0][0]);
  TEST_ASSERT_TRUE(proto->state().get("live/playbacks/1/flashing").as<bool>());
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 30);
  frame(2000);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
}

// PROPS > Speed: x 4 at +100 %, the FX runs 4 times as fast
static void test_props_speed() {
  const char *cue = "{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"3\":{\"Dimmer\":65535}},"
                    "\"fx\":[{\"kind\":\"position\",\"fx\":\"pan\",\"size\":65535,\"speed\":0,\"fixtures\":[3]}]}]}}";
  send(cue);
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 0);
  frame(1000);  // 1 s: 0.05 cycles at x 1 (sin 0.1 pi), 0.2 at x 4 (sin 0.4 pi)
  int slow = engine->valueOf(3, "Pan");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"release\"}", 2100);
  frame(4000);
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"speed\":32767}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 5000);
  frame(6000);
  int fast = engine->valueOf(3, "Pan");
  TEST_ASSERT_TRUE(fast - 32768 > (slow - 32768) * 2);  // the same 1 s, 4 times as far through the FX
}

// FX: Width 0 keeps Pan still; Direction back reverses the order; Depth 0 is white
static void test_fx_params() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[3]}");
  send("{\"t\":\"prog\",\"set\":{\"3\":{\"Pan\":32768,\"Tilt\":32768}}}");
  send("{\"t\":\"fx\",\"kind\":\"position\",\"fx\":\"circle\",\"size\":65535,\"speed\":40000,\"width\":0}");
  frame(1000);
  TEST_ASSERT_EQUAL(32768, engine->valueOf(3, "Pan"));
  TEST_ASSERT_NOT_EQUAL(32768, engine->valueOf(3, "Tilt"));
  send("{\"t\":\"sel\",\"fixtures\":[2]}");  // the bar: 3 cells
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps3\",\"size\":65535,\"speed\":0,\"phase\":65535,\"depth\":0}");
  frame(1100);
  // depth 0: no saturation: R = G = B on every cell
  TEST_ASSERT_EQUAL(dmx[0][10], dmx[0][11]);
  TEST_ASSERT_EQUAL(dmx[0][11], dmx[0][12]);
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps3\",\"size\":65535,\"speed\":0,\"phase\":65535}");
  frame(1200);
  uint8_t fwd0 = dmx[0][10], fwd2 = dmx[0][16];
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps3\",\"size\":65535,\"speed\":0,\"phase\":65535,\"dir\":\"back\"}");
  frame(1300);
  TEST_ASSERT_EQUAL(fwd0, dmx[0][16]);  // the first cell's colour is now on the last one
  TEST_ASSERT_EQUAL(fwd2, dmx[0][10]);
}

// BEAM FX Fade: the colour wheel runs on to the next slot at the end of a step
static void test_beam_fade_on_a_wheel() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[3]}");
  send("{\"t\":\"fx\",\"kind\":\"beam\",\"fx\":\"steps3\",\"attr\":\"Color1\",\"speed\":0,\"fade\":0}");
  std::vector<int> hard;
  for (uint32_t t = 0; t < 20000; t += 250) {
    frame(t);
    hard.push_back(engine->valueOf(3, "Color1"));
  }
  for (int v : hard) TEST_ASSERT_TRUE(v == 0 || v == 2560 || v == 5120);  // only the slots
  send("{\"t\":\"fx\",\"kind\":\"beam\",\"fx\":\"steps3\",\"attr\":\"Color1\",\"speed\":0,\"fade\":65535}");
  int between = 0;
  for (uint32_t t = 0; t < 20000; t += 250) {
    frame(t);
    int v = engine->valueOf(3, "Color1");
    between += v != 0 && v != 2560 && v != 5120;
  }
  TEST_ASSERT_TRUE(between > 10);  // on its way between the slots
}

// a channel with lamp on / off or a reset jumps: a fade from 0 to "Lamp on"
// (101-255) would pass through "Lamp off" (26-100)
static void test_lamp_never_fades() {
  send("{\"t\":\"set\",\"path\":\"library/beam\",\"v\":{\"maker\":\"T\",\"model\":\"Beam\",\"source\":\"dled\","
       "\"ranges\":[[[0,25,\"No function\",{\"k\":\"none\"}],[26,100,\"Lamp off\",{\"k\":\"lampoff\"}],"
       "[101,255,\"Lamp on\",{\"k\":\"lampon\"}]]],"
       "\"modes\":[{\"name\":\"3 ch\",\"channels\":3,\"attrs\":[\"Dimmer\",\"Focus1\",\"Control2\"],\"cells\":1,"
       "\"ranges\":[null,null,0]}]}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/4\",\"v\":{\"type\":\"beam\",\"mode\":\"3 ch\",\"univ\":2,\"addr\":21}}");
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[4]}");
  send("{\"t\":\"prog\",\"set\":{\"4\":{\"Dimmer\":65535,\"Focus1\":65535,\"Control2\":65535}}}");
  send("{\"t\":\"cue\",\"pb\":1,\"do\":\"record\"}");
  send("{\"t\":\"set\",\"path\":\"playbacks/1/cues/1\",\"v\":{\"fade\":1000}}");
  send("{\"t\":\"prog\",\"do\":\"clear_all\"}");
  send("{\"t\":\"edit\",\"on\":false}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 1000);
  for (uint32_t t = 1000; t <= 2100; t += 20) {
    frame(t);
    TEST_ASSERT_TRUE(dmx[1][22] == 0 || dmx[1][22] == 255);  // never "Lamp off"
    if (t == 1500) TEST_ASSERT_INT_WITHIN(2, 127, dmx[1][21]);  // the focus does fade
  }
  TEST_ASSERT_EQUAL(255, dmx[1][22]);
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"release\"}", 3000);
  for (uint32_t t = 3000; t <= 4200; t += 20) {
    frame(t);
    TEST_ASSERT_TRUE(dmx[1][22] == 0 || dmx[1][22] == 255);
  }
  TEST_ASSERT_EQUAL(0, dmx[1][22]);
}

// an open-library type has no sets: its wheel slots come from its ranges
static void test_slots_from_ranges() {
  send("{\"t\":\"set\",\"path\":\"library/wheel\",\"v\":{\"maker\":\"T\",\"model\":\"Wheel\",\"source\":\"qlcplus\","
       "\"ranges\":[[[0,9,\"Open\",{\"k\":\"slot\",\"rgb\":\"ffffff\"}],[10,19,\"Red\",{\"k\":\"slot\",\"rgb\":\"ff0000\"}],"
       "[20,29,\"Blue\",{\"k\":\"slot\",\"rgb\":\"0000ff\"}],[30,255,\"Rotate\",{\"k\":\"rotate\"}]],[[0,255,\"No function\",{\"k\":\"none\"}]]],"
       "\"modes\":[{\"name\":\"2 ch\",\"channels\":3,\"attrs\":[\"Dimmer\",\"Color1\",\"Gobo1\"],\"cells\":1,\"ranges\":[null,0,1]}]}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/4\",\"v\":{\"type\":\"wheel\",\"mode\":\"2 ch\",\"univ\":3,\"addr\":1}}");
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[4]}");
  send("{\"t\":\"fx\",\"kind\":\"beam\",\"fx\":\"steps3\",\"attr\":\"Color1\",\"speed\":0,\"fade\":0}");
  std::set<int> seen;
  for (uint32_t t = 0; t < 20000; t += 250) {
    frame(t);
    seen.insert(engine->valueOf(4, "Color1"));
  }
  TEST_ASSERT_TRUE(seen.count(2560) && seen.count(5120));  // Red and Blue: the slots, nothing between
  for (int v : seen) TEST_ASSERT_TRUE(v == 0 || v == 2560 || v == 5120);  // not the Rotate range (7680)
}

// COLOUR page: one thing moves the colours; a palette is which colours
static void test_colour_page_rules() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[2]}");
  send("{\"t\":\"effect\",\"fx\":\"rainbow\",\"sx\":128,\"ix\":128,\"pal\":0}");
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps\",\"count\":2,\"speed\":0,\"phase\":65535}");
  TEST_ASSERT_TRUE(proto->state().get("programmer/effect").isNull());  // the colour FX replaced the effect
  send("{\"t\":\"effect\",\"fx\":\"rainbow\",\"sx\":128,\"ix\":128,\"pal\":0}");
  TEST_ASSERT_EQUAL(0, (int)proto->state().get("programmer/fx").size());  // and the other way round
  send("{\"t\":\"effect\",\"fx\":\"none\"}");
  send("{\"t\":\"palette\",\"id\":6,\"spread\":\"all\"}");
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"rainbow\",\"speed\":0}");
  TEST_ASSERT_TRUE(proto->state().get("programmer/palette").isNull());  // rainbow: its own colours
  send("{\"t\":\"palette\",\"id\":6,\"spread\":\"all\"}");
  TEST_ASSERT_EQUAL(0, (int)proto->state().get("programmer/fx").size());  // a palette stops rainbow
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps\",\"count\":2,\"speed\":0,\"phase\":65535,\"from\":\"slots\"}");
  TEST_ASSERT_FALSE(proto->state().get("programmer/palette").isNull());  // steps keeps the palette
  send("{\"t\":\"palette\",\"id\":-1}");
  TEST_ASSERT_TRUE(proto->state().get("programmer/palette").isNull());  // tapped again: off
  // STEPS with 2 colours over the bar's 3 cells: 2 different colours, with 3: 3
  send("{\"t\":\"colour\",\"rgb\":[65535,0,0],\"slot\":\"C1\"}");
  send("{\"t\":\"colour\",\"rgb\":[0,65535,0],\"slot\":\"C2\"}");
  send("{\"t\":\"colour\",\"rgb\":[0,0,65535],\"slot\":\"C3\"}");
  auto distinct = [&]() {
    std::set<uint32_t> c;
    for (int k = 0; k < 3; k++) c.insert(dmx[0][10 + k * 3] << 16 | dmx[0][11 + k * 3] << 8 | dmx[0][12 + k * 3]);
    return (int)c.size();
  };
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps\",\"count\":2,\"speed\":0,\"phase\":65535,\"from\":\"slots\"}");
  frame(100);
  TEST_ASSERT_EQUAL(2, distinct());
  send("{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps\",\"count\":3,\"speed\":0,\"phase\":65535,\"from\":\"slots\"}");
  frame(200);
  TEST_ASSERT_EQUAL(3, distinct());
}

static void test_effect_on_cells() {
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[2]}");
  send("{\"t\":\"effect\",\"fx\":\"rainbow\",\"sx\":128,\"ix\":128,\"pal\":0}");
  frame(500);
  bool same = dmx[0][10] == dmx[0][13] && dmx[0][11] == dmx[0][14] && dmx[0][12] == dmx[0][15];
  TEST_ASSERT_FALSE(same);
  send("{\"t\":\"effect\",\"fx\":\"bogus\"}");
  TEST_ASSERT_TRUE(proto->state().get("programmer/effect/fx") == std::string("rainbow"));
}

static void test_blackout_and_flash() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"fade\":5000,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"flash\",\"on\":true}", 0);
  frame(10);
  TEST_ASSERT_EQUAL(255, dmx[0][0]);  // flash: no fade
  send("{\"t\":\"blackout\",\"on\":true}");
  frame(20);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  send("{\"t\":\"blackout\",\"on\":false}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"flash\",\"on\":false}", 30);
  frame(40);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
}


// The master dims every intensity: a dimmer channel, or the colours of a
// fixture without one; colour, position and colour wheel stay. BLACKOUT goes
// over it, and comes back to it.
static void test_master() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{"
       "\"1\":{\"Dimmer\":65535,\"ColorAdd_R\":65535,\"ColorAdd_W\":32768},"
       "\"2\":{\"Dimmer\":65535,\"ColorAdd_R\":65535,\"ColorAdd_G\":32768},"
       "\"3\":{\"Dimmer\":32768,\"Pan\":40000,\"Tilt\":20000,\"Color1\":2560}}}]}}");
  TEST_ASSERT_EQUAL(65535, proto->state().get("live/master").as<int>());
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 0);
  frame(10);
  uint8_t full[2][20];
  for (int u = 0; u < 2; u++) memcpy(full[u], dmx[u], 20);
  TEST_ASSERT_EQUAL(255, full[0][0]);
  TEST_ASSERT_EQUAL(255, full[0][10]);
  TEST_ASSERT_EQUAL(128, full[1][5]);

  send("{\"t\":\"master\",\"v\":32768}");
  frame(20);
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[0][0]);  // the par's dimmer
  for (int c = 1; c < 5; c++) TEST_ASSERT_EQUAL(full[0][c], dmx[0][c]);  // its colour stays
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[0][10]);  // the bar has no dimmer: its colours dim, evenly
  TEST_ASSERT_INT_WITHIN(1, 64, dmx[0][11]);
  TEST_ASSERT_EQUAL(0, dmx[0][12]);
  for (int c = 0; c < 5; c++) TEST_ASSERT_EQUAL(full[1][c], dmx[1][c]);  // pan, tilt, colour wheel stay
  TEST_ASSERT_INT_WITHIN(1, 64, dmx[1][5]);

  send("{\"t\":\"blackout\",\"on\":true}");
  frame(30);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  TEST_ASSERT_EQUAL(0, dmx[0][10]);
  TEST_ASSERT_EQUAL(full[0][1], dmx[0][1]);
  send("{\"t\":\"blackout\",\"on\":false}");
  frame(40);
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[0][0]);  // back to the master's level

  send("{\"t\":\"master\",\"v\":0}");
  frame(50);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  TEST_ASSERT_EQUAL(0, dmx[0][10]);
  send("{\"t\":\"master\"}");  // no level: refused, nothing changes
  send("{\"t\":\"master\",\"v\":\"x\"}");
  TEST_ASSERT_EQUAL(0, proto->state().get("live/master").as<int>());
  send("{\"t\":\"master\",\"v\":99999}");  // held to the ends
  frame(60);
  for (int u = 0; u < 2; u++) TEST_ASSERT_EQUAL_UINT8_ARRAY(full[u], dmx[u], 20);
}

// After a restart the master is full again: the lights that come on by
// themselves are to be seen.
static void test_master_full_after_restart() {
  uint32_t edits = engine->liveEdits();
  send("{\"t\":\"master\",\"v\":20000}");
  TEST_ASSERT_EQUAL(edits, engine->liveEdits());  // nothing to save
  Engine::Resume r = engine->resumeState();
  tearDown();
  setUp();
  engine->resume(r, 0);
  TEST_ASSERT_EQUAL(65535, proto->state().get("live/master").as<int>());
}

// R82: what plays and the faders survive a restart; cues that follow by
// themselves are not changes by hand (no save each step)
static void test_resume_after_restart() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"3\":{\"Dimmer\":10000}}},"
       "{\"n\":2,\"values\":{\"3\":{\"Dimmer\":40000}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/3\",\"v\":{\"cues\":[{\"n\":1,\"cond\":\"follow\",\"values\":{\"1\":{\"ColorAdd_R\":65535}}},"
       "{\"n\":2,\"cond\":\"follow\",\"values\":{\"1\":{\"ColorAdd_G\":65535}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 0);
  send("{\"t\":\"pb\",\"pb\":2,\"do\":\"go\"}", 0);
  send("{\"t\":\"pb\",\"pb\":2,\"do\":\"go\"}", 10);
  send("{\"t\":\"pb\",\"pb\":3,\"do\":\"go\"}", 20);
  uint8_t f[8] = {kFaders, 1, 0, 1, 0, 0, 0x00, 0x80};  // fader of playback 1 to half
  proto->onBinary(1, f, 8, 30);
  uint32_t edits = engine->liveEdits();
  for (uint32_t t = 40; t < 2000; t += 25) frame(t);  // playback 3 steps through its cues
  TEST_ASSERT_EQUAL(edits, engine->liveEdits());
  frame(2000);
  int dim1 = dmx[0][0], dim3 = dmx[1][5];
  TEST_ASSERT_INT_WITHIN(1, 128, dim1);

  Engine::Resume r = engine->resumeState();
  TEST_ASSERT_EQUAL(3, (int)r.cues.size());
  TEST_ASSERT_EQUAL(1, r.cues[0].first);  // in GO order
  TEST_ASSERT_EQUAL(2, r.cues[1].first);
  TEST_ASSERT_EQUAL(2, r.cues[1].second);
  TEST_ASSERT_EQUAL(0x8000, r.faders[1]);

  // a new box with the same show (as after a power cut)
  JsonDocument show;
  show.set(proto->state().doc());
  delete engine;
  delete proto;
  proto = new Protocol(*sink, BoxInfo());
  engine = new Engine(proto->state(), [](const std::string &p, JsonVariantConst v) { proto->change(p, v); });
  engine->attach(*proto);
  proto->state().loadShow(show.as<JsonVariantConst>());
  frame(0);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  engine->resume(r, 0);
  frame(100);
  TEST_ASSERT_EQUAL(dim1, dmx[0][0]);
  TEST_ASSERT_EQUAL(dim3, dmx[1][5]);
  TEST_ASSERT_EQUAL(2, proto->state().get("live/playbacks/2/cue").as<int>());
  TEST_ASSERT_TRUE(proto->state().get("live/playbacks/3/running").as<bool>());
}

// PROPS > On at start: after a power-on only those play, at full fader; the
// rest of what was kept stays; a show without them goes on as it was
static void test_start_look() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"cues\":[{\"n\":1,\"values\":{\"3\":{\"Dimmer\":32768}}},"
       "{\"n\":2,\"values\":{\"3\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/3\",\"v\":{\"go\":\"flash\",\"start\":true,\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}");
  Engine::Resume last;
  last.cues = {{1, 1}, {2, 2}};
  last.faders = {{1, 1000}, {2, 0}};
  last.knobs = {{2, 0}};
  last.blackout = true;
  Engine::Resume r = engine->startLook(last);  // none (Flash doesn't count)
  TEST_ASSERT_EQUAL(2, (int)r.cues.size());
  TEST_ASSERT_TRUE(r.blackout);

  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"start\":true}}");
  r = engine->startLook(last);
  TEST_ASSERT_EQUAL(1, (int)r.cues.size());
  TEST_ASSERT_EQUAL(2, r.cues[0].first);
  TEST_ASSERT_EQUAL(1, r.cues[0].second);
  TEST_ASSERT_FALSE(r.blackout);
  TEST_ASSERT_EQUAL(1000, r.faders[1]);
  engine->resume(r, 0);
  frame(100);
  TEST_ASSERT_EQUAL(0, dmx[0][0]);
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[1][5]);
}

// R14: colour fades slower than intensity
static void test_fade_per_group() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"fade\":1000,\"fades\":{\"colour\":4000},"
       "\"values\":{\"1\":{\"Dimmer\":65535,\"ColorAdd_R\":65535}}}]}}");
  send("{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}", 0);
  frame(1000);
  TEST_ASSERT_EQUAL(255, dmx[0][0]);          // intensity: done after 1 s
  TEST_ASSERT_INT_WITHIN(3, 63, dmx[0][1]);   // red: a quarter of its 4 s
  frame(4000);
  TEST_ASSERT_EQUAL(255, dmx[0][1]);
}

// R15: a playback that listens GOs on the beat, or follows the level
static void test_sound_triggers() {
  send("{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"sound\":{\"listen\":\"beat\",\"drives\":\"go\"},\"cues\":["
       "{\"n\":1,\"values\":{\"1\":{\"Dimmer\":10000}}},{\"n\":2,\"values\":{\"1\":{\"Dimmer\":20000}}}]}}");
  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"sound\":{\"listen\":\"level\",\"drives\":\"fader\",\"sens\":50},"
       "\"cues\":[{\"n\":1,\"values\":{\"3\":{\"Dimmer\":65535}}}]}}");
  send("{\"t\":\"pb\",\"pb\":2,\"do\":\"go\"}", 0);
  Engine::Audio a;
  a.beat = true;
  a.level = 0.5f;
  engine->audio(a, 100);
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());
  engine->audio(a, 150);  // too soon for another GO
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());
  engine->audio(a, 400);
  TEST_ASSERT_EQUAL(2, proto->state().get("live/playbacks/1/cue").as<int>());
  frame(400);
  TEST_ASSERT_INT_WITHIN(2, 127, dmx[1][5]);  // the head's dimmer follows the level (0.5)
}

// R46: an emitter's strength per fixture
static void test_calibration() {
  send("{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"cal\":{\"ColorAdd_R\":50}}}");
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"prog\",\"set\":{\"1\":{\"Dimmer\":65535,\"ColorAdd_R\":65535,\"ColorAdd_G\":65535}}}");
  frame(10);
  TEST_ASSERT_INT_WITHIN(1, 128, dmx[0][1]);
  TEST_ASSERT_EQUAL(255, dmx[0][2]);
}

// Colour groups: a GO releases the rest of its group on any row and page; the
// others stay. Without a group, exclusive stays the row of 8 (as the LPU).
static void test_colour_groups() {
  auto pb = [](int n, const char *props) {
    std::string j = "{\"t\":\"set\",\"path\":\"playbacks/" + std::to_string(n) + "\",\"v\":{\"label\":\"x\"" + props +
                    ",\"cues\":[{\"n\":1,\"values\":{\"1\":{\"Dimmer\":65535}}}]}}";
    send(j.c_str());
  };
  uint32_t now = 1000;
  auto go = [&now](int n) {
    std::string j = "{\"t\":\"pb\",\"pb\":" + std::to_string(n) + ",\"do\":\"go\"}";
    send(j.c_str(), now);
    frame(now += 100);
    frame(now += 100);
  };
  auto on = [](int n) {
    JsonVariantConst l = proto->state().get("live/playbacks/" + std::to_string(n));
    return (l["running"] | false) && !(l["releasing"] | false);  // not on its way out
  };
  pb(1, ",\"group\":1,\"exclusive\":true");
  pb(2, ",\"group\":2,\"exclusive\":true");  // same row, another colour
  pb(3, ",\"exclusive\":true");              // same row, no colour
  pb(4, ",\"exclusive\":true");
  pb(20, ",\"group\":1");  // another row
  pb(70, ",\"group\":1");  // another page
  pb(12, "");               // plain
  go(1), go(2), go(3), go(12);
  TEST_ASSERT_TRUE(on(1) && on(2) && on(3) && on(12));
  go(20);
  TEST_ASSERT_TRUE(!on(1) && on(20) && on(2) && on(3) && on(12));
  go(70);
  TEST_ASSERT_TRUE(!on(20) && on(70) && on(2) && on(3) && on(12));
  go(4);  // exclusive without a colour: only its row's exclusive ones without a colour
  TEST_ASSERT_TRUE(!on(3) && on(4) && on(2) && on(70) && on(12));
  go(1);
  TEST_ASSERT_TRUE(!on(70) && on(1) && on(4) && on(2) && on(12));
  send("{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"group\":0}}");  // taken out of its group
  send("{\"t\":\"pb\",\"pb\":2,\"do\":\"release\"}", now);
  frame(now += 100), frame(now += 100);
  go(2);  // exclusive again in its row, as before
  TEST_ASSERT_TRUE(on(2) && !on(4) && on(1) && on(12));
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_programmer_only_while_editing);
  RUN_TEST(test_colour_mixes_per_fixture);
  RUN_TEST(test_palette_spreads_over_cells);
  RUN_TEST(test_cue_fade_and_fader);
  RUN_TEST(test_htp_and_ltp);
  RUN_TEST(test_follow_and_loop);
  RUN_TEST(test_position_fx_moves);
  RUN_TEST(test_effect_on_cells);
  RUN_TEST(test_home);
  RUN_TEST(test_go_mode_flash);
  RUN_TEST(test_colour_groups);
  RUN_TEST(test_props_speed);
  RUN_TEST(test_fx_params);
  RUN_TEST(test_beam_fade_on_a_wheel);
  RUN_TEST(test_slots_from_ranges);
  RUN_TEST(test_lamp_never_fades);
  RUN_TEST(test_colour_page_rules);
  RUN_TEST(test_blackout_and_flash);
  RUN_TEST(test_master);
  RUN_TEST(test_master_full_after_restart);
  RUN_TEST(test_resume_after_restart);
  RUN_TEST(test_start_look);
  RUN_TEST(test_fade_per_group);
  RUN_TEST(test_sound_triggers);
  RUN_TEST(test_calibration);
  return UNITY_END();
}
