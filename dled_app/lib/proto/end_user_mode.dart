// OPTIONS > INTERFACE > Mode. END USER: the same page, with what
// opens a page or changes the show grayed out, for the people who
// run the lights and don't program them; DEVELOPER: everything. Kept on the
// device, not in the show or on the box: the bar's screen in END USER, the
// programmer's laptop not. Mode is for now, Start in for each time the app is
// opened.
//
// Holding OPTIONS goes back, with the box's PIN when it has one. A way back without
// it, so that no screen stays stuck: http://<box>/?developer in the browser,
// `wcue_led.exe --developer` on Windows. PATCH and OPTIONS ask the PIN there too.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _startKey = 'dled.startMode', _oldKey = 'dled.endUser';

/// The mode now, until the app is closed.
final endUserMode = ValueNotifier<bool>(false);

/// OPTIONS > INTERFACE > Start in: the mode each time the app is opened (true:
/// END USER), whatever it was left in. Kept on the device.
final startInEndUser = ValueNotifier<bool>(false);

/// [developer]: opened with ?developer / --developer, so DEVELOPER this time.
Future<void> loadEndUserMode({bool developer = false}) async {
  try {
    final p = await SharedPreferences.getInstance();
    // not chosen yet: the mode an app from before Start in was left in
    startInEndUser.value = p.getBool(_startKey) ?? p.getBool(_oldKey) ?? false;
  } catch (_) {}
  endUserMode.value = startInEndUser.value && !developer;
}

Future<void> setStartInEndUser(bool on) async {
  startInEndUser.value = on;
  try {
    await (await SharedPreferences.getInstance()).setBool(_startKey, on);
  } catch (_) {}
}
