# The app's own fixture library

`library.open.json.gz` is the open library, in every build: the QLC+ and
Open Fixture Library fixtures with every channel's ranges and wheel slots
(`OPEN_LIBRARY.md`: where from, the licences, how to make it again).

`library.gone.json` is the open library's removals: every maker and id an
earlier build had and this one lacks (a maker spelled otherwise, a model
gone), so apps and boxes drop their old copies (`DLED2_PROTOCOL.md` 5, the
fixture library). `tool/open_library.py` writes it with the library.

`library.local.json.gz` here is your own build's fixture library, made from
your converted library (`gdtf_out/`):

    dart run tool/make_app_library.dart ../gdtf_out

It is never in Git (the library is your own). Where both have a model with
the same id, the open library's type is used (it says more). Without either
the app knows the fixtures of the boxes it connects to and the GDTF files
you import.
