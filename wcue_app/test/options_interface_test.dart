// OPTIONS > INTERFACE: the button look is set here (kept on the device), and
// SHOW FILES no longer has it; the tabs fit a small screen.

import 'dart:convert';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/button_look.dart';
import 'package:wcue_app/screens/options_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_screen_test.dart' show FakeLink;

// (not pumpAndSettle: the dot pulses as long as there is no box)
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('INTERFACE sets the button look and keeps it', (t) async {
    SharedPreferences.setMockInitialValues({});
    fullColourTiles.value = false;
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: OptionsScreen(client: BoxClient())));
    expect(find.text('FULL COLOUR'), findsNothing);

    await t.tap(find.text('INTERFACE'));
    await t.pump();
    await t.tap(find.text('FULL COLOUR'));
    await t.pump();
    expect(fullColourTiles.value, isTrue);
    fullColourTiles.value = false;
    await loadButtonLook();
    expect(fullColourTiles.value, isTrue);

    await t.tap(find.text('STRIPE'));
    await t.pump();
    expect(fullColourTiles.value, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('INTERFACE sets the PIN of the box; BOX & NODES no longer does', (t) async {
    for (final size in const [Size(1024, 768), Size(740, 360)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final link = FakeLink();
      final c = BoxClient(opener: (_) async => link, boxApi: (m, p, b) async => (200, '{}'));
      await c.connect('box');
      link.box({'t': 'welcome', 'box': {'name': 'B'}, 'caps': []});
      link.box({'t': 'snapshot', 'rev': 1, 'state': {'box': {'pinSet': false}}});
      await t.pumpWidget(MaterialApp(key: UniqueKey(), home: OptionsScreen(client: c, tab: 'box')));
      await settle(t);
      expect(find.text('PIN'), findsNothing);
      await t.tap(find.text('INTERFACE'));
      await settle(t);
      List<Map> pins() => [
            for (final s in link.sent)
              if (s is String)
                if (jsonDecode(s) case final Map m when m['do'] == 'pin') m
          ];
      for (final (typed, sent) in const [('1234567890123', 0), ('2580', 1)]) {
        await t.ensureVisible(find.text('SET PIN'));
        await settle(t);
        await t.tap(find.text('SET PIN'));
        await settle(t);
        await t.enterText(find.byType(TextField), typed);
        await t.tap(find.text('Ok'));
        await settle(t);
        expect(pins(), hasLength(sent));
        if (sent == 1) {
          expect(pins().last['pin'], '2580');
          link.box({'t': 'ok', 'id': pins().last['id']});
          await settle(t);
          final unlock = jsonDecode(link.sent.whereType<String>().last) as Map; // this app stays unlocked
          expect(unlock, containsPair('t', 'pin'));
          link.box({'t': 'ok', 'id': unlock['id']});
          await settle(t);
        }
        expect(find.text('at most 12 characters'), sent == 0 ? findsOneWidget : findsNothing);
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      c.dispose();
    }
  });

  testWidgets('BOX & NODES: automatic updates off / full releases; not there on a box without them', (t) async {
    var channel = 'off', has = true;
    final posts = <String>[];
    final c = BoxClient(boxApi: (m, p, b) async {
      if (m == 'POST') {
        posts.add(p);
        channel = p.split('=').last;
      }
      return (200, has ? '{"update":{"channel":"$channel","state":"${channel == 'off' ? 'off' : 'current'}"}}' : '{"update":{"state":"off"}}');
    });
    for (final size in const [Size(1024, 768), Size(740, 360)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      channel = 'off';
      await t.pumpWidget(MaterialApp(key: UniqueKey(), home: OptionsScreen(client: c, tab: 'box')));
      await settle(t);
      expect(find.text('new versions only come by hand'), findsOneWidget);
      await t.tap(find.text('FULL RELEASES'));
      await settle(t);
      expect(posts.last, '/api/update?channel=stable');
      expect(find.text('up to date'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    has = false;
    await t.pumpWidget(MaterialApp(key: UniqueKey(), home: OptionsScreen(client: c, tab: 'box')));
    await settle(t);
    expect(find.text('FULL RELEASES'), findsNothing);
  });
}
