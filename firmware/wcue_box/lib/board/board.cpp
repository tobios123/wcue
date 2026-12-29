// board.cpp -- the board profiles (see board.h). Add a board: a new
// WCUE_BOARD_... block here and an environment in platformio.ini.

#include "board.h"

#ifndef WCUE_DMX_TX_PIN
#define WCUE_DMX_TX_PIN 2
#endif
#ifndef WCUE_DMX_EN_PIN
#define WCUE_DMX_EN_PIN -1
#endif
#ifndef WCUE_DMX_RX_PIN
#define WCUE_DMX_RX_PIN -1
#endif
#ifndef WCUE_DMX2_TX_PIN  // no second output
#define WCUE_DMX2_TX_PIN -1
#endif
#ifndef WCUE_DMX2_EN_PIN
#define WCUE_DMX2_EN_PIN -1
#endif
#ifndef WCUE_DMX2_RX_PIN
#define WCUE_DMX2_RX_PIN -1
#endif

namespace wcue {

#if defined(WCUE_BOARD_WT32_ETH01)

// WT32-ETH01 / -ETH02: LAN8720 at PHY address 1, its oscillator switched on
// by GPIO16, clock in on GPIO0, MDC 23, MDIO 18 (as the LPD-1 and the WCUE LED
// bridge).
static const Board kBoard = {
    "WT32-ETH01", EthChip::Lan8720,
    /* phyAddr */ 1, /* mdc */ 23, /* mdio */ 18, /* phyPower */ 16,
    /* cs, irq, rst, sck, miso, mosi */ -1, -1, -1, -1, -1, -1,
    {{WCUE_DMX_TX_PIN, WCUE_DMX_EN_PIN, WCUE_DMX_RX_PIN}, {WCUE_DMX2_TX_PIN, WCUE_DMX2_EN_PIN, WCUE_DMX2_RX_PIN}},
};

#elif defined(WCUE_BOARD_ESP32_S3_ETH)

// Waveshare ESP32-S3-ETH: W5500 on SPI, MOSI 11, MISO 12, SCLK 13, CS 14,
// RST 9, INT 10 (Waveshare's Arduino setup page).
static const Board kBoard = {
    "ESP32-S3-ETH", EthChip::W5500,
    /* phyAddr, mdc, mdio, phyPower */ 1, -1, -1, -1,
    /* cs */ 14, /* irq */ 10, /* rst */ 9, /* sck */ 13, /* miso */ 12, /* mosi */ 11,
    {{WCUE_DMX_TX_PIN, WCUE_DMX_EN_PIN, WCUE_DMX_RX_PIN}, {WCUE_DMX2_TX_PIN, WCUE_DMX2_EN_PIN, WCUE_DMX2_RX_PIN}},
};

#else
#error "No board chosen: build with an environment from platformio.ini (-D WCUE_BOARD_...)"
#endif

const Board &board() { return kBoard; }

}  // namespace wcue
