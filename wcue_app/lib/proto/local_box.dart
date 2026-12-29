// local_box.dart -- the WCUE LED Box built into the app ("THIS DEVICE"): the
// box's own protocol and show engine (firmware/wcue_box/src/local, built as
// wcue_local.dll / libwcue_local.so by native/CMakeLists.txt), reached
// through dart:ffi instead of a WebSocket. A show is made in the app
// without a box, the same way as on one; no light output. Not on the web
// (the web app always comes from a box).

export 'local_box_stub.dart' if (dart.library.ffi) 'local_box_io.dart';

/// The host name BoxClient uses for the built-in box.
const String kThisDevice = 'this-device';
