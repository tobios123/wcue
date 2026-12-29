// rdm.cpp -- see rdm.h. ANSI E1.20: packets (section 6), discovery (7),
// DEVICE_INFO (10.5.1), personalities (10.6), start address (10.6.3),
// identify (10.11.1).

#include "rdm.h"

#include <stdio.h>
#include <algorithm>
#include <string.h>

namespace wcue {
namespace rdm {

std::string Uid::str() const {
  char b[16];
  snprintf(b, sizeof b, "%04x:%08lx", man, (unsigned long)dev);
  return b;
}

bool Uid::parse(const std::string &s, Uid &out) {
  unsigned m = 0;
  unsigned long d = 0;
  char tail;
  if (s.size() != 13 || s[4] != ':' || sscanf(s.c_str(), "%4x:%8lx%c", &m, &d, &tail) != 2) return false;
  out = Uid{(uint16_t)m, (uint32_t)d};
  return true;
}

static void putUid(uint8_t *p, const Uid &u) {
  p[0] = u.man >> 8, p[1] = u.man & 0xFF;
  for (int i = 0; i < 4; i++) p[2 + i] = (u.dev >> (24 - 8 * i)) & 0xFF;
}

static Uid getUid(const uint8_t *p) {
  return Uid{(uint16_t)(p[0] << 8 | p[1]), (uint32_t)p[2] << 24 | (uint32_t)p[3] << 16 | (uint32_t)p[4] << 8 | p[5]};
}

static uint16_t get16(const uint8_t *p) { return (uint16_t)(p[0] << 8 | p[1]); }

size_t build(uint8_t *out, const Uid &dst, const Uid &src, uint8_t tn, uint8_t port, uint8_t cc, uint16_t pid,
             const uint8_t *pd, uint8_t pdl) {
  out[0] = kStartCode;
  out[1] = kSubStart;
  out[2] = 24 + pdl;
  putUid(out + 3, dst);
  putUid(out + 9, src);
  out[15] = tn;
  out[16] = port;
  out[17] = 0;                // message count
  out[18] = 0, out[19] = 0;  // sub-device: the root
  out[20] = cc;
  out[21] = pid >> 8, out[22] = pid & 0xFF;
  out[23] = pdl;
  if (pdl) memcpy(out + 24, pd, pdl);
  uint16_t sum = 0;
  for (int i = 0; i < 24 + pdl; i++) sum += out[i];
  out[24 + pdl] = sum >> 8, out[25 + pdl] = sum & 0xFF;
  return 26 + pdl;
}

bool parse(const uint8_t *d, size_t n, Packet &p) {
  for (size_t i = 0; i + 26 <= n; i++) {
    if (d[i] != kStartCode || d[i + 1] != kSubStart) continue;
    const uint8_t *b = d + i;
    uint8_t len = b[2];
    if (len < 24 || i + len + 2 > n || b[23] != len - 24) continue;
    uint16_t sum = 0;
    for (int k = 0; k < len; k++) sum += b[k];
    if (get16(b + len) != sum) continue;
    p.dst = getUid(b + 3);
    p.src = getUid(b + 9);
    p.tn = b[15];
    p.port = b[16];
    p.cc = b[20];
    p.pid = get16(b + 21);
    p.pdl = b[23];
    p.pd = b + 24;
    return true;
  }
  return false;
}

size_t encodeDub(const Uid &u, uint8_t *out) {
  uint8_t raw[6];
  putUid(raw, u);
  size_t n = 0;
  for (int i = 0; i < 7; i++) out[n++] = 0xFE;
  out[n++] = 0xAA;
  uint16_t sum = 0;
  for (int i = 0; i < 6; i++) {
    out[n++] = raw[i] | 0xAA;
    out[n++] = raw[i] | 0x55;
    sum += (uint8_t)(raw[i] | 0xAA) + (uint8_t)(raw[i] | 0x55);
  }
  uint8_t s[2] = {(uint8_t)(sum >> 8), (uint8_t)(sum & 0xFF)};
  for (int i = 0; i < 2; i++) {
    out[n++] = s[i] | 0xAA;
    out[n++] = s[i] | 0x55;
  }
  return n;  // 24
}

bool parseDub(const uint8_t *d, size_t n, Uid &u) {
  size_t i = 0;
  while (i < n && d[i] != 0xAA) i++;  // the break's 0, the 0xFE preamble
  if (i == n || n - i - 1 < 16) return false;
  const uint8_t *e = d + i + 1;
  uint16_t sum = 0;
  for (int k = 0; k < 12; k++) sum += e[k];
  uint8_t raw[6];
  for (int k = 0; k < 6; k++) raw[k] = e[2 * k] & e[2 * k + 1];
  uint16_t got = (uint16_t)((e[12] & e[13]) << 8 | (e[14] & e[15]));
  if (got != sum) return false;
  u = getUid(raw);
  return true;
}

// --- the Controller --------------------------------------------------------

Device *Controller::find(const Uid &u) {
  for (Device &d : devices_)
    if (d.uid == u) return &d;
  return nullptr;
}

const Device *Controller::device(const Uid &u) const { return const_cast<Controller *>(this)->find(u); }

void Controller::quiet(const Uid &but) {
  for (Device &o : devices_)
    if (o.identify && !(o.uid == but)) {
      Op off{Op::Set};
      off.uid = o.uid, off.pid = kIdentify, off.data = {0};
      ops_.push_back(off);
    }
}

Device &Controller::add(const Uid &u) {
  if (Device *d = find(u)) return *d;
  Device d;
  d.uid = u;
  auto at = devices_.begin();
  while (at != devices_.end() && at->uid < u) at++;  // in uid order
  changed_ = true;
  return *devices_.insert(at, d);
}

void Controller::read(const Uid &u) {
  for (uint16_t pid : {kDeviceInfo, kManufacturerLabel, kModelDescription, kDeviceLabel}) {
    Op o{Op::Get};
    o.uid = u;
    o.pid = pid;
    ops_.push_back(o);
  }
}

std::string Controller::command(JsonVariantConst c) {
  std::string what = c["do"] | "";
  if (what == "get") return "";
  if (what == "forget") {
    size_t n = devices_.size();
    devices_.erase(std::remove_if(devices_.begin(), devices_.end(), [](const Device &d) { return d.missing; }),
                   devices_.end());
    if (devices_.size() != n) changed_ = true;
    return "";
  }
  if (what == "find") {
    ops_.clear();
    if (c["fresh"] | false) devices_.clear();
    for (Device &d : devices_) d.seen = false;
    muteFails_.clear();
    finding_ = true;
    ops_.push_back(Op{Op::Unmute});
    Op d{Op::Dub};
    d.lo = 0, d.hi = kTopUid;
    ops_.push_back(d);
    changed_ = true;
    return "";
  }
  Uid u;
  if (!Uid::parse(c["uid"] | "", u)) return "value";
  Device *dev = find(u);
  if (!dev) return "missing";
  if (what == "identify") {
    bool on = c["on"] | true;
    if (on) quiet(u);  // one at a time
    Op o{Op::Set};
    o.uid = u, o.pid = kIdentify, o.data = {(uint8_t)(on ? 1 : 0)};
    ops_.push_back(o);
    return "";
  }
  if (what == "read") {  // its settings: what it has, then each one
    dev->read = true;
    dev->params.clear();
    get(u, kSupportedParameters);
    changed_ = true;
    return "";
  }
  if (what == "param") {
    Param *pr = param(*dev, (uint16_t)(c["pid"] | 0));
    if (!pr || !pr->canSet) return "value";
    std::vector<uint8_t> data;
    if (pr->kind == Param::Text) {
      std::string t = c["value"] | "";
      if (t.size() > 32) return "value";
      data.assign(t.begin(), t.end());
    } else {
      if (!c["value"].is<long long>()) return "value";
      int64_t v = c["value"].as<long long>();
      int64_t lo = pr->kind == Param::Bool ? 0 : pr->kind == Param::Choice ? pr->first : pr->min;
      int64_t hi = pr->kind == Param::Bool ? 1
                   : pr->kind == Param::Choice ? pr->first + (int64_t)pr->options.size() - 1
                                               : pr->max;
      if (v < lo || v > hi) return "value";
      for (int i = pr->size - 1; i >= 0; i--) data.push_back((uint8_t)((uint64_t)v >> (8 * i)));
    }
    dev->err.clear();
    Op o{Op::Set};
    o.uid = u, o.pid = pr->pid, o.data = data;
    ops_.push_back(o);  // (read back after)
    return "";
  }
  if (what == "set") {
    int addr = c["addr"] | 0, mode = c["mode"] | 0;
    if (!addr && !mode) return "value";
    if (addr < 0 || addr > 512 || mode < 0 || (dev->modes && mode > dev->modes)) return "value";
    dev->err.clear();
    if (mode) {  // first: a mode may move the address or change the footprint
      Op o{Op::Set};
      o.uid = u, o.pid = kPersonality, o.data = {(uint8_t)mode};
      ops_.push_back(o);
    }
    if (addr) {
      Op o{Op::Set};
      o.uid = u, o.pid = kStartAddress, o.data = {(uint8_t)(addr >> 8), (uint8_t)(addr & 0xFF)};
      ops_.push_back(o);
    }
    Op g{Op::Get};
    g.uid = u, g.pid = kDeviceInfo;  // read back what it has now
    ops_.push_back(g);
    return "";
  }
  return "value";
}

size_t Controller::send(const Uid &dst, uint8_t cc, uint16_t pid, const std::vector<uint8_t> &pd, uint8_t *resp,
                        bool expect) {
  uint8_t req[kMaxPacket];
  size_t n = build(req, dst, self_, ++tn_, port_, cc, pid, pd.data(), (uint8_t)pd.size());
  return line_.transact(req, n, resp, kMaxPacket + 16, expect);
}

bool Controller::step() {
  if (ops_.empty()) {
    if (wasBusy_) changed_ = true, wasBusy_ = false;
    return false;
  }
  if (!wasBusy_) changed_ = true, wasBusy_ = true;
  Op op = ops_.front();
  ops_.pop_front();
  switch (op.kind) {
    case Op::Unmute: {
      uint8_t resp[kMaxPacket + 16];
      send(Uid::of(kBroadcast), kDisc, kDiscUnMute, {}, resp, false);
      break;
    }
    case Op::Dub:
      dub(op);
      break;
    case Op::Mute:
      mute(op);
      break;
    case Op::Get:
    case Op::Set:
      getSet(op);
      break;
  }
  if (ops_.empty()) {
    changed_ = true, wasBusy_ = false;
    if (finding_) {  // the find is over: who did not answer is missing
      finding_ = false;
      for (Device &d : devices_)
        if (!d.seen) d.missing = true, d.identify = false;
    }
  }
  return true;
}

// DISC_UNIQUE_BRANCH over [lo, hi]: no reply: nobody (unmuted) there; one
// clean reply: mute that device and ask the same range again; a collision:
// split the range in two.
void Controller::dub(Op op) {
  uint8_t pd[12];
  putUid(pd, Uid::of(op.lo));
  putUid(pd + 6, Uid::of(op.hi));
  uint8_t resp[kMaxPacket + 16];
  size_t n = send(Uid::of(kBroadcast), kDisc, kDiscUniqueBranch, std::vector<uint8_t>(pd, pd + 12), resp, true);
  if (!n) return;
  Uid u;
  if (parseDub(resp, n, u) && u.v() >= op.lo && u.v() <= op.hi) {
    if (muteFails_[u.v()] >= 3) {  // answers but won't be muted: keep it, look around it
      bool known = find(u) != nullptr;
      Device &d = add(u);
      if (d.missing) changed_ = true;
      d.seen = true, d.missing = false;
      if (!known) read(u);
      if (u.v() < op.hi) {
        Op r = op;
        r.lo = u.v() + 1;
        ops_.push_front(r);
      }
      if (u.v() > op.lo) {
        Op l = op;
        l.hi = u.v() - 1;
        ops_.push_front(l);
      }
      return;
    }
    ops_.push_front(op);  // then this range again: more may be there
    Op m{Op::Mute};
    m.uid = u;
    ops_.push_front(m);
    return;
  }
  if (op.lo < op.hi) {  // a collision (or noise): halves
    uint64_t mid = op.lo + (op.hi - op.lo) / 2;
    Op r = op, l = op;
    l.hi = mid, r.lo = mid + 1;
    l.tries = r.tries = 0;
    ops_.push_front(r);
    ops_.push_front(l);
  } else if (++op.tries < 3) {
    ops_.push_front(op);
  }
}

void Controller::mute(Op op) {
  uint8_t resp[kMaxPacket + 16];
  size_t n = send(op.uid, kDisc, kDiscMute, {}, resp, true);
  Packet p;
  if (n && parse(resp, n, p) && p.cc == kDiscReply && p.src == op.uid && p.port == kAck) {
    bool known = find(op.uid) != nullptr;
    Device &d = add(op.uid);
    if (d.missing) changed_ = true;
    d.seen = true, d.missing = false;
    if (!known) {
      read(op.uid);
    } else {  // known: what it has now (someone may have set it at the fixture)
      Op g{Op::Get};
      g.uid = op.uid, g.pid = kDeviceInfo;
      ops_.push_back(g);
    }
  } else {
    muteFails_[op.uid.v()]++;
  }
}

void Controller::getSet(Op op) {
  Device *d = find(op.uid);
  if (!d) return;
  uint8_t resp[kMaxPacket + 16];
  bool get = op.kind == Op::Get;
  size_t n = send(op.uid, get ? kGet : kSet, op.pid, op.data, resp, true);
  Packet p;
  if (!n || !parse(resp, n, p) || !(p.src == op.uid) || p.cc != (get ? kGetReply : kSetReply) || p.pid != op.pid) {
    if (++op.tries < 3) {
      ops_.push_front(op);
    } else if (!get || op.pid == kDeviceInfo) {
      d->err = "no answer";
      changed_ = true;
    }
    return;
  }
  if (p.port == kNack) {  // a GET it doesn't know (DEVICE_LABEL is optional): nothing
    if (!get) d->err = "refused", changed_ = true;
    return;
  }
  if (p.port == kAckTimer) {  // later: ask again
    if (++op.tries < 10) ops_.push_back(op);
    return;
  }
  if (get && p.port == kAckOverflow) {  // more to come: the same GET again
    op.acc.insert(op.acc.end(), p.pd, p.pd + p.pdl);
    op.tries = 0;
    if (op.acc.size() < 4096) ops_.push_front(op);
    return;
  }
  if (get) {
    if (op.acc.empty()) {
      apply(*d, op.pid, p.pd, p.pdl);
    } else {
      op.acc.insert(op.acc.end(), p.pd, p.pd + p.pdl);
      apply(*d, op.pid, op.acc.data(), op.acc.size());
    }
  } else if (op.pid == kIdentify) {
    d->identify = op.data[0] != 0;
  } else if (op.pid == kStartAddress) {
    d->addr = op.data[0] << 8 | op.data[1];
  } else if (op.pid == kPersonality) {
    d->mode = op.data[0];
  } else {
    this->get(op.uid, op.pid, {}, true);  // a setting: what it has now
  }
  changed_ = true;
}

static std::string text(const uint8_t *pd, size_t n) {
  std::string s((const char *)pd, n);
  size_t z = s.find('\0');
  if (z != std::string::npos) s.resize(z);
  while (!s.empty() && s.back() == ' ') s.pop_back();
  return s;
}

namespace {

// The standard settings the box shows (E1.20, E1.37-1): a fixed choice's
// names ("a|b|c", values from 0), or a selector named by [desc] (GET:
// current, count; values from 1).
struct Known {
  uint16_t pid;
  const char *name;
  Param::Kind kind;
  uint8_t size;
  int64_t min, max;
  bool set;
  const char *options;
  uint16_t desc;
};
const Known kKnown[] = {
    {kDeviceLabel, "Name", Param::Text, 0, 0, 32, true, nullptr, 0},
    {kSoftwareVersionLabel, "Software", Param::Text, 0, 0, 0, false, nullptr, 0},
    {kLampState, "Lamp", Param::Choice, 1, 0, 3, true, "Off|On|Strike|Standby", 0},
    {kLampOnMode, "Lamp at power on", Param::Choice, 1, 0, 3, true, "Off|With DMX|On|After calibration", 0},
    {kPanInvert, "Pan invert", Param::Bool, 1, 0, 1, true, nullptr, 0},
    {kTiltInvert, "Tilt invert", Param::Bool, 1, 0, 1, true, nullptr, 0},
    {kPanTiltSwap, "Pan / tilt swap", Param::Bool, 1, 0, 1, true, nullptr, 0},
    {kCurve, "Dimmer curve", Param::Choice, 1, 1, 0, true, nullptr, kCurveDescription},
    {kOutputResponseTime, "Response time", Param::Choice, 1, 1, 0, true, nullptr, kOutputResponseTimeDescription},
    {kModulationFrequency, "PWM frequency", Param::Choice, 1, 1, 0, true, nullptr, kModulationFrequencyDescription},
    {kMaximumLevel, "Maximum level", Param::Number, 2, 0, 65535, true, nullptr, 0},
    {kDisplayInvert, "Display invert", Param::Choice, 1, 0, 2, true, "Off|On|Auto", 0},
    {kDisplayLevel, "Display level", Param::Number, 1, 0, 255, true, nullptr, 0},
    {kDeviceHours, "Device hours", Param::Number, 4, 0, 0xFFFFFFFFll, false, nullptr, 0},
    {kLampHours, "Lamp hours", Param::Number, 4, 0, 0xFFFFFFFFll, false, nullptr, 0},
    {kLampStrikes, "Lamp strikes", Param::Number, 4, 0, 0xFFFFFFFFll, false, nullptr, 0},
    {kDevicePowerCycles, "Power cycles", Param::Number, 4, 0, 0xFFFFFFFFll, false, nullptr, 0},
};

const Known *known(uint16_t pid) {
  for (const Known &k : kKnown)
    if (k.pid == pid) return &k;
  return nullptr;
}

// E1.20 table A-13 (the units a maker's parameter may give)
const char *const kUnits[] = {"",  "°C", "V",  "V AC", "A",  "A AC", "Hz",  "Ω",  "W",  "kg",
                              "m", "m²", "m³", "kg/m³", "m/s", "m/s²", "N", "J", "Pa", "s",
                              "°", "sr", "cd", "lm", "lx", "IRE", "B"};

int64_t number(const uint8_t *p, size_t size, bool sign) {
  uint64_t v = 0;
  for (size_t i = 0; i < size; i++) v = v << 8 | p[i];
  if (sign && size < 8 && (v >> (8 * size - 1)) & 1) v |= ~0ull << (8 * size);
  return (int64_t)v;
}

}  // namespace

void Controller::get(const Uid &u, uint16_t pid, std::vector<uint8_t> data, bool front) {
  Op o{Op::Get};
  o.uid = u, o.pid = pid, o.data = std::move(data);
  if (front) ops_.push_front(o);
  else ops_.push_back(o);
}

Param *Controller::param(Device &d, uint16_t pid) {
  for (Param &p : d.params)
    if (p.pid == pid) return &p;
  return nullptr;
}

// SUPPORTED_PARAMETERS: the settings it has; each one the box knows, and
// each of the maker's own (described first), is read.
void Controller::supported(Device &d, const uint8_t *pd, size_t n) {
  std::vector<uint16_t> pids;
  for (size_t i = 0; i + 1 < n; i += 2) pids.push_back(get16(pd + i));
  if (std::find(pids.begin(), pids.end(), kSoftwareVersionLabel) == pids.end())
    pids.push_back(kSoftwareVersionLabel);  // every fixture has it (E1.20 10.5.9)
  for (const Known &k : kKnown) {  // the standard ones in the box's order
    if (std::find(pids.begin(), pids.end(), k.pid) == pids.end() || param(d, k.pid)) continue;
    Param p;
    p.pid = k.pid, p.name = k.name, p.kind = k.kind, p.size = k.size, p.min = k.min, p.max = k.max;
    p.canSet = k.set;
    if (k.options) {
      std::string o = k.options;
      for (size_t a = 0, b; a <= o.size(); a = b + 1) {
        b = o.find('|', a);
        if (b == std::string::npos) b = o.size();
        p.options.push_back(o.substr(a, b - a));
      }
    }
    p.first = k.desc ? 1 : 0;
    d.params.push_back(p);
    get(d.uid, k.pid);
  }
  for (uint16_t pid : pids)
    if (pid >= kMakerFirst && pid <= kMakerLast) get(d.uid, kParameterDescription, {(uint8_t)(pid >> 8), (uint8_t)pid});
  changed_ = true;
}

// PARAMETER_DESCRIPTION (E1.20 10.3.2): a maker's own setting, its name,
// size, kind, unit and range; then its value.
void Controller::described(Device &d, const uint8_t *pd, size_t n) {
  if (n < 20) return;
  uint16_t pid = get16(pd);
  uint8_t size = pd[2], type = pd[3], cc = pd[4], unit = pd[6];
  if (cc == 0x02 || param(d, pid)) return;  // SET only: nothing to show
  Param p;
  p.pid = pid;
  p.name = text(pd + 20, n - 20);
  if (p.name.empty()) {
    char b[24];
    snprintf(b, sizeof b, "Setting %04x", pid);
    p.name = b;
  }
  if (type == 0x02) {  // ASCII
    p.kind = Param::Text;
  } else {
    if (size != 1 && size != 2 && size != 4) return;
    p.kind = Param::Number;
    p.size = size;
    p.sign = type == 0x04 || type == 0x06 || type == 0x08;
    p.min = number(pd + 8, 4, p.sign);
    p.max = number(pd + 12, 4, p.sign);
    if (p.max < p.min) std::swap(p.min, p.max);
  }
  if (unit < sizeof kUnits / sizeof *kUnits) p.unit = kUnits[unit];
  p.canSet = cc == 0x03;
  d.params.push_back(p);
  get(d.uid, pid);
  changed_ = true;
}

void Controller::apply(Device &d, uint16_t pid, const uint8_t *pd, size_t pdl) {
  switch (pid) {
    case kDeviceInfo:
      if (pdl < 19) return;
      d.modelId = get16(pd + 2);
      d.category = get16(pd + 4);
      d.footprint = get16(pd + 10);
      d.mode = pd[12];
      if (pd[13] != d.modes) {
        d.modes = pd[13];
        d.modeList.assign(d.modes, Mode{});
        for (int m = 1; m <= d.modes; m++) {
          Op o{Op::Get};
          o.uid = d.uid, o.pid = kPersonalityDescription, o.data = {(uint8_t)m};
          ops_.push_back(o);
        }
      }
      d.addr = get16(pd + 14) == 0xFFFF ? 0 : get16(pd + 14);
      break;
    case kManufacturerLabel:
      d.maker = text(pd, pdl);
      break;
    case kModelDescription:
      d.model = text(pd, pdl);
      break;
    case kDeviceLabel:
      d.label = text(pd, pdl);
      if (Param *p = param(d, pid)) p->text = d.label;
      break;
    case kPersonalityDescription:
      if (pdl >= 3 && pd[0] >= 1 && pd[0] <= (int)d.modeList.size())
        d.modeList[pd[0] - 1] = Mode{get16(pd + 1), text(pd + 3, pdl - 3)};
      break;
    case kSupportedParameters:
      supported(d, pd, pdl);
      break;
    case kParameterDescription:
      described(d, pd, pdl);
      break;
    case kCurveDescription:
    case kOutputResponseTimeDescription:
    case kModulationFrequencyDescription: {  // a selector's choice names
      Param *p = param(d, (uint16_t)(pid - 1));
      if (!p || pdl < 1 || pd[0] < 1 || pd[0] > (int)p->options.size()) break;
      std::string name;
      if (pid == kModulationFrequencyDescription) {
        if (pdl < 5) break;
        name = text(pd + 5, pdl - 5);
        if (name.empty()) name = std::to_string(number(pd + 1, 4, false)) + " Hz";
      } else {
        name = text(pd + 1, pdl - 1);
      }
      p->options[pd[0] - 1] = name.empty() ? std::to_string(pd[0]) : name;
      break;
    }
    default: {
      Param *p = param(d, pid);
      if (!p) break;
      const Known *k = known(pid);
      if (p->kind == Param::Text) {
        p->text = text(pd, pdl);
      } else if (k && k->desc) {  // a selector: current, count
        if (pdl < 2) break;
        p->value = pd[0];
        if ((int)p->options.size() != pd[1]) {
          p->options.assign(pd[1], "");
          for (int i = 1; i <= pd[1]; i++) {
            p->options[i - 1] = std::to_string(i);
            get(d.uid, k->desc, {(uint8_t)i});
          }
        }
      } else if (pdl >= p->size) {
        p->value = number(pd, p->size, p->sign);
      }
    }
  }
}

void Controller::json(JsonDocument &doc) const {
  doc["busy"] = busy();
  list(doc["devices"].to<JsonArray>());
}

void Controller::list(JsonArray a, int univ, const std::function<bool(const Device &)> &skip) const {
  for (const Device &d : devices_) {
    if (skip && skip(d)) continue;
    JsonObject o = a.add<JsonObject>();
    o["uid"] = d.uid.str();
    if (univ) o["univ"] = univ;
    o["maker"] = d.maker;
    o["model"] = d.model;
    o["modelId"] = d.modelId;
    if (!d.label.empty()) o["label"] = d.label;
    o["footprint"] = d.footprint;
    o["addr"] = d.addr;
    o["mode"] = d.mode;
    JsonArray ms = o["modes"].to<JsonArray>();
    for (const Mode &m : d.modeList) {
      JsonObject mo = ms.add<JsonObject>();
      mo["footprint"] = m.footprint;
      mo["name"] = m.name;
    }
    if (d.identify) o["identify"] = true;
    if (d.read) {
      JsonArray ps = o["params"].to<JsonArray>();
      for (const Param &p : d.params) {
        JsonObject j = ps.add<JsonObject>();
        j["pid"] = p.pid;
        j["name"] = p.name;
        j["kind"] = p.kind == Param::Bool ? "bool" : p.kind == Param::Choice ? "choice" : p.kind == Param::Text ? "text" : "number";
        if (p.kind == Param::Text) {
          j["value"] = p.text;
        } else {
          j["value"] = p.value;
        }
        if (p.kind == Param::Choice) {
          j["first"] = p.first;
          JsonArray os = j["options"].to<JsonArray>();
          for (const std::string &n : p.options) os.add(n);
        }
        if (p.kind == Param::Number) j["min"] = p.min, j["max"] = p.max;
        if (!p.unit.empty()) j["unit"] = p.unit;
        j["set"] = p.canSet;
      }
    }
    if (d.missing) o["missing"] = true;
    if (!d.err.empty()) o["err"] = d.err;
  }
}

// --- Lines ------------------------------------------------------------------

void Lines::add(Transport &line, int univ, Uid self) {
  lines_.push_back(Line{univ, std::make_unique<Controller>(line, self, (uint8_t)(lines_.size() + 1))});
}

std::string Lines::command(JsonVariantConst c) {
  std::string what = c["do"] | "";
  if (what == "get") return "";
  if (what == "find" || what == "forget") {
    for (Line &l : lines_) l.ctl->command(c);
    return "";
  }
  Uid u;
  if (!Uid::parse(c["uid"] | "", u)) return "value";
  Line *at = nullptr;  // where it answers, else where it did
  for (Line &l : lines_) {
    const Device *d = l.ctl->device(u);
    if (d && (!at || !d->missing)) at = &l;
  }
  if (!at) return "missing";
  if (what == "identify" && (c["on"] | true))  // one at a time, over all lines
    for (Line &l : lines_)
      if (&l != at) l.ctl->quiet();
  return at->ctl->command(c);
}

bool Lines::busy() const {
  for (const Line &l : lines_)
    if (l.ctl->busy()) return true;
  return false;
}

int Lines::turn() {
  for (size_t i = 1; i <= lines_.size(); i++) {
    size_t k = (last_ + i) % lines_.size();
    if (!lines_[k].ctl->busy()) continue;
    last_ = k;
    return lines_[k].univ;
  }
  return 0;
}

bool Lines::step(int univ) {
  for (Line &l : lines_)
    if (l.univ == univ) return l.ctl->step();
  return false;
}

bool Lines::takeChanged(uint32_t now) {
  if (busy() && now - lastTaken_ < 500) return false;
  bool any = false;
  for (Line &l : lines_)
    if (l.ctl->takeChanged(now)) any = true;
  if (any) lastTaken_ = now;
  return any;
}

bool Lines::elsewhere(const Line &l, const Uid &u) const {
  for (const Line &o : lines_) {
    const Device *d = &o == &l ? nullptr : o.ctl->device(u);
    if (d && !d->missing) return true;
  }
  return false;
}

void Lines::json(JsonDocument &doc) const {
  doc["busy"] = busy();
  JsonArray a = doc["devices"].to<JsonArray>();
  for (const Line &l : lines_)
    l.ctl->list(a, l.univ, [&](const Device &d) { return d.missing && elsewhere(l, d.uid); });
}

}  // namespace rdm
}  // namespace wcue
