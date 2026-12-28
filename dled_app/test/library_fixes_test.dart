// Our own corrections in the open library (tool/library_fixes.json): they
// are in the built library, and their slots come out as the app shows them.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dled_app/gdtf/gdtf.dart';
import 'package:dled_app/proto/app_library.dart';
import 'package:dled_app/widgets/gobo_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = jsonDecode(utf8.decode(AppLibrary.unpack(
      File('assets/library/library.open.json.gz').readAsBytesSync()))) as Map<String, dynamic>;
  final fixes = jsonDecode(File('tool/library_fixes.json').readAsStringSync()) as Map<String, dynamic>;

  test('the fixes are in the built library', () {
    for (final id in fixes.keys) {
      expect(lib[id], isNotNull, reason: id);
      expect(lib[id]['modes'], fixes[id]['modes'], reason: id);
      expect(lib[id]['ranges'], fixes[id]['ranges'], reason: id);
    }
  });

  test('Kanjo Spot 60: 8 colours and open + 7 gobos, at the manual\'s values, in both modes', () {
    final t = lib['showtec--kanjo-spot-60'] as Map;
    for (final m in t['modes'] as List) {
      expect((m['attrs'] as List).length, m['channels']);
      final sets = withSlots(t, (m as Map).cast<String, dynamic>())['sets'] as Map;
      expect([for (final s in sets['Color1'] as List) s['v'] >> 8], [0, 16, 32, 48, 64, 80, 96, 112]);
      expect([for (final s in sets['Gobo1'] as List) s['v'] >> 8], [0, 8, 16, 24, 32, 40, 48, 56]);
      expect((sets['Gobo1'] as List).skip(1).every((s) => GoboIcon.known(s['gobo'])), isTrue);
    }
  });

  test('On/Off Switch: OFF is 0, ON is 255', () {
    final t = lib['generic--on-off-switch'] as Map;
    final sets = withSlots(t, (t['modes'][0] as Map).cast<String, dynamic>())['sets'] as Map;
    expect([for (final s in sets['Shutter1'] as List) (s['name'], s['v'] >> 8)], [('OFF', 0), ('ON', 255)]);
  });

  testWidgets('the gobo pictures draw', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(Center(
      child: RepaintBoundary(
        key: key,
        child: Row(mainAxisSize: MainAxisSize.min, textDirection: TextDirection.ltr, children: [
          for (final n in kGoboIcons) GoboIcon('dled/$n', size: 90),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    final out = Platform.environment['GOBO_PNG'];
    if (out != null) {
      await tester.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        File(out).writeAsBytesSync((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      });
    }
  });
}
