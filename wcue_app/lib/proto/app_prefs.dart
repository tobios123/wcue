// app_prefs.dart -- the app's settings. Their names began with "dled." until
// 2.1.6: taken over once. The old ones stay, for an update that goes back.

import 'package:shared_preferences/shared_preferences.dart';

const _taken = 'wcue.taken';

Future<SharedPreferences> appPrefs() async {
  final p = await SharedPreferences.getInstance();
  if (p.getBool(_taken) == true) return p;
  // no await before all are set: who asks next must not see half of them
  final set = [p.setBool(_taken, true)];
  for (final k in p.getKeys().where((k) => k.startsWith('dled.')).toList()) {
    final to = 'wcue.${k.substring(5)}';
    if (p.containsKey(to)) continue;
    final v = p.get(k);
    if (v is String) set.add(p.setString(to, v));
    if (v is bool) set.add(p.setBool(to, v));
    if (v is int) set.add(p.setInt(to, v));
    if (v is double) set.add(p.setDouble(to, v));
    if (v is List) set.add(p.setStringList(to, v.cast<String>()));
  }
  await Future.wait(set);
  return p;
}
