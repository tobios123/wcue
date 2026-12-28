// A release for the box: what tools/release_sign.py makes and the box
// reads before it takes an update. One file: the first line is the signature
// (base64, ECDSA P-256 over SHA-256, DER), the rest is the manifest (JSON),
// signed byte for byte:
//
//   {"product":"<kProduct>","board":"esp32-s3-eth","channel":"stable",
//    "version":"2.1.0",
//    "fw":{"file":"firmware.bin","size":1707552,"sha256":"<64 hex>"},
//    "www":[{"path":"/index.html","size":1559,"sha256":"<64 hex>"}, ...]}
//
// Nothing here touches the network or the flash, so it is tested on the PC
// (test/test_release); the signature check itself is signature.cpp (the box).
#pragma once

#include <stddef.h>
#include <stdint.h>

#include <functional>
#include <string>
#include <vector>

namespace dled {

// The product's name in a release and in its file name (<kProduct>.release).
// The only place it is set: tools/release_sign.py and the test read it here.
// Change it before the first release: a box takes only its own name.
constexpr char kProduct[] = "wcue-box";

struct Version {
  int major = 0, minor = 0, patch = 0;
  bool dev = false;  // "2.1.0-dev", "2.1.0-test.7": older than 2.1.0
  int build = 0;     // the 7 of "2.1.0-test.7": of two such, the higher is newer
};
// "2.1.0", "v2.1.0" or "2.1.0-anything"; false: not a version.
bool parseVersion(const std::string &s, Version &v);
// < 0: [a] is older than [b]; 0: the same; > 0: newer.
int compareVersions(const Version &a, const Version &b);

struct ReleaseFile {
  std::string name;  // the file's name in the release
  std::string path;  // web app: where it goes under /www ("/index.html")
  uint32_t size = 0;
  std::string sha256;  // 64 lower case hex digits
};

struct Release {
  std::string channel;  // "stable" or "test"
  std::string versionText;
  Version version;
  ReleaseFile fw;
  std::vector<ReleaseFile> www;
};

// Checks [len] bytes against a signature (DER): signature.h on the box.
using VerifyFn = std::function<bool(const uint8_t *data, size_t len, const uint8_t *sig, size_t sigLen)>;

constexpr size_t kMaxRelease = 32 * 1024;      // the release file
constexpr uint32_t kMaxFirmware = 0x300000;    // an app slot (partitions_dled_16MB.csv)

// Reads a release file. The signature is checked before the JSON is looked
// at. "" when it is good, else why not: "size", "format", "signature",
// "json", "product", "board", "channel", "version", "fw" or "www".
std::string readRelease(const std::string &file, const std::string &board, const VerifyFn &verify, Release &out);

// Whether a box on [running] takes [r]: only a newer version, and a test
// release only when the box is set to take those.
bool wanted(const Release &r, const std::string &running, bool testChannel);

// The web app files the box lacks or has otherwise. [have] gives a path's
// SHA-256 on the box ("" when it isn't there). index.html comes last: it is
// what opens the new app, so it changes once the rest is in.
std::vector<ReleaseFile> changedFiles(const Release &r, const std::function<std::string(const std::string &path)> &have);

// Whether [files] fit one after another, each written next to the old one
// and then put in its place, with [reserve] bytes left for the shows.
// [oldSize]: a path's size on the box now (0: not there).
bool filesFit(const std::vector<ReleaseFile> &files, uint32_t freeBytes, uint32_t reserve,
              const std::function<uint32_t(const std::string &path)> &oldSize);

}  // namespace dled
