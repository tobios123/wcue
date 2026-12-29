# WCUE LED Box firmware

The firmware of the WCUE LED Box (WCUE LED, see `WCUE_REQUIREMENTS.md`):
**board bring-up** (Ethernet, mDNS, DMX out, Art-Net out) and the **WCUE LED
protocol** (`lib/proto`, `WCUE_PROTOCOL.md`) on `ws://<box>/ws`, with
`GET` / `PUT /api/show` and the show saved in LittleFS, and the **engine**
(`lib/show_engine`): playbacks with cue lists, fades, delays and follows,
HTP intensity and LTP for the rest, the programmer while EDIT is open,
colour mixing per fixture (RGB / W / A / UV / CMY / colour wheel), WLED's
73 palettes spread over groups, the FX set and EFFECTS, 4 universes out
(XLR, Art-Net, sACN).

| Part | What |
|---|---|
| `lib/board` | board profiles and `EthLink` (LAN8720 or W5500) |
| `lib/proto` | the protocol: `StateStore` (the state as JSON, paths, revisions, checks, the address lock) and `Protocol` (sessions, commands, pushes, binary frames, ping). Portable C++17 + ArduinoJson 7 |
| `lib/proto/shows.*` | show files on the box (OPTIONS > SHOW FILES) |
| `lib/show_engine/node_hub.*` | the WCUE LED Nodes on `ws://<box>/node`: setups, looks, clock, `nodes/<id>`, live view relay, IDENTIFY / TEST (`../wcue_node`) |
| `../common/lib/wcue_fx` | shared with the node: palettes, WCUE LED's FX, WLED's 214 ported effects (1D, 2D, sound) (`wled_effects.cpp`, made by `tools/port_wled_fx.py` from WLED's source, EUPL notice kept) on WCUE LED's WLED layer (`wled_compat.h`, `wled_segment.cpp`) and `effect_runner.*` |
| `test/test_effects`, `test/test_node` | every ported effect runs; the node's mapping, segments, power limit, and box and node back to back |
| `lib/show_engine` | the engine (`show_engine.*`): playbacks, programmer, colour mixing, palettes, FX and EFFECTS on the fixtures, the looks of matrix tiles. Portable C++17 |
| `test/test_proto` | 16 tests of the protocol on the PC: `python -m platformio test -e native` |
| `test/test_engine` | 9 tests of the engine (programmer, colour mixing, palettes, cues, fades, HTP / LTP, follows, FX, flash) |
| `tools/gen_palettes.py`, `tools/gen_effects.py` | make the palette tables (box + app) and the app's EFFECTS list from WLED's source (`PALETTES_CREDITS.md`) |
| `tools/ws_check.dart` | checks a running box over the network: `dart run tools/ws_check.dart wcue.local` |
| `src/main.cpp` | the board: Ethernet, mDNS `_dled._tcp`, web server + WebSocket, show file, DMX + Art-Net |

## The app on the box (R3) and updates from the page (R6)

The S3 build has 2 x 3 MB app slots and 9.9 MB LittleFS
(`partitions_wcue_16MB.csv`). The box serves the WCUE LED app from LittleFS
`/www`, gzipped, with CanvasKit on the box itself (a venue has no
internet):

```bash
cd ../../wcue_app && flutter build web --release --no-web-resources-cdn --pwa-strategy=none
```

```bash
python tools/build_www.py
```

That writes `data/www` (about 4.7 MB) and `wcue_web.zip`. First install:
`python -m platformio run -e esp32-s3-eth -t uploadfs` (this formats
LittleFS: shows saved on the box are gone). After that, OPTIONS > BOX &
NODES > WEB APP sends `wcue_web.zip` and keeps the shows, and UPDATE sends a
`firmware.bin` (`.pio/build/esp32-s3-eth/firmware.bin`). The WT32-ETH01 has
no room for the web app (4 MB flash).

## The mic (S3)

A generic I2S MEMS mic, e.g. the **INMP441**: VDD 3.3 V, GND, L/R to GND
(left channel), SCK to GPIO1, WS to GPIO2, SD to GPIO15 (set in
`platformio.ini`, `WCUE_MIC_*`; all pins: WCUE_S3_PINS.md).
The box reads 24-bit samples at 22,050 Hz; OPTIONS > AUDIO sets squelch,
gain, AGC and scaling.

## One firmware, two boards

| Environment | Board | Ethernet |
|---|---|---|
| `wt32-eth01` | WT32-ETH01 / WT32-ETH02 (classic ESP32), the boards here now | LAN8720 (RMII) |
| `esp32-s3-eth` | Waveshare ESP32-S3-ETH (ESP32-S3R8, 8 MB PSRAM, 16 MB flash): the WCUE LED Box | W5500 (SPI) |

`lib/board/board.cpp` holds each board's pins; `lib/board/eth_link.*`
starts whichever chip the board has. Nothing else names a pin. To add a
board: a profile in `board.cpp` and an environment in `platformio.ini`.

Built with Arduino core 3 (pioarduino): the LPD-1's core 2 has no W5500 in
`ETH.h`. DMX and Art-Net use the LPD-1's code (`../lpd1/lib`) unchanged.

## Test on the WT32-ETH01 (now)

```bash
python -m platformio run -e wt32-eth01 -t upload
```

```bash
python -m platformio device monitor
```

Expected on the log: the board, chip, flash and heap, then
`Ethernet up: <IP>, mDNS wcue.local`, and every 10 s a line with the frame
count. A fixture on DMX 1-8 fades in a slow wave. On the PC:

```bash
ping wcue.local
```

The protocol (from this folder):

```bash
dart run tools/ws_check.dart wcue.local
```

The Art-Net copy (universe 0), from `dled_flutter`:

```bash
dart run tool/lpd_capture.dart <box IP> --ch 1-8
```

## Test on the ESP32-S3-ETH (when it arrives)

```bash
python -m platformio run -e esp32-s3-eth -t upload
```

To check then: the log over the USB-C port (`ARDUINO_USB_CDC_ON_BOOT=1`; if
nothing shows, the board has a USB-serial chip and the flag must go), PSRAM
8192 kB in the log, and both DMX outputs with "(RDM)" behind them: DMX 1 on
GPIO17 / 16 / 18, DMX 2 on GPIO38 / 39 / 40 (TX, enable, RX; WCUE_S3_PINS.md).

## Updates from GitHub

The box can look for a release by itself (`src/updater.cpp`), **only when it
starts**: in the first 5 minutes (a router may start with it), never while a
show runs later on. The show runs meanwhile; a new release is installed at full
speed there and then, and the lights may stop for it. Newer firmware goes into
the other app slot and the box restarts into it. Once that firmware has proved
itself, the web app's changed files are all fetched next to the old app and
checked (one too large for that, CanvasKit, in the free app slot), and only
then put in their places. A power cut before that leaves the old app; one
during it is finished at the next start, without the network. When more changed
than fits, the fonts, icons and the open library go in place one by one first,
and the program itself after that in one go. A download that
stops for 15 s, or is not done 15 minutes after the start, is given up until
the next start. Files of an older
version go, but never the owner's own fixture library
(`library.local.json.gz`): no release has it.
`GET /api/status` has it under `update` (`channel`, `state`, `version`,
`error`).

`POST /api/update?channel=...` (with the PIN, if the box has one) sets which
releases a box takes, from its next start on:

| Channel | Takes |
|---|---|
| `off` (a new box) | nothing |
| `stable` | full releases: tag `v2.1.0`, marked "latest" on GitHub |
| `test` | the newer of the last branch build (tag `test`) and the last full release |

Making one (GitHub builds, the owner's PC signs):

1. Put the version in `VERSION`. Push a branch `test/<name>` for a test build
   (`2.1.0-test.<n>`, numbered by itself), or the tag `v2.1.0` for a full one.
   `.github/workflows/release.yml` runs the tests and builds the firmware, the
   web app, the Windows app and the Android app from the clean checkout.
2. `python tools/release_publish.py <run id> --key KEY.pem` gets that build,
   signs it and puts it on GitHub. The private key never goes into Git or to
   GitHub: without it nobody can make a box take anything. The Android app has
   its own key next to it (`--new-android-key` makes it, once): lose it, and
   phones have to remove the app before they can take a newer one.

   The release page then has a file for each piece of the web app (GitHub has
   no folders there). With `--one-file` the box's files are one
   `wcue-box.bin`, of which a box fetches only the parts it needs. **Boxes
   before 2.1.6 can't read that**: they refuse it and stay on their version.
   So 2.1.6 goes out without it, and it is used once every box runs 2.1.6.

The Windows app from a release updates itself the same way, with the box's key
(`wcue-windows.release`; `wcue_app/lib/proto/app_update.dart`): it gets a newer
full release in the background and runs it from the next start on. OPTIONS >
INTERFACE > App updates turns it off. The Android app only looks
(`wcue-android.release`): a button in the logo's place on PLAYBACK says there
is a new version, a tap gets it, and Android asks before it installs it.

The box takes only a signed release for its board, newer than what it runs
(`lib/release`).

**Fallback, for every update** (UPDATE in the app too): a new build must
answer over its own web server and keep its frames going 3 times in a row
within 2 minutes of its first start. If not, or if it restarts before that (a
crash, or the power goes), the version before it starts again. A version that
didn't last twice is not fetched again.

ArduinoOTA (UDP 3232) is only on in a build with `WCUE_OTA_PASSWORD`: it
doesn't ask for the box's PIN.
