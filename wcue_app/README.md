# WCUE LED (2.x)

The app for the **WCUE LED Box** (`firmware/wcue_box`): browser (served by the
box), Android and Windows. The look is DLED Classic's, from the shared
package `packages/wcue_ui`. Plans: `WCUE_REQUIREMENTS.md`,
`WCUE_UX_FLOW.md`, `WCUE_PROTOCOL.md`, `WCUE_CODE_SPLIT.md`.

| Part | What |
|---|---|
| `lib/proto/box_client.dart` | the WCUE LED protocol: WebSocket, hello / snapshot / pushes with revisions, commands with replies, faders as binary frames, ping, reconnect |
| `lib/proto/box_state.dart` | the app's copy of the box's state, by path |
| `lib/screens/connect_screen.dart` | CONNECT (skipped when the box serves the page) |
| `lib/screens/playback_screen.dart` | PLAYBACK: pages of 64, GO / FLASH / RELEASE / BLACKOUT, faders and speed knobs |
| `lib/proto/show_view.dart` | fixtures, pages, clashes, selection and attributes read from the state |
| `lib/gdtf/gdtf.dart` | GDTF reader: a .gdtf file to the library entry (maker, model, modes, attributes) |
| `lib/screens/help_screen.dart` | HELP (the ? on PLAYBACK): topics per page and a search that works without a box; the texts are `lib/help/help_text.dart`, the search `lib/help/help_search.dart`. A new button or setting needs a topic there: `test/help_test.dart` fails without one |
| `lib/screens/patch_screen.dart` | PATCH: the 64 grid per page, PERSONALITY from the library (IMPORT GDTF), RENAME, ADDRESS, CLEAR, flags |
| `lib/screens/edit_screen.dart` | EDIT: cues, FIXTURES / GROUPS, selection tools, RECORD / LOAD / CLEAR, cue timing, quick colours, attribute faders |
| `lib/screens/colour_screen.dart` | COLOUR: PALETTES & COLOUR FX (wheel with C1 / C2 / C3, emitters, wheel slots with AUTO MATCH, the 73 palettes + own ones with spread and result, colour FX) and EFFECTS (WLED's 218 with their labels) |
| `lib/screens/positions_screen.dart` | POSITIONS: stored positions, the XY pad, pan / tilt faders, CENTRE / FLIP / SPREAD, position FX |
| `lib/screens/beam_screen.dart` | BEAM: colour wheel, gobo, prism, shutter slots by name, beam faders, beam FX |
| `lib/screens/groups_screen.dart` | GROUPS: stored selections (STORE, RENAME, SWAP, DELETE) |
| `lib/screens/layout_screen.dart` | LAYOUT: fixtures and matrices on a grid, ROTATE / FLIP, AUTO row / block / circle |
| `lib/screens/matrix_screen.dart` | MATRIX: list + OUTPUTS / PANELS / TEST / SEGMENTS / PREVIEW / PATCH AS |
| `lib/screens/options_screen.dart` | OPTIONS: SHOW FILES, BOX & NODES, DMX OUTPUTS (with the DMX monitor), AUDIO, INTERFACE (this device's own look) |
| `lib/widgets/fx_panel.dart`, `lib/widgets/palette_view.dart` | the FX panel of every FX kind; palettes as gradients |
| `lib/data/palettes.dart`, `lib/data/effects.dart` | generated from WLED (see `firmware/wcue_box/tools`) |
| `tool/dmx_peek.dart` | prints a box's DMX output, optionally after some commands |
| `lib/import/classic_show.dart` | a DLED Classic / LPU `.show` as a WCUE LED show (OPTIONS > IMPORT); the reader is shared with Classic (`packages/wcue_core`) |
| `tool/import_show.dart` | the same from the PC: `dart run tool/import_show.dart <box> <file.show>` |
| `web/flutter_bootstrap.js` | loads CanvasKit from the box, never from the internet |
| `tool/import_gdtf.dart` | imports many .gdtf files into a box from the PC |
| `test/box_client_test.dart` | the protocol client against a fake box |
| `test/gdtf_test.dart` | the GDTF reader |

State: every page of WCUE_UX_FLOW.md is there and works against the box.
EFFECTS runs WLED's 214 effects (ported: 1D, 2D and sound) on fixtures and matrices, with
each effect's own controls; MATRIX > PREVIEW shows a node's live view
(try it with the PC node, `firmware/wcue_node`).
Waiting for hardware or phase 2: the WCUE LED Node (MATRIX live view, TEST on
the node) and the mic (SOUND palettes, PROPS > SOUND, AUDIO meters).
Firmware UPDATE and WEB APP are in OPTIONS > BOX & NODES (see
`firmware/wcue_box/README.md`); they are not yet tried on a board.

Without a board, run the box's protocol on the PC (`firmware/wcue_box`):

```bash
python -m platformio run -e pc
```

```bash
.pio/build/pc/program.exe --port 8080
```

With `--web ../../wcue_app/build/web` (after `flutter build web`) the PC
box also serves the app, as the real box does: open `http://localhost:8080`
and connect to `localhost:8080`. `--shows <folder>` keeps the show files,
`--artnet 0` stops its Art-Net output (on by default: universe 1 as
broadcast).
