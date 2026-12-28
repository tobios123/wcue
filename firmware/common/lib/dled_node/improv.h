// improv.h -- Improv Wi-Fi over serial (https://www.improv-wifi.com/serial/):
// the web flasher (ESP Web Tools) gives a freshly flashed node its Wi-Fi
// over the USB cable. Packets: "IMPROV", version 1, type, length, data,
// checksum (the sum of all bytes before it). Plain C++: tested natively.

#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace dled {
namespace improv {

enum State : uint8_t { kAuthorized = 0x02, kProvisioning = 0x03, kProvisioned = 0x04 };
enum Error : uint8_t { kNoError = 0x00, kInvalidRpc = 0x01, kUnknownRpc = 0x02, kNoConnect = 0x03, kUnknown = 0xFF };
enum Cmd : uint8_t { kWifi = 0x01, kGetState = 0x02, kGetInfo = 0x03, kScan = 0x04 };
enum Type : uint8_t { kTypeState = 0x01, kTypeError = 0x02, kTypeRpc = 0x03, kTypeResult = 0x04 };

struct Command {
  uint8_t cmd = 0;
  std::vector<std::string> args;  // kWifi: the Wi-Fi name, the password
};

enum Read { kNothing, kCommand, kBad };

// Takes the serial bytes one by one; other text on the line (the log) is
// skipped.
class Reader {
 public:
  // kCommand: a whole RPC command came in ([out]); kBad: a broken one ([err]).
  Read feed(uint8_t b, Command &out, Error &err);

 private:
  std::vector<uint8_t> buf_;
};

std::vector<uint8_t> packet(uint8_t type, const std::vector<uint8_t> &data);
std::vector<uint8_t> state(State s);
std::vector<uint8_t> error(Error e);
std::vector<uint8_t> result(Cmd cmd, const std::vector<std::string> &strings);

}  // namespace improv
}  // namespace dled
