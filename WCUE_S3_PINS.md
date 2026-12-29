# WCUE Box 6320: pins for the piggyback PCB

The WCUE Box 6320 has a Waveshare ESP32-S3-ETH inside.

The piggyback PCB plugs on the board's Pico-style 40-pin header. The pins
below are in the firmware (`firmware/wcue_box/platformio.ini`, env
`esp32-s3-eth`). No camera is fitted, so the camera's pins are free; the
board's own parts are left alone.

## Used by the board (do not use)

| GPIO | Use |
|---|---|
| 9, 10, 11, 12, 13, 14 | W5500 Ethernet (RST, INT, MOSI, MISO, SCLK, CS) |
| 4, 5, 6, 7 | TF card |
| 33-37 | octal PSRAM (inside the module) |
| 19, 20 | USB-C (flashing and the log) |
| 0 | BOOT button (WCUE LED: hold 10 s = DHCP again, PIN off) |
| 21 | the board's RGB LED (WS2812) |
| 3, 45, 46 | strapping pins (boot mode, flash voltage): keep free |
| 43, 44 | UART0 (free for now, but the ROM prints on 43 at boot) |

## Chosen for WCUE LED

| Function | GPIO | Header pin | Notes |
|---|---|---|---|
| DMX out TX | 17 | 7 | to the RS-485 driver's DI |
| DMX out driver enable | 16 | 9 | to DE and /RE together (high = send) |
| DMX RX (RDM replies) | 18 | 10 | to the driver's RO: RDM (`lib/rdm`) reads the fixtures' replies here; not wired yet on the first piggyback |
| DMX 2 out TX | 38 | - | the second output (universe 2): to its RS-485 driver's DI |
| DMX 2 out driver enable | 39 | - | to its DE and /RE together (high = send) |
| DMX 2 RX (RDM replies) | 40 | - | to its RO |
| Mic I2S SCK | 1 | 16 | INMP441 / ICS-43434 SCK |
| Mic I2S WS | 2 | 15 | WS (L/R of the mic to GND: left channel) |
| Mic I2S SD | 15 | 12 | SD (data from the mic) |
| Power | 3V3 / VSYS (5 V) / GND | 5 / 2 / 3, 8, 13 ... | |

Why these: DMX on UART pins 17 / 16 / 18 is what most ESP32 DMX boards and
the esp_dmx library use (TX 17, RX 16 there; here RX moves to 18 so that 16 can
switch the driver); all three sit together on header pins 7, 9, 10. The mic
uses three camera pins with no boot role (1, 2, 15), close together on header
pins 12, 15, 16.

DMX 2 uses three more camera pins (D5, PCLK, D4), on a UART of its own (UART1;
DMX 1 is on UART2, the log on USB). Nothing else on the board is on them. 39
and 40 are also JTAG (MTCK, MTDO), only used by an external debugger. At power
on the chip pulls 39 up weakly (45 k) until the firmware starts: with 10 k to
GND at the driver's enable it stays below 0.8 V, so the driver listens. The
RO of a 5 V driver goes through a level shifter, on both outputs.

## Free for later

41, 42, 47, 48 (41 and 42 are JTAG, only needed for a debugger): for example
the PCM1808 line-in, a status LED or buttons.

## Parts

- RS-485 driver at **3.3 V** (the ESP32 pins are 3.3 V): MAX3485, SN65HVD72
  or an isolated one (ISO3082, ADM2587E) for a stage box. With a 5 V driver
  (MAX485), add a level shifter on DI / DE.
- DMX connector: XLR-5 (or XLR-3); 120 ohm termination only at the end of the line.
- Mic: INMP441 module (3.3 V, about 1.4 mA).
