// The box's fixture library (lib/proto/fixlib): packed shared files, add
// with the merge rule (rank, version), the reserve, clear, the move of a
// library from before, browsing, and the `lib` command over the protocol.
// Run: python -m platformio test -e native

#include <unity.h>

#include <ArduinoJson.h>

#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "fixlib.h"
#include "proto.h"
#include "zfile.h"

using namespace dled;

struct MemFiles : ShowFiles {
  std::map<std::string, std::string> f;
  int writes = 0;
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
  bool write(const std::string &n, const std::string &d) override { return writes++, f[n] = d, true; }
  bool remove(const std::string &n) override { return f.erase(n) > 0; }
  bool rename(const std::string &a, const std::string &b) override {
    f[b] = f[a];
    return f.erase(a) > 0;
  }
};

struct FakeSink : Sink {
  std::map<int, std::vector<std::string>> texts;
  void text(int c, const std::string &m) override { texts[c].push_back(m); }
  void binary(int, const uint8_t *, size_t) override {}
  void close(int) override {}
  JsonDocument last(int c) {
    JsonDocument d;
    deserializeJson(d, texts[c].back());
    return d;
  }
  JsonDocument lastOf(int c, const char *t) {
    JsonDocument d;
    for (auto &m : texts[c]) {
      JsonDocument x;
      deserializeJson(x, m);
      if (std::string(x["t"] | "") == t) d = x;
    }
    return d;
  }
  int count(int c, const char *t) {
    int n = 0;
    for (auto &m : texts[c]) {
      JsonDocument d;
      deserializeJson(d, m);
      n += std::string(d["t"] | "") == t;
    }
    return n;
  }
};

static MemFiles *files;
static FixLib *lib;

void setUp() {
  files = new MemFiles();
  lib = new FixLib(*files);
}
void tearDown() {
  delete lib;
  delete files;
}

static const char *kPar =
    "{\"maker\":\"Chauvet\",\"model\":\"SlimPAR 56\",\"source\":\"converted\","
    "\"modes\":[{\"name\":\"3 ch\",\"channels\":3,\"attrs\":[\"ColorAdd_R\",\"ColorAdd_G\",\"ColorAdd_B\"]}]}";

static std::string body;
static JsonDocument cmd(const std::string &json, std::string &err) {
  JsonDocument c, out;
  deserializeJson(c, json);
  LibReply r;
  err = lib->command(c.as<JsonVariantConst>(), r);
  body = r.body;
  if (err.empty()) TEST_ASSERT_FALSE_MESSAGE(deserializeJson(out, r.body), r.body.c_str());  // a JSON object
  return out;
}

static std::string addJson(const std::string &types, std::string &err) {
  cmd("{\"t\":\"lib\",\"do\":\"add\",\"types\":" + types + "}", err);
  return body;
}

static void test_file_names() {
  std::string a = FixLib::fileFor("American DJ"), b = FixLib::fileFor("American-DJ");
  TEST_ASSERT_EQUAL_STRING("american-dj", a.substr(0, a.size() - 7).c_str());
  TEST_ASSERT_TRUE(a != b);  // the same slug, another hash
  std::string longName = FixLib::fileFor("A very long maker name that goes on and on");
  TEST_ASSERT_TRUE(longName.size() <= 27);
  TEST_ASSERT_EQUAL_STRING("maker", FixLib::fileFor("***").substr(0, 5).c_str());
}

static void test_add_browse_get() {
  std::string err;
  std::string types = std::string("{\"chauvet--slimpar-56\":") + kPar +
                      ",\"robe--robin-600\":{\"maker\":\"Robe\",\"model\":\"Robin 600\",\"modes\":["
                      "{\"name\":\"Mode 1\",\"channels\":2,\"attrs\":[\"Pan\",\"Tilt\"]},"
                      "{\"name\":\"Mode 2\",\"channels\":1,\"attrs\":[\"Dimmer\"]}]}}";
  addJson(types, err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL(2, lib->makers());
  TEST_ASSERT_EQUAL(2, lib->types());
  TEST_ASSERT_EQUAL(1, (int)lib->rev());
  // the index and packed shared files (z-NN types, zm-NN models)
  for (auto &f : files->f) {
    if (f.first == "_index") continue;
    TEST_ASSERT_TRUE_MESSAGE(f.first.rfind("z-", 0) == 0 || f.first.rfind("zm-", 0) == 0, f.first.c_str());
    TEST_ASSERT_EQUAL(0, std::memcmp(f.second.data(), "\0DZ1", 4));
  }
  TEST_ASSERT_TRUE(files->f["_index"].find("fmt\t2\n") != std::string::npos);

  JsonDocument m = cmd("{\"do\":\"makers\"}", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL(2, (int)m["makers"].size());
  TEST_ASSERT_EQUAL_STRING("Chauvet", m["makers"][0]["maker"]);
  TEST_ASSERT_EQUAL(1, m["makers"][0]["n"].as<int>());
  // the digest: FNV-1a of "<id> TAB <hash> LF" per type, ids sorted
  std::string d = m["makers"][0]["digest"] | "";
  TEST_ASSERT_EQUAL(8, (int)d.size());
  JsonDocument par;
  deserializeJson(par, kPar);
  std::string line = "chauvet--slimpar-56\t" + FixLib::hashOf(par.as<JsonVariantConst>()) + "\n";
  uint32_t h = 2166136261u;
  for (char ch : line) h = (h ^ (uint8_t)ch) * 16777619u;
  char want[9];
  snprintf(want, sizeof want, "%08x", (unsigned)h);
  TEST_ASSERT_EQUAL_STRING(want, d.c_str());

  JsonDocument r = cmd("{\"do\":\"models\",\"maker\":\"Robe\"}", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL(1, (int)r["models"].size());
  TEST_ASSERT_EQUAL_STRING("robe--robin-600", r["models"][0]["id"]);
  TEST_ASSERT_EQUAL_STRING("Robin 600", r["models"][0]["model"]);
  TEST_ASSERT_EQUAL(2, r["models"][0]["modes"].as<int>());
  TEST_ASSERT_EQUAL(8, (int)std::strlen(r["models"][0]["hash"] | ""));

  JsonDocument g = cmd("{\"do\":\"get\",\"maker\":\"Robe\",\"ids\":[\"robe--robin-600\",\"nope\"]}", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL_STRING("Mode 2", g["types"]["robe--robin-600"]["modes"][1]["name"]);
  TEST_ASSERT_TRUE(g["types"]["nope"].isNull());

  cmd("{\"do\":\"get\",\"maker\":\"Robe\",\"ids\":[\"nope\"]}", err);
  TEST_ASSERT_EQUAL_STRING("missing", err.c_str());
  cmd("{\"do\":\"models\",\"maker\":\"Nobody\"}", err);
  TEST_ASSERT_EQUAL_STRING("missing", err.c_str());
  cmd("{\"do\":\"models\"}", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());

  FixLib again(*files);  // after a restart: the counts from the index
  again.begin();
  TEST_ASSERT_EQUAL(2, again.makers());
  TEST_ASSERT_EQUAL(2, again.types());
}

static void test_merge_rule() {
  std::string err;
  addJson(std::string("{\"chauvet--slimpar-56\":") + kPar + "}", err);
  int writes = files->writes;
  std::string r = addJson(std::string("{\"chauvet--slimpar-56\":") + kPar + "}", err);  // the same again
  TEST_ASSERT_TRUE(r.find("\"same\":1") != std::string::npos);
  TEST_ASSERT_EQUAL(writes, files->writes);  // nothing written
  TEST_ASSERT_EQUAL(1, (int)lib->rev());

  // a Classic import of the same model: the converted one stays
  r = addJson("{\"chauvet--slimpar-56\":{\"maker\":\"Chauvet\",\"model\":\"SlimPAR 56\",\"source\":\"classic\","
              "\"modes\":[{\"name\":\"3 ch\",\"channels\":3}]}}",
              err);
  TEST_ASSERT_TRUE(r.find("\"kept\":1") != std::string::npos);
  // the maker's own GDTF (no source): replaces it
  r = addJson("{\"chauvet--slimpar-56\":{\"maker\":\"Chauvet\",\"model\":\"SlimPAR 56\",\"gdtfId\":\"X\","
              "\"modes\":[{\"name\":\"3ch\",\"channels\":3}]}}",
              err);
  TEST_ASSERT_TRUE(r.find("\"replaced\":1") != std::string::npos);
  TEST_ASSERT_TRUE(r.find("\"changed\":[\"Chauvet\"]") != std::string::npos);
  TEST_ASSERT_EQUAL(2, (int)lib->rev());
  JsonDocument g = cmd("{\"do\":\"get\",\"maker\":\"Chauvet\",\"ids\":[\"chauvet--slimpar-56\"]}", err);
  TEST_ASSERT_EQUAL_STRING("X", g["types"]["chauvet--slimpar-56"]["gdtfId"]);
  TEST_ASSERT_EQUAL(1, lib->types());
}

static void test_pack() {
  std::string plain, packed, back;
  for (int i = 0; i < 20000; i++) plain += "line " + std::to_string(i % 97) + "\t{\"a\":" + std::to_string(i) + "}\n";
  TEST_ASSERT_TRUE(zpack(plain, packed));
  TEST_ASSERT_TRUE(packed.size() < plain.size() / 4);
  TEST_ASSERT_TRUE(zunpack(packed, back));
  TEST_ASSERT_TRUE(back == plain);
  TEST_ASSERT_TRUE(zunpack("plain\tfile\n", back));  // a file from before: as it is
  TEST_ASSERT_EQUAL_STRING("plain\tfile\n", back.c_str());
  packed[packed.size() / 2] ^= 0x55;  // broken: the check finds it
  TEST_ASSERT_FALSE(zunpack(packed, back));
  TEST_ASSERT_TRUE(zpack("", packed));
  TEST_ASSERT_TRUE(zunpack(packed, back));
  TEST_ASSERT_EQUAL(0, (int)back.size());
}

// the open library: rank 2; a newer "ver" replaces an older one of the same rank
static void test_version() {
  std::string err;
  const char *t1 = R"({"ofl--a":{"maker":"O","model":"A","source":"ofl","modes":[{"name":"m","channels":1}]}})";
  const char *t2 =
      R"({"ofl--a":{"maker":"O","model":"A2","source":"ofl","ver":20261201,"modes":[{"name":"m","channels":1}]}})";
  const char *t3 =
      R"({"ofl--a":{"maker":"O","model":"A3","source":"qlcplus","ver":20261130,"modes":[{"name":"m","channels":1}]}})";
  const char *t4 =
      R"({"ofl--a":{"maker":"O","model":"A4","source":"converted","ver":30000000,"modes":[{"name":"m","channels":1}]}})";
  addJson(t1, err);
  std::string r = addJson(t2, err);
  TEST_ASSERT_TRUE_MESSAGE(r.find("\"replaced\":1") != std::string::npos, r.c_str());
  r = addJson(t3, err);  // older: the newer stays
  TEST_ASSERT_TRUE_MESSAGE(r.find("\"kept\":1") != std::string::npos, r.c_str());
  r = addJson(t1, err);  // none: older still
  TEST_ASSERT_TRUE_MESSAGE(r.find("\"kept\":1") != std::string::npos, r.c_str());
  r = addJson(t4, err);  // a lower rank, whatever its version
  TEST_ASSERT_TRUE_MESSAGE(r.find("\"kept\":1") != std::string::npos, r.c_str());
  JsonDocument g = cmd(R"({"do":"get","maker":"O","ids":["ofl--a"]})", err);
  TEST_ASSERT_EQUAL_STRING("A2", g["types"]["ofl--a"]["model"]);
  TEST_ASSERT_TRUE(FixLib::better(2, 5, 2, 4));
  TEST_ASSERT_FALSE(FixLib::better(2, 5, 2, 5));
  TEST_ASSERT_TRUE(FixLib::better(3, 0, 2, 9));
}

// many makers share 64 files; each finds its own
static void test_many_makers() {
  std::string err, types = "{";
  for (int i = 0; i < 300; i++) {
    std::string n = std::to_string(i);
    types += std::string(i ? "," : "") + "\"m" + n + "--x\":{\"maker\":\"Maker " + n + "\",\"model\":\"X" + n +
             "\",\"modes\":[{\"name\":\"m\",\"channels\":1}]}";
  }
  addJson(types + "}", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL(300, lib->makers());
  TEST_ASSERT_EQUAL(300, lib->types());
  TEST_ASSERT_TRUE(files->f.size() <= 129);
  for (int i : {0, 77, 299}) {
    std::string n = std::to_string(i);
    JsonDocument m = cmd("{\"do\":\"models\",\"maker\":\"Maker " + n + "\"}", err);
    TEST_ASSERT_EQUAL_STRING("", err.c_str());
    TEST_ASSERT_EQUAL(1, (int)m["models"].size());
    TEST_ASSERT_EQUAL_STRING(("m" + n + "--x").c_str(), m["models"][0]["id"]);
    // m1--x is another maker's: not found under this one
    JsonDocument g = cmd("{\"do\":\"get\",\"maker\":\"Maker " + n + "\",\"ids\":[\"m" + n + "--x\",\"m1--x\"]}", err);
    TEST_ASSERT_EQUAL(1, (int)g["types"].size());
    TEST_ASSERT_EQUAL_STRING(("X" + n).c_str(), g["types"][("m" + n + "--x").c_str()]["model"]);
  }
}

// adding keeps the reserve free; not known: no guard
static void test_reserve() {
  std::string err;
  int64_t freeNow = 2000000;
  lib->reserve = 1000000;
  lib->freeSpace = [&] { return freeNow; };
  std::string big = "{\"b--1\":{\"maker\":\"B\",\"model\":\"1\",\"modes\":[{\"name\":\"m\",\"channels\":1}],\"x\":\"";
  for (int i = 0; i < 4000; i++) big += std::to_string(i * 7919 % 10007);  // ~17 kB that does not pack small
  big += "\"}}";
  addJson(big, err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  LibReply r;
  lib->clear(r);
  freeNow = 1000000 + 1000;  // the walk (after the clear) finds little room
  addJson(big, err);
  TEST_ASSERT_EQUAL_STRING("full", err.c_str());
  TEST_ASSERT_EQUAL(0, lib->types());
  freeNow = -1;
  lib->clear(r);
  addJson(big, err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
}

static void test_clear() {
  std::string err;
  addJson(std::string("{\"chauvet--slimpar-56\":") + kPar + "}", err);
  LibReply r;
  TEST_ASSERT_EQUAL_STRING("", lib->clear(r).c_str());
  TEST_ASSERT_EQUAL(0, lib->types());
  TEST_ASSERT_EQUAL(0, lib->makers());
  TEST_ASSERT_EQUAL(2, (int)lib->rev());
  TEST_ASSERT_EQUAL(1, (int)r.changed.size());
  TEST_ASSERT_EQUAL_STRING("Chauvet", r.changed[0].c_str());
  TEST_ASSERT_EQUAL(1, (int)files->f.size());  // the index
  cmd(R"({"do":"models","maker":"Chauvet"})", err);
  TEST_ASSERT_EQUAL_STRING("missing", err.c_str());
}

// an add cut short by a reset: the shared files written, the index not.
// An add of the same types puts the index right; so does a start, which
// finds _dirty and rebuilds it (a maker the index lacks by one of its types).
static void test_cut_short() {
  std::string err;
  auto noRev = [](const std::string &i) { return i.substr(i.find('\n') + 1); };
  addJson(std::string("{\"chauvet--slimpar-56\":") + kPar + "}", err);
  std::string before = files->f["_index"];
  std::string more = std::string("{\"chauvet--other\":") + kPar +
                     ",\"robe--robin\":{\"maker\":\"Robe\",\"model\":\"Robin\",\"modes\":[{\"name\":\"1\",\"channels\":1}]}}";
  addJson(more, err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_FALSE(files->f.count("_dirty"));  // gone once the index is written
  std::string good = noRev(files->f["_index"]);

  // the reset: the index from before, _dirty left
  files->f["_index"] = before;
  files->f["_dirty"] = "1";
  {
    FixLib again(*files);
    again.begin();
    TEST_ASSERT_EQUAL_STRING(good.c_str(), noRev(files->f["_index"]).c_str());
    TEST_ASSERT_EQUAL(2, again.makers());
    TEST_ASSERT_EQUAL(3, again.types());
    TEST_ASSERT_FALSE(files->f.count("_dirty"));
  }

  // the same without the start (a box that had no _dirty yet): the add of
  // the same types finds them there and puts the index right
  files->f["_index"] = before;
  delete lib;
  lib = new FixLib(*files);
  lib->begin();
  TEST_ASSERT_EQUAL(1, lib->makers());
  JsonDocument d = cmd(R"({"t":"lib","do":"add","types":)" + more + "}", err);
  TEST_ASSERT_EQUAL(0, (int)(d["added"] | -1));
  TEST_ASSERT_EQUAL(2, (int)(d["same"] | -1));
  TEST_ASSERT_EQUAL(2, (int)d["changed"].size());
  TEST_ASSERT_EQUAL_STRING(good.c_str(), noRev(files->f["_index"]).c_str());
  TEST_ASSERT_EQUAL(3, lib->types());
  // and again: nothing to put right, nothing changed
  d = cmd(R"({"t":"lib","do":"add","types":)" + more + "}", err);
  TEST_ASSERT_EQUAL(0, (int)d["changed"].size());

  // a clear cut short: the shared files gone, the index not
  before = files->f["_index"];
  LibReply r;
  lib->clear(r);
  TEST_ASSERT_FALSE(files->f.count("_dirty"));
  files->f["_index"] = before;
  files->f["_dirty"] = "1";
  FixLib third(*files);
  third.begin();
  TEST_ASSERT_EQUAL(0, third.makers());
  TEST_ASSERT_EQUAL(0, third.types());
}

// a library from before (a file per maker, an index without "fmt") moves
// into the shared files at start, digests worked out
static void test_move_old_library() {
  std::string robe = R"({"maker":"Robe","model":"Robin","modes":[{"name":"m","channels":2}]})";
  JsonDocument par, rb;
  deserializeJson(par, kPar);
  deserializeJson(rb, robe);
  std::string hp = FixLib::hashOf(par.as<JsonVariantConst>()), hr = FixLib::hashOf(rb.as<JsonVariantConst>());
  std::string fc = FixLib::fileFor("Chauvet"), fr = FixLib::fileFor("Robe");
  files->f[fc] = std::string("chauvet--slimpar-56\t") + kPar + "\n";
  files->f["m-" + fc] = "chauvet--slimpar-56\t" + hp +
                        "\t1\t{\"id\":\"chauvet--slimpar-56\",\"model\":\"SlimPAR 56\",\"modes\":1,\"hash\":\"" + hp +
                        "\"}\n";
  files->f[fr] = "robe--robin\t" + robe + "\n";
  files->f["m-" + fr] =
      "robe--robin\t" + hr + "\t3\t{\"id\":\"robe--robin\",\"model\":\"Robin\",\"modes\":1,\"hash\":\"" + hr + "\"}\n";
  files->f["_index"] = "rev\t7\n" + fc + "\t{\"maker\":\"Chauvet\",\"n\":1}\n" + fr +
                       "\t{\"maker\":\"Robe\",\"n\":1,\"digest\":\"x\"}\n";
  int idle = 0;
  lib->idle = [&] { idle++; };
  lib->begin();
  TEST_ASSERT_TRUE(idle >= 1);
  TEST_ASSERT_FALSE(files->f.count(fc) || files->f.count("m-" + fc) || files->f.count(fr) || files->f.count("m-" + fr));
  TEST_ASSERT_EQUAL(2, lib->types());
  TEST_ASSERT_EQUAL(7, (int)lib->rev());
  std::string err;
  JsonDocument g = cmd(R"({"do":"get","maker":"Robe","ids":["robe--robin"]})", err);
  TEST_ASSERT_EQUAL_STRING("Robin", g["types"]["robe--robin"]["model"]);
  JsonDocument m = cmd(R"({"do":"makers"})", err);
  std::string line = "chauvet--slimpar-56\t" + hp + "\n";
  uint32_t h = 2166136261u;
  for (char ch : line) h = (h ^ (uint8_t)ch) * 16777619u;
  char want[9];
  snprintf(want, sizeof want, "%08x", (unsigned)h);
  TEST_ASSERT_EQUAL_STRING(want, m["makers"][0]["digest"]);
  std::string r = addJson(std::string("{\"chauvet--slimpar-56\":") + kPar + "}", err);  // the same: found
  TEST_ASSERT_TRUE_MESSAGE(r.find("\"same\":1") != std::string::npos, r.c_str());
  FixLib again(*files);  // once only
  int writes = files->writes;
  again.begin();
  TEST_ASSERT_EQUAL(writes, files->writes);

  // a move cut short (the shared files written, the maker's own not yet
  // removed, the index still from before): the next start ends it, once each
  files->f[fr] = "robe--robin\t" + robe + "\n";
  files->f["m-" + fr] =
      "robe--robin\t" + hr + "\t3\t{\"id\":\"robe--robin\",\"model\":\"Robin\",\"modes\":1,\"hash\":\"" + hr + "\"}\n";
  std::string idx = files->f["_index"];
  idx.erase(idx.find("fmt\t2\n"), 6);
  files->f["_index"] = idx;
  FixLib third(*files);
  third.begin();
  TEST_ASSERT_EQUAL(2, third.types());
  TEST_ASSERT_FALSE(files->f.count(fr) || files->f.count("m-" + fr));
  std::string models;
  zunpack(files->f["zm-" + std::string(FixLib::bucketOf(fr) < 10 ? "0" : "") + std::to_string(FixLib::bucketOf(fr))],
          models);
  size_t at = models.find(fr + "/robe--robin\t");
  TEST_ASSERT_TRUE(at != std::string::npos);
  TEST_ASSERT_TRUE(models.find(fr + "/robe--robin\t", at + 1) == std::string::npos);
}

static void test_bad_types_change_nothing() {
  std::string err;
  // the second type is wrong: neither goes in
  addJson(std::string("{\"chauvet--slimpar-56\":") + kPar +
              ",\"x--y\":{\"maker\":\"X\",\"model\":\"Y\",\"modes\":[{\"name\":\"a\",\"channels\":0}]}}",
          err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  TEST_ASSERT_EQUAL(0, (int)files->f.size());
  addJson("{\"no-maker\":{\"model\":\"Y\"}}", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  addJson("{\"a/b\":{\"maker\":\"X\",\"model\":\"Y\"}}", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  addJson("[1]", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
}

static void send(Protocol &p, int c, const std::string &json) { p.onText(c, json.data(), json.size(), 0); }

static void test_over_the_protocol() {
  FakeSink sink;
  Protocol p(sink, BoxInfo());
  std::string err;
  send(p, 1, "{}");  // not open yet: ignored
  for (int c : {1, 2}) {
    p.opened(c, 0);
    send(p, c, "{\"t\":\"hello\",\"app\":\"test\",\"proto\":1}");
  }
  send(p, 1, "{\"t\":\"lib\",\"id\":5,\"do\":\"makers\"}");
  TEST_ASSERT_EQUAL_STRING("busy", sink.last(1)["code"]);  // no library on this box

  p.onLib = [](JsonVariantConst c, LibReply &r) { return lib->command(c, r); };
  send(p, 1, std::string("{\"t\":\"lib\",\"id\":6,\"do\":\"add\",\"types\":{\"chauvet--slimpar-56\":") + kPar + "}}");
  JsonDocument r = sink.lastOf(1, "lib");  // the reply, then libChanged to every app
  TEST_ASSERT_EQUAL(6, r["id"].as<int>());
  TEST_ASSERT_EQUAL(1, r["added"].as<int>());
  TEST_ASSERT_EQUAL_STRING("libChanged", sink.last(1)["t"]);
  JsonDocument ch = sink.last(2);  // the other app is told
  TEST_ASSERT_EQUAL_STRING("libChanged", ch["t"]);
  TEST_ASSERT_EQUAL(1, ch["rev"].as<int>());
  TEST_ASSERT_EQUAL_STRING("Chauvet", ch["makers"][0]);

  send(p, 2, "{\"t\":\"lib\",\"id\":7,\"do\":\"models\",\"maker\":\"Chauvet\"}");
  r = sink.last(2);
  TEST_ASSERT_EQUAL(7, r["id"].as<int>());
  TEST_ASSERT_EQUAL_STRING("chauvet--slimpar-56", r["models"][0]["id"]);
  send(p, 2, "{\"t\":\"lib\",\"id\":8,\"do\":\"models\",\"maker\":\"Nobody\"}");
  TEST_ASSERT_EQUAL_STRING("missing", sink.last(2)["code"]);

  // the same add again: no change, nobody told
  int before = sink.count(2, "libChanged");
  send(p, 1, std::string("{\"t\":\"lib\",\"id\":9,\"do\":\"add\",\"types\":{\"chauvet--slimpar-56\":") + kPar + "}}");
  TEST_ASSERT_EQUAL(before, sink.count(2, "libChanged"));

  // a PIN guards adding, not browsing
  p.setPin("1234");
  send(p, 2, "{\"t\":\"lib\",\"id\":10,\"do\":\"add\",\"types\":{}}");
  TEST_ASSERT_EQUAL_STRING("pin", sink.last(2)["code"]);
  send(p, 2, "{\"t\":\"lib\",\"id\":11,\"do\":\"makers\"}");
  TEST_ASSERT_EQUAL_STRING("lib", sink.last(2)["t"]);
  TEST_ASSERT_EQUAL(1, (int)sink.last(2)["makers"].size());

  // the box's own way (no lock): libAllowed, the library, libReply
  JsonDocument c;
  deserializeJson(c, "{\"t\":\"lib\",\"do\":\"add\",\"types\":{}}");
  TEST_ASSERT_EQUAL_STRING("pin", p.libAllowed(2, c.as<JsonVariantConst>(), 0).c_str());
  TEST_ASSERT_EQUAL_STRING("hello", p.libAllowed(9, c.as<JsonVariantConst>(), 0).c_str());
  send(p, 2, "{\"t\":\"pin\",\"pin\":\"1234\"}");
  TEST_ASSERT_EQUAL_STRING("", p.libAllowed(2, c.as<JsonVariantConst>(), 0).c_str());
  LibReply r2;
  JsonDocument id;
  id.set("x7");
  p.libReply(2, id.as<JsonVariantConst>(), lib->command(c.as<JsonVariantConst>(), r2), r2);
  TEST_ASSERT_EQUAL_STRING("x7", sink.last(2)["id"]);
  TEST_ASSERT_EQUAL(0, sink.last(2)["added"].as<int>());
}

static void test_names_and_order() {
  std::string err;
  // a maker with quotes and a backslash; ids in the order they came, a replaced one in its place
  addJson(R"({"q--a":{"maker":"Q \"x\" \\ y","model":"A","source":"converted"},"q--b":{"maker":"Q \"x\" \\ y","model":"B"}})", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  addJson(R"({"q--a":{"maker":"Q \"x\" \\ y","model":"A2"}})", err);
  JsonDocument m = cmd(R"({"do":"models","maker":"Q \"x\" \\ y"})", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL_STRING("Q \"x\" \\ y", m["maker"]);
  TEST_ASSERT_EQUAL_STRING("A2", m["models"][0]["model"]);
  TEST_ASSERT_EQUAL_STRING("B", m["models"][1]["model"]);
  JsonDocument g = cmd(R"({"do":"get","maker":"Q \"x\" \\ y","ids":["q--a","q--b"]})", err);
  TEST_ASSERT_EQUAL_STRING("A2", g["types"]["q--a"]["model"]);
  TEST_ASSERT_EQUAL_STRING("B", g["types"]["q--b"]["model"]);
  JsonDocument k = cmd(R"({"do":"makers"})", err);
  TEST_ASSERT_EQUAL(2, k["makers"][0]["n"].as<int>());
}

// the box's way: the protocol tells the feed (onPushed, under the lock),
// then the types go into the library (catchUp, without it)
static LibFeed *feed;
static Protocol *fp;
static std::vector<std::string> told;
static void catchUp() {
  std::string types;
  if (!feed->take(types)) return;
  JsonDocument d;
  TEST_ASSERT_FALSE(deserializeJson(d, types));
  LibReply r;
  TEST_ASSERT_EQUAL_STRING("", lib->add(d.as<JsonVariantConst>(), r).c_str());
  if (!r.changed.empty()) fp->libChanged(r.rev, r.changed);
  for (auto &m : r.changed) told.push_back(m);
}

static void test_show_types_feed_the_library() {
  FakeSink sink;
  Protocol p(sink, BoxInfo());
  LibFeed f;
  feed = &f;
  fp = &p;
  told.clear();
  p.onPushed = [&p, &f](const std::string &path) { f.seen(p.state(), path); };
  p.opened(1, 0);
  send(p, 1, "{\"t\":\"hello\",\"app\":\"test\",\"proto\":1}");

  // an app imports a type into the show: it goes into the library too
  send(p, 1, std::string("{\"t\":\"set\",\"path\":\"library/chauvet--slimpar-56\",\"v\":") + kPar + "}");
  TEST_ASSERT_EQUAL(1, (int)f.pending());
  catchUp();
  TEST_ASSERT_EQUAL(1, lib->types());
  TEST_ASSERT_EQUAL(1, (int)told.size());
  TEST_ASSERT_EQUAL(1, sink.count(1, "libChanged"));

  // the same type again (a fixture patched, the type set again): nothing new
  send(p, 1, "{\"t\":\"set\",\"path\":\"fixtures/1\",\"v\":{\"type\":\"chauvet--slimpar-56\",\"mode\":\"3 ch\",\"univ\":1,\"addr\":1}}");
  send(p, 1, std::string("{\"t\":\"set\",\"path\":\"library/chauvet--slimpar-56\",\"v\":") + kPar + "}");
  TEST_ASSERT_EQUAL(0, (int)f.pending());

  // a whole new show (PUT /api/show, a show file, a backup): its types; one
  // without a maker and a Classic one the library has better are left alone
  JsonDocument show;
  deserializeJson(show, std::string(R"({"library":{
      "robe--robin":{"maker":"Robe","model":"Robin","modes":[{"name":"m","channels":2,"attrs":["Pan","Tilt"]}]},
      "nomaker--x":{"model":"X","modes":[{"name":"m","channels":1}]},
      "bad--y":{"maker":"Bad","model":"Y","modes":[{"name":"m","channels":0}]},
      "chauvet--slimpar-56":{"maker":"Chauvet","model":"SlimPAR 56","source":"classic","modes":[{"name":"3 ch","channels":3}]}},
    "fixtures":{}})"));
  p.state().loadShow(show.as<JsonVariantConst>());
  p.resync();
  TEST_ASSERT_EQUAL(2, (int)f.pending());  // robe and the Classic Chauvet: the library decides
  catchUp();
  TEST_ASSERT_EQUAL(2, lib->makers());
  TEST_ASSERT_EQUAL(2, lib->types());
  std::string err;
  JsonDocument g = cmd(R"({"do":"get","maker":"Chauvet","ids":["chauvet--slimpar-56"]})", err);
  TEST_ASSERT_EQUAL_STRING("converted", g["types"]["chauvet--slimpar-56"]["source"]);  // kept
  TEST_ASSERT_EQUAL(2, sink.count(1, "libChanged"));
  TEST_ASSERT_FALSE(f.take(err));  // nothing left
}

// removals: a removal under the maker and id beats the type it removed and
// every older copy (an old app, a show), a newer version or a better source
// brings the type back; browsing lists types only unless asked with "gone"
static std::string fnvHex(const std::string &s) {
  uint32_t h = 2166136261u;
  for (char ch : s) h = (h ^ (uint8_t)ch) * 16777619u;
  char b[9];
  snprintf(b, sizeof b, "%08x", (unsigned)h);
  return b;
}

static void test_removals() {
  std::string err;
  const char *open1 = R"({"cameo--flat":{"maker":"cameo","model":"Flat","source":"qlcplus","ver":20261201,)"
                      R"("modes":[{"name":"m","channels":1}]},)"
                      R"("cameo--spot":{"maker":"cameo","model":"Spot","source":"qlcplus","ver":20261201,)"
                      R"("modes":[{"name":"m","channels":1}]}})";
  const char *renamed = R"({"cameo--flat":{"maker":"Cameo","model":"Flat","source":"qlcplus","ver":20261202,)"
                        R"("modes":[{"name":"m","channels":1}]}})";
  addJson(open1, err);
  addJson(renamed, err);  // the same id under the new spelling: another maker
  TEST_ASSERT_EQUAL(3, lib->types());

  // the removal of cameo/cameo--flat: the type's source, ver + 1
  const char *gone = R"({"cameo--flat":{"maker":"cameo","model":"Flat","source":"qlcplus","ver":20261202,"gone":true}})";
  JsonDocument d = cmd(std::string(R"({"do":"add","types":)") + gone + "}", err);
  TEST_ASSERT_EQUAL_STRING("", err.c_str());
  TEST_ASSERT_EQUAL(1, (int)(d["replaced"] | -1));
  TEST_ASSERT_EQUAL(1, (int)(d["removed"] | -1));
  TEST_ASSERT_EQUAL_STRING("cameo", d["changed"][0]);
  TEST_ASSERT_EQUAL(2, lib->types());
  TEST_ASSERT_EQUAL(2, lib->makers());
  // the new spelling's type is untouched
  JsonDocument g = cmd(R"({"do":"get","maker":"Cameo","ids":["cameo--flat"]})", err);
  TEST_ASSERT_EQUAL(20261202, (int)(g["types"]["cameo--flat"]["ver"] | 0));
  TEST_ASSERT_TRUE(g["types"]["cameo--flat"]["gone"].isNull());

  // the old copies again (an old app, a show): the removed one kept, nothing written
  int writes = files->writes;
  d = cmd(std::string(R"({"do":"add","types":)") + open1 + "}", err);
  TEST_ASSERT_EQUAL(1, (int)(d["kept"] | -1));
  TEST_ASSERT_EQUAL(1, (int)(d["same"] | -1));
  TEST_ASSERT_EQUAL(writes, files->writes);
  d = cmd(std::string(R"({"do":"add","types":)") + gone + "}", err);  // the removal again: the same
  TEST_ASSERT_EQUAL(1, (int)(d["same"] | -1));

  // browsing as before: the removal not listed, the digest over types only
  JsonDocument m = cmd(R"({"do":"models","maker":"cameo"})", err);
  TEST_ASSERT_EQUAL(1, (int)m["models"].size());
  TEST_ASSERT_EQUAL_STRING("cameo--spot", m["models"][0]["id"]);
  TEST_ASSERT_TRUE(m["gone"].isNull());
  m = cmd(R"({"do":"models","maker":"cameo","gone":true})", err);
  TEST_ASSERT_TRUE(m["gone"] | false);
  TEST_ASSERT_EQUAL(2, (int)m["models"].size());
  TEST_ASSERT_TRUE(m["models"][0]["gone"] | false);  // cameo--flat
  TEST_ASSERT_EQUAL(0, (int)(m["models"][0]["modes"] | -1));
  JsonDocument t1, t2;  // the digests: types only, and types with removals ("all")
  deserializeJson(t1, R"({"maker":"cameo","model":"Spot","source":"qlcplus","ver":20261201,"modes":[{"name":"m","channels":1}]})");
  deserializeJson(t2, R"({"maker":"cameo","model":"Flat","source":"qlcplus","ver":20261202,"gone":true})");
  std::string spot = "cameo--spot\t" + FixLib::hashOf(t1.as<JsonVariantConst>()) + "\n";
  std::string flat = "cameo--flat\t" + FixLib::hashOf(t2.as<JsonVariantConst>()) + "\n";
  JsonDocument withGone = cmd(R"({"do":"makers","gone":true})", err);
  JsonDocument plain = cmd(R"({"do":"makers"})", err);
  int seen = 0;
  for (JsonDocument *x : {&withGone, &plain})
    for (JsonVariantConst e : (*x)["makers"].as<JsonArrayConst>()) {
      if (std::string(e["maker"] | "") != "cameo") continue;
      seen++;
      TEST_ASSERT_EQUAL(1, (int)(e["n"] | 0));
      TEST_ASSERT_EQUAL(1, (int)(e["gone"] | 0));
      TEST_ASSERT_EQUAL_STRING(fnvHex(spot).c_str(), e["digest"]);
      TEST_ASSERT_EQUAL_STRING(fnvHex(flat + spot).c_str(), e["all"]);
    }
  TEST_ASSERT_EQUAL(2, seen);

  // a newer version brings it back; at the same rank and ver a type beats a removal
  d = cmd(R"({"do":"add","types":{"cameo--flat":{"maker":"cameo","model":"Flat","source":"ofl","ver":20261202,)"
          R"("modes":[{"name":"m","channels":2}]}}})",
          err);
  TEST_ASSERT_EQUAL(1, (int)(d["replaced"] | -1));
  TEST_ASSERT_EQUAL(0, (int)(d["removed"] | -1));
  TEST_ASSERT_EQUAL(3, lib->types());
  TEST_ASSERT_TRUE(FixLib::better(2, 5, false, 2, 5, true));
  TEST_ASSERT_FALSE(FixLib::better(2, 5, true, 2, 5, false));
  TEST_ASSERT_FALSE(FixLib::better(2, 5, true, 2, 5, true));
  TEST_ASSERT_TRUE(FixLib::better(2, 6, true, 2, 5, false));
  TEST_ASSERT_FALSE(FixLib::better(1, 9, true, 2, 5, false));  // a removal of a lower rank: the type stays

  // a maker removed whole: not listed (or counted) without "gone"
  d = cmd(R"({"do":"add","types":{"cameo--flat":{"maker":"cameo","source":"ofl","ver":20261203,"gone":true},)"
          R"("cameo--spot":{"maker":"cameo","source":"qlcplus","ver":20261202,"gone":true}}})",
          err);
  TEST_ASSERT_EQUAL(2, (int)(d["removed"] | -1));
  TEST_ASSERT_EQUAL(1, lib->makers());
  TEST_ASSERT_EQUAL(1, lib->types());
  plain = cmd(R"({"do":"makers"})", err);
  TEST_ASSERT_EQUAL(1, (int)plain["makers"].size());
  TEST_ASSERT_EQUAL_STRING("Cameo", plain["makers"][0]["maker"]);
  withGone = cmd(R"({"do":"makers","gone":true})", err);
  TEST_ASSERT_EQUAL(2, (int)withGone["makers"].size());
  cmd(R"({"do":"models","maker":"cameo"})", err);
  TEST_ASSERT_EQUAL_STRING("missing", err.c_str());
  g = cmd(R"({"do":"get","maker":"cameo","ids":["cameo--spot"]})", err);  // get: as it is
  TEST_ASSERT_TRUE(g["types"]["cameo--spot"]["gone"] | false);
  {
    FixLib again(*files);  // after a restart: the counts from the index
    again.begin();
    TEST_ASSERT_EQUAL(1, again.makers());
    TEST_ASSERT_EQUAL(1, again.types());
  }

  // a start that rebuilds the index (an add cut short) keeps the removals apart
  std::string good = files->f["_index"];
  files->f["_dirty"] = "1";
  {
    FixLib third(*files);
    third.begin();
    std::string now = files->f["_index"];
    TEST_ASSERT_EQUAL_STRING(good.substr(good.find('\n')).c_str(), now.substr(now.find('\n')).c_str());
  }

  // removals the library refuses: anything but maker / model / source / ver / gone
  cmd(R"({"do":"add","types":{"x--a":{"maker":"X","gone":true,"modes":[]}}})", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  cmd(R"({"do":"add","types":{"x--a":{"maker":"X","gone":true,"ver":"1"}}})", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  cmd(R"({"do":"add","types":{"x--a":{"gone":true}}})", err);
  TEST_ASSERT_EQUAL_STRING("value", err.c_str());
  // a removal of a type this library never had: kept, so it travels on
  d = cmd(R"({"do":"add","types":{"x--a":{"maker":"X","ver":1,"gone":true}}})", err);
  TEST_ASSERT_EQUAL(1, (int)(d["added"] | -1));
  TEST_ASSERT_EQUAL(1, lib->types());
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_file_names);
  RUN_TEST(test_add_browse_get);
  RUN_TEST(test_merge_rule);
  RUN_TEST(test_bad_types_change_nothing);
  RUN_TEST(test_over_the_protocol);
  RUN_TEST(test_names_and_order);
  RUN_TEST(test_show_types_feed_the_library);
  RUN_TEST(test_pack);
  RUN_TEST(test_version);
  RUN_TEST(test_many_makers);
  RUN_TEST(test_reserve);
  RUN_TEST(test_clear);
  RUN_TEST(test_cut_short);
  RUN_TEST(test_move_old_library);
  RUN_TEST(test_removals);
  return UNITY_END();
}
