// OPTIONS > INTERFACE > Mode. END USER: the same page, with what
// opens a page or changes the show grayed out, for the people who
// run the lights and don't program them; DEVELOPER: everything. Kept on the
// device, not in the show or on the box: the bar's screen in END USER, the
// programmer's laptop not.
//
// Holding OPTIONS goes back, with the box's PIN when it has one. A way back without
// it, so that no screen stays stuck: http://<box>/?developer in the browser,
// `dled_app.exe --developer` on Windows. PATCH and OPTIONS ask the PIN there too.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'dled.endUser';

final endUserMode = ValueNotifier<bool>(false);

/// [developer]: opened with ?developer / --developer, so the mode goes off.
Future<void> loadEndUserMode({bool developer = false}) async {
  if (developer) return setEndUserMode(false);
  try {
    endUserMode.value = (await SharedPreferences.getInstance()).getBool(_key) ?? false;
  } catch (_) {}
}

Future<void> setEndUserMode(bool on) async {
  endUserMode.value = on;
  try {
    await (await SharedPreferences.getInstance()).setBool(_key, on);
  } catch (_) {}
}
