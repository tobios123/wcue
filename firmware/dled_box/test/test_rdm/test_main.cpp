// RDM (lib/rdm) against simulated fixtures: packets, discovery with
// collisions, reading what a fixture is, setting its address and mode,
// identify. Run: python -m platformio test -e native -f test_rdm

#include <unity.h>

#include <ArduinoJson.h>

#include <map>
#include <string.h>

#include "rdm.h"
#include "rdm_sim.h"

using namespace dled::rdm;

static const Uid kSelf{0x7FF0, 0x00000001};

// steps until idle (with a guard); the number of steps
static int run(Controller &c, int guard = 20000) {
  int n = 0;
  while (c.step() && ++n < guard) {
  }
  TEST_ASSERT_LESS_THAN(guard, n);
  return n;
}

static std::string cmd(Controller &c, const char *json) {
  JsonDocument d;
  deserializeJson(d, json);
  return c.command(d.as<JsonVariantConst>());
}

void setUp() {}
void tearDown() {}

void test_packet_round_trip() {
  uint8_t pd[3] = {1, 2, 3}, buf[64];
  size_t n = build(buf, Uid{0x1234, 0x56789ABC}, kSelf, 7, 1, kGet, kDeviceInfo, pd, 3);
  TEST_ASSERT_EQUAL(29, n);
  Packet p;
  TEST_ASSERT_TRUE(parse(buf, n, p));
  TEST_ASSERT_TRUE(p.dst == (Uid{0x1234, 0x56789ABC}));
  TEST_ASSERT_TRUE(p.src == kSelf);
  TEST_ASSERT_EQUAL(7, p.tn);
  TEST_ASSERT_EQUAL(kGet, p.cc);
  TEST_ASSERT_EQUAL(kDeviceInfo, p.pid);
  TEST_ASSERT_EQUAL(3, p.pdl);
  TEST_ASSERT_EQUAL(3, p.pd[2]);
  // a break (0) and noise before it are skipped
  uint8_t noisy[80] = {0x00, 0x13, 0xCC};
  memcpy(noisy + 3, buf, n);
  TEST_ASSERT_TRUE(parse(noisy, n + 3, p));
  buf[10] ^= 1;  // one bit wrong: the checksum says no
  TEST_ASSERT_FALSE(parse(buf, n, p));
  TEST_ASSERT_FALSE(parse(buf, 20, p));
}

void test_uid_text() {
  Uid u;
  TEST_ASSERT_TRUE(Uid::parse("7ff1:0010002a", u));
  TEST_ASSERT_EQUAL_HEX16(0x7FF1, u.man);
  TEST_ASSERT_EQUAL_HEX32(0x0010002A, u.dev);
  TEST_ASSERT_EQUAL_STRING("7ff1:0010002a", u.str().c_str());
  TEST_ASSERT_FALSE(Uid::parse("7ff1-0010002a", u));
  TEST_ASSERT_FALSE(Uid::parse("7ff1:0010002", u));
}

void test_dub_reply_and_collision() {
  uint8_t a[24], b[24];
  encodeDub(Uid{0x7FF1, 0x00000005}, a);
  encodeDub(Uid{0x7FF2, 0x80000000}, b);
  Uid u;
  TEST_ASSERT_TRUE(parseDub(a, 24, u));
  TEST_ASSERT_EQUAL_HEX32(5, u.dev);
  uint8_t mix[24];
  for (int i = 0; i < 24; i++) mix[i] = a[i] | b[i];
  TEST_ASSERT_FALSE(parseDub(mix, 24, u));
  TEST_ASSERT_FALSE(parseDub(a, 10, u));  // cut short
}

void test_find_reads_every_fixture() {
  SimLine line = SimLine::demo(12);
  Controller c(line, kSelf);
  TEST_ASSERT_EQUAL_STRING("", cmd(c, "{\"do\":\"find\"}").c_str());
  TEST_ASSERT_TRUE(c.busy());
  int steps = run(c);
  TEST_ASSERT_FALSE(c.busy());
  TEST_ASSERT_EQUAL(12, (int)c.devices().size());
  TEST_ASSERT_LESS_THAN(600, steps);  // ~3 ms each on a real line
  for (const SimDevice &s : line.devices) {
    const Device *d = nullptr;
    for (const Device &x : c.devices())
      if (x.uid == s.uid) d = &x;
    TEST_ASSERT_NOT_NULL(d);
    TEST_ASSERT_EQUAL_STRING(s.maker.c_str(), d->maker.c_str());
    TEST_ASSERT_EQUAL_STRING(s.model.c_str(), d->model.c_str());
    TEST_ASSERT_EQUAL_STRING(s.noLabel ? "" : s.label.c_str(), d->label.c_str());
    TEST_ASSERT_EQUAL(s.footprint(), d->footprint);
    TEST_ASSERT_EQUAL(s.addr, d->addr);
    TEST_ASSERT_EQUAL(s.mode, d->mode);
    TEST_ASSERT_EQUAL((int)s.modes.size(), (int)d->modeList.size());
    TEST_ASSERT_EQUAL_STRING(s.modes.back().name.c_str(), d->modeList.back().name.c_str());
    TEST_ASSERT_EQUAL(s.modes.back().footprint, d->modeList.back().footprint);
    TEST_ASSERT_TRUE(d->err.empty());
  }
  for (size_t i = 1; i < c.devices().size(); i++) TEST_ASSERT_TRUE(c.devices()[i - 1].uid < c.devices()[i].uid);
  TEST_ASSERT_TRUE(c.takeChanged(1000));
  TEST_ASSERT_FALSE(c.takeChanged(1001));
  // while busy: at most every 500 ms
  cmd(c, "{\"do\":\"find\"}");
  c.step();
  TEST_ASSERT_FALSE(c.takeChanged(1200));
  TEST_ASSERT_TRUE(c.takeChanged(1500));
  run(c);
  TEST_ASSERT_TRUE(c.takeChanged(1501));  // idle again: at once
}

void test_find_neighbours_none_and_a_broken_one() {
  SimLine line = SimLine::demo(3);
  line.devices[1].uid = Uid{line.devices[0].uid.man, line.devices[0].uid.dev + 1};  // uids next to each other
  line.devices[2].noMute = true;                                                     // never takes the mute
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  TEST_ASSERT_EQUAL(3, (int)c.devices().size());

  SimLine empty;
  Controller e(empty, kSelf);
  cmd(e, "{\"do\":\"find\"}");
  TEST_ASSERT_LESS_THAN(5, run(e));
  TEST_ASSERT_EQUAL(0, (int)e.devices().size());

  // a second find keeps a fixture that has gone, as missing; it comes back
  line.devices[0].deaf = true;
  line.devices[1].addr = 42;  // set at the fixture meanwhile
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  TEST_ASSERT_EQUAL(3, (int)c.devices().size());
  int missing = 0;
  for (const Device &d : c.devices()) {
    if (d.uid == line.devices[0].uid) {
      TEST_ASSERT_TRUE(d.missing);
      missing++;
    } else {
      TEST_ASSERT_FALSE(d.missing);
    }
    if (d.uid == line.devices[1].uid) TEST_ASSERT_EQUAL(42, d.addr);  // read again
  }
  TEST_ASSERT_EQUAL(1, missing);
  line.devices[0].deaf = false;
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  for (const Device &d : c.devices()) TEST_ASSERT_FALSE(d.missing);
  // gone again: forget drops it; a fresh find starts from nothing
  line.devices[0].deaf = true;
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  TEST_ASSERT_EQUAL_STRING("", cmd(c, "{\"do\":\"forget\"}").c_str());
  TEST_ASSERT_EQUAL(2, (int)c.devices().size());
  line.devices.push_back(line.devices[1]);
  line.devices.back().uid.dev += 100;
  cmd(c, "{\"do\":\"find\",\"fresh\":true}");
  run(c);
  TEST_ASSERT_EQUAL(3, (int)c.devices().size());
}

void test_set_address_and_mode() {
  SimLine line = SimLine::demo(3);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  const SimDevice &s = line.devices[2];  // the bar: 3 modes
  std::string set = "{\"do\":\"set\",\"uid\":\"" + s.uid.str() + "\",\"addr\":101,\"mode\":3}";
  TEST_ASSERT_EQUAL_STRING("", cmd(c, set.c_str()).c_str());
  run(c);
  TEST_ASSERT_EQUAL(101, s.addr);
  TEST_ASSERT_EQUAL(3, s.mode);
  for (const Device &d : c.devices())
    if (d.uid == s.uid) {
      TEST_ASSERT_EQUAL(101, d.addr);
      TEST_ASSERT_EQUAL(3, d.mode);
      TEST_ASSERT_EQUAL(28, d.footprint);  // read back after the mode
    }
  // address only
  set = "{\"do\":\"set\",\"uid\":\"" + s.uid.str() + "\",\"addr\":200}";
  cmd(c, set.c_str());
  run(c);
  TEST_ASSERT_EQUAL(200, s.addr);
  TEST_ASSERT_EQUAL(3, s.mode);
}

void test_identify_one_at_a_time() {
  SimLine line = SimLine::demo(3);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  std::string a = line.devices[0].uid.str(), b = line.devices[1].uid.str();
  cmd(c, ("{\"do\":\"identify\",\"uid\":\"" + a + "\",\"on\":true}").c_str());
  run(c);
  TEST_ASSERT_TRUE(line.devices[0].identify);
  cmd(c, ("{\"do\":\"identify\",\"uid\":\"" + b + "\",\"on\":true}").c_str());
  run(c);
  TEST_ASSERT_FALSE(line.devices[0].identify);
  TEST_ASSERT_TRUE(line.devices[1].identify);
  cmd(c, ("{\"do\":\"identify\",\"uid\":\"" + b + "\",\"on\":false}").c_str());
  run(c);
  TEST_ASSERT_FALSE(line.devices[1].identify);
  for (const Device &d : c.devices()) TEST_ASSERT_FALSE(d.identify);
}

void test_errors() {
  SimLine line = SimLine::demo(2);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  std::string u = line.devices[0].uid.str();
  TEST_ASSERT_EQUAL_STRING("missing", cmd(c, "{\"do\":\"set\",\"uid\":\"0001:00000001\",\"addr\":5}").c_str());
  TEST_ASSERT_EQUAL_STRING("value", cmd(c, "{\"do\":\"set\",\"uid\":\"nope\",\"addr\":5}").c_str());
  TEST_ASSERT_EQUAL_STRING("value", cmd(c, ("{\"do\":\"set\",\"uid\":\"" + u + "\",\"addr\":600}").c_str()).c_str());
  TEST_ASSERT_EQUAL_STRING("value", cmd(c, ("{\"do\":\"set\",\"uid\":\"" + u + "\",\"mode\":9}").c_str()).c_str());
  TEST_ASSERT_EQUAL_STRING("value", cmd(c, "{\"do\":\"dance\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("", cmd(c, "{\"do\":\"get\"}").c_str());
  line.devices[0].deaf = true;  // unplugged after the find
  cmd(c, ("{\"do\":\"set\",\"uid\":\"" + u + "\",\"addr\":5}").c_str());
  run(c);
  TEST_ASSERT_EQUAL_STRING("no answer", c.devices()[0].uid == line.devices[0].uid ? c.devices()[0].err.c_str()
                                                                                  : c.devices()[1].err.c_str());
}

void test_json() {
  SimLine line = SimLine::demo(2);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  JsonDocument d;
  c.json(d);
  TEST_ASSERT_FALSE(d["busy"].as<bool>());
  TEST_ASSERT_EQUAL(2, d["devices"].size());
  JsonVariantConst first = d["devices"][0];
  TEST_ASSERT_EQUAL(13, strlen(first["uid"] | ""));
  TEST_ASSERT_TRUE(first["modes"].size() >= 2);
  TEST_ASSERT_TRUE(first["footprint"].as<int>() > 0);
  TEST_ASSERT_EQUAL(0x1234, first["modelId"].as<int>());
}

// the fixtures named as real ones: the model id tells two makes of fixture
// apart, two modes with the same channel count keep their own names
void test_real_named() {
  SimLine line = SimLine::real(5);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  TEST_ASSERT_EQUAL(5, (int)c.devices().size());
  for (const SimDevice &s : line.devices) {
    const Device *d = c.device(s.uid);
    TEST_ASSERT_NOT_NULL(d);
    TEST_ASSERT_EQUAL(s.modelId, d->modelId);
    TEST_ASSERT_EQUAL(s.modes.size(), d->modeList.size());
    for (size_t i = 0; i < s.modes.size(); i++)
      TEST_ASSERT_EQUAL_STRING(s.modes[i].name.c_str(), d->modeList[i].name.c_str());
  }
}

static const Param *par(const Device &d, const char *name) {
  for (const Param &p : d.params)
    if (p.name == name) return &p;
  return nullptr;
}

static const Device &dev(Controller &c, const Uid &u) {
  for (const Device &d : c.devices())
    if (d.uid == u) return d;
  TEST_FAIL_MESSAGE("no such device");
  return c.devices()[0];
}

// Settings: the list comes in parts (ACK_OVERFLOW); standard ones by the
// box's table, selectors with their names, the maker's own by description;
// set within range, read back; shown-only ones refused.
void test_settings() {
  SimLine line = SimLine::demo(2);
  Controller c(line, kSelf);
  cmd(c, "{\"do\":\"find\"}");
  run(c);
  const SimDevice &sp = line.devices[0], &ss = line.devices[1];
  std::string u = sp.uid.str(), us = ss.uid.str();
  TEST_ASSERT_EQUAL_STRING("", cmd(c, ("{\"do\":\"read\",\"uid\":\"" + u + "\"}").c_str()).c_str());
  run(c);
  const Device &dp = dev(c, sp.uid);
  TEST_ASSERT_TRUE(dp.read);
  TEST_ASSERT_EQUAL(8, (int)dp.params.size());  // 7 listed (2 parts) + Software
  const Param *curve = par(dp, "Dimmer curve");
  TEST_ASSERT_NOT_NULL(curve);
  TEST_ASSERT_EQUAL('c', curve->kind);
  TEST_ASSERT_EQUAL(1, curve->first);
  TEST_ASSERT_EQUAL(1, (int)curve->value);
  TEST_ASSERT_EQUAL(4, (int)curve->options.size());
  TEST_ASSERT_EQUAL_STRING("S-curve", curve->options[3].c_str());
  TEST_ASSERT_EQUAL_STRING("25 kHz", par(dp, "PWM frequency")->options[3].c_str());
  TEST_ASSERT_EQUAL_STRING("Smooth", par(dp, "Response time")->options[1].c_str());
  TEST_ASSERT_EQUAL(200, (int)par(dp, "Display level")->value);
  TEST_ASSERT_EQUAL(1234, (int)par(dp, "Device hours")->value);
  TEST_ASSERT_FALSE(par(dp, "Device hours")->canSet);
  TEST_ASSERT_EQUAL_STRING("1.4.2", par(dp, "Software")->text.c_str());
  TEST_ASSERT_EQUAL_STRING("Par 1", par(dp, "Name")->text.c_str());
  const Param *fan = par(dp, "Fan mode");
  TEST_ASSERT_NOT_NULL(fan);
  TEST_ASSERT_TRUE(fan->canSet);
  TEST_ASSERT_EQUAL(2, (int)fan->max);

  auto set = [&](const std::string &uid, int pid, const std::string &v) {
    return cmd(c, ("{\"do\":\"param\",\"uid\":\"" + uid + "\",\"pid\":" + std::to_string(pid) + ",\"value\":" + v + "}").c_str());
  };
  TEST_ASSERT_EQUAL_STRING("", set(u, kCurve, "3").c_str());
  run(c);
  TEST_ASSERT_EQUAL(3, (int)line.devices[0].vals.at(kCurve));
  TEST_ASSERT_EQUAL(3, (int)par(dev(c, sp.uid), "Dimmer curve")->value);  // read back
  TEST_ASSERT_EQUAL_STRING("value", set(u, kCurve, "5").c_str());
  TEST_ASSERT_EQUAL_STRING("value", set(u, 0x8001, "3").c_str());
  TEST_ASSERT_EQUAL_STRING("", set(u, 0x8001, "2").c_str());
  TEST_ASSERT_EQUAL_STRING("value", set(u, kDeviceHours, "1").c_str());
  TEST_ASSERT_EQUAL_STRING("value", set(u, 0x7777, "1").c_str());
  TEST_ASSERT_EQUAL_STRING("", set(u, kDeviceLabel, "\"Front left\"").c_str());
  run(c);
  TEST_ASSERT_EQUAL(2, (int)line.devices[0].vals.at(0x8001));
  TEST_ASSERT_EQUAL_STRING("Front left", line.devices[0].label.c_str());
  TEST_ASSERT_EQUAL_STRING("Front left", dev(c, sp.uid).label.c_str());

  // the spot: switches, a signed sensor with a unit (shown only)
  cmd(c, ("{\"do\":\"read\",\"uid\":\"" + us + "\"}").c_str());
  run(c);
  const Device &ds = dev(c, ss.uid);
  const Param *temp = par(ds, "Head temperature");
  TEST_ASSERT_NOT_NULL(temp);
  TEST_ASSERT_EQUAL(41, (int)temp->value);
  TEST_ASSERT_EQUAL(-40, (int)temp->min);
  TEST_ASSERT_EQUAL_STRING("°C", temp->unit.c_str());
  TEST_ASSERT_FALSE(temp->canSet);
  TEST_ASSERT_EQUAL('b', par(ds, "Pan invert")->kind);
  TEST_ASSERT_EQUAL_STRING("Auto", par(ds, "Display invert")->options[2].c_str());
  TEST_ASSERT_EQUAL(2, (int)par(ds, "Display invert")->value);
  TEST_ASSERT_EQUAL_STRING("", set(us, kPanInvert, "1").c_str());
  run(c);
  TEST_ASSERT_EQUAL(1, (int)line.devices[1].vals.at(kPanInvert));
  TEST_ASSERT_EQUAL(1, (int)par(dev(c, ss.uid), "Pan invert")->value);

  JsonDocument d;
  c.json(d);
  JsonArrayConst ps = d["devices"][0]["params"];
  TEST_ASSERT_TRUE(ps.size() >= 8);
  bool sawChoice = false;
  for (JsonVariantConst p : ps)
    if (std::string(p["kind"] | "") == "choice") sawChoice = p["options"].size() > 0;
  TEST_ASSERT_TRUE(sawChoice);
}

// --- two DMX outputs --------------------------------------------------------

// Works both lines as the box does, a turn a frame; the turns each had.
static std::map<int, int> run(Lines &l, int guard = 20000) {
  std::map<int, int> turns;
  while (int u = l.turn()) {
    turns[u]++;
    for (int i = 0; i < 4 && l.step(u); i++) {
    }
    TEST_ASSERT_TRUE_MESSAGE(--guard > 0, "never done");
  }
  return turns;
}

static std::string cmd(Lines &l, const std::string &json) {
  JsonDocument d;
  deserializeJson(d, json);
  return l.command(d.as<JsonVariantConst>());
}

// "uid univ[ missing]" of each fixture in the list
static std::string told(const Lines &l) {
  JsonDocument d;
  l.json(d);
  std::string out;
  for (JsonVariantConst v : d["devices"].as<JsonArrayConst>())
    out += std::string(v["uid"] | "") + " " + std::to_string(v["univ"] | 0) + (v["missing"] | false ? " missing" : "") + "\n";
  return out;
}

void test_two_lines_find_and_set() {
  SimLine one = SimLine::demo(5), two;
  two.devices.assign(one.devices.begin() + 3, one.devices.end());
  one.devices.resize(3);
  Lines l;
  TEST_ASSERT_TRUE(l.empty());
  l.add(one, 1, kSelf);
  l.add(two, 2, kSelf);
  TEST_ASSERT_EQUAL(0, l.turn());
  TEST_ASSERT_EQUAL_STRING("", cmd(l, "{\"do\":\"find\"}").c_str());
  TEST_ASSERT_TRUE(l.busy());
  // turns: neither line waits for the other's find to end
  int a = l.turn(), b = l.turn();
  TEST_ASSERT_TRUE(a != b && a && b);
  std::map<int, int> turns = run(l);
  TEST_ASSERT_TRUE(turns[1] > 1 && turns[2] > 1);

  JsonDocument d;
  l.json(d);
  TEST_ASSERT_FALSE(d["busy"] | true);
  TEST_ASSERT_EQUAL(5, (int)d["devices"].size());
  int on[3] = {};
  for (JsonVariantConst v : d["devices"].as<JsonArrayConst>()) on[v["univ"] | 0]++;
  TEST_ASSERT_EQUAL(3, on[1]);
  TEST_ASSERT_EQUAL(2, on[2]);

  // a command reaches the line its fixture is on, and only that one
  int before = one.transactions;
  std::string u = two.devices[1].uid.str();
  TEST_ASSERT_EQUAL_STRING("", cmd(l, "{\"do\":\"set\",\"uid\":\"" + u + "\",\"addr\":321}").c_str());
  turns = run(l);
  TEST_ASSERT_EQUAL(321, two.devices[1].addr);
  TEST_ASSERT_EQUAL(before, one.transactions);
  TEST_ASSERT_EQUAL(0, turns[1]);
  TEST_ASSERT_EQUAL_STRING("missing", cmd(l, "{\"do\":\"identify\",\"uid\":\"1234:00000001\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("value", cmd(l, "{\"do\":\"identify\"}").c_str());
}

void test_two_lines_one_flashes() {
  SimLine one = SimLine::demo(2), two;
  two.devices.push_back(one.devices[1]);
  one.devices.pop_back();
  Lines l;
  l.add(one, 1, kSelf);
  l.add(two, 2, kSelf);
  cmd(l, "{\"do\":\"find\"}");
  run(l);
  cmd(l, "{\"do\":\"identify\",\"uid\":\"" + one.devices[0].uid.str() + "\",\"on\":true}");
  run(l);
  TEST_ASSERT_TRUE(one.devices[0].identify && !two.devices[0].identify);
  cmd(l, "{\"do\":\"identify\",\"uid\":\"" + two.devices[0].uid.str() + "\",\"on\":true}");
  run(l);
  TEST_ASSERT_TRUE(!one.devices[0].identify && two.devices[0].identify);
}

// A fixture plugged into the other output: after a find it is there, once.
void test_moved_to_the_other_line() {
  SimLine one = SimLine::demo(2), two;
  Lines l;
  l.add(one, 1, kSelf);
  l.add(two, 2, kSelf);
  cmd(l, "{\"do\":\"find\"}");
  run(l);
  std::string a = one.devices[0].uid.str(), b = one.devices[1].uid.str();
  two.devices.push_back(one.devices[1]);
  one.devices.pop_back();
  cmd(l, "{\"do\":\"find\"}");
  run(l);
  std::string s = told(l);
  TEST_ASSERT_TRUE(s.find(a + " 1\n") != std::string::npos);
  TEST_ASSERT_TRUE(s.find(b + " 2\n") != std::string::npos);
  TEST_ASSERT_TRUE(s.find("missing") == std::string::npos);
  TEST_ASSERT_EQUAL_STRING("", cmd(l, "{\"do\":\"set\",\"uid\":\"" + b + "\",\"addr\":77}").c_str());
  run(l);
  TEST_ASSERT_EQUAL(77, two.devices[0].addr);
  // unplugged there too: missing, then forgotten
  two.devices.clear();
  cmd(l, "{\"do\":\"find\"}");
  run(l);
  TEST_ASSERT_TRUE(told(l).find(b + " 2 missing\n") != std::string::npos);
  cmd(l, "{\"do\":\"forget\"}");
  TEST_ASSERT_EQUAL_STRING((a + " 1\n").c_str(), told(l).c_str());
  TEST_ASSERT_TRUE(l.takeChanged(100000));  // the apps hear of a forget
  TEST_ASSERT_FALSE(l.takeChanged(100001));
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_packet_round_trip);
  RUN_TEST(test_uid_text);
  RUN_TEST(test_dub_reply_and_collision);
  RUN_TEST(test_find_reads_every_fixture);
  RUN_TEST(test_find_neighbours_none_and_a_broken_one);
  RUN_TEST(test_set_address_and_mode);
  RUN_TEST(test_identify_one_at_a_time);
  RUN_TEST(test_errors);
  RUN_TEST(test_json);
  RUN_TEST(test_real_named);
  RUN_TEST(test_settings);
  RUN_TEST(test_two_lines_find_and_set);
  RUN_TEST(test_two_lines_one_flashes);
  RUN_TEST(test_moved_to_the_other_line);
  return UNITY_END();
}
