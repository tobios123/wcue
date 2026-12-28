// board.h -- which board the firmware runs on: its Ethernet chip and pins,
// and the DMX pins. One profile per board in board.cpp, chosen at build
// time by platformio.ini (-D DLED_BOARD_...). The rest of the firmware only
// asks board() and never names a pin itself.

#pragma once

#include <stdint.h>

namespace dled {

enum class EthChip : uint8_t {
  Lan8720,  // RMII, wired to the classic ESP32's own Ethernet MAC
  W5500,    // SPI chip with its own MAC (any ESP32, the S3 has no RMII)
};

struct Board {
  const char *name;
  EthChip eth;

  // LAN8720 (RMII): PHY address, MDC / MDIO, the oscillator's power pin
  // (-1: none); the 50 MHz clock comes in on GPIO0.
  int phyAddr, mdc, mdio, phyPower;

  // W5500 (SPI): chip select, interrupt, reset and the SPI pins.
  int cs, irq, rst, sck, miso, mosi;

  // DMX out on a MAX485: TX (-1: no such output), driver enable (-1: wired
  // for sending); RX: the driver's RO for RDM replies (-1: not wired; RDM
  // needs it and the enable pin, DE and /RE together). [0] universe 1, [1]
  // universe 2.
  struct Dmx {
    int tx, en, rx;
  } dmx[2];
};

// The board this firmware was built for.
const Board &board();

}  // namespace dled
