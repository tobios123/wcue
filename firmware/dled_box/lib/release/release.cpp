#include "release.h"

#include <ArduinoJson.h>

#include <algorithm>
#include <set>

namespace dled {

static bool number(const std::string &s, size_t &i, int &out) {
  size_t from = i;
  int v = 0;
  while (i < s.size() && s[i] >= '0' && s[i] <= '9' && i - from < 5) v = v * 10 + (s[i++] - '0');
  out = v;
  return i > from;
}

bool parseVersion(const std::string &s, Version &v) {
  v = Version();
  size_t i = !s.empty() && s[0] == 'v' ? 1 : 0;
  if (!number(s, i, v.major) || i >= s.size() || s[i++] != '.') return false;
  if (!number(s, i, v.minor) || i >= s.size() || s[i++] != '.') return false;
  if (!number(s, i, v.patch)) return false;
  if (i == s.size()) return true;
  v.dev = s[i] == '-' && i + 1 < s.size();
  size_t dot = s.rfind('.');
  if (v.dev && dot > i && dot + 1 < s.size()) {
    size_t at = dot + 1;
    if (!number(s, at, v.build) || at != s.size()) v.build = 0;
  }
  return v.dev;
}

int compareVersions(const Version &a, const Version &b) {
  if (a.major != b.major) return a.major < b.major ? -1 : 1;
  if (a.minor != b.minor) return a.minor < b.minor ? -1 : 1;
  if (a.patch != b.patch) return a.patch < b.patch ? -1 : 1;
  if (a.dev != b.dev) return a.dev ? -1 : 1;
  return a.build == b.build ? 0 : a.build < b.build ? -1 : 1;
}

static bool base64(const std::string &s, std::vector<uint8_t> &out) {
  if (s.empty() || s.size() % 4) return false;
  uint32_t v = 0;
  int bits = 0;
  size_t pad = 0;
  for (char c : s) {
    int d = c >= 'A' && c <= 'Z'   ? c - 'A'
            : c >= 'a' && c <= 'z' ? c - 'a' + 26
            : c >= '0' && c <= '9' ? c - '0' + 52
            : c == '+'             ? 62
            : c == '/'             ? 63
                                   : -1;
    if (c == '=') {
      if (++pad > 2) return false;
      continue;
    }
    if (d < 0 || pad) return false;
    v = (v << 6 | (uint32_t)d) & 0xFFFFFF;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push_back((uint8_t)(v >> bits));
    }
  }
  return true;
}

static bool goodHash(const std::string &h) {
  return h.size() == 64 && h.find_first_not_of("0123456789abcdef") == std::string::npos;
}

// a file name in the release: no folders, nothing a URL would need escaped
static bool goodName(const std::string &n) {
  if (n.empty() || n.size() > 80 || n[0] == '.') return false;
  for (char c : n)
    if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-'))
      return false;
  return true;
}

static bool goodPath(const std::string &p) {
  if (p.size() < 2 || p.size() > 120 || p[0] != '/' || p.back() == '/') return false;
  if (p.find("..") != std::string::npos || p.find("//") != std::string::npos) return false;
  for (char c : p)
    if (c <= ' ' || c > '~' || c == '\\' || c == '%' || c == '?' || c == '#') return false;
  return true;
}

std::string readRelease(const std::string &file, const std::string &board, const VerifyFn &verify, Release &out) {
  out = Release();
  if (file.empty() || file.size() > kMaxRelease) return "size";
  size_t nl = file.find('\n');
  if (nl == std::string::npos || nl > 200 || nl + 1 >= file.size()) return "format";
  std::vector<uint8_t> sig;
  if (!base64(file.substr(0, nl), sig)) return "format";
  const char *body = file.data() + nl + 1;
  size_t len = file.size() - nl - 1;
  if (!verify || !verify((const uint8_t *)body, len, sig.data(), sig.size())) return "signature";

  JsonDocument d;
  if (deserializeJson(d, body, len)) return "json";
  Release r;
  if (d["product"] != kProduct) return "product";
  if (d["board"] != board) return "board";
  r.channel = d["channel"] | "";
  if (r.channel != "stable" && r.channel != "test") return "channel";
  r.versionText = d["version"] | "";
  if (!parseVersion(r.versionText, r.version)) return "version";
  if (!goodName(r.versionText)) return "version";  // it goes into an address
  if (r.channel == "stable" && r.version.dev) return "version";
  // all in one file: where [f] is in it, false when that can't be
  JsonObjectConst pack = d["pack"];
  std::string packName = pack["file"] | "";
  uint32_t packSize = pack["size"] | 0u;
  if (!pack.isNull() && (!goodName(packName) || !packSize)) return "pack";
  auto inPack = [&](JsonObjectConst f, ReleaseFile &o) {
    if (!f["at"].is<uint32_t>()) return false;
    o.name = packName;
    o.packed = true;
    o.at = f["at"];
    return o.at <= packSize && o.size <= packSize - o.at;
  };
  JsonObjectConst fw = d["fw"];
  r.fw.name = fw["file"] | "";
  r.fw.size = fw["size"] | 0u;
  r.fw.sha256 = fw["sha256"] | "";
  if (!pack.isNull() && !inPack(fw, r.fw)) return "pack";
  if (!goodName(r.fw.name) || !r.fw.size || r.fw.size > kMaxFirmware || !goodHash(r.fw.sha256)) return "fw";
  std::set<std::string> paths;
  for (JsonObjectConst f : d["www"].as<JsonArrayConst>()) {
    ReleaseFile w;
    w.path = f["path"] | "";
    w.size = f["size"] | 0u;
    w.sha256 = f["sha256"] | "";
    if (!goodPath(w.path) || !w.size || !goodHash(w.sha256) || !paths.insert(w.path).second) return "www";
    w.name = "www-" + w.sha256.substr(0, 16);  // release_sign.py names them so
    if (!pack.isNull() && !inPack(f, w)) return "pack";
    r.www.push_back(w);
  }
  if (!paths.count("/index.html")) return "www";
  out = r;
  return "";
}

bool wanted(const Release &r, const std::string &running, bool testChannel) {
  Version now;
  if (r.channel != "stable" && !testChannel) return false;
  if (!parseVersion(running, now)) return false;
  return compareVersions(r.version, now) > 0;
}

std::vector<ReleaseFile> changedFiles(const Release &r, const std::function<std::string(const std::string &path)> &have) {
  std::vector<ReleaseFile> v;
  for (const ReleaseFile &f : r.www)
    if (have(f.path) != f.sha256) v.push_back(f);
  std::stable_partition(v.begin(), v.end(), [](const ReleaseFile &f) { return f.path != "/index.html"; });
  return v;
}

std::vector<std::string> leftFiles(const Release &r, const std::vector<std::string> &have) {
  std::vector<std::string> v;
  for (const std::string &p : have) {
    if (p.find("/library.local.") != std::string::npos) continue;
    if (std::none_of(r.www.begin(), r.www.end(), [&](const ReleaseFile &f) { return f.path == p; })) v.push_back(p);
  }
  return v;
}

}  // namespace dled
