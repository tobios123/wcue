// The WCUE LED protocol (lib/proto) without a network: a fake transport records
// what the box would send. Run: python -m platformio test -e native

#include <unity.h>

#include <ArduinoJson.h>

#include <map>
#include <string>
#include <vector>

#include "proto.h"

using namespace wcue;

struct FakeSink : Sink {
  std::map<int, std::vector<std::string>> texts;
  std::map<int, std::vector<std::vector<uint8_t>>> bins;
  std::vector<int> closed;
  void text(int c, const std::string &m) override { texts[c].push_back(m); }
  void binary(int c, const uint8_t *d, size_t n) override { bins[c].emplace_back(d, d + n); }
  void close(int c) override { closed.push_back(c); }
  JsonDocument last(int c) {
    JsonDocument d;
    deserializeJson(d, texts[c].back());
    return d;
  }
  // every message of type [t] sent to [c]
  std::vector<JsonDocument> of(int c, const char *t) {
    std::vector<JsonDocument> out;
    for (auto &m : texts[c]) {
      JsonDocument d;
      deserializeJson(d, m);
      if (std::string(d["t"] | "") == t) out.push_back(d);
    }
    return out;
  }
};

static FakeSink *sink;
static Protocol *proto;

static void send(int c, const char *json, uint32_t now = 0) { proto->onText(c, json, strlen(json), now); }
static void join(int c) {
  proto->opened(c, 0);
  send(c, "{\"t\":\"hello\",\"app\":\"test\",\"proto\":1}");
}

void setUp() {
  sink = new FakeSink();
  BoxInfo info;
  info.name = "Test box";
  info.board = "native";
  proto = new Protocol(*sink, info);
}
void tearDown() {
  delete proto;
  delete sink;
}

static void test_hello_welcome_snapshot() {
  join(1);
  auto w = sink->of(1, "welcome");
  TEST_ASSERT_EQUAL(1, (int)w.size());
  TEST_ASSERT_EQUAL(kProtoVersion, w[0]["proto"].as<int>());
  TEST_ASSERT_EQUAL_STRING("Test box", w[0]["box"]["name"]);
  auto s = sink->of(1, "snapshot");
  TEST_ASSERT_EQUAL(1, (int)s.size());
  TEST_ASSERT_TRUE(s[0]["state"]["fixtures"].is<JsonObject>());
  TEST_ASSERT_FALSE(s[0]["state"]["live"]["locked"].as<bool>());
}

static void test_nothing_before_hello() {
  proto->opened(1, 0);
  send(1, "{\"t\":\"get\",\"id\":3}");
  JsonDocument d = sink->last(1);
  TEST_ASSERT_EQUAL_STRING("err", d["t"]);
  TEST_ASSERT_EQUAL_STRING("hello", d["code"]);
}

static void test_newer_proto_refused() {
  proto->opened(1, 0);
  send(1, "{\"t\":\"hello\",\"proto\":99}");
  TEST_ASSERT_EQUAL_STRING("proto", sink->last(1)["code"]);
  TEST_ASSERT_EQUAL(0, (int)sink->of(1, "welcome").size());
}

static void test_set_pushes_to_every_client() {
  join(1);
  join(2);
  uint32_t rev = proto->state().rev();
  send(1, "{\"t\":\"set\",\"id\":7,\"path\":\"fixtures/12\",\"v\":{\"label\":\"PAR 5\",\"univ\":1,\"addr\":33}}");
  TEST_ASSERT_EQUAL(1, (int)sink->of(1, "ok").size());
  for (int c : {1, 2}) {
    auto ch = sink->of(c, "changed");
    TEST_ASSERT_EQUAL(1, (int)ch.size());
    TEST_ASSERT_EQUAL_STRING("fixtures/12", ch[0]["path"]);
    TEST_ASSERT_EQUAL(33, ch[0]["v"]["addr"].as<int>());
    TEST_ASSERT_EQUAL(rev + 1, ch[0]["rev"].as<uint32_t>());
  }
  TEST_ASSERT_TRUE(proto->state().doc()["show"]["dirty"].as<bool>());
}

static void test_set_merges_fields() {
  join(1);
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"label\":\"A\",\"addr\":1}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"addr\":9}}");
  JsonVariantConst f = proto->state().get("fixtures/1");
  TEST_ASSERT_EQUAL_STRING("A", f["label"]);
  TEST_ASSERT_EQUAL(9, f["addr"].as<int>());
}

static void test_bad_values_named() {
  join(1);
  send(1, "{\"t\":\"set\",\"id\":1,\"path\":\"fixtures/1\",\"v\":{\"addr\":600}}");
  JsonDocument d = sink->last(1);
  TEST_ASSERT_EQUAL_STRING("value", d["code"]);
  TEST_ASSERT_EQUAL_STRING("addr", d["field"]);
  send(1, "{\"t\":\"set\",\"id\":2,\"path\":\"live\",\"v\":{\"blackout\":true}}");
  TEST_ASSERT_EQUAL_STRING("path", sink->last(1)["code"]);
  send(1, "{\"t\":\"set\",\"id\":3,\"path\":\"box\",\"v\":{\"fw\":\"9\"}}");
  TEST_ASSERT_EQUAL_STRING("value", sink->last(1)["code"]);
  TEST_ASSERT_EQUAL(0, (int)sink->of(1, "changed").size());
}

static void test_del_pushes_null() {
  join(1);
  send(1, "{\"t\":\"set\",\"path\":\"groups/2\",\"v\":{\"name\":\"FRONT\",\"fixtures\":[5,6]}}");
  send(1, "{\"t\":\"del\",\"id\":4,\"path\":\"groups/2\"}");
  auto ch = sink->of(1, "changed");
  TEST_ASSERT_TRUE(ch.back()["v"].isNull());
  TEST_ASSERT_TRUE(proto->state().get("groups/2").isNull());
}

static void test_address_clash_locks() {
  join(1);
  send(1, "{\"t\":\"set\",\"id\":1,\"path\":\"library/par\",\"v\":{\"modes\":[{\"name\":\"8 ch\",\"channels\":0}]}}");
  TEST_ASSERT_EQUAL_STRING("channels", sink->last(1)["field"]);  // a mode needs 1-512 channels
  send(1, "{\"t\":\"set\",\"path\":\"library/par\",\"v\":{\"maker\":\"G\",\"model\":\"Par\",\"modes\":[{\"name\":\"8 ch\",\"channels\":8}]}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"type\":\"par\",\"mode\":\"8 ch\",\"addr\":1}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/2\",\"v\":{\"type\":\"par\",\"mode\":\"8 ch\",\"addr\":5}}");
  TEST_ASSERT_TRUE(proto->state().doc()["live"]["locked"].as<bool>());
  TEST_ASSERT_EQUAL(2, (int)proto->state().get("live/clashes").size());
  send(1, "{\"t\":\"pb\",\"id\":9,\"pb\":1,\"do\":\"go\"}");
  TEST_ASSERT_EQUAL_STRING("locked", sink->last(1)["code"]);
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/2\",\"v\":{\"addr\":9}}");
  TEST_ASSERT_FALSE(proto->state().doc()["live"]["locked"].as<bool>());
  // every push, the clash list and the lock among them, is rev + 1: no gap
  // a client would answer with a snapshot request
  long prev = -1;
  int pushes = 0;
  for (const std::string &m : sink->texts[1]) {
    JsonDocument d;
    deserializeJson(d, m);
    if (d["t"] != "changed") continue;
    long rev = d["rev"].as<long>();
    if (prev >= 0) TEST_ASSERT_EQUAL(prev + 1, rev);
    prev = rev;
    pushes++;
  }
  TEST_ASSERT_TRUE(pushes >= 6);  // the sets, clashes twice, locked twice
}

static void test_selection_tools() {
  join(1);
  for (int i = 1; i <= 4; i++) {
    std::string m = "{\"t\":\"set\",\"path\":\"fixtures/" + std::to_string(i) + "\",\"v\":{\"addr\":" + std::to_string(i * 10) + "}}";
    send(1, m.c_str());
  }
  send(1, "{\"t\":\"set\",\"path\":\"groups/1\",\"v\":{\"name\":\"G\",\"fixtures\":[3,4]}}");
  send(1, "{\"t\":\"sel\",\"do\":\"all\"}");
  TEST_ASSERT_EQUAL(4, (int)proto->state().get("programmer/selection/fixtures").size());
  send(1, "{\"t\":\"sel\",\"do\":\"odd\"}");
  JsonVariantConst s = proto->state().get("programmer/selection/fixtures");
  TEST_ASSERT_EQUAL(2, (int)s.size());
  TEST_ASSERT_EQUAL(1, s[0].as<int>());
  TEST_ASSERT_EQUAL(3, s[1].as<int>());
  send(1, "{\"t\":\"sel\",\"do\":\"invert\"}");
  TEST_ASSERT_EQUAL(2, proto->state().get("programmer/selection/fixtures")[0].as<int>());
  send(1, "{\"t\":\"sel\",\"fixtures\":[],\"groups\":[1]}");
  s = proto->state().get("programmer/selection/fixtures");
  TEST_ASSERT_EQUAL(2, (int)s.size());
  TEST_ASSERT_EQUAL(3, s[0].as<int>());
  send(1, "{\"t\":\"sel\",\"fixtures\":[4]}");
  send(1, "{\"t\":\"sel\",\"do\":\"next\"}");
  TEST_ASSERT_EQUAL(1, proto->state().get("programmer/selection/fixtures")[0].as<int>());  // wraps
}

static void test_programmer_record_load_go() {
  join(1);
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"addr\":1}}");
  send(1, "{\"t\":\"sel\",\"fixtures\":[1]}");
  send(1, "{\"t\":\"prog\",\"set\":{\"1\":{\"Dimmer\":65535,\"ColorAdd_B\":40000}}}");
  send(1, "{\"t\":\"prog\",\"id\":5,\"set\":{\"1\":{\"Dimmer\":70000}}}");
  TEST_ASSERT_EQUAL_STRING("value", sink->last(1)["code"]);
  send(1, "{\"t\":\"fx\",\"kind\":\"colour\",\"fx\":\"steps3\",\"size\":45875}");
  send(1, "{\"t\":\"cue\",\"pb\":1,\"do\":\"record\"}");
  JsonVariantConst q = proto->state().get("playbacks/1/cues/1");
  TEST_ASSERT_EQUAL(1, q["n"].as<int>());
  TEST_ASSERT_EQUAL(40000, q["values"]["1"]["ColorAdd_B"].as<int>());
  TEST_ASSERT_EQUAL_STRING("steps3", q["fx"][0]["fx"]);
  send(1, "{\"t\":\"prog\",\"do\":\"clear_all\"}");
  TEST_ASSERT_EQUAL(0, (int)proto->state().get("programmer/values").size());
  send(1, "{\"t\":\"cue\",\"pb\":1,\"do\":\"load\",\"cue\":1}");
  TEST_ASSERT_EQUAL(65535, proto->state().get("programmer/values/1/Dimmer").as<int>());
  TEST_ASSERT_EQUAL(1, proto->state().get("programmer/loaded/cue").as<int>());
  send(1, "{\"t\":\"pb\",\"pb\":1,\"do\":\"go\"}");
  TEST_ASSERT_TRUE(proto->state().get("live/playbacks/1/running").as<bool>());
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());
  send(1, "{\"t\":\"pb\",\"do\":\"release_all\"}");
  TEST_ASSERT_FALSE(proto->state().get("live/playbacks/1/running").as<bool>());
}

static void test_insert_keeps_order() {
  join(1);
  send(1, "{\"t\":\"cue\",\"pb\":2,\"do\":\"record\",\"cue\":1}");
  send(1, "{\"t\":\"cue\",\"pb\":2,\"do\":\"record\",\"cue\":3}");
  send(1, "{\"t\":\"cue\",\"pb\":2,\"do\":\"insert\",\"cue\":2}");
  JsonVariantConst c = proto->state().get("playbacks/2/cues");
  TEST_ASSERT_EQUAL(3, (int)c.size());
  TEST_ASSERT_EQUAL(2, c[1]["n"].as<int>());
  send(1, "{\"t\":\"cue\",\"pb\":2,\"do\":\"delete\",\"cue\":2}");
  TEST_ASSERT_EQUAL(2, (int)proto->state().get("playbacks/2/cues").size());
  // ADD: a new, empty cue, even with values in the programmer
  send(1, "{\"t\":\"sel\",\"fixtures\":[1]}");
  send(1, "{\"t\":\"prog\",\"set\":{\"1\":{\"Dimmer\":1000}}}");
  send(1, "{\"t\":\"cue\",\"pb\":2,\"do\":\"add\",\"cue\":4}");
  c = proto->state().get("playbacks/2/cues");
  TEST_ASSERT_EQUAL(3, (int)c.size());
  TEST_ASSERT_EQUAL(4, c[2]["n"].as<int>());
  TEST_ASSERT_EQUAL(0, (int)c[2]["values"].size());
  send(1, "{\"t\":\"prog\",\"do\":\"clear_all\"}");
}

static void test_positions() {
  join(1);
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/8\",\"v\":{\"addr\":100}}");
  send(1, "{\"t\":\"sel\",\"fixtures\":[8]}");
  send(1, "{\"t\":\"prog\",\"set\":{\"8\":{\"Pan\":40000,\"Tilt\":22000}}}");
  send(1, "{\"t\":\"pos\",\"do\":\"store\",\"n\":1,\"name\":\"Drums\"}");
  TEST_ASSERT_EQUAL(40000, proto->state().get("positions/1/pan/8").as<int>());
  send(1, "{\"t\":\"prog\",\"do\":\"clear_all\"}");
  send(1, "{\"t\":\"pos\",\"do\":\"recall\",\"n\":1,\"mode\":\"fixtures\"}");
  TEST_ASSERT_EQUAL(22000, proto->state().get("programmer/values/8/Tilt").as<int>());
  TEST_ASSERT_EQUAL(8, proto->state().get("programmer/selection/fixtures")[0].as<int>());
  // a fan of two heads (9 then 8), then VALUE and BY ORDER on other heads
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/9\",\"v\":{\"addr\":120}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/10\",\"v\":{\"addr\":140}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/11\",\"v\":{\"addr\":160}}");
  send(1, "{\"t\":\"sel\",\"fixtures\":[9,8]}");
  send(1, "{\"t\":\"prog\",\"set\":{\"9\":{\"Pan\":1000,\"Tilt\":2000},\"8\":{\"Pan\":3000,\"Tilt\":4000}}}");
  send(1, "{\"t\":\"pos\",\"do\":\"store\",\"n\":2,\"name\":\"Fan\"}");
  send(1, "{\"t\":\"prog\",\"do\":\"clear_all\"}");
  send(1, "{\"t\":\"sel\",\"fixtures\":[10,11]}");
  send(1, "{\"t\":\"pos\",\"do\":\"recall\",\"n\":2,\"mode\":\"value\"}");  // one aim to both
  TEST_ASSERT_EQUAL(1000, proto->state().get("programmer/values/10/Pan").as<int>());
  TEST_ASSERT_EQUAL(1000, proto->state().get("programmer/values/11/Pan").as<int>());
  send(1, "{\"t\":\"pos\",\"do\":\"recall\",\"n\":2,\"mode\":\"order\"}");  // the fan, in order
  TEST_ASSERT_EQUAL(1000, proto->state().get("programmer/values/10/Pan").as<int>());
  TEST_ASSERT_EQUAL(3000, proto->state().get("programmer/values/11/Pan").as<int>());
  TEST_ASSERT_EQUAL(4000, proto->state().get("programmer/values/11/Tilt").as<int>());
  send(1, "{\"t\":\"pos\",\"do\":\"swap\",\"n\":1,\"with\":5}");
  TEST_ASSERT_TRUE(proto->state().get("positions/1").isNull());
  TEST_ASSERT_EQUAL_STRING("Drums", proto->state().get("positions/5/name"));
}

static void test_fader_frames() {
  join(1);
  int got = 0;
  proto->onFader = [&](int pb, uint8_t kind, uint16_t v) {
    if (pb == 3 && kind == 0 && v == 50000) got++;
  };
  const uint8_t f[] = {kFaders, 2, 0, 3, 0, 0, 0x50, 0xc3, 3, 0, 1, 0x00, 0x40};
  proto->onBinary(1, f, sizeof f, 0);
  TEST_ASSERT_EQUAL(1, got);
  TEST_ASSERT_EQUAL(50000, proto->fader(3));
  TEST_ASSERT_EQUAL(0x4000, proto->speedKnob(3));
}

static void test_subscriptions() {
  join(1);
  join(2);
  send(2, "{\"t\":\"sub\",\"live\":false,\"dmx\":[1],\"audio\":true}");
  uint8_t dmx[512] = {7};
  proto->sendDmx(1, dmx);
  proto->sendLive({{1, 65535, 0, 2, 1}});
  uint8_t bands[16] = {};
  proto->sendAudio(100, 1, 0, bands);
  TEST_ASSERT_EQUAL(1, (int)sink->bins[1].size());  // live only
  TEST_ASSERT_EQUAL(kLive, sink->bins[1][0][0]);
  TEST_ASSERT_EQUAL(2, (int)sink->bins[2].size());  // dmx + audio
  TEST_ASSERT_EQUAL(kDmx, sink->bins[2][0][0]);
  TEST_ASSERT_EQUAL(7, sink->bins[2][0][2]);
  TEST_ASSERT_EQUAL(kAudio, sink->bins[2][1][0]);
}

// R118: wrong PINs: after 5 in a row every try is refused for 30 s
static void test_pin_tries_limited() {
  proto->setPin("1234");
  for (int i = 0; i < 5; i++) TEST_ASSERT_FALSE(proto->pinOk("0000", 1000));
  TEST_ASSERT_FALSE(proto->pinOk("1234", 2000));   // blocked, even the right one
  TEST_ASSERT_TRUE(proto->pinOk("1234", 32000));   // 30 s later
  TEST_ASSERT_FALSE(proto->pinOk("0000", 33000));  // the count starts again
  TEST_ASSERT_TRUE(proto->pinOk("1234", 33001));
  proto->setPin("");
  TEST_ASSERT_TRUE(proto->pinOk("", 34000));
}

static void test_ping_and_drop() {
  join(1);
  proto->tick(5000);
  TEST_ASSERT_EQUAL_STRING("ping", sink->last(1)["t"]);
  send(1, "{\"t\":\"pong\"}", 6000);
  proto->tick(20000);
  TEST_ASSERT_EQUAL(0, (int)sink->closed.size());
  proto->tick(21001);
  TEST_ASSERT_EQUAL(1, (int)sink->closed.size());
  TEST_ASSERT_EQUAL(0, proto->clients());
}

static void test_unknown_ignored_and_show_json() {
  join(1);
  size_t before = sink->texts[1].size();
  send(1, "{\"t\":\"future_thing\",\"id\":1}");
  TEST_ASSERT_EQUAL(before, sink->texts[1].size());
  send(1, "{\"t\":\"set\",\"path\":\"groups/1\",\"v\":{\"name\":\"G\"}}");
  JsonDocument show;
  proto->state().showJson(show);
  TEST_ASSERT_EQUAL_STRING("G", show["groups"]["1"]["name"]);
  TEST_ASSERT_TRUE(show["live"].isNull());
  StateStore other;
  other.loadShow(show.as<JsonVariantConst>());
  TEST_ASSERT_EQUAL_STRING("G", other.get("groups/1/name"));
  TEST_ASSERT_FALSE(other.doc()["show"]["dirty"].as<bool>());
}

// writeShow (saving straight into a file) gives the same JSON as showJson
static void test_write_show_streams() {
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/7\",\"v\":{\"label\":\"Sören\",\"univ\":1,\"addr\":9}}");
  JsonDocument a;
  proto->state().showJson(a);
  std::string want, got;
  serializeJson(a, want);
  int pieces = 0;
  TEST_ASSERT_TRUE(proto->state().writeShow([&](const uint8_t *d, size_t n) { return pieces++, got.append((const char *)d, n), true; }));
  TEST_ASSERT_EQUAL_STRING(want.c_str(), got.c_str());
  std::string named;
  proto->state().writeShow([&](const uint8_t *d, size_t n) { return named.append((const char *)d, n), true; }, "Gig");
  JsonDocument b;
  TEST_ASSERT_FALSE(deserializeJson(b, named));
  TEST_ASSERT_EQUAL_STRING("Gig", b["name"].as<const char *>());
}

// A client back after a drop (hello "resume"): only the pushes it missed,
// no snapshot; another box start, a gap or a whole new show: a snapshot.
static void test_resume_after_drop() {
  join(1);
  uint32_t epoch = sink->of(1, "welcome")[0]["epoch"].as<uint32_t>();
  TEST_ASSERT_TRUE(epoch != 0);
  send(1, "{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"name\":\"A\"}}");
  uint32_t rev = proto->state().rev();
  proto->closed(1);
  // meanwhile another client changes two things
  join(2);
  send(2, "{\"t\":\"set\",\"path\":\"playbacks/2\",\"v\":{\"name\":\"B\"}}");
  send(2, "{\"t\":\"set\",\"path\":\"playbacks/3\",\"v\":{\"name\":\"C\"}}");
  // back: the two pushes it missed, in order
  proto->opened(3, 0);
  char hello[160];
  snprintf(hello, sizeof hello, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}", (unsigned)epoch,
           (unsigned)rev);
  send(3, hello);
  auto w = sink->of(3, "welcome");
  TEST_ASSERT_TRUE(w[0]["resume"].as<bool>());
  TEST_ASSERT_EQUAL(0, (int)sink->of(3, "snapshot").size());
  auto ch = sink->of(3, "changed");
  TEST_ASSERT_EQUAL(2, (int)ch.size());
  TEST_ASSERT_EQUAL(rev + 1, ch[0]["rev"].as<uint32_t>());
  TEST_ASSERT_EQUAL_STRING("playbacks/2", ch[0]["path"]);
  TEST_ASSERT_EQUAL_STRING("playbacks/3", ch[1]["path"]);

  // up to date: neither a push nor a snapshot
  proto->opened(4, 0);
  snprintf(hello, sizeof hello, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}", (unsigned)epoch,
           (unsigned)proto->state().rev());
  send(4, hello);
  TEST_ASSERT_TRUE(sink->of(4, "welcome")[0]["resume"].as<bool>());
  TEST_ASSERT_EQUAL(0, (int)sink->of(4, "snapshot").size());
  TEST_ASSERT_EQUAL(0, (int)sink->of(4, "changed").size());

  // another box start (epoch): a snapshot
  proto->opened(5, 0);
  snprintf(hello, sizeof hello, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}",
           (unsigned)(epoch + 7), (unsigned)rev);
  send(5, hello);
  TEST_ASSERT_FALSE(sink->of(5, "welcome")[0]["resume"].as<bool>());
  TEST_ASSERT_EQUAL(1, (int)sink->of(5, "snapshot").size());

  // a revision from the future (another box at the same epoch): a snapshot
  proto->opened(6, 0);
  snprintf(hello, sizeof hello, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}", (unsigned)epoch,
           (unsigned)(proto->state().rev() + 5));
  send(6, hello);
  TEST_ASSERT_EQUAL(1, (int)sink->of(6, "snapshot").size());

  // a whole new show (resync): a new epoch, the old one gets a snapshot
  proto->resync();
  uint32_t after = proto->state().rev();
  proto->opened(7, 0);
  snprintf(hello, sizeof hello, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}", (unsigned)epoch,
           (unsigned)after);
  send(7, hello);
  TEST_ASSERT_TRUE(sink->of(7, "welcome")[0]["epoch"].as<uint32_t>() != epoch);
  TEST_ASSERT_EQUAL(1, (int)sink->of(7, "snapshot").size());
}

// More missed than the box keeps: a snapshot.
static void test_resume_too_far_back() {
  join(1);
  uint32_t epoch = sink->of(1, "welcome")[0]["epoch"].as<uint32_t>();
  uint32_t rev = proto->state().rev();
  char m[120];
  for (int i = 0; i < (int)kHistoryEntries + 20; i++) {
    snprintf(m, sizeof m, "{\"t\":\"set\",\"path\":\"playbacks/%d\",\"v\":{\"name\":\"P\"}}", 1 + i % 50);
    send(1, m);
  }
  proto->opened(2, 0);
  snprintf(m, sizeof m, "{\"t\":\"hello\",\"proto\":1,\"resume\":{\"epoch\":%u,\"rev\":%u}}", (unsigned)epoch,
           (unsigned)rev);
  send(2, m);
  TEST_ASSERT_FALSE(sink->of(2, "welcome")[0]["resume"].as<bool>());
  TEST_ASSERT_EQUAL(1, (int)sink->of(2, "snapshot").size());
}

// Live levels: every playback once a second and to a new client; between
// those only the playbacks that moved, nothing when none did.
static void test_live_only_what_moved() {
  join(1);
  std::vector<LiveLevel> lv = {{1, 0, 0, 0, 0}, {2, 0, 0, 0, 0}, {3, 0, 0, 0, 0}};
  proto->sendLive(lv);  // a new client: all three
  TEST_ASSERT_EQUAL(1, (int)sink->bins[1].size());
  TEST_ASSERT_EQUAL(3, sink->bins[1][0][5] | sink->bins[1][0][6] << 8);
  proto->sendLive(lv);  // nothing moved: nothing
  TEST_ASSERT_EQUAL(1, (int)sink->bins[1].size());
  lv[1].level = 30000;
  proto->sendLive(lv);  // playback 2 only
  TEST_ASSERT_EQUAL(2, (int)sink->bins[1].size());
  auto &f = sink->bins[1][1];
  TEST_ASSERT_EQUAL(1, f[5] | f[6] << 8);
  TEST_ASSERT_EQUAL(2, f[7] | f[8] << 8);
  TEST_ASSERT_EQUAL(30000, f[9] | f[10] << 8);
  TEST_ASSERT_EQUAL(7 + 9, (int)f.size());
  for (int i = 0; i < 10; i++) proto->sendLive(lv);  // once a second: all again
  bool all = false;
  for (auto &b : sink->bins[1])
    if ((b[5] | b[6] << 8) == 3 && &b != &sink->bins[1][0]) all = true;
  TEST_ASSERT_TRUE(all);
}

// RDM: the command goes to onRdm, the reply carries its body; without
// onRdm "busy"; with a PIN only "get" works locked; rdmChanged reaches all.
static void test_rdm_command() {
  join(1);
  join(2);
  send(1, "{\"t\":\"rdm\",\"do\":\"get\",\"id\":1}");
  TEST_ASSERT_EQUAL_STRING("busy", sink->last(1)["code"] | "");
  std::string seen;
  proto->onRdm = [&](JsonVariantConst c, std::string &body) {
    seen = c["do"] | "";
    if (seen == "get") body = "{\"busy\":false,\"devices\":[]}";
    return seen == "dance" ? std::string("value") : std::string();
  };
  send(1, "{\"t\":\"rdm\",\"do\":\"get\",\"id\":2}");
  JsonDocument r = sink->last(1);
  TEST_ASSERT_EQUAL_STRING("rdm", r["t"] | "");
  TEST_ASSERT_EQUAL(2, r["id"] | 0);
  TEST_ASSERT_TRUE(r["devices"].is<JsonArrayConst>());
  send(1, "{\"t\":\"rdm\",\"do\":\"find\",\"id\":3}");
  TEST_ASSERT_EQUAL_STRING("find", seen.c_str());
  TEST_ASSERT_EQUAL_STRING("rdm", sink->last(1)["t"] | "");
  TEST_ASSERT_EQUAL(3, sink->last(1)["id"] | 0);
  send(1, "{\"t\":\"rdm\",\"do\":\"dance\",\"id\":4}");
  TEST_ASSERT_EQUAL_STRING("value", sink->last(1)["code"] | "");

  proto->setPin("1234");
  seen.clear();
  send(2, "{\"t\":\"rdm\",\"do\":\"set\",\"uid\":\"7ff1:00000001\",\"addr\":5,\"id\":5}");
  TEST_ASSERT_EQUAL_STRING("pin", sink->last(2)["code"] | "");
  TEST_ASSERT_TRUE(seen.empty());
  send(2, "{\"t\":\"rdm\",\"do\":\"get\",\"id\":6}");
  TEST_ASSERT_EQUAL_STRING("rdm", sink->last(2)["t"] | "");

  proto->rdmChanged("{\"busy\":true,\"devices\":[]}");
  for (int c : {1, 2}) {
    JsonDocument e = sink->last(c);
    TEST_ASSERT_EQUAL_STRING("rdm", e["t"] | "");
    TEST_ASSERT_TRUE(e["busy"] | false);
    TEST_ASSERT_TRUE(e["id"].isNull());
  }
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_hello_welcome_snapshot);
  RUN_TEST(test_nothing_before_hello);
  RUN_TEST(test_newer_proto_refused);
  RUN_TEST(test_set_pushes_to_every_client);
  RUN_TEST(test_set_merges_fields);
  RUN_TEST(test_bad_values_named);
  RUN_TEST(test_del_pushes_null);
  RUN_TEST(test_address_clash_locks);
  RUN_TEST(test_selection_tools);
  RUN_TEST(test_programmer_record_load_go);
  RUN_TEST(test_insert_keeps_order);
  RUN_TEST(test_positions);
  RUN_TEST(test_fader_frames);
  RUN_TEST(test_subscriptions);
  RUN_TEST(test_ping_and_drop);
  RUN_TEST(test_pin_tries_limited);
  RUN_TEST(test_unknown_ignored_and_show_json);
  RUN_TEST(test_write_show_streams);
  RUN_TEST(test_resume_after_drop);
  RUN_TEST(test_resume_too_far_back);
  RUN_TEST(test_live_only_what_moved);
  RUN_TEST(test_rdm_command);
  return UNITY_END();
}
