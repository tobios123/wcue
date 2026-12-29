# The open fixture library

`library.open.json.gz` is WCUE LED's open fixture library, in every build. It is
made by `tool/open_library.py` from two open fixture collections, converted
to WCUE LED's library format (WCUE_PROTOCOL.md 4, `library/<id>`): every
channel's DMX ranges, the colour wheel and gobo slots, the defaults and the
physical data (pan / tilt range, beam angle, power, weight, size).

| Source | Licence | Types here (`source`) | Version used |
|---|---|---|---|
| [QLC+](https://github.com/mcallegari/qlcplus) fixture definitions (`resources/fixtures`) | Apache License 2.0, `LICENSE-QLCPLUS-APACHE-2.0.txt` | `qlcplus` | commit 6e7fdae6d7 |
| [Open Fixture Library](https://github.com/OpenLightingProject/open-fixture-library) (`fixtures`) | MIT, Copyright (c) 2017 Florian & Felix Edelmann, `LICENSE-OFL-MIT.txt` | `ofl` | commit d4cc0dd6dc |

Changes made to the source data: the fixtures are converted to WCUE LED's own
JSON (GDTF attribute names; ranges and wheel slots as DMX values and short
names; gobo pictures are not included, only their names). A model in both
collections is taken from the Open Fixture Library unless QLC+ has more
modes. A maker spelt more than one way (QLC+ "beamZ", the Open Fixture
Library "cameo") is spelt one way (`MAKERS` in the script: the spelling of
WCUE LED's converted library, else the one most of its types have), so it is one
maker with one set of ids. A decimal a box would write back otherwise (8.9
becomes 8.900001 in ArduinoJson) is stored as the box writes it, so a type's
hash is the same in the app and on a box. Nothing else is changed.

Remake it from newer copies of both:

    git clone --depth 1 https://github.com/mcallegari/qlcplus
    git clone --depth 1 https://github.com/OpenLightingProject/open-fixture-library
    python tool/open_library.py --qlc qlcplus/resources/fixtures --ofl open-fixture-library/fixtures

and update the commits above. When the script makes different types, raise
its `VERSION` (every type's `ver`) to the day's date (or one more): boxes and apps
replace an open type of an older version with the new one (an open type
of the same version stays as they have it).
