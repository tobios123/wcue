// OPTIONS > INTERFACE: the button look is set here (kept on the device), and
// SHOW FILES no longer has it; the tabs fit a small screen.

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/button_look.dart';
import 'package:dled_app/screens/options_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
