// END USER (OPTIONS > INTERFACE): the normal PLAYBACK page with everything
// that opens a page or changes the show grayed out; holding OPTIONS goes back, with the
// box's PIN when it has one, and never stays stuck when the box is gone.

import 'dart:convert';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/end_user_mode.dart';
import 'package:wcue_app/screens/options_screen.dart';
import 'package:wcue_app/screens/page_buttons.dart';
import 'package:wcue_app/screens/playback_screen.dart';
import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/playback_widgets.dart';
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

  List<String> buttons(WidgetTester t, {required bool on}) => [
        for (final b in t.widgetList<AppButton>(find.byType(AppButton)))
          if ((b.onTap != null || b.onLongPress != null) == on) b.label
      ];

  for (final size in const [Size(1024, 768), Size(768, 500), Size(768, 1300)]) {
    testWidgets('the same page, these buttons off, at ${size.width} x ${size.height}', (t) async {
      await start(t, size: size);
      expect(buttons(t, on: false), isEmpty);
      final tile = t.getRect(find.byType(PlaybackTile).first), fader = t.getRect(find.byType(FaderStrip).first);
      endUserMode.value = true;
      await t.pump();
      expect(buttons(t, on: false), ['PATCH', 'OPTIONS', 'EDIT', 'RENAME', 'SWAP', 'PROPS', '+']);
      expect(buttons(t, on: true), ['RELEASE', '1', '2', 'BLACKOUT']);
      expect(find.byType(PlaybackTile), findsNWidgets(64));
      expect(find.byType(FaderStrip), findsNWidgets(8));
      expect(t.getRect(find.byType(PlaybackTile).first), tile); // nothing moved
      expect(t.getRect(find.byType(FaderStrip).first), fader);
      await t.tap(find.text('Red'));
      expect(sent().last, containsPair('do', 'go'));
      await t.drag(find.byType(PlaybackFader).first, const Offset(0, 30));
      await t.pump(const Duration(milliseconds: 50));
      expect(link.sent.whereType<List<int>>().last.sublist(0, 6), [1, 1, 0, 1, 0, 0]); // playback 1's fader
      for (final l in ['PATCH', 'OPTIONS', 'EDIT', 'PROPS', 'MIC']) {
        await t.tap(find.text(l));
        await t.pump();
      }
      await t.tap(find.text('Red'));
      await t.pumpAndSettle();
      expect(sent().last, containsPair('do', 'go')); // nothing was armed, no page opened
      expect(find.byType(PlaybackScreen), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 2));
      await stop(t);
    });
  }

  testWidgets('from INTERFACE into the mode; no PIN: holding OPTIONS goes back', (t) async {
    await start(t);
    await t.tap(find.text('OPTIONS'));
    await t.pumpAndSettle();
    await t.tap(find.text('INTERFACE'));
    await t.pump();
    await t.tap(find.text('END USER').first); // Mode; Start in has one too
    await t.pumpAndSettle();
    expect(find.byType(OptionsScreen), findsNothing);
    expect(buttons(t, on: false), contains('PATCH'));
    await t.longPress(find.text('OPTIONS'));
    await t.pumpAndSettle();
    expect(endUserMode.value, isFalse);
    await stop(t);
  });

  testWidgets('a PIN: a wrong one stays, the right one goes back', (t) async {
    await start(t, pin: true);
    endUserMode.value = true;
    await t.pump();
    for (final ok in [false, true]) {
      await t.longPress(find.text('OPTIONS'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), ok ? '1234' : '1');
      await t.tap(find.text('Ok'));
      await t.pump();
      final m = sent().lastWhere((m) => m['t'] == 'pin');
      link.box(ok ? {'t': 'ok', 'id': m['id']} : {'t': 'err', 'id': m['id'], 'code': 'pin'});
      await t.pumpAndSettle();
      expect(endUserMode.value, !ok);
    }
    c.lock(); // as END USER does: the PIN is asked again
    expect(c.unlocked, isFalse);
    await stop(t);
  });

  testWidgets('box gone: holding OPTIONS goes back, a tap still asks the PIN', (t) async {
    await start(t, pin: true);
    endUserMode.value = true;
    c.linkState = LinkState.lost;
    await t.pump();
    await t.longPress(find.text('OPTIONS'));
    await t.pump();
    expect(endUserMode.value, isFalse);
    expect(c.unlocked, isFalse);
    await stop(t);
  });

  testWidgets('Start in: DEVELOPER or END USER, whatever the mode was left in', (t) async {
    await start(t);
    await t.tap(find.text('OPTIONS'));
    await t.pumpAndSettle();
    await t.tap(find.text('INTERFACE'));
    await t.pump();
    expect(find.text('LAST MODE'), findsNothing);
    await t.tap(find.text('END USER').last);
    await t.pumpAndSettle();
    expect(endUserMode.value, isFalse); // from the next time on
    for (final left in [false, true]) {
      endUserMode.value = left;
      startInEndUser.value = false;
      await loadEndUserMode();
      expect((startInEndUser.value, endUserMode.value), (true, true));
    }
    await t.tap(find.text('DEVELOPER').last);
    await t.pumpAndSettle();
    endUserMode.value = true;
    await loadEndUserMode();
    expect((startInEndUser.value, endUserMode.value), (false, false));
    await stop(t);
  });

  test('a device left in END USER by an app from before Start in stays so', () async {
    SharedPreferences.setMockInitialValues({'dled.endUser': true});
    await loadEndUserMode();
    expect((startInEndUser.value, endUserMode.value), (true, true));
    await setStartInEndUser(false);
    await loadEndUserMode();
    expect(endUserMode.value, isFalse);
  });

  test('?developer / --developer: DEVELOPER this time', () async {
    await setStartInEndUser(true);
    await loadEndUserMode(developer: true);
    expect((startInEndUser.value, endUserMode.value), (true, false));
  });
}
