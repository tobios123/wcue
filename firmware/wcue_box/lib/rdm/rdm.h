// rdm.h -- RDM (ANSI E1.20) on the box's DMX ports: find the fixtures on the
// line, read what they are (maker, model, footprint, address, modes), make
// one flash (identify) and set its DMX address and mode. Portable C++17: the
// line is a Transport (the UART on the box, dmx_port.h; simulated fixtures
// on a PC and in the tests, rdm_sim.h).
//
// The Controller is stepped: step() does one transaction (a few ms), so the
// box runs it between DMX frames and the lights keep going. Only one task
// uses a Controller (the box's loop); the commands come in as JSON. A box
// with two ports has a Controller for each: Lines keeps them as one list.

#pragma once

#include <ArduinoJson.h>

#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <stddef.h>
#include <stdint.h>
#include <string>
#include <vector>

namespace wcue {
namespace rdm {

// A device's unique id: manufacturer (ESTA id) and device number.
struct Uid {
  uint16_t man = 0;
  uint32_t dev = 0;
  uint64_t v() const { return (uint64_t)man << 32 | dev; }
  static Uid of(uint64_t v) { return Uid{(uint16_t)(v >> 32), (uint32_t)v}; }
  bool operator==(const Uid &o) const { return v() == o.v(); }
  bool operator<(const Uid &o) const { return v() < o.v(); }
  std::string str() const;                           // "7ff0:00000001"
  static bool parse(const std::string &s, Uid &out);  // from str()
};
constexpr uint64_t kBroadcast = 0xFFFFFFFFFFFFull;
constexpr uint64_t kTopUid = 0xFFFFFFFFFFFEull;  // the last a device may have

// Command classes and the parameters used.
enum : uint8_t { kDisc = 0x10, kDiscReply = 0x11, kGet = 0x20, kGetReply = 0x21, kSet = 0x30, kSetReply = 0x31 };
enum : uint8_t { kAck = 0, kAckTimer = 1, kNack = 2, kAckOverflow = 3 };
enum : uint16_t {
  kDiscUniqueBranch = 0x0001,
  kDiscMute = 0x0002,
  kDiscUnMute = 0x0003,
  kDeviceInfo = 0x0060,
  kModelDescription = 0x0080,
  kManufacturerLabel = 0x0081,
  kDeviceLabel = 0x0082,
  kPersonality = 0x00E0,
  kPersonalityDescription = 0x00E1,
  kStartAddress = 0x00F0,
  kIdentify = 0x1000,
  // settings (E1.20 10.x, E1.37-1)
  kSupportedParameters = 0x0050,
  kParameterDescription = 0x0051,
  kSoftwareVersionLabel = 0x00C0,
  kDeviceHours = 0x0400,
  kLampHours = 0x0401,
  kLampStrikes = 0x0402,
  kLampState = 0x0403,
  kLampOnMode = 0x0404,
  kDevicePowerCycles = 0x0405,
  kDisplayInvert = 0x0500,
  kDisplayLevel = 0x0501,
  kPanInvert = 0x0600,
  kTiltInvert = 0x0601,
  kPanTiltSwap = 0x0602,
  kMaximumLevel = 0x0342,
  kCurve = 0x0343,
  kCurveDescription = 0x0344,
  kOutputResponseTime = 0x0345,
  kOutputResponseTimeDescription = 0x0346,
  kModulationFrequency = 0x0347,
  kModulationFrequencyDescription = 0x0348,
};
// a maker's own parameters: 0x8000-0xFFDF, described by PARAMETER_DESCRIPTION
constexpr uint16_t kMakerFirst = 0x8000, kMakerLast = 0xFFDF;
constexpr uint8_t kStartCode = 0xCC, kSubStart = 0x01;
constexpr size_t kMaxPacket = 257;  // 24 + 231 parameter bytes + checksum

// A packet: a controller's request or a device's reply (the same layout).
struct Packet {
  Uid dst, src;
  uint8_t tn = 0, port = 0;  // port: a request's port id, a reply's response type
  uint8_t cc = 0;
  uint16_t pid = 0;
  uint8_t pdl = 0;
  const uint8_t *pd = nullptr;
};
// Writes a packet (start code to checksum) into [out]; its length.
size_t build(uint8_t *out, const Uid &dst, const Uid &src, uint8_t tn, uint8_t port, uint8_t cc, uint16_t pid,
             const uint8_t *pd, uint8_t pdl);
// Reads a packet from [d] (anything before the start code is skipped: the
// break as a 0 byte, line noise); false when there is none or the checksum
// is wrong. [p.pd] points into [d].
bool parse(const uint8_t *d, size_t n, Packet &p);
// The reply to DISC_UNIQUE_BRANCH (no break: up to 7 x 0xFE, 0xAA, the uid
// and its checksum, each byte twice, OR-ed with 0xAA / 0x55). [out]: 24 bytes.
size_t encodeDub(const Uid &u, uint8_t *out);
// false: no reply, or two devices at once (a collision: the checksum is wrong).
bool parseDub(const uint8_t *d, size_t n, Uid &u);

// The line: send [req] (with a break), then read a reply into [resp]
// (with [expect], up to [cap] bytes); returns its length, 0 when none.
struct Transport {
  virtual ~Transport() = default;
  virtual size_t transact(const uint8_t *req, size_t n, uint8_t *resp, size_t cap, bool expect) = 0;
};

struct Mode {
  int footprint = 0;
  std::string name;
};

// One setting of a fixture (its PID): a switch, a choice, a number or a
// text; [canSet] false: only shown (hours, versions, a sensor).
struct Param {
  enum Kind : char { Bool = 'b', Choice = 'c', Number = 'n', Text = 't' };
  uint16_t pid = 0;
  std::string name;
  Kind kind = Number;
  int64_t value = 0, min = 0, max = 0;
  std::string text;                  // Text
  std::vector<std::string> options;  // Choice: [value - first]
  int first = 0;                     // Choice: the first option's value (selectors count from 1)
  std::string unit;
  uint8_t size = 1;  // bytes on the wire (Number / Choice / Bool)
  bool sign = false, canSet = false;
};

struct Device {
  Uid uid;
  std::string maker, model, label;  // MANUFACTURER_LABEL, DEVICE_MODEL_DESCRIPTION, DEVICE_LABEL
  uint16_t modelId = 0, category = 0;
  int footprint = 0, addr = 0, mode = 0, modes = 0;  // addr 1..512 (0: none), mode 1..modes
  std::vector<Mode> modeList;                         // [mode - 1]
  bool identify = false;
  // the settings, after {"do":"read"} (read = asked for; in the list order)
  bool read = false;
  std::vector<Param> params;
  bool missing = false;  // known, but did not answer the last find
  bool seen = true;      // (during a find: answered)
  std::string err;  // the last command's problem ("" fine): "no answer", "refused"
};

class Controller {
 public:
  // [port]: the port id in its requests (E1.20: 1 for the first port).
  Controller(Transport &line, Uid self, uint8_t port = 1) : line_(line), self_(self), port_(port) {}

  // {"do":"find"}: find the devices again, keeping the known ones (those
  // that don't answer get "missing"); {"do":"find","fresh":true}: forget
  // them all first; {"do":"forget"}: drop the missing ones;
  // {"do":"identify","uid":"7ff0:00000001","on":true} (one at a time: the
  // others go off); {"do":"set","uid":...,"addr":1..512,"mode":n} (either);
  // {"do":"read","uid":...}: its settings (SUPPORTED_PARAMETERS, the
  // standard ones the box knows, the maker's own by PARAMETER_DESCRIPTION);
  // {"do":"param","uid":...,"pid":n,"value":v}: set one (then read back);
  // {"do":"get"}: nothing (the caller sends the list). "" or an error code.
  std::string command(JsonVariantConst c);
  // One transaction, if there is work; false when there was none.
  bool step();
  bool busy() const { return !ops_.empty(); }
  // Whether the list or busy changed since it was last taken; while busy
  // at most every 500 ms ([now] in ms), so a find sends the list a few
  // times, not after every transaction.
  bool takeChanged(uint32_t now) {
    if (!changed_ || (busy() && now - lastTaken_ < 500)) return false;
    changed_ = false;
    lastTaken_ = now;
    return true;
  }
  // {"busy":..,"devices":[{uid, maker, model, modelId, label, footprint, addr, mode, modes:[{footprint,name}], identify, err}]}
  void json(JsonDocument &d) const;
  // Its devices added to [a], each with "univ" (0: left out), but not those [skip] says.
  void list(JsonArray a, int univ = 0, const std::function<bool(const Device &)> &skip = nullptr) const;
  const std::vector<Device> &devices() const { return devices_; }
  const Device *device(const Uid &u) const;
  // Whichever fixture flashes stops (not [but]).
  void quiet(const Uid &but = Uid{});

 private:
  struct Op {
    enum Kind { Unmute, Dub, Mute, Get, Set } kind;
    Uid uid;
    uint64_t lo = 0, hi = 0;
    uint16_t pid = 0;
    std::vector<uint8_t> data;
    int tries = 0;
    std::vector<uint8_t> acc;  // ACK_OVERFLOW: the parts so far
  };
  Transport &line_;
  Uid self_;
  uint8_t port_;
  uint8_t tn_ = 0;
  std::deque<Op> ops_;
  std::vector<Device> devices_;
  std::map<uint64_t, int> muteFails_;
  bool changed_ = false, wasBusy_ = false, finding_ = false;
  uint32_t lastTaken_ = 0;

  Device *find(const Uid &u);
  Device &add(const Uid &u);
  void read(const Uid &u);  // queue the reads that fill a Device
  size_t send(const Uid &dst, uint8_t cc, uint16_t pid, const std::vector<uint8_t> &pd, uint8_t *resp, bool expect);
  void dub(Op op);
  void mute(Op op);
  void getSet(Op op);
  void apply(Device &d, uint16_t pid, const uint8_t *pd, size_t pdl);
  void get(const Uid &u, uint16_t pid, std::vector<uint8_t> data = {}, bool front = false);
  void supported(Device &d, const uint8_t *pd, size_t n);
  void described(Device &d, const uint8_t *pd, size_t n);
  Param *param(Device &d, uint16_t pid);
};

// The box's RDM lines, one per DMX port, as one: a command goes to the line
// its fixture is on (find and forget to all), one list tells every fixture
// with its line's universe. Used as a Controller: one task, under the lock.
class Lines {
 public:
  void add(Transport &line, int univ, Uid self);
  bool empty() const { return lines_.empty(); }
  // As Controller::command.
  std::string command(JsonVariantConst c);
  bool busy() const;
  // The universe of the line to work on now, 0 when none has work: with
  // work on both they take turns, so each keeps most of its DMX frames.
  int turn();
  // One transaction on that universe's line; false when it had no work.
  bool step(int univ);
  // As Controller::takeChanged, over all lines.
  bool takeChanged(uint32_t now);
  // {"busy":..,"devices":[{"univ":1, ...}]}. A fixture moved to the other
  // line is told once, not also as missing on the one it left.
  void json(JsonDocument &d) const;

 private:
  struct Line {
    int univ;
    std::unique_ptr<Controller> ctl;
  };
  std::vector<Line> lines_;
  size_t last_ = 0;  // whose turn it was
  uint32_t lastTaken_ = 0;
  bool elsewhere(const Line &l, const Uid &u) const;  // it answers on another line
};

}  // namespace rdm
}  // namespace wcue
