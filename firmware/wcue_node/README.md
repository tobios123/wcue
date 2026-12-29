# WCUE LED Node firmware

A WCUE LED Node drives LED screens (pixel matrices) for a WCUE LED Box
(`WCUE_REQUIREMENTS.md` 4.7, R60-R66b; `WCUE_PROTOCOL.md` 9). It finds the
box, connects to `ws://<box>/node`, takes the setup of the matrix that names
it (PATCH > MATRIX > OUTPUTS > NODE) and the look of every segment, and
renders them at 40 frames / s with the same effect code as the box
(`../common/lib`). When the box is gone it keeps playing its last look.

| Part | What |
|---|---|
| `../common/lib/wcue_node/node_core.*` | the matrix: outputs, panels / ledmap wiring, segments (grouping, spacing, offset, reverse, mirror, transpose, 1D-on-2D: pixels / bar / arc / corner / pinwheel, overlapping), white mode, brightness, gamma 2.2, power limit (WLED's ABL), live view, TEST |
| `../common/lib/wcue_node/node_client.*` | the conversation with the box: hello, setup, looks, own palettes, clock (best round trip), stats, live view, IDENTIFY / TEST |
| `../common/lib/wcue_fx` | palettes and WLED's 214 ported effects (1D, 2D, sound) (shared with the box) |
| `src/main.cpp` | ESP32: network (Ethernet or Wi-Fi), mDNS (finds `_dled._tcp` role=box, announces role=node), WebSocket, LED outputs (NeoPixelBus, RMT) |
| `src/pc/main_pc.cpp` | the node as a Windows program, no LEDs: for MATRIX and the live view without a board |

## Boards

| Environment | Board | Network |
|---|---|---|
| `wt32-eth01` | WT32-ETH01 (classic ESP32 + LAN8720), the board here now | the cable when one is plugged in, else Wi-Fi |
| `esp32-wifi` | any classic ESP32 dev board | Wi-Fi |
| `esp32s3-wifi` | any ESP32-S3 board, 4 MB flash or more (log and Improv on its native USB) | Wi-Fi |

```bash
python -m platformio run -e wt32-eth01 -t upload
```

Network: with a cable plugged in the node uses the cable and its Wi-Fi is
off; without one (3 s) it joins the Wi-Fi set on its page. Only when there
is no network at all (no Wi-Fi set, or it isn't found for 20 s) the node
opens its setup access point **WCUE-Node-xxxxxx** (DLED-Node-xxxxxx on an older one) (no password). A phone that
joins it opens the node's page by itself (captive portal: every name points
to 192.168.4.1); pick the Wi-Fi from the list, enter the password, save. The
access point closes once the Wi-Fi is found and no phone is on it. A network
without a box opens no access point.

## Installer in the browser (first install, no PlatformIO)

`flasher/` is a web installer (ESP Web Tools): plug an ESP32 in by USB,
click Install, and enter the Wi-Fi right after; the node takes it over the
USB line (Improv serial, `../common/lib/wcue_node/improv.*`) and joins.

```bash
python flasher/flasher.py   # builds both boards, serves http://localhost:8123 (Chrome / Edge)
```

`--no-serve` only makes the files (index.html, manifests, binaries): they
can go on any https host as they are. Web Serial needs https or localhost,
so the box (plain http) can't host it. On GitHub Pages:
`.github/workflows/node-installer.yml` builds and publishes it at
https://tobios123.github.io/dled/node/ (the app's NEW NODE button).

Set `-D WCUE_BOX_HOST=\"192.168.1.40\"` when mDNS can't find the box. The
node's id is `node-` + the end of its MAC; it shows up in OPTIONS > BOX &
NODES and in MATRIX > OUTPUTS > NODE.

Outputs: mainly **WS2812B** (5 V) and **WS2815** (12 V), both WS281x on the
wire (800 kHz, GRB), on up to 4 outputs (RMT), any GPIO, colour order per
output; also WS2811, SK6812 / WS2814 (RGBW), WS2805 (RGB-CCT) and APA102
(data + clock). A level shifter (3.3 V to 5 V) on each data line is
advised. Tried on a WT32-ETH01 without LEDs attached (2026-11-22): 3,000 px on
4 outputs at 40 fps for most effects (`WCUE_NEXT.md`, A7 / A8); a strip is
not tried yet.

The node's stats (OPTIONS > BOX & NODES, `nodes/<id>` in the state): fps,
`ms` / `avgMs` (a frame's work: render and LED output, worst and average),
`outMs` (of it the LED output), `heap` (free bytes), `audio` (the box's sound
comes in).

Checks through a box (`../wcue_box/tools`): `node_check.py` (colour, effects,
live view), `node_stress.py` (3,000 px, 15 effects: fps, frame time, heap),
`node_dropout.py` (node restart, box gone).

Update: the node's page (`http://<node>/`, UPDATE) or
`curl -F "fw=@.pio/build/wt32-eth01/firmware.bin" http://<node>/update`.

## Without a board

```bash
python -m platformio run -e pc
```

```bash
.pio/build/pc/program.exe --box localhost:8080 --id pc-node-1
```

Then, with the PC box running (`../wcue_box`), set a matrix's node to
`pc-node-1`, patch it (PATCH AS) and give it an effect: MATRIX > PREVIEW
shows the node's live view.
