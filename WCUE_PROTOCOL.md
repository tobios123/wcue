# WCUE LED: protocol (draft)

Status 2026-11-10, draft, protocol version **1**. How the WCUE LED app (browser,
Android, Windows) talks to the WCUE LED Box, and how the box talks to WCUE LED
Nodes. Requirements: R2-R2e, R4, R7, R63, R64, R74, R108 in
[WCUE_REQUIREMENTS.md](WCUE_REQUIREMENTS.md).

## 1. Principles

- **One WebSocket per client**, `ws://<box>/ws` on port 80, the same for the
  page served by the box and for the apps. TCP gives order and delivery.
- **Text frames are JSON** (commands, replies, changes); **binary frames**
  carry the fast, repeating data (faders, live levels, DMX monitor, matrix
  view, audio meters).
- **The box owns the state.** A client sends commands; the box applies
  them, bumps a revision number and tells **every** client what changed,
  the sender too. A client never assumes its own change landed until it
  sees it (R4: all clients show the same).
- **Big things go over HTTP** on the same port: the show file, GDTF
  uploads, firmware updates. WebSocket messages stay small (under 4 kB).
- **No pop-ups** (house rule): an error reply names the field it belongs
  to, the page shows it there.
- **Names as GDTF**: fixture attributes use GDTF's attribute names
  (`Dimmer`, `Pan`, `Tilt`, `ColorAdd_R`, `ColorAdd_W`, `ColorAdd_UV`,
  `ColorSub_C`, `Color1`, `Gobo1`, `Prism1`, `Zoom`, `Focus1`, `Iris`,
  `Frost1`, `Shutter1` ...), so the library, the engine and the protocol
  share one vocabulary (R34).
- **Forward compatible**: unknown fields and unknown message types are
  ignored, so an older app works with a newer box for what it knows (R7).

## 2. Finding the box

| Way | Detail |
|---|---|
| mDNS (first) | Services `_wcue._tcp` and `_dled._tcp` (the same; until 2.1.6 only the second), port 80. TXT records: `name` (the box's name), `fw` (firmware version), `proto` (protocol version), `role` (`box` or `node`), `mac`. Hostnames `wcue.local` and `dled.local` (R5). Android: through the system picker (R2d) |
| UDP broadcast (fallback) | The client sends the text `WCUE?` (`DLED?` for those of 2.1.6 and before, still answered) to 255.255.255.255, port **21330**; every box and node answers with one JSON line: `{"wcue":1,"dled":1,"role":"box","name":"Main stage","ip":"192.168.1.40","fw":"2.0.0","proto":1}` |
| Typed address | ENTER IP on CONNECT |

### The box built into the app (THIS DEVICE)

The Windows and Android apps carry the box's own protocol, show files and
show engine as a library (`firmware/wcue_box/src/local/local_box.h`, built
by `wcue_app/native/CMakeLists.txt`). The app speaks this same protocol to
it, through dart:ffi instead of a WebSocket: it hands over each message it
would send and takes back what the box would send (`wcue_local_text`,
`wcue_local_binary`, `wcue_local_next`); `wcue_local_api` answers
`GET` / `PUT /api/show` and `/api/backup`. Its `welcome` names the box
`This device` with caps `local` and without `lib` (PERSONALITY uses the
app's own library; types go into the show as on a box without a library).
No light output, no nodes, no mic. Its files: `show.json` (the current
show, saved 2 s after a change), `wcue_box.json`, `shows/`, in the app's
storage.

## 3. Session

```text
client                                  box
  | -- WebSocket open /ws -------------> |
  | -- {"t":"hello", ...} -------------> |
  | <------------ {"t":"welcome", ...} -- |
  | <------------ {"t":"snapshot", ...} - |   the whole live state
  | -- {"t":"sub", ...} ---------------> |   which fast data it wants
  | <---- {"t":"changed", ...} (pushes) - |   from now on: only changes
```

```json
{"t":"hello","app":"WCUE LED","ver":"2.0.0","proto":1,"client":"iPad stage left"}
```

```json
{"t":"welcome","proto":1,"rev":4182,
 "box":{"name":"Main stage","fw":"2.0.0","board":"ESP32-S3-ETH","mac":"a0:b7:65:12:34:56"},
 "caps":["dmx","universes:4","gdtf","matrix","audio","effects"],
 "clients":3,"epoch":2813399051}
```

`epoch` names this start of the box (random at boot, new again after a
whole new show: PUT /api/show, OPEN). A client that comes back to the
same box (Wi-Fi gone for a moment) says where it was:

```json
{"t":"hello","app":"WCUE LED","proto":1,"client":"iPad stage left","resume":{"epoch":2813399051,"rev":4180}}
```

When the epoch is the same and the box still has the pushes after that
revision (it keeps the last 256, at most 16 kB; a push over 4 kB is not
kept), `welcome` says `"resume":true` and the box sends only the missed
`changed` pushes, in order, instead of a snapshot. Otherwise it sends the
snapshot as usual. A box from before ignores `resume`.

`caps` says what this box can do; the app shows only that (R7). A box
with a newer `proto` still answers an older client in the older form
where it can; a client with a newer `proto` than the box gets
`{"t":"err","code":"proto"}` and shows "update the box".

Keep-alive: the box sends `{"t":"ping"}` every 5 s; no `pong` within 15 s
and it drops the client. The client counts the link as lost when it has
heard nothing for 12 s (Wi-Fi gone without the connection closing). It
reconnects by itself (backoff 1, 2, 4 ... 10 s) and resumes, or gets a
fresh snapshot; the connection dot shows the state
(red / green, orange when a node is offline).

## 4. Revisions and changes

Every change the box sends bumps `rev` by 1 (one set that also changes the
address clashes is three pushes: three revisions). Pushes carry it:

```json
{"t":"changed","rev":4183,"path":"fixtures/12","v":{"label":"PAR 5","univ":1,"addr":33}}
```

A client that sees a gap in `rev` (it missed a push) asks for the whole
state again with `{"t":"get","what":"snapshot"}`. `v` is the new value of
that part of the state; `"v":null` means it was removed.

### The state, by path

| Path | What |
|---|---|
| `box` | name, IP settings, firmware, board, clock; `rdmLinks`: which library type an RDM model is (5, RDM) |
| `outputs/<u>` | universe u: XLR on/off, Art-Net on/off + universe, sACN on/off + universe |
| `library/<id>` | a fixture type from GDTF: maker, model, modes (`name`, `channels`, `attrs` in channel order, `cells`, `sets`: named slots per attribute with `v` and a colour `rgb` on colour wheels, `defaults`: levels that don't start at 0). The **app** reads the `.gdtf` file and sends this summary with `set` (the box doesn't unpack zips); the file itself can follow over HTTP for other clients. A type from the open library (`source` `qlcplus` / `ofl`, `wcue_app/assets/library/OPEN_LIBRARY.md`) also has `ranges`: each channel's DMX ranges once, a list of `[from, to, name, {k, rgb, gobo}]` (0-255 of the coarse byte; `k` the kind: `open`, `closed`, `strobe`, `pulse`, `random`, `slot`, `rotate`, `shake`, `reset`, `sound`, `none` ...; `rgb` a colour slot's colour, `gobo` its picture's name), and each mode's `ranges` gives the index into it per channel (`null`: none); it has no `sets`, they are read from the ranges (the named ranges of a slot attribute, not `none`, on a colour or gobo wheel only `slot` / `open` / no kind, the first of a name at its `from`; `gdtf.dart` `withSlots`, the engine the same). `kind` (Moving Head, Par ...) and `phys` (`pan`, `tilt` in degrees, `beam` [min, max] degrees, `power` W, `weight` kg, `size` [w, h, d] mm, `bulb`, `lumens`, `kelvin`) |
| `fixtures/<slot>` | patch: label, type id, mode, universe, address, flags (invert / swap / virtual dimmer), `whiteMode` (`accurate` / `brighter` / `none`), `amberMix`; a matrix tile has `type` `matrix`, `matrix` and `seg` instead of an address (PATCH AS) |
| `groups/<n>` | name, fixture slots (in order) |
| `layout/<slot>` | x, y, rot, flip; a screen also w, h (layout cells it covers, R110: a 2D effect over screens and fixtures is drawn on one canvas, each node shows its part: `canvas` [cw, ch, ox, oy, ow, oh] in its look) |
| `matrices/<n>` | node, outputs, panels, ledmap (WLED ledmap.json, place -> LED), gaps (WLED 2d-gaps.json: per place in wiring order -1 no LED, 0 dark, 1 normal; R104), segments, patch-as, streamIn |
| `playbacks/<n>` | label, go mode, repeat, background, exclusive, `group` (1-10: a colour group, higher numbers work the same without a colour in the app; a GO releases the others of its group, on any row and page, instead of `exclusive`'s row of 8; 0 / absent: none), intensity, speed, sound trigger, cue list; `merge`: `htp` for a playback imported from Classic / an LPU (every attribute HTP against the other playbacks, as the LPU; else LTP); `start`: true: on by itself after a power-on (then only these play, from their first cue, instead of what played before; not for go mode Flash / Solo; other restarts go on as it was) |
| `playbacks/<n>/cues/<i>` | number, label, fade, delay, condition, the recorded values and FX; an imported FX also has `lpu` (`wave`, `size`, `speed`: the LPU's bytes, run with the LPU's maths) and `offsets` (each fixture's phase) |
| `positions/<n>` | stored positions |
| `palettes/<n>` | own palettes (the 73 WLED ones are built in, by id) |
| `programmer` | selection, values, FX, loaded cue |
| `live` | the slow part of the live state: active cue per playback, flash, release, `blackout`, `master` (0-65535, the level of all output; absent on a box from before it: the app hides its master), `locked` and `clashes` (the slots whose addresses overlap, shown red in PATCH) (the fast part is binary, 8) |
| `nodes/<id>` | node status: online, link, fps, clock offset, firmware |
| `box/shows` | the show files kept on the box (OPTIONS > SHOW FILES); `box/randomSecs`: the random palette's timer (1-255 s); `box/pinSet` |
| `input` | the DMX input map (R114): `source` (off / artnet / sacn), `universe`, `map` [{`ch`, `do`: fader / speed / go / back / flash / release / blackout, `pb`}] |
| `audio` | mic settings (the levels are binary) |
| `show` | name, saved state |

### The state as JSON

The snapshot (`{"t":"snapshot","rev":N,"state":{...}}`) holds every path
above. Rules for the values:

- **Levels are integers 0-65535** (16 bit), never floats: intensity,
  colour, faders, pan / tilt (32768 = centre), FX size / speed / phase.
  8-bit channels use the high byte. Times are **milliseconds**.
- Numbering starts at **1** for slots, playbacks, cues, groups, universes
  (as the pages show them); lists in JSON are in that order.
- Absent fields mean "default"; the box leaves defaults out of pushes.

```json
{
 "box": {"name":"Main stage","fw":"2.0.0","board":"ESP32-S3-ETH","mac":"a0:b7:65:12:34:56",
         "ip":"192.168.1.40","dhcp":true,"mask":"255.255.255.0","clock":482113},
 "outputs": {"1": {"xlr":true,"artnet":true,"artnetUniverse":0,"sacn":false,"sacnUniverse":1},
             "2": {"xlr":true,"artnet":true,"artnetUniverse":1,"sacn":false,"sacnUniverse":2}},
 "library": {"generic-rgbw-par": {"maker":"Generic","model":"RGBW Par","source":"converted",
             "modes":[{"name":"4 ch","channels":4,"cells":1,"attrs":["ColorAdd_R","ColorAdd_G","ColorAdd_B","ColorAdd_W"]}]}},
 "fixtures": {"1": {"label":"PAR 1","type":"generic-rgbw-par","mode":"8 ch","univ":1,"addr":1,
                    "invPan":false,"invTilt":false,"swapPT":false,"virtDim":false,"whiteMode":"accurate"}},
 "groups": {"1": {"name":"ALL PARS","fixtures":[1,2,3,4]}},
 "layout": {"1": {"x":6,"y":21,"rot":0}},
 "playbacks": {"1": {"label":"Intro","go":"go","repeat":"loop","background":false,"exclusive":false,
                     "intensity":65535,"speed":0,"sound":{"listen":"off"},
                     "cues":[{"n":1,"label":"Blue wash","fade":2000,"delay":0,"cond":"halt",
                              "values":{"1":{"Dimmer":65535,"ColorAdd_B":65535}},
                              "palette":{"id":9,"spread":"group","fixtures":[1,2,3,4]},
                              "fx":[{"kind":"intensity","fx":"sine","fixtures":[1,2,3,4],"size":65535,"speed":16384,"phase":65535}]}]}},
 "positions": {"1": {"name":"Drums","pan":{"8":40000},"tilt":{"8":22000}}},
 "palettes": {"201": {"name":"Club","stops":[[0,"1e88e5"],[128,"7c4dff",{"UV":40000}],[255,"000000"]]}},
 "programmer": {"selection":{"fixtures":[1,2,3,4],"groups":[]},"values":{"1":{"Dimmer":65535}},"fx":[],"loaded":null},
 "live": {"blackout":false,"master":65535,"locked":false,"playbacks":{"1":{"cue":1,"running":true}}},
 "show": {"name":"Main stage 2026","dirty":false,"savedAt":"2026-11-10T12:04:00"}
}
```

Phase 2 adds `matrices/<n>` (node, outputs, panels, gaps, segments,
patchAs; the fields of MATRIX in WCUE_UX_FLOW.md 2.3), `nodes/<id>`
(`online`, `link`, `fps`, `offset`, `fw`) and `audio` (`source`,
`squelch`, `gain`, `agc`, `scale`, `limiter`, `rise`, `fall`, `toNodes`),
with the same rules.

## 5. Commands (client to box)

Every command may carry `"id"`; the box answers `{"t":"ok","id":...}` or
`{"t":"err","id":...,"code":"...","field":"...","msg":"..."}`. The real
effect always arrives as a `changed` push.

### Show objects (edit)

```json
{"t":"set","id":7,"path":"fixtures/12","v":{"type":"generic-rgbw-par","mode":"8 ch","univ":1,"addr":33}}
{"t":"set","id":8,"path":"groups/2","v":{"name":"FRONT BARS","fixtures":[5,6]}}
{"t":"del","id":9,"path":"fixtures/12"}
```

`set` replaces the given fields of that object and leaves the others. The
box checks it (an address clash is allowed, as Classic, and shows red;
PLAYBACK / EDIT are locked while it lasts: R35).

### Playback (PLAYBACK page)

```json
{"t":"pb","pb":12,"do":"go"}
{"t":"pb","pb":12,"do":"flash","on":true}
{"t":"pb","pb":12,"do":"release"}
{"t":"pb","do":"release_all"}
{"t":"pb","pb":12,"do":"swap","with":13}
{"t":"blackout","on":true}
{"t":"master","v":32768}
```

The master dims the intensity of everything, where BLACKOUT works: the dimmer
channels, the colours of a fixture without one, and the matrices; not colour,
position, gobo or shutter. Not kept: after a restart
of the box it is full again.

Faders and speed knobs move often: they go as **binary** (8.1), not JSON.

### Programmer (EDIT and its pages)

```json
{"t":"sel","fixtures":[1,2,3,4],"groups":[]}
{"t":"sel","do":"odd"}
{"t":"prog","set":{"1":{"Dimmer":65535,"ColorAdd_R":6554}}}
{"t":"colour","rgb":[6554,29491,65535],"extra":{"W":0,"A":0,"UV":0},"slot":"C1"}
{"t":"palette","id":9,"spread":"group"}
{"t":"fx","kind":"colour","fx":"steps3","size":45875,"speed":32768,"phase":65535,"from":"palette"}
{"t":"effect","fx":"colorwaves","sx":115,"ix":179,"c1":128,"pal":9}
{"t":"prog","do":"clear"}
{"t":"cue","pb":1,"do":"record","cue":3}
{"t":"cue","pb":1,"do":"load","cue":3}
```

`{"t":"edit","on":true}` tells the box that EDIT (or one of its pages) is
open on this client: the programmer shows on the output only while some
client has EDIT open, as Classic (decided 2026-11-11).

What the engine keeps in `programmer` (and RECORD copies into the cue):
`values` (slot to attribute to level), `colours` (`C1`-`C3`: `rgb` +
`extra`), `colour` (the last pick, for the wheel), `palette` (`id`,
`spread`, `parts`: the fixture lists the palette spreads over, one per
selected group plus the rest), `effect` (`fx`, `sx`, `ix`, `pal`,
`fixtures`), `fx` (list: `kind`, `fx`, `size`, `speed`, `phase`,
`fixtures`, and per kind `from` / `pal` (colour), `smooth` (position),
`attr` / `slots` (beam)), `wheelMatch`. A `colour` pick on C1 writes the
mixed emitter levels into `values` (so the faders show it) and takes the
fixtures out of the palette and effect; a `palette` pick removes their
colour values (the palette shows instead).

`colour` and `palette` work on the whole selection: each fixture mixes
with its own emitters, a wheel-only fixture takes the nearest slot, a
group gets the palette spread over its heads (R22f, R22g). `spread` is
`group`, `all` or `solid`.

### Files and box

| HTTP | What |
|---|---|
| `GET /api/show` | the show as JSON (gzip) |
| `GET /api/backup`, `PUT /api/backup` | R119: box settings (no PIN), the show and every show file in one JSON |
| `PUT /api/show` | load a show (replaces the current one; every client gets a snapshot) |
| `POST /api/www?path=<file>` | one file of the app's web build into the box's `/www` (`?clear=1` empties it first); OPTIONS > BOX & NODES > WEB APP |
| `POST /api/lib` | fixture types into the box's library (`{"types":{...}}`, the fixture library below) |
| `POST /api/gdtf` | one or more `.gdtf` files or a zip (R34f) |
| `GET /api/gdtf/<id>` | a fixture type's file |
| `POST /update` | firmware update (R6): a multipart upload of `firmware.bin`; the box restarts |
| `GET /` | the WCUE LED page |
| `GET /api/status`, `GET /api/alive`, `GET /api/coredump` | how the box is doing (with the hang guard's note), a probe, the last crash's core dump |

With a PIN set (R118), the writes (`PUT /api/show`, `PUT /api/backup`,
`POST /api/lib`, `POST /api/www`, `POST /update`) need it in the header
`X-WCUE-PIN` (or `X-DLED-PIN`, all that 2.1.6 and before know), else `403` / `{"t":"err","code":"pin"}`. Five wrong PINs
in a row (here or with the `pin` command) block every try for 30 s.

A Classic / LPU `.show` (R33, R34c) is converted **in the app**
(`wcue_app/lib/import/classic_show.dart`, with the shared reader in
`packages/wcue_core`) and sent as a whole show with `PUT /api/show`; the
fixture types it needs are made from the profile codes the `.show` carries
when the box's library doesn't have them.

Show files on the box (OPTIONS > SHOW FILES) are commands:
`{"t":"show","do":"save_as","name":"Bar night"}`, `"open"`, `"rename"`,
`"remove"`, `"new"`. `{"t":"show","do":"keep"}` saves the current show under a
free name ("Bar night kept") when its show file isn't the same, and does
nothing when it is (the apps 2.1.5 and 2.1.6 send it before a synced show;
later ones don't). `save_as` with
`"free":true` takes a free name ("Bar night (2)") when that file is another
show, instead of writing over it.

SYNCED SHOWS (below the show files) come from GitHub: the public repository
`wcue-shows` has only `index.json` and the shows, put there with
`show_publish.py`. The **app** fetches them (`wcue_app/lib/proto/synced_shows.dart`),
the box needs no internet. OPEN there is `PUT /api/show`, then `save_as` with `free`:
as OPEN of a show file, it replaces the current show, changes not saved are gone.

A big show takes the box's flash seconds to write: the reply to a `show` command
comes when it is done, so an app waits a minute for it (5 s for the others). The box
writes from a copy, without the lock its frames need: the lights go on meanwhile.

### The fixture library (`lib`)

A box with the `lib` cap (the S3: on its flash, 9.9 MB; the WT32's 192 kB
is too small) keeps a fixture library apart from the show: every type it
has, in 64 files the makers share, packed with deflate
(`firmware/wcue_box/lib/proto/fixlib.h`, `zfile.h`: the open and the
converted library, 10 MB unpacked, take 1.7 MB). A show
keeps only the types it uses (`library/<id>`); PERSONALITY browses the
box's library and patching copies a type into the show. Every app on the
box sees the same library.

| Command | Reply (`t`: `lib`, with the `id`) |
|---|---|
| `{"t":"lib","do":"makers"}` (`"gone":true`: with removals, below) | `rev`, `makers`: [{`maker`, `n`, `digest`, and with removals `gone`, `all`}] |
| `{"t":"lib","do":"models","maker":"Chauvet"}` (`"gone":true`: with removals) | `rev`, `maker`, `models`: [{`id`, `model`, `modes` (how many), `hash`, a removal's `gone`}] |
| `{"t":"lib","do":"get","maker":"Chauvet","ids":["chauvet--slimpar-56"]}` (`ids`, not `id`: that is the command's own) | `rev`, `maker`, `types`: {id: type or removal} (the ones it has) |
| `{"t":"lib","do":"add","types":{"<id>":type, ...}}` (types and removals) | `added`, `same`, `replaced`, `kept`, `removed`, `rev`, `changed` (makers) |

A type is as in `library/<id>` and has its `maker`; `hash` (8 hex digits)
is the same for the same type, so an app sees what it already has. The
merge rule for an id the library has: the same type is `same`; a better
source replaces it (`replaced`: a maker's GDTF, no `source`, over the open
library's `"source":"qlcplus"` / `"ofl"`, over `"source":"converted"`, over
`"source":"classic"`), and of the same source rank a newer `ver` (the open
library's, e.g. `20261201`; none is 0); else the library's stays (`kept`). After a change every client gets
`{"t":"libChanged","rev":12,"makers":["Chauvet"]}`. Adding needs the PIN
when there is one (R118); browsing does not. Errors: `missing` (no such
maker / ids), `value`, `full` (the flash: adding keeps 1 MB free for the
shows; the files written before stay), `broken` (a library file does not
unpack: never written over), `busy` (no library).

The box also adds the types a show brings on its own: a `set
library/<id>` (IMPORT GDTF, PERSONALITY, a Classic import) and every type of
a whole new show (PUT /api/show, a show file opened, a backup restored, the
saved show at start) go into the library by the same merge rule, after the
command (without the lock, like `lib`); a change brings `libChanged`. Types
without a `maker`, or that the library would refuse, stay in the show only.

**Removals.** A type leaves the libraries by a removal under its maker and
id (a library keeps a type by maker and id: the same id may be another
maker's, as after the open library spelled makers one way and kept the ids):

```json
{"maker":"Zz Test","model":"T1","source":"ofl","ver":20261202,"gone":true}
```

the removed type's `maker`, `model` and `source` (so the same rank) and its
`ver` + 1, nothing else (`lib_sums.dart` `libRemoval`; the same type, the same
removal). It goes in by `add` like a type and is merged by the same rule, with
one more step: of the same rank and `ver` a type beats a removal. So it beats
the type it removed and every older copy: an app or an app build from before,
a show (`set library/<id>`, a show opened) bring that copy back no more (the
box answers `kept`). A newer version (the next open library) or a better
source (a maker's GDTF) brings the type back. A removal that wins drops that
maker's type; `removed` counts those. There is no remove command: an app
makes the removal from the type (PATCH > PERSONALITY > REMOVE: a model, or
with none chosen the maker's every model; IMPORT GDTF of a type removed
before gives it a `ver` past the removal) and adds it to its own library and
the box's; the sync takes it to every other box and app.

Browsing as before lists types only: `makers` leaves out a maker with
removals only, its `n` and `digest` are over its types; `models` lists types.
With `"gone":true` (an app that knows removals) the reply says
`"gone":true`, `makers` lists every maker, with removals `gone` (how many) and
`all` (the digest over types and removals together), and `models` lists the
removals too (`"gone":true`, `modes` 0). A box from before ignores the field:
no `gone` in the reply, and the app syncs types only, as before. The box keeps
removals in the same files as types (a models line's rank field ends in `g`);
`DELETE /api/lib` drops them too, and the apps bring theirs again.

The open library's removals come with it:
`wcue_app/assets/library/library.gone.json` (`[[id, removal], ...]`), made by
`tool/open_library.py` from the library before (every maker and id it had and
the new one lacks, `ver` at least the new `VERSION`; `--gone-from <old>` without
the sources). The app adds them at start, after the built-in types, and keeps
the removals it learns or makes on the device.

A maker's `digest` (8 hex digits) is FNV-1a over `<id> TAB <hash> LF` of
its types, ids sorted (`all`: of its types and removals); a type's `hash` is
FNV-1a over its JSON. An app
works out the same from its own library (`wcue_app/lib/proto/lib_sums.dart`),
so on connect (asking with `"gone":true`) it reads only the makers whose
digests differ, takes what the box has better or it lacks, and adds what the
box lacks, removals as types
(`wcue_app/lib/proto/lib_sync.dart`, in parts of 40 kB: the box takes
messages up to 64 kB); after `libChanged` it compares the changed makers.
After a sync the app remembers, per box (its `mac`), each compared maker's
two digests; the next connect compares only the makers whose digests are
not the remembered ones, so a reconnect to a box where nothing changed is one
`makers`. The web app does not copy the box's types (a browser keeps only a
few MB, and the app from the box reads the box's library in PERSONALITY; a
show carries its own types): it gives the box its types and removals and
takes the box's removals only. Running a show needs no library.
A library from before (a file per maker) is moved into the shared files
once at start, digests worked out (on the S3: 7,103 types, ~15 min, the web
server after it; a move cut short goes on at the next start).

`POST /api/lib` takes the same `{"types":{...}}` (up to 1 MB) and answers as
`add`: the PC tool `dart run tool/upload_library.dart <box> ../gdtf_out`
(in `wcue_app`) loads the whole converted library that way, one maker at a
time (on the S3: 6,073 types, ~11 min). Parts of ~100 kB: a part of 600 kB
took ArduinoJson longer than the watchdog's 5 s. `DELETE /api/lib` (the PIN
when there is one) empties the library (`{"t":"ok","do":"clear","rev":n}`,
then `libChanged` with every maker it had); the apps bring theirs again
when they connect.

### RDM on the DMX ports (`rdm`)

A box with the `rdm` cap talks RDM (ANSI E1.20) on its DMX ports (universe 1's
XLR, and universe 2's on a box with the `xlr:2` cap): it finds the fixtures on
the lines that answer RDM, reads what they are, makes one flash and sets its
DMX address and mode (`firmware/wcue_box/lib/rdm`). The S3 needs the RS-485
drivers' RO wired to GPIO18 and GPIO40 (WCUE_S3_PINS.md); the WT32 has no RDM.
The PC box simulates fixtures with `--sim-rdm N`, on a second output with
`--sim-rdm2 N`; `--sim-rdm-real N`: named as real ones (their model ids are
made up), to try the link to the library.

| Command | What it does |
|---|---|
| `{"t":"rdm","do":"get"}` | the reply is the list (below) |
| `{"t":"rdm","do":"find"}` | finds the fixtures again (6 in ~1 s), keeping the known ones: one that does not answer gets `missing`; with `"fresh":true` the list starts empty |
| `{"t":"rdm","do":"forget"}` | drops the missing ones from the list |
| `{"t":"rdm","do":"read","uid":"..."}` | reads its settings (below) |
| `{"t":"rdm","do":"param","uid":"...","pid":n,"value":v}` | sets one setting (a number, or a text for `text`), then reads it back |
| `{"t":"rdm","do":"identify","uid":"7ff2:00201f19","on":true}` | that fixture flashes (one at a time: the others stop) |
| `{"t":"rdm","do":"set","uid":"...","addr":1-512,"mode":n}` | its DMX address and / or mode (1..its modes); read back after |

The reply is `rdm` with the `id` (for `get` also the list); errors: `value`,
`missing` (no such uid in the list), `busy` (no RDM). Everything but `get`
needs the PIN when there is one. A command goes to the line its fixture is on,
`find` and `forget` to both. The work goes on between DMX frames (that line's
DMX at 20 frames / s meanwhile, both at 30 when both lines have work, taking
turns); every client hears the list as it changes (while
busy at most twice a second):

```json
{"t":"rdm","busy":false,"devices":[{"uid":"7ff2:00201f19","univ":1,"maker":"Sim Movers","model":"Spot 60","modelId":4660,
 "label":"","footprint":11,"addr":1,"mode":1,"modes":[{"footprint":11,"name":"11 ch basic"},
 {"footprint":16,"name":"16 ch extended"}],"identify":true,"err":"no answer"}]}
```

After `read` a fixture also has `params`, its settings in the box's order:
`{"pid":835,"name":"Dimmer curve","kind":"choice","value":1,"first":1,
"options":["Linear","Square"],"set":true}`. `kind`: `bool` (0 / 1), `choice`
(`value` from `first`: the option at `value - first`), `number` (`min`,
`max`, maybe `unit`), `text`. `set` false: shown only (hours, a sensor,
the software version). The fixture says what it has (SUPPORTED_PARAMETERS):
the standard settings the box knows (name, lamp, pan / tilt invert and
swap, display, dimmer curve, response time, PWM frequency, maximum level,
hours) and the maker's own (0x8000-0xFFDF, PARAMETER_DESCRIPTION: name,
range, unit; their values have no names).

`univ`: the universe whose XLR the fixture hangs on (not told: 1).
`label` (DEVICE_LABEL) only when the fixture has one, `identify` only when
on, `missing` only when it did not answer the last find, `err` only after a
command it did not take (`no answer`, `refused`). A patched fixture keeps
the RDM fixture it was given to in `fixtures/<slot>` `rdm` (its uid, set by
the app's PATCH > RDM), so the app can tell later whether that unit still
has the patch's address and mode.

**Which library type it is.** The box only tells what the fixture says; the
app finds its type (`wcue_app/lib/proto/rdm_link.dart`), in this order:

1. What was chosen before, kept on the box for every show and app:
   `box` `rdmLinks` `{"02e2:0007":{"maker":"CLF","type":"clf--yara",
   "modes":{"4":"11 ch"}}}`. The key is the uid's maker id and `modelId`
   (4 hex digits each), `modes` the RDM mode -> the type's mode name. `set
   box` replaces the whole `rdmLinks`.
2. The names it tells: the maker by its ESTA id or name without company
   words ("CLF Lighting BV" is CLF), the model by the same letters and
   digits ("RUSH MH 6 Wash" is Rush MH6 Wash; "Yara XS" is not Yara).
3. Neither: the user picks it in PERSONALITY's library.

The mode is the type's one with the same channel count; where either side
has several with that count (HSV / HSI), their names must agree, else the
user picks. Nothing is patched by itself: the user taps an empty tile and
says Ok (once per model and mode on a visit).

## 6. Subscriptions

The box only sends fast data a client asked for, so a phone on PLAYBACK
doesn't get the DMX monitor:

```json
{"t":"sub","live":true,"dmx":[1],"view":"matrices/1","audio":true}
```

`live`: playback levels and states (8.2), on by default. `dmx`: universes
for the channel view (OPTIONS > DMX OUTPUTS). `view`: one matrix's live
view (R108; the box relays it from the node only while someone watches).
`audio`: meters for OPTIONS > AUDIO and the MIC dot. Sending `sub` again
replaces the earlier one.

## 7. Errors

| Code | When |
|---|---|
| `proto` | the client's protocol is newer than the box's |
| `path` | no such object |
| `value` | a field out of range; `field` names it |
| `locked` | EDIT / PLAYBACK locked (an address clash) |
| `busy` | the box is loading a show or updating |
| `full` | memory full (a show bigger than the box can hold) |
| `missing` | `lib`: no such maker or type in the box's library |

## 8. Binary frames

Little-endian. Byte 0 is the frame type.

| Type | Direction | Content | Rate |
|---|---|---|---|
| `0x01` faders | client to box | count n (u16), then n x (playback u16, kind u8: 0 fader / 1 speed, value u16 0-65535) | as the finger moves, at most 50 / s per client |
| `0x02` live | box to client | rev u32, count n (u16), then n x (playback u16, level u16, speed i16, cue u16, flags u8: running / flashing / fading). Every playback once a second and in a client's first frame; in between only the playbacks that changed (the client keeps the others) | 10 / s while something moves, else once a second |
| `0x03` DMX | box to client | universe u8, 512 bytes | 10 / s, only when subscribed |
| `0x04` matrix view | box to client | matrix u8, width u8, height u8, then width x height x RGB (scaled down as WLED: at most 1,024 pixels) | 10 / s, only when subscribed |
| `0x05` audio | box to client | volume u8, peak u8, beat u8, 16 bands u8 | 20 / s, only when subscribed |

## 9. Box and nodes (R2b, R63, R64, R74)

| What | How |
|---|---|
| Discovery | Nodes announce `_wcue._tcp` and `_dled._tcp` with `role=node`; a node finds the box as `_dled._tcp` with `role=box` (or is given its address). The box lists the nodes that connect (`nodes/<id>`: OPTIONS > BOX & NODES, MATRIX > OUTPUTS > NODE) |
| Setup and looks | The node opens a WebSocket to the box, `ws://<box>/node` (the box doesn't need to know the node's address in advance) and says `{"t":"node_hello","id":"node-a1b2c3","fw":"2.0.0"}`; the box answers `welcome` (with its time), then sends `{"t":"setup","matrix":1,"m":{...matrices/1}}` (the matrix whose `node` is this id; `matrix` 0: none), `{"t":"palettes","own":{...}}`, and on every change the **look** per segment: `{"t":"look","seg":1,"fx":"pacifica","sx":128,"ix":128,"c1":128,"c2":128,"c3":16,"o1":false,"o2":false,"o3":false,"pal":0,"cols":[[r,g,b,w],...3],"bri":255,"start":482113}` (`seg` 0: every segment, a matrix patched as one tile; `fx` is an effect id, or `palette` / `solid`; `start`: box clock time the effect counts from). The node sends `{"t":"stat","fps":40,"offset":-12,"ma":2400,"limited":false,"leds":512,"ip":"..."}` every 2 s; `{"t":"identify"}` blinks it, `{"t":"test"}` runs the wiring test |
| Clock | The node pings over its WebSocket every 2 s (`{"t":"time","t0":<node ms>}`, the box answers `{"t":"time","t0":...,"box":<box ms>}`) and keeps the offset of the shortest round trip, so effects run on the box's time and all screens and fixtures stay in step (target: within one frame). A UDP clock (**21331**) is not needed so far |
| Audio | UDP **21332**, broadcast, the WLED-style 44-byte packet (volume, peak, 16 bands, major peak, magnitude) about 50 times a second (R74) |
| Live view | While a client subscribes to `matrices/<n>` the box sends the node `{"t":"view","on":true}`; the node sends its scaled-down frame (8, type `0x04`: matrix, width, height, RGB, at most 1,024 pixels) 10 times a second and the box passes it to those clients |
| Box gone | The node keeps playing its last look on its own clock and reconnects; then the box sends the setup and look again (R60d) |
| Streaming instead | For third-party pixel controllers on a cable: DDP / Art-Net from the box (R62, later) |

## 10. Open points

1. Access control: none (local network, as WLED and Classic). A PIN for
   EDIT / PATCH later?
2. The WebSocket library on the box (ESPAsyncWebServer's `AsyncWebSocket`,
   as WLED) and its limits (8 clients, queue per client): measure on the
   S3.
3. ~~Exact JSON~~: section 4 ("The state as JSON"); `GET /api/show` is the
   same JSON without `live`, `programmer` and `box`.

## 11. Message reference

Client to box (JSON, `t` = type; `id` optional on all):

| `t` | Fields | Does |
|---|---|---|
| `hello` | `app`, `ver`, `proto`, `client`, `resume` (`epoch`, `rev`; optional) | starts the session (first message) |
| `get` | `what`: `snapshot` or a path | the box answers `snapshot` or `value` (`path`, `v`) |
| `set` | `path`, `v` | change the given fields of an object (creates it if absent) |
| `del` | `path` | remove an object |
| `sub` | `live`, `dmx` (list), `view`, `audio` | which binary data this client wants |
| `pb` | `pb`, `do`: `go` / `back` / `flash` (+ `on`) / `release` / `release_all` / `swap` (+ `with`) / `memory` (+ `levels` {slot: level}, an LPU show's intensity memory; for the replay tests) | playback actions (faders: binary `0x01`) |
| `blackout` | `on` | blackout |
| `master` | `v` (0-65535) | the level of all output |
| `sel` | `fixtures`, `groups`, or `do`: `all` / `odd` / `even` / `invert` / `next` / `prev` / `none` | the programmer's selection |
| `prog` | `set` (slot to attribute to level), or `do`: `clear` / `clear_all` / `home` | programmer values |
| `colour` | `rgb` (3 x 0-65535), `extra` (W / A / UV ...), `slot` (`C1`-`C3`); or `empty`: true (the slot holds no colour: black, colour FX from C1 C2 C3 skip it) | one colour for the selection (R22g) |
| `palette` | `id`, `spread`: `group` / `all` / `solid` | a palette over the selection |
| `wheel` | `match`: true / false | colour wheel auto match (R22f) |
| `fx` | `kind`: `intensity` / `colour` / `position` / `beam`, `fx`, `size`, `speed`, `phase`, options | an FX on the selection (`fx`: `none` removes) |
| `effect` | `fx`, `sx`, `ix`, `c1`-`c3`, `o1`-`o3`, `pal`, `text` (Scrolling Text, max 64 bytes; "" = date and time) | a WLED effect on the selection (EFFECTS, phase 2) |
| `cue` | `pb`, `do`: `add` / `record` / `insert` / `load` / `delete`, `cue` | cue list editing from the programmer; `add` makes a new, empty cue (RECORD fills it) |
| `pos` | `do`: `store` / `recall` / `delete` / `swap`, `n`, `with`, `mode`: `fixtures` / `value` / `order` | stored positions: STORE keeps each selected head's aim and their order; recall `fixtures` = those heads, their own aims, selected; `value` = the first stored aim to every selected head; `order` = the stored aims to the selected heads in order (repeating) |
| `show` | `do`: `new` / `open` / `save` / `save_as` / `keep` / `rename` / `remove`, `name`, `to` | show files on the box |
| `box` | `do`: `restart` / `identify` | the box itself |
| `edit` | `on` | EDIT open / closed on this client (the programmer shows while any client has it open) |
| `pin` | `pin` | unlocks PATCH / OPTIONS on this client when the box has a PIN (R118; `{"t":"box","do":"pin","pin":"..."}` sets it, "" = none; errors `pin`) |
| `lib` | `do`: `makers` / `models` / `get` / `add` (the fixture library, 5) | the box's fixture library; the reply is `lib` |
| `rdm` | `do`: `get` / `find` / `identify` / `set` (RDM, 5) | the fixtures on the DMX line; the reply is `rdm` |
| `pong` | - | answer to `ping` |

Box to client (JSON):

| `t` | Fields | When |
|---|---|---|
| `welcome` | `proto`, `rev`, `box`, `caps`, `clients`, `epoch`, `resume` (true: only the missed pushes follow) | after `hello` |
| `snapshot` | `rev`, `state` | after `welcome`, and on `get snapshot` |
| `value` | `rev`, `path`, `v` | answer to `get` with a path |
| `changed` | `rev`, `path`, `v` | after every change, to every client |
| `ok` | `id` | a command with `id` was done |
| `err` | `id`, `code`, `field`, `msg` | a command failed (7) |
| `lib` | `id`, `do`, and per `do` (5, the fixture library) | answer to `lib` |
| `libChanged` | `rev`, `makers` | the box's fixture library changed, to every client |
| `rdm` | `busy`, `devices` (and `id` as a reply) | the RDM list (5), to every client as it changes |
| `ping` | - | every 5 s |
| `bye` | `reason`: `restart` / `update` / `full` | before the box closes the connection |
