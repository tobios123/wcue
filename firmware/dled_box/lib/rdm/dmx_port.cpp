// dmx_port.cpp -- see dmx_port.h. The DMX part is lpd::DmxOut's (after
// SparkFunDMX in WLED, MIT; README "Credits"); RDM timing from ANSI E1.20
// section 3: a controller's break 176-352 us and mark-after-break 12-88 us,
// a reply starting within 2.8 ms of the request.

#if defined(ARDUINO_ARCH_ESP32)

#include "dmx_port.h"

#include <Arduino.h>
#include <HardwareSerial.h>
#include <driver/gpio.h>

namespace dled {

namespace {

constexpr uint32_t kDmxBaud = 250000;      // 8N2
constexpr uint32_t kBreakBaud = 83333;     // DMX: a 0 byte = 108 us low, the stop bits 24 us mark
constexpr uint32_t kRdmBreakBaud = 45455;  // RDM: 198 us low, 44 us mark
constexpr uint32_t kFirstByteUs = 3000;    // 2.8 ms and a little
constexpr uint32_t kQuietUs = 1500;        // the reply is over
constexpr uint32_t kMaxUs = 20000;         // longest reply ~11.5 ms

// The reply in [d] is whole: to DISC_UNIQUE_BRANCH ([dub]) 16 bytes after
// the 0xAA, else a packet as long as its length field says.
bool whole(const uint8_t *d, size_t n, bool dub) {
  for (size_t i = 0; i < n; i++) {
    if (dub && d[i] == 0xAA) return n - i - 1 >= 16;
    if (!dub && d[i] == rdm::kStartCode && i + 2 < n && d[i + 1] == rdm::kSubStart && n >= i + d[i + 2] + 2u)
      return true;
  }
  return false;
}

}  // namespace

void DmxPort::begin(int txPin, int enPin, int rxPin) {
  txPin_ = txPin, enPin_ = enPin, rxPin_ = rxPin;
  port_ = new HardwareSerial(uart_);  // (kept: a port is never closed)
  if (enPin_ >= 0) {
    pinMode(enPin_, OUTPUT);
    digitalWrite(enPin_, HIGH);  // send
  }
  port_->setTxBufferSize(1024);  // a whole frame: send() returns while it goes out
  port_->setRxBufferSize(1024);
  port_->begin(kDmxBaud, SERIAL_8N2, rdm() ? rxPin_ : -1, txPin_);
  // while sending, /RE is high and the driver's RO floats: hold it at mark
  if (rdm()) gpio_pullup_en((gpio_num_t)rxPin_);
}

void DmxPort::send(const uint8_t dmx[512]) {
  port_->flush();  // the previous frame is out
  port_->updateBaudRate(kBreakBaud);
  port_->write((uint8_t)0);
  port_->flush();  // ~130 us
  port_->updateBaudRate(kDmxBaud);
  frame_[0] = 0;  // start code
  for (int i = 0; i < 512; i++) frame_[i + 1] = dmx[i];
  port_->write(frame_, sizeof frame_);
}

size_t DmxPort::transact(const uint8_t *req, size_t n, uint8_t *resp, size_t cap, bool expect) {
  if (!rdm()) return 0;
  port_->flush();  // a DMX frame still going out
  port_->updateBaudRate(kRdmBreakBaud);
  port_->write((uint8_t)0);
  port_->flush();
  port_->updateBaudRate(kDmxBaud);
  port_->write(req, n);
  port_->flush();  // the last stop bit is out
  if (!expect) {
    delayMicroseconds(200);  // E1.20: a gap before the next request after a broadcast
    return 0;
  }
  bool dub = n > 22 && req[20] == rdm::kDisc && req[21] == 0 && req[22] == rdm::kDiscUniqueBranch;
  while (port_->available()) port_->read();  // whatever came in while sending
  digitalWrite(enPin_, LOW);             // listen
  uint32_t t0 = micros(), last = t0;
  size_t got = 0;
  for (;;) {
    while (port_->available() && got < cap) {
      resp[got++] = (uint8_t)port_->read();
      last = micros();
    }
    uint32_t now = micros();
    if (got && whole(resp, got, dub)) break;
    if (!got && now - t0 > kFirstByteUs) break;
    if (got && now - last > kQuietUs) break;
    if (now - t0 > kMaxUs || got == cap) break;
  }
  digitalWrite(enPin_, HIGH);  // the line is the box's again
  return got;
}

}  // namespace dled

#endif
