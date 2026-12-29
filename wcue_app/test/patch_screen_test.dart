// PATCH: each patched tile shows its universe with its address (`2-30`),
// an empty slot and a matrix tile show none, and it fits a small screen.

import 'dart:async';
import 'dart:convert';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/screens/patch_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Box implements BoxLink {
  final ctl = StreamController<dynamic>();
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  void send(Object data) {}
  @override
  Future<void> close() async {}
}

Future<BoxClient> _open(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final box = _Box();
  final c = BoxClient(opener: (_) async => box, clientName: 'test');
  await c.connect('box');
  box.ctl.add(jsonEncode({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']}));
  box.ctl.add(jsonEncode({
    't': 'snapshot',
    'rev': 1,
    'state': {
      'library': {
        'par': {'maker': 'Gen', 'model': 'Par', 'modes': [{'name': '5ch', 'channels': 5, 'attrs': ['Dimmer']}]},
      },
      'fixtures': {
        '1': {'type': 'par', 'mode': '5ch', 'addr': 7}, // no univ: 1
        '2': {'type': 'par', 'mode': '5ch', 'univ': 2, 'addr': 30},
        '3': {'type': 'par', 'mode': '5ch', 'univ': 4, 'addr': 508},
        '4': {'type': 'par', 'mode': '5ch', 'univ': 4, 'addr': 508},
        '5': {'type': 'matrix', 'matrix': 1},
      },
      'live': {'clashes': [3, 4]},
    },
  }));
  await t.pumpWidget(MaterialApp(home: PatchScreen(client: c)));
  await t.pump(const Duration(milliseconds: 100));
  return c;
}

void main() {
  testWidgets('each tile shows universe and address', (t) async {
    final c = await _open(t, const Size(1200, 900));
    expect(find.text('1-7'), findsOneWidget);
    expect(find.text('2-30'), findsOneWidget);
    expect(find.text('4-508'), findsNWidgets(2));
    expect(find.text('1-1'), findsNothing); // the matrix tile
    expect(t.widget<Text>(find.text('4-508').first).style?.color, const Color(0xFFFF2020)); // they clash
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('fits the tiles of a small screen', (t) async {
    final c = await _open(t, const Size(667, 375));
    expect(find.text('4-508'), findsNWidgets(2));
    final tile = 667 / 8;
    for (final e in find.text('4-508').evaluate()) {
      final r = t.getRect(find.byWidget(e.widget));
      expect((r.left / tile).floor(), ((r.right - 1) / tile).floor()); // inside its own tile
    }
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}
