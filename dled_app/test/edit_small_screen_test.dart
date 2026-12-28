// EDIT on a small, low screen: the fixture tiles stop shrinking while the
// name is whole and the grid scrolls (wheel, bar); RECORD and the other cue
// buttons stay above the faders. A big screen has no scroll bar.

import 'dart:async';
import 'dart:convert';

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/screens/edit_screen.dart';
import 'package:dled_ui/design_scale.dart';
import 'package:dled_ui/fixture_grid.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeBox implements BoxLink {
  final ctl = StreamController<dynamic>();
  final sent = <Map<String, dynamic>>[];
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  void send(Object data) {
    if (data is String) sent.add(jsonDecode(data) as Map<String, dynamic>);
  }

  @override
  Future<void> close() async {}
}

Future<(BoxClient, FakeBox)> open(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final box = FakeBox();
  final c = BoxClient(opener: (_) async => box, clientName: 'test');
  await c.connect('box');
  box.ctl.add(jsonEncode({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': []}));
  box.ctl.add(jsonEncode({
    't': 'snapshot',
    'rev': 1,
    'state': {
      'library': {
        'par': {
          'maker': 'Sim',
          'model': 'Par',
          'modes': [
            {'name': '4ch', 'channels': 4}
          ]
        }
      },
      'fixtures': {
        for (var i = 1; i <= 26; i++) '$i': {'label': 'Lamp $i', 'type': 'par', 'mode': '4ch', 'univ': 1, 'addr': i * 4}
      },
      'playbacks': {
        '1': {
          'label': 'A',
          'cues': [
            {'n': 1, 'label': 'One'}
          ]
        }
      },
      'live': {},
    }
  }));
  await t.pumpWidget(MaterialApp(
      builder: (_, child) => DesignScale(child: child!), home: EditScreen(client: c, playback: 1)));
  await t.pump();
  await t.pump();
  return (c, box);
}

Future<void> close(WidgetTester t, BoxClient c) async {
  await t.pumpWidget(const SizedBox());
  await t.pump();
  c.dispose();
  await t.pump(const Duration(seconds: 1));
}

final bar = find.descendant(of: find.byType(FixtureGrid), matching: find.byType(Scrollbar));

void main() {
  for (final size in const [
    Size(1024, 768), Size(1024, 650), Size(1280, 720), Size(1280, 600), Size(1366, 768), Size(1366, 650),
    Size(1000, 700), Size(700, 1000) //
  ]) {
    testWidgets('names whole and every button in reach at ${size.width.toInt()} x ${size.height.toInt()}', (t) async {
      final (c, _) = await open(t, size);
      expect(t.takeException(), isNull); // nothing overflows
      final grid = t.getRect(find.byType(FixtureGrid));
      for (var i = 1; i <= 26; i++) {
        final name = t.getRect(find.text('Lamp $i'));
        expect(name.top >= grid.top && name.bottom <= grid.bottom, isTrue, reason: 'Lamp $i in view');
        final tile = t.getRect(find.ancestor(of: find.text('Lamp $i'), matching: find.byType(Container)).first);
        expect(name.top >= tile.top && name.bottom <= tile.bottom, isTrue, reason: 'Lamp $i whole');
      }
      final faders = t.getRect(find.text('INTENSITY FX')).top;
      for (final b in ['RENAME', 'CONDITION', 'DELAY', 'FADE', 'LOAD', 'RECORD', 'CLEAR', 'CLEAR ALL']) {
        expect(find.text(b).hitTestable(), findsOneWidget, reason: b);
        expect(t.getRect(find.text(b)).bottom, lessThan(faders), reason: b);
      }
      await close(t, c);
    });
  }

  testWidgets('the wheel and the bar scroll; a tap and a drag take the tiles in view', (t) async {
    final (c, box) = await open(t, const Size(1280, 600));
    expect(bar, findsOneWidget);
    expect(find.text('64').hitTestable(), findsNothing);
    final grid = t.getRect(find.byType(FixtureGrid));

    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    mouse.hover(grid.center);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 500)));
    await t.pump();
    expect(find.text('64').hitTestable(), findsOneWidget);
    await t.tap(find.text('64'));
    expect(box.sent.last, containsPair('fixtures', [64]));

    await t.pump(const Duration(seconds: 1)); // the bar has faded in
    // the bar, dragged back up
    final thumb = await t.startGesture(Offset(grid.right - 5, grid.bottom - 20), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await thumb.moveBy(const Offset(0, -10));
      await t.pump(const Duration(milliseconds: 16));
    }
    await thumb.up();
    await t.pumpAndSettle();
    expect(find.text('Lamp 1').hitTestable(), findsOneWidget);

    // a mouse drag selects, and past the bottom only the rows in view
    box.sent.clear();
    final from = t.getCenter(find.text('Lamp 1'));
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await g.moveTo(Offset(from.dx, grid.top + 60));
    await g.moveTo(Offset(from.dx, grid.bottom + 150));
    await g.up();
    await t.pump();
    final slots = {
      for (final m in box.sent)
        if (m['t'] == 'sel') ...(m['fixtures'] as List).cast<int>()
    };
    expect(slots, contains(9));
    expect(slots, isNot(contains(57)));
    await close(t, c);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows)); // as the web app on a PC

  testWidgets('a big screen: no bar, one column of buttons', (t) async {
    final (c, _) = await open(t, const Size(1920, 1080));
    expect(bar, findsNothing);
    expect(t.getCenter(find.text('RENAME')).dx, t.getCenter(find.text('RECORD')).dx);
    await close(t, c);
  });
}
