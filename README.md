<p align="center">
  <img src="docs/images/play.webp" width="860" alt="The WCUE LED app: a page of named buttons such as Blue, Sunset, Sparkle and Drums, with knobs, faders and flash buttons below.">
</p>

# WCUE LED

**Make and play light shows from any screen.** WCUE LED controls moving
heads, stage lights and LED pixel screens in one show. It is free and open
source.

It has two parts:

- **The app** is where you make and play the show, on Windows, Android or in
  a browser.
- **The box** is a small ESP32-S3 board that keeps the show and drives the
  lights. The show goes on when your phone sleeps or the Wi-Fi drops, and it
  needs no internet.

You can start without a box: the Windows and Android apps have one built in,
so you can make a show at home and load it on a real box later.

**[Download the latest version](https://github.com/tobios123/wcue/releases/latest)**

## What it does

- **Playbacks:** each button is a colour, an effect, a position or a list of
  cues with their own fades. 64 on a page, up to 10 pages, with faders and
  speed knobs.
- **Effects:** more than 200 from WLED, also for ordinary stage lights, and
  its 73 colour palettes next to your own. With a microphone on the box they
  can follow the music.
- **Moving heads:** stored positions, movements, gobos, prisms and zoom.
- **LED screens:** strips and matrices on extra ESP32 boards ("nodes"), split
  into segments.
- **Fixture library:** 2,298 lights from 212 makers, still growing. Check
  yours before a show. Something missing? Import its GDTF file.
- **For the venue:** an end user mode with only the buttons to play, and a
  PIN that keeps the show as you made it.
- **Outputs:** 2 x DMX, Art-Net and sACN; 4 universes. RDM, to find and
  address your lights from the app, is there but not yet tried on real lights.

| Build a cue by touch | Set up an LED screen |
|---|---|
| ![The EDIT page: cues, a grid of lights, colours and faders](docs/images/edit.webp) | ![The setup page of one 64 x 16 LED screen](docs/images/screen.webp) |

## Get the app

Everything is on the [download page](https://github.com/tobios123/wcue/releases/latest).

| Device | How |
|---|---|
| **Windows** | Get `wcue-led-windows.zip`, unpack it and start `wcue_led.exe`. Windows may warn that it doesn't know the program: choose *More info*, then *Run anyway*. |
| **Android** | Get `wcue-led-android.apk`, open it and allow the installation. |
| **iPhone, iPad, Mac, Linux** | Nothing to install: the box has the app. Open `http://wcue.local` in a browser on the same network, or the box's IP address. |

The app looks for a box on your network. Is it not in the list? Type its IP
address in **OPTIONS > CONNECTION**. The **?** on the first page opens the
help, which has a search.

The other files on the download page are for the box and for the updates.
You don't need them.

## Updates

| What | How it updates |
|---|---|
| **Windows app** | Gets a new version by itself and uses it from the next start. |
| **Android app** | Shows a button when there is a new version. Tap it, and Android asks before it installs. |
| **Box** | Switch **Automatic updates** on in **OPTIONS > BOX & NODES** (a new box has it off). It then looks for a new version each time it starts, never later during a show. The lights may stop for a few minutes while it installs. |

The box and the apps only take updates signed by this project. If new
firmware doesn't run well on the box, the version before it comes back by
itself.

## The box

<img src="docs/images/box-front.webp" width="520" alt="A 3D render of the WCUE Box 6320: line in, network, USB and two DMX sockets.">

*The **WCUE Box 6320** (3D render, not a photo).*

### The number of a box

Every box has a model name such as **Box-6320**. Each digit tells something
about the hardware. The software is the same on every box.

| Digit | In 6320 | Means |
|---|---|---|
| 1st | **6** | the year: 6 is 2026 |
| 2nd | **3** | the feature level: a higher number has more hardware features |
| 3rd | **2** | the DMX outputs: 1, 2 or 3 outputs with 3-pin XLR; 4, 5 or 6 for 1, 2 or 3 outputs with 5-pin XLR |
| 4th | **0** | the revision, starting at 0 |

### Build one yourself

You need:

- a **Waveshare ESP32-S3-ETH** board, on a network cable
- a **3.3 V RS-485 driver** and an XLR connector for each DMX output
- if you want effects that follow the music: an **INMP441** microphone

[WCUE_S3_PINS.md](WCUE_S3_PINS.md) has the wiring. The first time, put the
software on the board over USB. With [Flutter](https://docs.flutter.dev/get-started/install),
Python and [PlatformIO](https://docs.platformio.org/en/latest/core/installation/index.html)
installed:

```bash
cd wcue_app
flutter build web --release --no-web-resources-cdn --pwa-strategy=none
cd ../firmware/wcue_box
python tools/build_www.py
python -m platformio run -e esp32-s3-eth -t upload
python -m platformio run -e esp32-s3-eth -t uploadfs
```

The last command also erases any shows on the board. After this first time,
updates come over the network and keep them.

## For developers

| Folder | What |
|---|---|
| [`wcue_app/`](wcue_app/README.md) | the app (Flutter) |
| `packages/` | the look and the shared code of the app |
| [`firmware/wcue_box/`](firmware/wcue_box/README.md) | the box |
| [`firmware/wcue_node/`](firmware/wcue_node/README.md) | a node for LED screens |
| `firmware/common/` | code that box and node share |
| [WCUE_PROTOCOL.md](WCUE_PROTOCOL.md) | how app, box and nodes talk, open for your own software |

Run the tests, from the top folder:

```bash
cd wcue_app && flutter test
cd ../firmware/wcue_box && python -m platformio test -e native
```

How a release is made and how a box takes it:
[Updates from GitHub](firmware/wcue_box/README.md#updates-from-github).
Some notes in the code point to plans that are not in this repository.

The project was called DLED before. The old name still works where older
apps, boxes and shows need it, for example `dled.local` next to `wcue.local`.

Found a problem? [Report it here](https://github.com/tobios123/wcue/issues).

## Licence

[GPL-3.0](LICENSE). It has parts of others: effects and palettes from WLED
(notices in the files and in [PALETTES_CREDITS.md](PALETTES_CREDITS.md)),
miniz, and lights from QLC+ and the Open Fixture Library
([OPEN_LIBRARY.md](wcue_app/assets/library/OPEN_LIBRARY.md)). WCUE LED is not
made by those projects.
