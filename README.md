# WCUE LED

An open DMX and LED controller: a small box with an ESP32-S3 that plays a
light show by itself, and an app (browser, Windows, Android) to make and play
it.

- 64 fixtures a page, playbacks with cue lists, groups, positions, colour
  palettes and effects, among them WLED's 1D, 2D and sound effects
- DMX, Art-Net and sACN out; RDM
- LED screens on extra ESP32 nodes
- the box serves the app itself, no internet needed

| Folder | What |
|---|---|
| `dled_app/` | the app (Flutter) |
| `packages/` | the look and shared code of the app |
| `firmware/dled_box/` | the box: Waveshare ESP32-S3-ETH ([README](firmware/dled_box/README.md)) |
| `firmware/dled_node/` | a node for LED screens |
| `firmware/common/`, `firmware/lpd1/lib/netout/` | code they share |
| [DLED2_PROTOCOL.md](DLED2_PROTOCOL.md) | how app, box and nodes talk |
| [DLED2_S3_PINS.md](DLED2_S3_PINS.md) | the box's pins |

The project was called DLED 2 before; many names in the code, `dled.local`
and the file formats still say so. Some notes point to plans that are not in
this repository.

## Build

```bash
cd dled_app && flutter test && flutter build web --release --no-web-resources-cdn --pwa-strategy=none
cd ../firmware/dled_box && python tools/build_www.py
python -m platformio test -e native
python -m platformio run -e esp32-s3-eth
```

How a release is made and how a box takes it:
[firmware/dled_box/README.md](firmware/dled_box/README.md#updates-from-github).

## Licence

GPL-3.0 ([LICENSE](LICENSE)). It has parts of others: WLED's effects and
palettes (notices in the files, [PALETTES_CREDITS.md](PALETTES_CREDITS.md)),
miniz, and fixtures from QLC+ and the Open Fixture Library
([OPEN_LIBRARY.md](dled_app/assets/library/OPEN_LIBRARY.md)).
