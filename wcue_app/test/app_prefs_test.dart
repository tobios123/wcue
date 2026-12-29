import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wcue_app/proto/app_prefs.dart';

void main() {
  test('settings of 2.1.6 and before are taken over once', () async {
    SharedPreferences.setMockInitialValues({'dled.box.last': '10.0.0.7', 'dled.startMode': true, 'other': 1});
    // two at the same moment, as at the start of the app
    final two = await Future.wait([appPrefs(), appPrefs()]);
    for (final p in two) {
      expect(p.getString('wcue.box.last'), '10.0.0.7');
      expect(p.getBool('wcue.startMode'), isTrue);
    }
    final p = two.first;
    expect(p.getString('dled.box.last'), '10.0.0.7', reason: 'an older version may come back');
    await p.remove('wcue.box.last');
    expect((await appPrefs()).getString('wcue.box.last'), isNull, reason: 'only once');
  });
}
