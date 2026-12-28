// eth_link.cpp -- see eth_link.h.

#include "eth_link.h"

#include <ETH.h>
#include <Network.h>
#include <SPI.h>

namespace dled {

namespace {

volatile bool gUp = false;
volatile uint32_t gDrops = 0;
const char *gHostname = "dled";

void onEvent(arduino_event_id_t event) {
  switch (event) {
    case ARDUINO_EVENT_ETH_START:
      ETH.setHostname(gHostname);
      break;
    case ARDUINO_EVENT_ETH_GOT_IP:
      gUp = true;
      break;
    case ARDUINO_EVENT_ETH_LOST_IP:
    case ARDUINO_EVENT_ETH_DISCONNECTED:
    case ARDUINO_EVENT_ETH_STOP:
      if (gUp) gDrops = gDrops + 1;
      gUp = false;
      break;
    default:
      break;
  }
}

}  // namespace

bool EthLink::begin(const Board &b, const char *hostname) {
  board_ = &b;
  gHostname = hostname;
  Network.onEvent(onEvent);
  switch (b.eth) {
    case EthChip::Lan8720:
#if CONFIG_ETH_USE_ESP32_EMAC
      return ETH.begin(ETH_PHY_LAN8720, b.phyAddr, b.mdc, b.mdio, b.phyPower, ETH_CLOCK_GPIO0_IN);
#else
      return false;  // RMII needs the classic ESP32's Ethernet MAC
#endif
    case EthChip::W5500:
#if CONFIG_ETH_SPI_ETHERNET_W5500
      // ESP-IDF's own SPI driver (SPI2, DMA), not Arduino's SPIClass: with
      // that, the W5500's receive task and lwip's sends locked up under load
      // (Art-Net out plus the web socket: the loop hung in a UDP send)
      return ETH.begin(ETH_PHY_W5500, 1, b.cs, b.irq, b.rst, SPI2_HOST, b.sck, b.miso, b.mosi);
#else
      return false;
#endif
  }
  return false;
}

bool EthLink::up() const { return gUp; }

uint32_t EthLink::drops() const { return gDrops; }

bool EthLink::linkUp() const { return ETH.linkUp(); }

IPAddress EthLink::ip() const { return ETH.localIP(); }

void EthLink::mac(uint8_t out[6]) const { ETH.macAddress(out); }

void EthLink::config(IPAddress ip, IPAddress mask, IPAddress gateway) {
  if (ip == IPAddress()) {
    ETH.config(INADDR_NONE, INADDR_NONE, INADDR_NONE);  // DHCP again
    return;
  }
  if (gateway == IPAddress()) {
    uint32_t a = (uint32_t)ip & (uint32_t)mask;  // network, then .1
    gateway = IPAddress(a);
    gateway[3] = 1;
  }
  ETH.config(ip, gateway, mask, gateway);  // DNS too: the router (updates look for a name)
}

const char *EthLink::chipName() const {
  if (!board_) return "-";
  return board_->eth == EthChip::W5500 ? "W5500 (SPI)" : "LAN8720 (RMII)";
}

}  // namespace dled
