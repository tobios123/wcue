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
| `wcue_app/` | the app (Flutter) |
| `packages/` | the look and shared code of the app |
| `firmware/wcue_box/` | the box: Waveshare ESP32-S3-ETH ([README](firmware/wcue_box/README.md)) |
| `firmware/wcue_node/` | a node for LED screens |
| `firmware/common/`, `firmware/lpd1/lib/netout/` | code they share |
| [WCUE_PROTOCOL.md](WCUE_PROTOCOL.md) | how app, box and nodes talk |
| [WCUE_S3_PINS.md](WCUE_S3_PINS.md) | the box's pins |

The project was called DLED 2 before. The old name is left where something
in use depends on it: `dled.local`, `_dled._tcp`, `DLED?` and `X-DLED-PIN`
work next to the new ones, the Android app's ID and the Windows app's
settings folder stay, and shows and the fixture library hold it in a few
places. Some notes point to plans that are not in this repository.

## Build

```bash
cd wcue_app && flutter test && flutter build web --release --no-web-resources-cdn --pwa-strategy=none
cd ../firmware/wcue_box && python tools/build_www.py
python -m platformio test -e native
python -m platformio run -e esp32-s3-eth
```

How a release is made and how a box takes it:
[firmware/wcue_box/README.md](firmware/wcue_box/README.md#updates-from-github).

## Licence

GPL-3.0 ([LICENSE](LICENSE)). It has parts of others: WLED's effects and
palettes (notices in the files, [PALETTES_CREDITS.md](PALETTES_CREDITS.md)),
miniz, and fixtures from QLC+ and the Open Fixture Library
([OPEN_LIBRARY.md](wcue_app/assets/library/OPEN_LIBRARY.md)).
