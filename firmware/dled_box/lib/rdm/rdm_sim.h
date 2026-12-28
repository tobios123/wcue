// rdm_sim.h -- RDM fixtures on a simulated DMX line, for the PC box
// (--sim-rdm N) and the tests: they answer discovery (two at once collide,
// as on a real line), mute, DEVICE_INFO, the labels, personalities, start
// address and identify, and NACK the rest.

#pragma once

#include <map>
#include <string>
#include <vector>

#include "rdm.h"

namespace dled {
namespace rdm {

// A maker's own setting (answered by PARAMETER_DESCRIPTION).
struct SimMakerParam {
  uint16_t pid;
  std::string name;
  uint8_t size, type, cc, unit;  // type: E1.20 data type; cc: 1 GET, 3 GET + SET
  int32_t min, max;
};

struct SimDevice {
  Uid uid;
  std::string maker, model, label;
  uint16_t modelId = 0x1234;
  std::vector<Mode> modes;  // at least one
  int mode = 1, addr = 1;
  bool muted = false, identify = false;
  bool noLabel = false;  // NACKs DEVICE_LABEL (it is optional)
  bool deaf = false;     // never answers (a fixture that has gone)
  bool noMute = false;   // answers discovery but never takes the mute (a broken one)
  // settings: the PIDs it lists (SUPPORTED_PARAMETERS, [chunk] a reply:
  // more come by ACK_OVERFLOW), their values, a selector's choice names,
  // the maker's own
  std::vector<uint16_t> pids;
  std::map<uint16_t, int64_t> vals;
  std::map<uint16_t, std::vector<std::string>> choices;
  std::vector<SimMakerParam> own;
  std::string software = "1.4.2";
  size_t chunk = 4, sent = 0;
  int footprint() const { return modes[mode - 1].footprint; }
};

class SimLine : public Transport {
 public:
  std::vector<SimDevice> devices;
  int transactions = 0;
  size_t transact(const uint8_t *req, size_t n, uint8_t *resp, size_t cap, bool expect) override;
  // [n] made-up fixtures of a few kinds (the PC box's --sim-rdm N)
  static SimLine demo(int n);
  // [n] fixtures named and with modes as in the manuals of real ones (the PC
  // box's --sim-rdm-real N), to try the link to the library. Their model ids
  // and the exact texts are made up: the makers don't publish them.
  static SimLine real(int n);

 private:
  size_t answer(SimDevice &d, const Packet &q, uint8_t *resp);
};

}  // namespace rdm
}  // namespace dled
