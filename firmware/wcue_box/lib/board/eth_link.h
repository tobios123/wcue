// eth_link.h -- wired Ethernet for the board in board(): LAN8720 or W5500,
// the same calls for both. Arduino core 3 (ETH.h drives both chips).

#pragma once

#include <Arduino.h>
#include <IPAddress.h>

#include "board.h"

namespace wcue {

class EthLink {
 public:
  // Starts the chip of [b] with DHCP; [hostname] goes to DHCP. False when
  // the chip doesn't answer or this board's chip isn't in this build.
  bool begin(const Board &b, const char *hostname);

  bool up() const;          // link up and an address
  bool linkUp() const;      // a cable plugged in (an address or not)
  // How often the network went away (cable out, address lost) since boot.
  uint32_t drops() const;
  IPAddress ip() const;
  void mac(uint8_t out[6]) const;
  // Static address (gateway x.x.x.1 when [gateway] is 0), or DHCP again
  // when [ip] is 0.
  void config(IPAddress ip, IPAddress mask, IPAddress gateway = IPAddress());
  const char *chipName() const;

 private:
  const Board *board_ = nullptr;
};

}  // namespace wcue
