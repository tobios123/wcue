// dmx_port.h -- one of the box's DMX ports: DMX512 out as lpd::DmxOut (a UART
// of its own, 250 kbaud 8N2, the break a 0 byte at a slower baud), and RDM over the same
// line when the RS-485 driver's RO is wired to an RX pin and its DE + /RE to
// the enable pin: send the request, switch the driver to receive, read the
// reply (rdm::Transport). ESP32 (Arduino) only; the PC box and the tests use
// rdm_sim.h.

#pragma once

#include <stddef.h>
#include <stdint.h>

#include "rdm.h"

class HardwareSerial;

namespace dled {

class DmxPort : public rdm::Transport {
 public:
  explicit DmxPort(int uart) : uart_(uart) {}
  // Starts the UART. enPin: DE and /RE together (high = send; -1: wired for sending);
  // rxPin: the driver's RO (-1: not wired: no RDM).
  void begin(int txPin, int enPin, int rxPin);
  // Started: there is such an output on this board.
  bool ready() const { return port_ != nullptr; }
  // RDM can work: RX and the enable pin wired.
  bool rdm() const { return rxPin_ >= 0 && enPin_ >= 0; }
  // Break, mark-after-break, start code 0 and the 512 channels; returns at
  // once (the UART sends them, ~23 ms), waiting only for the frame before.
  void send(const uint8_t dmx[512]);
  // One RDM request and its reply (waits for the DMX frame on the line first).
  size_t transact(const uint8_t *req, size_t n, uint8_t *resp, size_t cap, bool expect) override;

 private:
  int uart_;
  HardwareSerial *port_ = nullptr;
  int txPin_ = -1, enPin_ = -1, rxPin_ = -1;
  uint8_t frame_[513] = {};
};

}  // namespace dled
