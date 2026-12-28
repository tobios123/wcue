// OPTIONS > INTERFACE: the button look is set here (kept on the device), and
// SHOW FILES no longer has it; the tabs fit a small screen.

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/button_look.dart';
import 'package:dled_app/screens/options_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
}
