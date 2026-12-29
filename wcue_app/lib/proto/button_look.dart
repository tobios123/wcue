// OPTIONS > INTERFACE > Button colour: how the PLAYBACK tiles show their
// colour group. Kept on the device, not in the show: each screen its own.

import 'package:flutter/foundation.dart';
import 'app_prefs.dart';

const _key = 'wcue.tiles.fullColour';

/// false: a stripe on top, the tile keeps its state colour. true: the whole
/// tile in its group's colour, a white border when it is on.
final fullColourTiles = ValueNotifier<bool>(false);

Future<void> loadButtonLook() async {
  try {
    fullColourTiles.value = (await appPrefs()).getBool(_key) ?? false;
  } catch (_) {}
}

Future<void> setButtonLook(bool full) async {
  fullColourTiles.value = full;
  try {
    await (await appPrefs()).setBool(_key, full);
  } catch (_) {}
}
