// END USER (OPTIONS > INTERFACE): only the playbacks with something on them,
// the pages and BLACKOUT; UNLOCK goes back, with the box's PIN when it has
// one, and never stays stuck when the box is gone.

import 'dart:convert';

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/end_user_mode.dart';
import 'package:dled_app/screens/options_screen.dart';
import 'package:dled_app/screens/page_buttons.dart';
import 'package:dled_app/screens/playback_screen.dart';
import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/playback_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_screen_test.dart' show FakeLink;

void main() {
  late FakeLink link;
  late BoxClient c;

  setUp(() {
    forgetOpenedPages();
    SharedPreferences.setMockInitialValues({});
    endUserMode.value = false;
  });

  Future<void> start(WidgetTester t, {bool pin = false, Size size = const Size(1024, 768)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    link = FakeLink();
    c = BoxClient(opener: (_) async => link);
    await c.connect('box');
    link.box({'t': 'welcome', 'box': {'name': 'B'}, 'caps': []});
    link.box({
      't': 'snapshot',
      'rev': 1,
      'state': {
        'box': {'pinSet': pin},
        'playbacks': {
          '1': {'label': 'Red', 'cues': [{}]},
          '9': {'label': 'A long name for a playback', 'cues': [{}, {}]},
          '65': {'label': 'Two', 'cues': [{}]},
        },
      },
    });
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: c)));
    await t.pump();
  }

  // the client's timers must be gone before the test ends
  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    c.dispose();
  }

  List<Map> sent() => [for (final s in link.sent) if (s is String) jsonDecode(s) as Map];

  for (final size in const [Size(1024, 768), Size(768, 500), Size(768, 1300)]) {
    testWidgets('only the playbacks, at ${size.width} x ${size.height}', (t) async {
      await start(t, size: size);
      await setEndUserMode(true);
      await t.pump();
      expect(find.byType(PlaybackTile), findsNWidgets(2));
      expect(find.byType(FaderStrip), findsNothing);
      expect([for (final b in t.widgetList<AppButton>(find.byType(AppButton))) b.label], ['UNLOCK', '1', '2', 'BLACKOUT']);
      await t.tap(find.text('Red'));
      expect(sent().last, containsPair('do', 'go'));
      expect(t.takeException(), isNull);
      await stop(t);
    });
  }

  testWidgets('from INTERFACE into the mode; no PIN: UNLOCK goes back', (t) async {
    await start(t);
    await t.tap(find.text('OPTIONS'));
    await t.pumpAndSettle();
    await t.tap(find.text('INTERFACE'));
    await t.pump();
    await t.tap(find.text('END USER'));
    await t.pumpAndSettle();
    expect(find.byType(OptionsScreen), findsNothing);
    expect(find.text('PATCH'), findsNothing);
    endUserMode.value = false; // kept on the device: on again at the next start
    await loadEndUserMode();
    await t.pump();
    expect(find.text('UNLOCK'), findsOneWidget);
    await t.tap(find.text('UNLOCK'));
    await t.pumpAndSettle();
    expect(find.text('PATCH'), findsOneWidget);
    await stop(t);
  });

  testWidgets('a PIN: a wrong one stays, the right one goes back', (t) async {
    await start(t, pin: true);
    await setEndUserMode(true);
    await t.pump();
    for (final ok in [false, true]) {
      await t.tap(find.text('UNLOCK'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), ok ? '1234' : '1');
      await t.tap(find.text('Ok'));
      await t.pump();
      final m = sent().lastWhere((m) => m['t'] == 'pin');
      link.box(ok ? {'t': 'ok', 'id': m['id']} : {'t': 'err', 'id': m['id'], 'code': 'pin'});
      await t.pumpAndSettle();
      expect(find.text('PATCH'), ok ? findsOneWidget : findsNothing);
    }
    c.lock(); // as END USER does: the PIN is asked again
    expect(c.unlocked, isFalse);
    await stop(t);
  });

  testWidgets('box gone: UNLOCK goes back, OPTIONS still asks the PIN', (t) async {
    await start(t, pin: true);
    await setEndUserMode(true);
    c.linkState = LinkState.lost;
    await t.pump();
    await t.tap(find.text('UNLOCK'));
    await t.pump();
    expect(find.text('PATCH'), findsOneWidget);
    expect(c.unlocked, isFalse);
    await stop(t);
  });

  test('?developer / --developer turns the mode off for good', () async {
    await setEndUserMode(true);
    await loadEndUserMode(developer: true);
    expect(endUserMode.value, isFalse);
    await loadEndUserMode();
    expect(endUserMode.value, isFalse);
  });
}
