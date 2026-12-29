// improv.cpp -- see improv.h.

#include "improv.h"

namespace wcue {
namespace improv {

namespace {
const char kHeader[] = "IMPROV";
const uint8_t kVersion = 1;
}  // namespace

Read Reader::feed(uint8_t b, Command &out, Error &err) {
  size_t i = buf_.size();
  if (i < 6) {  // the header: anything else is the log
    if (b == (uint8_t)kHeader[i]) {
      buf_.push_back(b);
    } else {
      buf_.clear();
      if (b == (uint8_t)kHeader[0]) buf_.push_back(b);
    }
    return kNothing;
  }
  buf_.push_back(b);
  if (buf_.size() < 9) return kNothing;
  size_t len = buf_[8];
  if (buf_.size() < 9 + len + 1) return kNothing;
  std::vector<uint8_t> p;
  p.swap(buf_);
  uint8_t sum = 0;
  for (size_t k = 0; k + 1 < p.size(); k++) sum += p[k];
  if (sum != p.back() || p[6] != kVersion) {
    err = kInvalidRpc;
    return kBad;
  }
  if (p[7] != kTypeRpc) return kNothing;  // only commands come this way
  const uint8_t *d = p.data() + 9;
  if (len < 2 || (size_t)d[1] + 2 > len) {
    err = kInvalidRpc;
    return kBad;
  }
  out = Command();
  out.cmd = d[0];
  size_t end = 2 + d[1];
  for (size_t k = 2; k < end;) {
    size_t n = d[k];
    if (k + 1 + n > end) {
      err = kInvalidRpc;
      return kBad;
    }
    out.args.emplace_back((const char *)d + k + 1, n);
    k += 1 + n;
  }
  return kCommand;
}

std::vector<uint8_t> packet(uint8_t type, const std::vector<uint8_t> &data) {
  std::vector<uint8_t> p(kHeader, kHeader + 6);
  p.push_back(kVersion);
  p.push_back(type);
  p.push_back((uint8_t)data.size());
  p.insert(p.end(), data.begin(), data.end());
  uint8_t sum = 0;
  for (uint8_t c : p) sum += c;
  p.push_back(sum);
  return p;
}

std::vector<uint8_t> state(State s) { return packet(kTypeState, {(uint8_t)s}); }

std::vector<uint8_t> error(Error e) { return packet(kTypeError, {(uint8_t)e}); }

std::vector<uint8_t> result(Cmd cmd, const std::vector<std::string> &strings) {
  std::vector<uint8_t> d{(uint8_t)cmd, 0};
  for (const std::string &s : strings) {
    size_t n = s.size() > 255 ? 255 : s.size();
    d.push_back((uint8_t)n);
    d.insert(d.end(), s.begin(), s.begin() + n);
  }
  d[1] = (uint8_t)(d.size() - 2);
  return packet(kTypeResult, d);
}

}  // namespace improv
}  // namespace wcue
