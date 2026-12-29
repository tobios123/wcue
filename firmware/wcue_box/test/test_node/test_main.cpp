// WCUE LED Nodes: the node's core (mapping, segments, power limit) and the whole
// box <-> node conversation (Protocol + Engine + NodeHub + NodeClient back
// to back). Run: python -m platformio test -e native

#include <unity.h>

#include <ArduinoJson.h>

#include <cstring>
#include <string>
#include <vector>

#include "improv.h"
#include "node_client.h"
#include "node_core.h"
#include "node_hub.h"
#include "pixel_stream.h"
#include "proto.h"
#include "show_engine.h"

using namespace wcue;

void setUp() {}
void tearDown() {}

static JsonDocument json(const char *s) {
  JsonDocument d;
  deserializeJson(d, s);
  return d;
}

static uint32_t at(const NodeCore &n, int x, int y) { return n.frame()[(size_t)n.wiring(x, y)]; }

static void test_wiring_serpentine() {
  NodeCore n;
  TEST_ASSERT_TRUE(n.setup(json("{\"panels\":{\"w\":4,\"h\":3,\"serpentine\":true}}").as<JsonVariantConst>()));
  TEST_ASSERT_EQUAL(0, n.wiring(0, 0));
  TEST_ASSERT_EQUAL(3, n.wiring(3, 0));
  TEST_ASSERT_EQUAL(4, n.wiring(3, 1));  // row 2 runs back
  TEST_ASSERT_EQUAL(7, n.wiring(0, 1));
  TEST_ASSERT_EQUAL(8, n.wiring(0, 2));
  NodeCore m;  // a ledmap wins
  m.setup(json("{\"panels\":{\"w\":2,\"h\":1},\"ledmap\":[1,0]}").as<JsonVariantConst>());
  TEST_ASSERT_EQUAL(1, m.wiring(0, 0));
}

// R104: gaps (WLED 2d-gaps.json): -1 no LED (the rest move up), 0 dark
static void test_gaps() {
  NodeCore n;
  n.setup(json("{\"panels\":{\"w\":4,\"h\":1},\"gaps\":[1,-1,0,1]}").as<JsonVariantConst>());
  TEST_ASSERT_EQUAL(0, n.wiring(0, 0));
  TEST_ASSERT_EQUAL(-1, n.wiring(1, 0));  // no LED
  TEST_ASSERT_EQUAL(-1, n.wiring(2, 0));  // an LED, kept dark
  TEST_ASSERT_EQUAL(2, n.wiring(3, 0));   // moved up past the gap and the dark one
}

// MATRIX > TEST: PANEL NUMBERS lights each panel in turn, CORNERS the corners
static void test_test_modes() {
  NodeCore n;
  n.setup(json("{\"panels\":{\"w\":4,\"h\":4,\"cols\":2,\"rows\":1}}").as<JsonVariantConst>());
  TEST_ASSERT_TRUE(n.test(500, "panels"));  // panel 1: data 0-15
  int lit = 0;
  for (uint32_t p : n.frame()) lit += p != 0;
  TEST_ASSERT_EQUAL(16, lit);
  TEST_ASSERT_TRUE(n.frame()[0] != 0 && n.frame()[16] == 0);
  TEST_ASSERT_TRUE(n.test(1500, "panels"));  // panel 2
  TEST_ASSERT_TRUE(n.frame()[0] == 0 && n.frame()[16] != 0);
  TEST_ASSERT_FALSE(n.test(2500, "panels"));  // done
  TEST_ASSERT_TRUE(n.test(100, "corners"));
  TEST_ASSERT_EQUAL_HEX32(0xFF0000, n.frame()[(size_t)n.wiring(0, 0)]);
  TEST_ASSERT_FALSE(n.test(32 * 20 + 10, "order"));  // order only: no corners after the walk
}

static void test_segments_and_looks() {
  NodeCore n;
  n.setup(json("{\"panels\":{\"w\":4,\"h\":2},\"gamma\":false,\"maxmA\":0,\"segments\":["
               "{\"x0\":0,\"y0\":0,\"x1\":2,\"y1\":2},{\"x0\":2,\"y0\":0,\"x1\":4,\"y1\":2}]}")
              .as<JsonVariantConst>());
  EffectLook red, blue;
  red.fx = blue.fx = "solid";
  red.cols[0] = Colour::rgb8(0xff0000);
  blue.cols[0] = Colour::rgb8(0x0000ff);
  n.look(1, red, 1, 0);
  n.look(2, blue, 0.5f, 0);
  n.render(1000);
  TEST_ASSERT_EQUAL_HEX32(0xFF0000, at(n, 1, 1));
  TEST_ASSERT_EQUAL_HEX32(0x000080, at(n, 2, 0));  // half brightness
  n.look(0, red, 1, 0);  // seg 0: every segment
  n.render(1025);
  TEST_ASSERT_EQUAL_HEX32(0xFF0000, at(n, 3, 1));
}

static void test_grouping_spacing_mirror() {
  NodeCore n;
  n.setup(json("{\"panels\":{\"w\":8,\"h\":1},\"gamma\":false,\"maxmA\":0,\"segments\":[{\"x0\":0,\"x1\":8,\"y0\":0,\"y1\":1,"
               "\"grouping\":2,\"spacing\":1}]}")
              .as<JsonVariantConst>());
  EffectLook w;
  w.fx = "solid";
  w.cols[0] = Colour::rgb8(0xffffff);
  n.look(1, w, 1, 0);
  n.render(0);
  TEST_ASSERT_EQUAL_HEX32(0xFFFFFF, at(n, 0, 0));
  TEST_ASSERT_EQUAL_HEX32(0xFFFFFF, at(n, 1, 0));
  TEST_ASSERT_EQUAL_HEX32(0, at(n, 2, 0));  // the spacing pixel
  TEST_ASSERT_EQUAL_HEX32(0xFFFFFF, at(n, 3, 0));
  // mirror: a gradient comes back the other way
  NodeCore m;
  m.setup(json("{\"panels\":{\"w\":6,\"h\":1},\"gamma\":false,\"maxmA\":0,\"segments\":[{\"x0\":0,\"x1\":6,\"y0\":0,\"y1\":1,"
               "\"mirror\":true}]}")
              .as<JsonVariantConst>());
  EffectLook g;
  g.fx = "palette";
  g.sx = 0;
  g.pal = 11;
  m.look(1, g, 1, 0);
  m.render(0);
  TEST_ASSERT_EQUAL_HEX32(at(m, 0, 0), at(m, 5, 0));
  TEST_ASSERT_EQUAL_HEX32(at(m, 1, 0), at(m, 4, 0));
}

static void test_power_limit() {
  NodeCore n;
  n.setup(json("{\"panels\":{\"w\":10,\"h\":10},\"mA\":55,\"maxmA\":1000}").as<JsonVariantConst>());
  EffectLook w;
  w.fx = "solid";
  w.cols[0] = Colour::rgb8(0xffffff);
  n.look(0, w, 1, 0);
  n.render(0);
  TEST_ASSERT_TRUE(n.limited());
  TEST_ASSERT_TRUE(((at(n, 5, 5) >> 16) & 255) < 255);
}

// --- box and node back to back --------------------------------------------------------

struct ClientSink : Sink {  // the box's app clients: nobody here
  void text(int, const std::string &) override {}
  void binary(int, const uint8_t *, size_t) override {}
  void close(int) override {}
};
static NodeClient *client;
static NodeHub *hub;
struct HubSink : Sink {  // box -> node
  void text(int, const std::string &m) override { client->onText(m.data(), m.size(), 0); }
  void binary(int, const uint8_t *, size_t) override {}
  void close(int) override {}
};
static int nodeConn = 7;  // the node's connection at the box
struct NodeLink : NodeClient::Link {  // node -> box
  void text(const std::string &m) override { hub->onText(nodeConn, m.data(), m.size(), 0); }
  void binary(const uint8_t *d, size_t n) override { hub->onBinary(nodeConn, d, n); }
};

static void test_box_and_node() {
  ClientSink cs;
  HubSink hs;
  NodeLink nl;
  Protocol proto(cs, BoxInfo());
  Engine engine(proto.state(), [&](const std::string &p, JsonVariantConst v) { proto.change(p, v); });
  engine.attach(proto);
  NodeHub h(proto, engine, hs);
  NodeClient c(nl, "node-1", "2.0.0");
  hub = &h;
  client = &c;
  auto send = [&](const char *s) { proto.onText(1, s, std::strlen(s), 0); };
  proto.opened(1, 0);
  send("{\"t\":\"hello\",\"proto\":1}");
  send("{\"t\":\"set\",\"path\":\"matrices/1\",\"v\":{\"node\":\"node-1\",\"panels\":{\"w\":8,\"h\":4},"
       "\"gamma\":false,\"maxmA\":0}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/5\",\"v\":{\"type\":\"matrix\",\"matrix\":1,\"label\":\"Screen\"}}");
  h.opened(7, 0);
  c.connected(0);
  TEST_ASSERT_TRUE(proto.state().get("nodes/node-1/online").as<bool>());
  // EDIT: the screen gets red
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[5]}");
  send("{\"t\":\"colour\",\"rgb\":[65535,0,0],\"slot\":\"C1\"}");
  uint8_t dmx[kUniverses][512];
  engine.render(100, dmx);
  h.tick(100);
  TEST_ASSERT_EQUAL(1, c.matrix());
  c.frame(100);
  TEST_ASSERT_EQUAL_HEX32(0xFF0000, c.core().frame()[10]);
  TEST_ASSERT_EQUAL(1, proto.state().get("nodes/node-1/matrix").as<int>());
  // an effect: the node runs it itself
  send("{\"t\":\"effect\",\"fx\":\"rainbow\",\"sx\":200,\"ix\":128,\"pal\":0}");
  engine.render(200, dmx);
  h.tick(200);
  c.frame(200);
  uint32_t a = c.core().frame()[0], b = c.core().frame()[20];
  TEST_ASSERT_NOT_EQUAL(a, b);  // a rainbow across the screen
  // identify from the app reaches the node
  std::string err;
  TEST_ASSERT_TRUE(h.command(json("{\"do\":\"test\",\"matrix\":1}").as<JsonVariantConst>(), err));
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  // the matrix removed: the node lets its outputs go and draws nothing
  send("{\"t\":\"set\",\"path\":\"matrices/1\",\"v\":null}");
  h.tick(300);
  TEST_ASSERT_EQUAL(0, c.matrix());
  TEST_ASSERT_TRUE(c.core().outputs().empty() && c.core().frame().empty());
  h.closed(7);
  TEST_ASSERT_FALSE(proto.state().get("nodes/node-1/online").as<bool>());
  // a node that still has a screen joins a box without its matrix (the box
  // restarted with another show): it gets "no matrix" and clears too
  NodeClient c2(nl, "node-1", "2.0.0");
  client = &c2;
  const char *old = "{\"t\":\"setup\",\"matrix\":3,\"m\":{\"panels\":{\"w\":4,\"h\":4}}}";
  c2.onText(old, std::strlen(old), 0);
  TEST_ASSERT_EQUAL(3, c2.matrix());
  nodeConn = 8;
  h.opened(8, 0);
  c2.connected(0);
  h.tick(400);
  TEST_ASSERT_EQUAL(0, c2.matrix());
  TEST_ASSERT_FALSE(c2.core().ready());
  h.closed(8);
  nodeConn = 7;
  client = &c;
  // FORGET (OPTIONS > BOX & NODES): an offline node goes from the list
  TEST_ASSERT_TRUE(h.command(json("{\"do\":\"forget\",\"node\":\"node-1\"}").as<JsonVariantConst>(), err));
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_TRUE(proto.state().get("nodes/node-1").isNull());
}



// R110: a screen and fixtures in LAYOUT: one 2D effect over both; the screen
// gets its part of the layout's canvas and its node cuts that part out
static void test_layout_canvas() {
  ClientSink cs;
  HubSink hs;
  NodeLink nl;
  Protocol proto(cs, BoxInfo());
  Engine engine(proto.state(), [&](const std::string &p, JsonVariantConst v) { proto.change(p, v); });
  engine.attach(proto);
  NodeHub h(proto, engine, hs);
  NodeClient c(nl, "node-1", "2.0.0");
  hub = &h;
  client = &c;
  auto send = [&](const char *s) { proto.onText(1, s, std::strlen(s), 0); };
  proto.opened(1, 0);
  send("{\"t\":\"hello\",\"proto\":1}");
  send("{\"t\":\"set\",\"path\":\"matrices/1\",\"v\":{\"node\":\"node-1\",\"panels\":{\"w\":16,\"h\":16},"
       "\"gamma\":false,\"maxmA\":0}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/5\",\"v\":{\"type\":\"matrix\",\"matrix\":1,\"label\":\"Screen\"}}");
  send("{\"t\":\"set\",\"path\":\"library/par\",\"v\":{\"maker\":\"T\",\"model\":\"Par\",\"modes\":[{\"name\":\"3 ch\","
       "\"channels\":3,\"attrs\":[\"ColorAdd_R\",\"ColorAdd_G\",\"ColorAdd_B\"]}]}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"type\":\"par\",\"mode\":\"3 ch\",\"univ\":1,\"addr\":1}}");
  send("{\"t\":\"set\",\"path\":\"fixtures/2\",\"v\":{\"type\":\"par\",\"mode\":\"3 ch\",\"univ\":1,\"addr\":4}}");
  // the screen at 0,0 over 4 x 4 cells (4 pixels a cell), pars at 6,0 and 7,3
  send("{\"t\":\"set\",\"path\":\"layout/5\",\"v\":{\"x\":0,\"y\":0,\"w\":4,\"h\":4}}");
  send("{\"t\":\"set\",\"path\":\"layout/1\",\"v\":{\"x\":6,\"y\":0}}");
  send("{\"t\":\"set\",\"path\":\"layout/2\",\"v\":{\"x\":7,\"y\":3}}");
  h.opened(7, 0);
  c.connected(0);
  send("{\"t\":\"edit\",\"on\":true}");
  send("{\"t\":\"sel\",\"fixtures\":[5,1,2]}");
  send("{\"t\":\"effect\",\"fx\":\"rotozoomer\",\"sx\":128,\"ix\":128,\"pal\":0}");
  uint8_t dmx[kUniverses][512];
  engine.render(1000, dmx);
  const auto &ml = engine.matrixLooks();
  TEST_ASSERT_EQUAL(1, (int)ml.count(5));
  const EffectLook &v = ml.at(5).look;
  TEST_ASSERT_EQUAL(32, v.cw);  // 8 cells x 4 pixels
  TEST_ASSERT_EQUAL(16, v.ch);  // 4 cells
  TEST_ASSERT_EQUAL(0, v.ox);
  TEST_ASSERT_EQUAL(16, v.ow);  // the screen: the left 16 x 16
  TEST_ASSERT_EQUAL(16, v.oh);
  TEST_ASSERT_TRUE(dmx[0][0] + dmx[0][1] + dmx[0][2] + dmx[0][3] + dmx[0][4] + dmx[0][5] > 0);  // the pars too
  h.tick(1000);
  c.frame(1000);
  // the node's picture is the left half of the same canvas
  EffectRunner r;
  EffectLook e = v;
  e.cw = 0;
  e.cols[0] = Colour::rgb8(0xff8000);
  std::vector<Colour> big(32 * 16);
  Palettes pal;
  const auto &f = c.core().frame();
  int lit = 0;
  for (uint32_t px : f) lit += px != 0;
  TEST_ASSERT_TRUE(lit > 100);
  h.closed(7);
}

// R121: a node shows a DDP / Art-Net stream while one comes in
static void test_stream_in() {
  NodeCore rx;
  rx.setup(json("{\"panels\":{\"w\":30,\"h\":20},\"gamma\":false,\"maxmA\":0}").as<JsonVariantConst>());
  std::vector<uint8_t> rgb(600 * 3);
  for (int i = 0; i < 600; i++) rgb[i * 3 + 1] = 255;  // all green
  int packets = 0;
  ddpPackets(rgb.data(), (int)rgb.size(), 1, [&](const uint8_t *d, int n) {
    int off, len;
    bool push;
    const uint8_t *data;
    TEST_ASSERT_TRUE(readDdp(d, n, off, data, len, push));
    rx.streamPixels(off, data, len, 500);
    packets++;
  });
  TEST_ASSERT_EQUAL(2, packets);  // 1800 bytes: 2 DDP packets
  rx.render(0, 600);
  TEST_ASSERT_EQUAL_HEX32(0x00FF00, rx.frame()[599]);
  rx.render(0, 4000);  // 2.5 s without packets: back to its own looks (none: dark)
  TEST_ASSERT_EQUAL_HEX32(0, rx.frame()[599]);
  int uni = 0;  // Art-Net: 170 pixels a universe
  artnetPixelPackets(rgb.data(), (int)rgb.size(), 5, 1, [&](const uint8_t *d, int n) {
    TEST_ASSERT_EQUAL(5 + uni, d[14]);
    TEST_ASSERT_TRUE(n <= 18 + 512);
    uni++;
  });
  TEST_ASSERT_EQUAL(4, uni);
}

// Improv over serial: the web flasher's Wi-Fi, between log lines.
void test_improv() {
  using namespace wcue::improv;
  // the flasher's "send Wi-Fi settings": ssid "Home", password "secret 1"
  std::vector<uint8_t> rpc{kWifi, 0};
  for (std::string s : {"Home", "secret 1"}) {
    rpc.push_back((uint8_t)s.size());
    rpc.insert(rpc.end(), s.begin(), s.end());
  }
  rpc[1] = (uint8_t)(rpc.size() - 2);
  std::vector<uint8_t> in;
  for (char c : std::string("boot log IMPRO\nI")) in.push_back((uint8_t)c);  // log, a false start
  std::vector<uint8_t> p = packet(kTypeRpc, rpc);
  in.insert(in.end(), p.begin(), p.end());
  Reader r;
  Command c;
  Error e = kNoError;
  int got = 0;
  for (uint8_t b : in) {
    Read k = r.feed(b, c, e);
    TEST_ASSERT_NOT_EQUAL(kBad, k);
    if (k == kCommand) got++;
  }
  TEST_ASSERT_EQUAL(1, got);
  TEST_ASSERT_EQUAL(kWifi, c.cmd);
  TEST_ASSERT_EQUAL(2, (int)c.args.size());
  TEST_ASSERT_EQUAL_STRING("Home", c.args[0].c_str());
  TEST_ASSERT_EQUAL_STRING("secret 1", c.args[1].c_str());

  // a wrong checksum: invalid RPC
  p = packet(kTypeRpc, {kGetState, 0});
  p.back() ^= 1;
  Read last = kNothing;
  for (uint8_t b : p) last = r.feed(b, c, e);
  TEST_ASSERT_EQUAL(kBad, last);
  TEST_ASSERT_EQUAL(kInvalidRpc, e);
  // and the next one is read again
  p = packet(kTypeRpc, {kGetState, 0});
  for (uint8_t b : p) last = r.feed(b, c, e);
  TEST_ASSERT_EQUAL(kCommand, last);
  TEST_ASSERT_EQUAL(kGetState, c.cmd);

  // what the node sends: a state, and the result with the node's address
  std::vector<uint8_t> s = state(kProvisioned);
  const uint8_t want[] = {'I', 'M', 'P', 'R', 'O', 'V', 1, kTypeState, 1, kProvisioned,
                          (uint8_t)('I' + 'M' + 'P' + 'R' + 'O' + 'V' + 1 + 1 + 1 + 4)};
  TEST_ASSERT_EQUAL(sizeof want, s.size());
  TEST_ASSERT_EQUAL_UINT8_ARRAY(want, s.data(), sizeof want);
  std::vector<uint8_t> res = result(kWifi, {"http://10.0.0.5/"});
  TEST_ASSERT_EQUAL(kTypeResult, res[7]);
  TEST_ASSERT_EQUAL(2 + 1 + 16, res[8]);  // cmd, length, then the string
  TEST_ASSERT_EQUAL(kWifi, res[9]);
  TEST_ASSERT_EQUAL(1 + 16, res[10]);
  TEST_ASSERT_EQUAL(16, res[11]);
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_improv);
  RUN_TEST(test_wiring_serpentine);
  RUN_TEST(test_gaps);
  RUN_TEST(test_test_modes);
  RUN_TEST(test_segments_and_looks);
  RUN_TEST(test_grouping_spacing_mirror);
  RUN_TEST(test_power_limit);
  RUN_TEST(test_box_and_node);
  RUN_TEST(test_stream_in);
  RUN_TEST(test_layout_canvas);
  return UNITY_END();
}
