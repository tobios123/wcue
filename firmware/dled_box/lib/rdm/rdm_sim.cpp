// rdm_sim.cpp -- see rdm_sim.h.

#include "rdm_sim.h"

#include <string.h>

#include <algorithm>

namespace dled {
namespace rdm {

static size_t reply(uint8_t *out, const Packet &q, const Uid &me, uint8_t type, const uint8_t *pd, uint8_t pdl) {
  return build(out, q.src, me, q.tn, type, q.cc + 1, q.pid, pd, pdl);
}

static size_t textReply(uint8_t *out, const Packet &q, const Uid &me, const std::string &s) {
  return reply(out, q, me, kAck, (const uint8_t *)s.data(), (uint8_t)std::min<size_t>(s.size(), 32));
}

size_t SimLine::transact(const uint8_t *req, size_t n, uint8_t *resp, size_t cap, bool expect) {
  transactions++;
  Packet q;
  if (!parse(req, n, q) || q.src.v() == 0) return 0;
  if (q.cc == kDisc && q.pid == kDiscUniqueBranch && q.pdl == 12) {
    uint64_t lo = 0, hi = 0;
    for (int i = 0; i < 6; i++) lo = lo << 8 | q.pd[i], hi = hi << 8 | q.pd[6 + i];
    size_t len = 0;
    int count = 0;
    for (SimDevice &d : devices) {
      if (d.muted || d.deaf || d.uid.v() < lo || d.uid.v() > hi) continue;
      uint8_t e[24];
      size_t k = encodeDub(d.uid, e);
      if (count++ == 0) {
        memcpy(resp, e, k);
        len = k;
      } else {
        for (size_t i = 0; i < k; i++) resp[i] |= e[i];  // two drivers at once: the bits mix
      }
    }
    Uid u;
    if (count > 1 && parseDub(resp, len, u)) resp[len - 1] ^= 0x01;  // a collision never reads clean
    return expect ? len : 0;
  }
  size_t out = 0;
  for (SimDevice &d : devices) {
    // to all, to all of one maker (man:ffffffff), or to this one; nobody answers a broadcast
    bool all = q.dst.v() == kBroadcast || (q.dst.dev == 0xFFFFFFFF && q.dst.man == d.uid.man);
    if (d.deaf || !(all || q.dst == d.uid)) continue;
    size_t k = answer(d, q, resp);
    if (!all) out = k;
  }
  return expect && out <= cap ? out : 0;
}

size_t SimLine::answer(SimDevice &d, const Packet &q, uint8_t *resp) {
  uint8_t pd[32];
  if (q.cc == kDisc) {
    if (q.pid == kDiscMute && d.noMute) return 0;
    if (q.pid == kDiscMute || q.pid == kDiscUnMute) {
      d.muted = q.pid == kDiscMute;
      pd[0] = 0, pd[1] = 0;  // control field
      return reply(resp, q, d.uid, kAck, pd, 2);
    }
    return 0;
  }
  if (q.cc == kGet) {
    switch (q.pid) {
      case kDeviceInfo: {
        memset(pd, 0, 19);
        pd[0] = 0x01;                         // RDM 1.0
        pd[2] = d.modelId >> 8, pd[3] = d.modelId & 0xFF;
        pd[4] = 0x01, pd[5] = 0x01;           // a fixture
        pd[10] = d.footprint() >> 8, pd[11] = d.footprint() & 0xFF;
        pd[12] = (uint8_t)d.mode;
        pd[13] = (uint8_t)d.modes.size();
        pd[14] = d.addr >> 8, pd[15] = d.addr & 0xFF;
        return reply(resp, q, d.uid, kAck, pd, 19);
      }
      case kManufacturerLabel:
        return textReply(resp, q, d.uid, d.maker);
      case kModelDescription:
        return textReply(resp, q, d.uid, d.model);
      case kDeviceLabel:
        if (d.noLabel) break;
        return textReply(resp, q, d.uid, d.label);
      case kPersonalityDescription: {
        int m = q.pdl ? q.pd[0] : 0;
        if (m < 1 || m > (int)d.modes.size()) break;
        const Mode &mo = d.modes[m - 1];
        pd[0] = (uint8_t)m, pd[1] = mo.footprint >> 8, pd[2] = mo.footprint & 0xFF;
        size_t k = std::min<size_t>(mo.name.size(), 29);
        memcpy(pd + 3, mo.name.data(), k);
        return reply(resp, q, d.uid, kAck, pd, (uint8_t)(3 + k));
      }
      case kIdentify:
        pd[0] = d.identify;
        return reply(resp, q, d.uid, kAck, pd, 1);
    }
    if (q.pid == kSupportedParameters && !d.pids.empty()) {  // in parts of [chunk]
      uint8_t buf[64];
      size_t k = 0;
      for (; k < d.chunk && d.sent + k < d.pids.size(); k++)
        buf[2 * k] = d.pids[d.sent + k] >> 8, buf[2 * k + 1] = d.pids[d.sent + k] & 0xFF;
      d.sent += k;
      bool more = d.sent < d.pids.size();
      if (!more) d.sent = 0;
      return reply(resp, q, d.uid, more ? kAckOverflow : kAck, buf, (uint8_t)(2 * k));
    }
    if (q.pid == kSoftwareVersionLabel) return textReply(resp, q, d.uid, d.software);
    auto listed = [&](uint16_t p) { return std::find(d.pids.begin(), d.pids.end(), p) != d.pids.end(); };
    if (q.pid == kParameterDescription && q.pdl == 2) {
      uint16_t want = q.pd[0] << 8 | q.pd[1];
      for (const SimMakerParam &m : d.own) {
        if (m.pid != want) continue;
        uint8_t b[52] = {};
        b[0] = m.pid >> 8, b[1] = m.pid & 0xFF, b[2] = m.size, b[3] = m.type, b[4] = m.cc, b[6] = m.unit;
        for (int i = 0; i < 4; i++) b[8 + i] = (uint32_t)m.min >> (24 - 8 * i), b[12 + i] = (uint32_t)m.max >> (24 - 8 * i);
        size_t k = std::min<size_t>(m.name.size(), 32);
        memcpy(b + 20, m.name.data(), k);
        return reply(resp, q, d.uid, kAck, b, (uint8_t)(20 + k));
      }
    }
    if ((q.pid == kCurveDescription || q.pid == kOutputResponseTimeDescription ||
         q.pid == kModulationFrequencyDescription) &&
        q.pdl == 1 && d.choices.count(q.pid - 1)) {
      const std::vector<std::string> &c = d.choices[q.pid - 1];
      if (q.pd[0] < 1 || q.pd[0] > c.size()) return reply(resp, q, d.uid, kNack, (const uint8_t *)"\0\x06", 2);
      uint8_t b[40] = {q.pd[0]};
      size_t at = 1;
      if (q.pid == kModulationFrequencyDescription) at = 5;  // the frequency (0: not given)
      size_t k = std::min<size_t>(c[q.pd[0] - 1].size(), 32);
      memcpy(b + at, c[q.pd[0] - 1].data(), k);
      return reply(resp, q, d.uid, kAck, b, (uint8_t)(at + k));
    }
    if (listed(q.pid) && d.vals.count(q.pid)) {
      int64_t v = d.vals[q.pid];
      if (d.choices.count(q.pid)) {  // a selector: current, count
        pd[0] = (uint8_t)v, pd[1] = (uint8_t)d.choices[q.pid].size();
        return reply(resp, q, d.uid, kAck, pd, 2);
      }
      uint8_t size = q.pid == kMaximumLevel ? 2 : (q.pid >= kDeviceHours && q.pid <= kDevicePowerCycles && q.pid != kLampState && q.pid != kLampOnMode) ? 4 : 1;
      for (const SimMakerParam &m : d.own)
        if (m.pid == q.pid) size = m.size;
      for (int i = 0; i < size; i++) pd[i] = (uint8_t)((uint64_t)v >> (8 * (size - 1 - i)));
      return reply(resp, q, d.uid, kAck, pd, size);
    }
  } else if (q.cc == kSet) {
    auto listed = [&](uint16_t p) { return std::find(d.pids.begin(), d.pids.end(), p) != d.pids.end(); };
    if (q.pid == kDeviceLabel && listed(kDeviceLabel) && q.pdl <= 32) {
      d.label.assign((const char *)q.pd, q.pdl);
      return reply(resp, q, d.uid, kAck, nullptr, 0);
    }
    bool info = q.pid == kDeviceHours || q.pid == kLampHours || q.pid == kLampStrikes || q.pid == kDevicePowerCycles;
    for (const SimMakerParam &m : d.own)
      if (m.pid == q.pid && m.cc != 3) info = true;
    if (listed(q.pid) && d.vals.count(q.pid) && !info && q.pdl >= 1 && q.pdl <= 4) {
      int64_t v = 0;
      for (int i = 0; i < q.pdl; i++) v = v << 8 | q.pd[i];
      for (const SimMakerParam &m : d.own)
        if (m.pid == q.pid && (v < m.min || v > m.max)) return reply(resp, q, d.uid, kNack, (const uint8_t *)"\0\x06", 2);
      if (d.choices.count(q.pid) && (v < 1 || v > (int64_t)d.choices[q.pid].size()))
        return reply(resp, q, d.uid, kNack, (const uint8_t *)"\0\x06", 2);
      d.vals[q.pid] = v;
      return reply(resp, q, d.uid, kAck, nullptr, 0);
    }
    switch (q.pid) {
      case kStartAddress: {
        int a = q.pdl == 2 ? q.pd[0] << 8 | q.pd[1] : 0;
        if (a < 1 || a > 512) break;
        d.addr = a;
        return reply(resp, q, d.uid, kAck, nullptr, 0);
      }
      case kPersonality: {
        int m = q.pdl == 1 ? q.pd[0] : 0;
        if (m < 1 || m > (int)d.modes.size()) break;
        d.mode = m;
        return reply(resp, q, d.uid, kAck, nullptr, 0);
      }
      case kIdentify:
        if (q.pdl != 1 || q.pd[0] > 1) break;
        d.identify = q.pd[0];
        return reply(resp, q, d.uid, kAck, nullptr, 0);
    }
  }
  pd[0] = 0, pd[1] = (q.cc == kSet && (q.pid == kStartAddress || q.pid == kPersonality || q.pid == kIdentify))
                         ? 0x06   // data out of range
                         : 0x00;  // unknown pid
  return reply(resp, q, d.uid, kNack, pd, 2);
}

SimLine SimLine::demo(int n) {
  SimLine l;
  for (int i = 0; i < n; i++) {
    SimDevice d;
    // made-up makers in the prototype id range (0x7FF0-0x7FFF), uids spread out
    d.uid = Uid{(uint16_t)(0x7FF1 + i % 3), (uint32_t)(0x00100000u * (i + 1) + 0x2A + i * 7919u)};
    switch (i % 3) {
      case 0:
        d.maker = "Sim Lighting", d.model = "Par RGBW 7x10", d.label = "Par " + std::to_string(i + 1);
        d.modes = {{4, "4 ch RGBW"}, {8, "8 ch RGBW + dimmer + strobe"}};
        d.pids = {kDeviceLabel, kCurve, kOutputResponseTime, kModulationFrequency, kDisplayLevel, kDeviceHours, 0x8001};
        d.choices[kCurve] = {"Linear", "Square", "Inverse square", "S-curve"};
        d.choices[kOutputResponseTime] = {"Fast", "Smooth"};
        d.choices[kModulationFrequency] = {"600 Hz", "1200 Hz", "2400 Hz", "25 kHz"};
        d.vals = {{kCurve, 1}, {kOutputResponseTime, 1}, {kModulationFrequency, 2}, {kDisplayLevel, 200},
                  {kDeviceHours, 1234 + i}, {0x8001, 1}};
        d.own = {{0x8001, "Fan mode", 1, 0x03, 3, 0, 0, 2}};
        break;
      case 1:
        d.maker = "Sim Movers", d.model = "Spot 60", d.noLabel = true;
        d.modes = {{11, "11 ch basic"}, {16, "16 ch extended"}};
        d.pids = {kPanInvert, kTiltInvert, kPanTiltSwap, kDisplayInvert, kMaximumLevel, kDeviceHours, 0x8002, 0x8003};
        d.vals = {{kPanInvert, 0}, {kTiltInvert, 0}, {kPanTiltSwap, 0}, {kDisplayInvert, 2}, {kMaximumLevel, 65535},
                  {kDeviceHours, 310 + i}, {0x8002, 80}, {0x8003, 41}};
        d.own = {{0x8002, "Pan / tilt speed", 1, 0x03, 3, 0, 0, 100},  // %
                 {0x8003, "Head temperature", 2, 0x06, 1, 1, -40, 125}};  // s16, GET only, °C
        break;
      default:
        d.maker = "Sim Lighting", d.model = "Bar 8 pixel", d.label = "Bar";
        d.modes = {{3, "3 ch RGB"}, {24, "24 ch 8 x RGB"}, {28, "28 ch 8 x RGB + dimmer"}};
        d.pids = {kDeviceLabel, kCurve};
        d.choices[kCurve] = {"Linear", "Square"};
        d.vals = {{kCurve, 2}};
    }
    d.addr = 1;  // out of the box: all on 1
    l.devices.push_back(d);
  }
  return l;
}

SimLine SimLine::real(int n) {
  SimLine l;
  for (int i = 0; i < n; i++) {
    SimDevice d;
    // uids in the prototype range: these are not the makers' own
    d.uid = Uid{0x7FF4, (uint32_t)(0x00200000u * (i + 1) + 0x51 + i * 7919u)};
    switch (i % 5) {
      case 0:
      case 1:
        d.maker = "CLF Lighting", d.model = "YARA", d.modelId = 0xF001;
        d.modes = {{4, "4CH"}, {6, "6CH"}, {7, "7CH"}, {11, "11CH"}, {3, "HSV"}, {3, "HSI"}};
        d.mode = 4;
        break;
      case 2:
        d.maker = "CLF Lighting", d.model = "HERA", d.modelId = 0xF002;
        d.modes = {{4, "4CH"}, {5, "5CH"}, {6, "6CH"}, {7, "7CH"}, {8, "8CH"}, {11, "11CH"}, {13, "13CH"}, {3, "HSV"}, {3, "HSI"}};
        d.mode = 9;
        break;
      case 3:
        d.maker = "CLF Lighting", d.model = "AORUN", d.modelId = 0xF003;
        d.modes = {{14, "14CH"}, {16, "Standard 16CH"}, {16, "16CH PLUS"}};
        d.mode = 2;
        break;
      default:  // a name the library doesn't have: picked once
        d.maker = "OEM", d.model = "LED PAR 7in1", d.modelId = 0xF004;
        d.modes = {{4, "4CH"}, {8, "8CH"}};
    }
    d.addr = 1;
    l.devices.push_back(d);
  }
  return l;
}

}  // namespace rdm
}  // namespace dled
