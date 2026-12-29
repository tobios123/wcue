// A release for the box (lib/release): only a signed, newer one for this
// board is taken; which web app files change and whether they fit.
// Run: python -m platformio test -e native -f test_release

#include <unity.h>

#include "release.h"

using namespace wcue;

static const std::string A(64, 'a'), B(64, 'b'), C(64, 'c');
static int asked;
static const VerifyFn yes = [](const uint8_t *, size_t, const uint8_t *sig, size_t n) {
  asked++;
  return n == 3 && sig[0] == 'k' && sig[1] == 'e' && sig[2] == 'y';
};

static std::string body(const char *board = "esp32-s3-eth", const char *ver = "2.1.0", const char *channel = "stable",
                        const std::string &path = "/main.dart.js.gz", const char *size = "1000",
                        const char *product = kProduct) {
  return std::string("{\"product\":\"") + product + "\",\"board\":\"" + board + "\",\"channel\":\"" + channel +
         "\",\"version\":\"" + ver + "\",\"fw\":{\"file\":\"firmware.bin\",\"size\":" + size + ",\"sha256\":\"" + A +
         "\"},\"www\":[{\"path\":\"/index.html\",\"size\":10,\"sha256\":\"" + B + "\"},{\"path\":\"" + path +
         "\",\"size\":500,\"sha256\":\"" + C + "\"}]}";
}
static std::string read(const std::string &b, Release &r, const char *sig = "a2V5") {
  return readRelease(std::string(sig) + "\n" + b, "esp32-s3-eth", yes, r);
}

void setUp() { asked = 0; }
void tearDown() {}

void test_versions() {
  Version a, b;
  TEST_ASSERT_TRUE(parseVersion("2.10.0", a) && parseVersion("v2.9.3", b));
  TEST_ASSERT_GREATER_THAN(0, compareVersions(a, b));
  TEST_ASSERT_TRUE(parseVersion("2.0.0-dev", a) && parseVersion("2.0.0", b));
  TEST_ASSERT_LESS_THAN(0, compareVersions(a, b));
  TEST_ASSERT_TRUE(parseVersion("2.1.0-test.9", a) && parseVersion("2.1.0-test.10", b));
  TEST_ASSERT_LESS_THAN(0, compareVersions(a, b));
  parseVersion("2.1.0", b);
  TEST_ASSERT_LESS_THAN(0, compareVersions(a, b));
  for (const char *s : {"", "2", "2.1", "2.1.", "2.1.0x", "2.1.0-", "a.b.c", "2.123456.0"}) TEST_ASSERT_FALSE(parseVersion(s, a));
}

void test_good() {
  Release r;
  TEST_ASSERT_EQUAL_STRING("", read(body(), r).c_str());
  TEST_ASSERT_EQUAL_STRING("2.1.0", r.versionText.c_str());
  TEST_ASSERT_EQUAL(1000, r.fw.size);
  TEST_ASSERT_EQUAL(2, r.www.size());
  TEST_ASSERT_EQUAL_STRING("www-bbbbbbbbbbbbbbbb", r.www[0].name.c_str());
}

static std::string packed(const std::string &fwAt, const std::string &wwwAt, const char *file = "wcue-box.bin") {
  return std::string("{\"product\":\"") + kProduct +
         "\",\"board\":\"esp32-s3-eth\",\"channel\":\"stable\",\"version\":\"2.1.7\",\"pack\":{\"file\":\"" + file +
         "\",\"size\":1010},\"fw\":{" + fwAt + "\"size\":1000,\"sha256\":\"" + A + "\"},\"www\":[{" + wwwAt +
         "\"path\":\"/index.html\",\"size\":10,\"sha256\":\"" + B + "\"}]}";
}

void test_packed() {
  Release r;
  TEST_ASSERT_EQUAL_STRING("", read(packed("\"at\":0,", "\"at\":1000,"), r).c_str());
  TEST_ASSERT_TRUE(r.fw.packed && r.www[0].packed);
  TEST_ASSERT_EQUAL_STRING("wcue-box.bin", r.fw.name.c_str());
  TEST_ASSERT_EQUAL_STRING("wcue-box.bin", r.www[0].name.c_str());
  TEST_ASSERT_EQUAL(0, r.fw.at);
  TEST_ASSERT_EQUAL(1000, r.www[0].at);
  // past the end, no place, not a number
  for (const char *at : {"\"at\":1001,", "\"at\":4294967295,", "", "\"at\":-1,", "\"at\":\"0\","}) {
    TEST_ASSERT_EQUAL_STRING("pack", read(packed("\"at\":0,", at), r).c_str());
    TEST_ASSERT_EQUAL_STRING("pack", read(packed(at, "\"at\":1000,"), r).c_str());
  }
  TEST_ASSERT_EQUAL_STRING("pack", read(packed("\"at\":0,", "\"at\":1000,", "a/b"), r).c_str());
  read(body(), r);
  TEST_ASSERT_FALSE(r.fw.packed || r.www[0].packed);
}

void test_signature_first() {
  Release r;
  TEST_ASSERT_EQUAL_STRING("signature", read(body(), r, "a2V6").c_str());
  TEST_ASSERT_EQUAL_STRING("signature", read("no json", r, "a2V6").c_str());
  TEST_ASSERT_EQUAL(2, asked);
  TEST_ASSERT_EQUAL_STRING("signature", readRelease("a2V5\n" + body(), "esp32-s3-eth", nullptr, r).c_str());
  TEST_ASSERT_EQUAL_STRING("format", read(body(), r, "a2V").c_str());
  TEST_ASSERT_EQUAL_STRING("format", readRelease(body(), "esp32-s3-eth", yes, r).c_str());
  TEST_ASSERT_EQUAL_STRING("size", readRelease(std::string(kMaxRelease + 1, 'a'), "esp32-s3-eth", yes, r).c_str());
}

void test_wrong_content() {
  Release r;
  TEST_ASSERT_EQUAL_STRING("json", read("no json", r).c_str());
  TEST_ASSERT_EQUAL_STRING("product", read(body("esp32-s3-eth", "2.1.0", "stable", "/a", "1000", "other"), r).c_str());
  TEST_ASSERT_EQUAL_STRING("board", read(body("wt32-eth01"), r).c_str());
  TEST_ASSERT_EQUAL_STRING("version", read(body("esp32-s3-eth", "new"), r).c_str());
  TEST_ASSERT_EQUAL_STRING("version", read(body("esp32-s3-eth", "2.1.0-test.1"), r).c_str());  // stable: no test version
  TEST_ASSERT_EQUAL_STRING("version", read(body("esp32-s3-eth", "2.1.0-a/b", "test"), r).c_str());
  TEST_ASSERT_EQUAL_STRING("channel", read(body("esp32-s3-eth", "2.1.0", "x"), r).c_str());
  TEST_ASSERT_EQUAL_STRING("fw", read(body("esp32-s3-eth", "2.1.0", "stable", "/a", "3145729"), r).c_str());
  for (const char *p : {"/../box.json", "a", "/", "/a//b", "/index.html", "/a b"})
    TEST_ASSERT_EQUAL_STRING("www", read(body("esp32-s3-eth", "2.1.0", "stable", p), r).c_str());
}

void test_wanted() {
  Release r;
  read(body(), r);
  TEST_ASSERT_TRUE(wanted(r, "2.0.0-dev", false));
  TEST_ASSERT_TRUE(wanted(r, "2.1.0-dev", false));
  TEST_ASSERT_FALSE(wanted(r, "2.1.0", false));
  TEST_ASSERT_FALSE(wanted(r, "2.2.0", false));  // never back to an older one
  TEST_ASSERT_FALSE(wanted(r, "?", false));
  read(body("esp32-s3-eth", "2.1.0", "test"), r);
  TEST_ASSERT_FALSE(wanted(r, "2.0.0", false));
  TEST_ASSERT_TRUE(wanted(r, "2.0.0", true));
}

void test_changed_files() {
  Release r;
  read(body(), r);
  auto none = [](const std::string &) { return std::string(); };
  auto v = changedFiles(r, none);
  TEST_ASSERT_EQUAL(2, v.size());
  TEST_ASSERT_EQUAL_STRING("/index.html", v[1].path.c_str());  // last
  v = changedFiles(r, [](const std::string &p) { return p == "/index.html" ? B : A; });
  TEST_ASSERT_EQUAL(1, v.size());
  TEST_ASSERT_EQUAL_STRING("/main.dart.js.gz", v[0].path.c_str());
}

static void test_left_files() {
  Release r;
  read(body(), r);
  auto v = leftFiles(r, {"/index.html", "/old.js.gz", "/assets/assets/library/library.local.json.gz.gz",
                         "/assets/assets/library/library.local.json.gz", "/main.dart.js.gz"});
  TEST_ASSERT_EQUAL(1, v.size());  // the owner's own library stays
  TEST_ASSERT_EQUAL_STRING("/old.js.gz", v[0].c_str());
}

int main(int, char **) {
  UNITY_BEGIN();
  RUN_TEST(test_versions);
  RUN_TEST(test_good);
  RUN_TEST(test_packed);
  RUN_TEST(test_signature_first);
  RUN_TEST(test_wrong_content);
  RUN_TEST(test_wanted);
  RUN_TEST(test_changed_files);
  RUN_TEST(test_left_files);
  return UNITY_END();
}
