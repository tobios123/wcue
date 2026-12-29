// eth_link.cpp -- see eth_link.h.

#include "eth_link.h"

#include <ETH.h>
#include <Network.h>
#include <SPI.h>
#include <driver/gpio.h>
#include <esp_timer.h>

namespace wcue {

namespace {

volatile bool gUp = false;
volatile uint32_t gDrops = 0;
const char *gHostname = "wcue";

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

// ETH.begin installs the GPIO interrupt service, which IDF does in its helper
// task ipc1 with 1 KB of stack: with an interrupt on top of that (the chip's
// INT line still waiting from before the restart, or the tick) it overflowed
// and the box crashed in its first second (2026-12-28). So the line is quiet,
// and it is done here right after a tick, with a whole ms until the next.
void installGpioIsr(int irq) {
  gpio_intr_disable((gpio_num_t)irq);
  vTaskDelay(1);
  int64_t t = esp_timer_get_time();
  gpio_install_isr_service(0);  // ETH.begin finds it there
  t = esp_timer_get_time() - t;
  TaskHandle_t ipc = xTaskGetHandle("ipc1");
  Serial.printf("GPIO interrupts: %d us, ipc1 had %u bytes of stack left\n", (int)t,
                ipc ? (unsigned)uxTaskGetStackHighWaterMark(ipc) : 0);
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
      installGpioIsr(b.irq);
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

}  // namespace wcue
