// The box's own settings: PIN (R118), DMX input (R114), backup / restore
// (R119). Run: python -m platformio test -e native

#include <unity.h>

#include <ArduinoJson.h>

#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "box_settings.h"
#include "dmx_input.h"
#include "proto.h"
#include "show_engine.h"
#include "shows.h"

using namespace wcue;

struct Sink1 : Sink {
  std::vector<std::string> texts;
  void text(int, const std::string &m) override { texts.push_back(m); }
  void binary(int, const uint8_t *, size_t) override {}
  void close(int) override {}
  std::string lastCode() {
    JsonDocument d;
    deserializeJson(d, texts.back());
    return d["t"] == "err" ? std::string(d["code"] | "") : std::string("ok");
  }
};
struct MemShows : ShowFiles {
  std::map<std::string, std::string> f;
  std::vector<std::string> list() override {
    std::vector<std::string> o;
    for (auto &k : f) o.push_back(k.first);
    return o;
  }
  bool read(const std::string &n, std::string &out) override {
    if (!f.count(n)) return false;
    out = f[n];
    return true;
  }
  bool write(const std::string &n, const std::string &d) override { return f[n] = d, true; }
  bool remove(const std::string &n) override { return f.erase(n) > 0; }
  bool rename(const std::string &a, const std::string &b) override {
    f[b] = f[a];
    return f.erase(a) > 0;
  }
};

static Sink1 *sink;
static Protocol *proto;
static Engine *engine;
static void send(int c, const char *s) { proto->onText(c, s, std::strlen(s), 0); }

void setUp() {
  sink = new Sink1();
  proto = new Protocol(*sink, BoxInfo());
  engine = new Engine(proto->state(), [](const std::string &p, JsonVariantConst v) { proto->change(p, v); });
  engine->attach(*proto);
  for (int c : {1, 2}) {
    proto->opened(c, 0);
    send(c, "{\"t\":\"hello\",\"proto\":1}");
  }
}
void tearDown() {
  delete engine;
  delete proto;
  delete sink;
}

static void test_pin() {
  int saved = 0;
  proto->onSettings = [&] { saved++; };
  send(1, "{\"t\":\"box\",\"do\":\"pin\",\"pin\":\"1234\",\"id\":1}");
  TEST_ASSERT_EQUAL_STRING("ok", sink->lastCode().c_str());
  TEST_ASSERT_TRUE(proto->state().get("box/pinSet").as<bool>());
  TEST_ASSERT_TRUE(saved > 0);
  // client 2: PATCH is locked, PLAYBACK / EDIT are not
  send(2, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"label\":\"x\"},\"id\":2}");
  TEST_ASSERT_EQUAL_STRING("pin", sink->lastCode().c_str());
  send(2, "{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"label\":\"x\"},\"id\":3}");
  TEST_ASSERT_EQUAL_STRING("ok", sink->lastCode().c_str());
  send(2, "{\"t\":\"pin\",\"pin\":\"0000\",\"id\":4}");
  TEST_ASSERT_EQUAL_STRING("pin", sink->lastCode().c_str());
  send(2, "{\"t\":\"pin\",\"pin\":\"1234\",\"id\":5}");
  send(2, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"label\":\"x\"},\"id\":6}");
  TEST_ASSERT_EQUAL_STRING("ok", sink->lastCode().c_str());
  // the PIN is not in what clients see
  std::string all;
  serializeJson(proto->state().doc(), all);
  TEST_ASSERT_TRUE(all.find("1234") == std::string::npos);
  // R113: the reset button: DHCP again and no PIN
  send(1, "{\"t\":\"set\",\"path\":\"box\",\"v\":{\"dhcp\":false,\"ip\":\"10.0.0.9\",\"name\":\"Stage\"}}");
  saved = 0;
  resetNetworkAndPin(*proto);
  TEST_ASSERT_TRUE(proto->state().get("box/dhcp").as<bool>());
  TEST_ASSERT_FALSE(proto->state().get("box/pinSet").as<bool>());
  TEST_ASSERT_EQUAL_STRING("Stage", proto->state().get("box/name").as<const char *>());
  TEST_ASSERT_TRUE(saved > 0);
  JsonDocument d;
  boxSettingsJson(*proto, d);
  TEST_ASSERT_TRUE(d["pin"].isNull());
}

// which library type an RDM model is (the app's PATCH > RDM): kept with the
// box's settings, so for every show and after a restart
static void test_rdm_links_kept() {
  JsonDocument v;
  deserializeJson(v, "{\"rdmLinks\":{\"02e2:0005\":{\"maker\":\"CLF\",\"type\":\"clf--yara\",\"modes\":{\"4\":\"11 ch\"}}}}");
  TEST_ASSERT_EQUAL_STRING("", proto->state().set("box", v.as<JsonVariantConst>(), true).c_str());
  JsonDocument saved;
  boxSettingsJson(*proto, saved);
  TEST_ASSERT_EQUAL_STRING("clf--yara", saved["rdmLinks"]["02e2:0005"]["type"] | "");
  JsonDocument none;
  deserializeJson(none, "{\"rdmLinks\":{}}");
  proto->state().set("box", none.as<JsonVariantConst>(), true);
  loadBoxSettings(*proto, saved.as<JsonVariantConst>());
  TEST_ASSERT_EQUAL_STRING("11 ch", proto->state().get("box/rdmLinks/02e2:0005/modes/4") | "");
  JsonDocument bad;
  deserializeJson(bad, "{\"rdmLinks\":7}");
  TEST_ASSERT_EQUAL_STRING("value", proto->state().set("box", bad.as<JsonVariantConst>(), true).c_str());
}

// the show name lives on after the command's own JSON is gone (ArduinoJson
// 7.2 kept a pointer to it: garbage in the snapshot on the box)
static void test_show_name_kept() {
  MemShows files;
  {
    JsonDocument c;
    deserializeJson(c, "{\"do\":\"new\",\"name\":\"Gig 42\"}");
    TEST_ASSERT_EQUAL_STRING("", showCommand(*proto, files, c.as<JsonVariantConst>()).c_str());
  }
  JsonDocument junk;
  for (int i = 0; i < 50; i++) junk["k" + std::to_string(i)] = std::string(40, 'y');
  TEST_ASSERT_EQUAL_STRING("Gig 42", proto->state().get("show/name").as<const char *>());
}

// `keep`: a copy only when the current show isn't the same as its show file;
// no file is written over, the show and its name stay
static void test_show_keep() {
  MemShows files;
  auto cmd = [&](const char *json) {
    JsonDocument c;
    deserializeJson(c, json);
    return showCommand(*proto, files, c.as<JsonVariantConst>());
  };
  cmd("{\"do\":\"new\",\"name\":\"Gig\"}");
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());  // no file yet: its own name
  TEST_ASSERT_EQUAL(1, (int)files.list().size());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());  // the same: nothing
  TEST_ASSERT_EQUAL(1, (int)files.list().size());
  std::string before, after;
  files.read("Gig", before);
  send(1, "{\"t\":\"set\",\"path\":\"groups/1\",\"v\":{\"name\":\"G\"}}");
  proto->state().doc()["show"]["dirty"] = false;  // as after a restart
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());
  files.read("Gig", after);
  TEST_ASSERT_EQUAL_STRING(before.c_str(), after.c_str());
  TEST_ASSERT_TRUE(files.read("Gig kept", after));
  TEST_ASSERT_TRUE(after.find("\"G\"") != std::string::npos);
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());  // "Gig kept" has it already
  TEST_ASSERT_EQUAL(2, (int)files.list().size());
  send(1, "{\"t\":\"set\",\"path\":\"groups/1\",\"v\":{\"name\":\"H\"}}");
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());
  TEST_ASSERT_TRUE(files.read("Gig kept (2)", after));
  TEST_ASSERT_EQUAL_STRING("Gig", proto->state().get("show/name").as<const char *>());
  // save_as with free: beside another show's file, and the same one twice is one file
  for (int i = 0; i < 2; i++) {
    TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"save_as\",\"name\":\"Gig\",\"free\":true}").c_str());
    TEST_ASSERT_EQUAL_STRING("Gig (2)", proto->state().get("show/name").as<const char *>());
    TEST_ASSERT_EQUAL(4, (int)files.list().size());
  }
  files.read("Gig", after);
  TEST_ASSERT_EQUAL_STRING(before.c_str(), after.c_str());
}

// The box runs show commands without its lock: the files (seconds on the
// flash) are only touched while it is free, the state only while it is held,
// and it is never taken twice. What changes during a save stays "changed".
static void test_show_files_without_lock() {
  static bool held;
  held = false;
  struct Files : MemShows {
    std::function<void()> onWrite;
    static void free() { TEST_ASSERT_FALSE_MESSAGE(held, "a file used with the lock held"); }
    std::vector<std::string> list() override { return free(), MemShows::list(); }
    bool read(const std::string &n, std::string &o) override { return free(), MemShows::read(n, o); }
    bool write(const std::string &n, const std::string &d) override {
      free();
      if (onWrite) onWrite();
      return MemShows::write(n, d);
    }
    bool remove(const std::string &n) override { return free(), MemShows::remove(n); }
    bool rename(const std::string &a, const std::string &b) override { return free(), MemShows::rename(a, b); }
    size_t size(const std::string &n) override { return free(), MemShows::size(n); }
    uint32_t saved(const std::string &) override { return free(), 0; }
  } files;
  int pushes = 0;
  auto cmd = [&](const char *json) {
    JsonDocument c;
    deserializeJson(c, json);
    return showCommand(*proto, files, c.as<JsonVariantConst>(), [&](const std::function<void()> &f) {
      TEST_ASSERT_FALSE_MESSAGE(held, "the lock taken twice");
      held = true;
      size_t before = sink->texts.size();
      f();
      pushes += (int)(sink->texts.size() - before);
      held = false;
    });
  };
  size_t all = sink->texts.size();
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"new\",\"name\":\"Gig\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"save\"}").c_str());
  TEST_ASSERT_FALSE(proto->state().get("show/dirty") | true);
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"save_as\",\"name\":\"Gig 2\",\"free\":true}").c_str());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"keep\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"rename\",\"name\":\"Gig 2\",\"to\":\"Gig 3\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("Gig 3", proto->state().get("show/name").as<const char *>());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"open\",\"name\":\"Gig\"}").c_str());
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"remove\",\"name\":\"Gig 3\"}").c_str());
  TEST_ASSERT_EQUAL((int)(sink->texts.size() - all), pushes);  // the apps hear only with the lock held
  files.onWrite = [] { send(1, "{\"t\":\"set\",\"path\":\"groups/1\",\"v\":{\"name\":\"late\"}}"); };
  TEST_ASSERT_EQUAL_STRING("", cmd("{\"do\":\"save\"}").c_str());
  TEST_ASSERT_TRUE(proto->state().get("show/dirty") | false);
  TEST_ASSERT_TRUE(files.f["Gig"].find("late") == std::string::npos);
}

// the box asks this before it runs a show command itself
static void test_show_allowed() {
  JsonDocument c;
  deserializeJson(c, "{\"t\":\"show\",\"do\":\"save\"}");
  TEST_ASSERT_EQUAL_STRING("", proto->showAllowed(1, c.as<JsonVariantConst>(), 0).c_str());
  TEST_ASSERT_EQUAL_STRING("hello", proto->showAllowed(77, c.as<JsonVariantConst>(), 0).c_str());
  proto->setPin("1234");
  TEST_ASSERT_EQUAL_STRING("pin", proto->showAllowed(1, c.as<JsonVariantConst>(), 0).c_str());
  proto->setPin("");
}

// a client that connects while loop() holds an older clock reading is not
// dropped (the time difference went "negative": a huge unsigned number)
static void test_new_client_not_dropped() {
  proto->opened(3, 50000);
  const char *h = "{\"t\":\"hello\",\"proto\":1}";
  proto->onText(3, h, std::strlen(h), 50000);
  proto->tick(49990);
  TEST_ASSERT_EQUAL(1, proto->clients());  // 1 and 2 (silent since 0) go; 3 stays
}

// no memory for a change: it is left out, the clients get a snapshot later
static void test_no_room_then_snapshot() {
  bool roomy = false;
  proto->canSend = [&](size_t) { return roomy; };
  sink->texts.clear();
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/9\",\"v\":{\"label\":\"Far\"}}");
  for (auto &t : sink->texts) TEST_ASSERT_TRUE(t.find("Far") == std::string::npos);
  proto->resyncMissed();  // still no room: nothing
  for (auto &t : sink->texts) TEST_ASSERT_TRUE(t.find("snapshot") == std::string::npos);
  roomy = true;
  proto->resyncMissed();
  int snaps = 0;
  for (auto &t : sink->texts) snaps += t.find("\"snapshot\"") != std::string::npos && t.find("Far") != std::string::npos;
  TEST_ASSERT_EQUAL(2, snaps);  // both clients
  JsonDocument d;
  TEST_ASSERT_FALSE(deserializeJson(d, sink->texts.back()));
  sink->texts.clear();
  proto->resyncMissed();  // owed no more
  TEST_ASSERT_EQUAL(0, (int)sink->texts.size());
  proto->canSend = nullptr;
}

// OPTIONS > SHOW FILES: the names and their sizes
static void test_show_sizes() {
  MemShows files;
  files.f["Gig"] = std::string(1234, 'x');
  publishShows(*proto, files);
  TEST_ASSERT_EQUAL_STRING("Gig", proto->state().get("box/shows").as<JsonArrayConst>()[0].as<const char *>());
  TEST_ASSERT_EQUAL(1234, proto->state().get("box/showSizes/Gig").as<int>());
}

static void test_dmx_input() {
  send(1, "{\"t\":\"set\",\"path\":\"input\",\"v\":{\"source\":\"artnet\",\"universe\":0,\"map\":["
          "{\"ch\":1,\"do\":\"go\",\"pb\":1},{\"ch\":2,\"do\":\"blackout\"}]}}");
  send(1, "{\"t\":\"set\",\"path\":\"playbacks/1\",\"v\":{\"cues\":[{\"n\":1,\"values\":{}}]}}");
  DmxInput in(*proto, *engine);
  uint8_t pkt[18 + 512] = {'A', 'r', 't', '-', 'N', 'e', 't', 0, 0x00, 0x50, 0, 14, 1, 0, 0, 0, 2, 0};
  pkt[18] = 255;  // ch 1 up: GO
  TEST_ASSERT_TRUE(in.packet(pkt, sizeof pkt, true, 10));
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());
  TEST_ASSERT_TRUE(in.packet(pkt, sizeof pkt, true, 20));  // still up: no second GO
  TEST_ASSERT_EQUAL(1, proto->state().get("live/playbacks/1/cue").as<int>());
  pkt[19] = 200;  // ch 2: blackout
  in.packet(pkt, sizeof pkt, true, 30);
  TEST_ASSERT_TRUE(proto->state().get("live/blackout").as<bool>());
  pkt[14] = 3;  // another universe: ignored
  TEST_ASSERT_FALSE(in.packet(pkt, sizeof pkt, true, 40));
}

static void test_backup_restore() {
  MemShows files;
  files.f["Old"] = "{\"name\":\"Old\",\"fixtures\":{}}";
  send(1, "{\"t\":\"set\",\"path\":\"box\",\"v\":{\"name\":\"Stage left\"}}");
  send(1, "{\"t\":\"set\",\"path\":\"fixtures/3\",\"v\":{\"label\":\"PAR\"}}");
  JsonDocument b;
  backupJson(*proto, files, b);
  TEST_ASSERT_EQUAL_STRING("Stage left", b["box"]["name"]);
  TEST_ASSERT_EQUAL_STRING("PAR", b["show"]["fixtures"]["3"]["label"]);
  TEST_ASSERT_TRUE(b["shows"]["Old"].is<JsonObject>());
  // another box
  Sink1 s2;
  Protocol p2(s2, BoxInfo());
  MemShows f2;
  TEST_ASSERT_EQUAL_STRING("", restoreBackup(p2, f2, b.as<JsonVariantConst>()).c_str());
  TEST_ASSERT_EQUAL_STRING("Stage left", p2.state().get("box/name"));
  TEST_ASSERT_EQUAL_STRING("PAR", p2.state().get("fixtures/3/label"));
  TEST_ASSERT_TRUE(f2.f.count("Old") == 1);
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_pin);
  RUN_TEST(test_rdm_links_kept);
  RUN_TEST(test_show_name_kept);
  RUN_TEST(test_show_keep);
  RUN_TEST(test_show_files_without_lock);
  RUN_TEST(test_show_allowed);
  RUN_TEST(test_new_client_not_dropped);
  RUN_TEST(test_no_room_then_snapshot);
  RUN_TEST(test_show_sizes);
  RUN_TEST(test_dmx_input);
  RUN_TEST(test_backup_restore);
  return UNITY_END();
}
