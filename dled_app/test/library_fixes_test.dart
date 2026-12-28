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

  test('every fix has whole ranges and as many channels as it says', () {
    for (final e in fixes.entries) {
      final t = e.value as Map;
      for (final r in (t['ranges'] as List? ?? const []).cast<List>()) {
        expect(r.first[0], 0, reason: e.key);
        expect(r.last[1], 255, reason: e.key);
        for (var i = 1; i < r.length; i++) {
          expect(r[i][0], r[i - 1][1] + 1, reason: '${e.key} ${r[i]}');
        }
      }
      for (final m in (t['modes'] as List).cast<Map>()) {
        expect((m['attrs'] as List).length, m['channels'], reason: '${e.key} ${m['name']}');
      }
    }
  });

  Map<String, List<(String, int)>> slots(String id, String mode) {
    final t = lib[id] as Map;
    final m = (t['modes'] as List).cast<Map>().firstWhere((m) => m['name'] == mode);
    final sets = withSlots(t, m.cast<String, dynamic>())['sets'] as Map;
    return {
      for (final e in sets.entries)
        '${e.key}': [for (final s in e.value as List) ('${s['name']}', (s['v'] as int) >> 8)],
    };
  }

  test('CLF Aorun: the lamp and reset channels, 15 colours, 14 gobos, the shutter starts open', () {
    for (final (mode, reset, lamp) in [('14 CH', 14, 14), ('16 CH', 15, 16), ('16 CH PLUS', 15, 16)]) {
      final t = lib['clf--aorun'] as Map;
      final m = (t['modes'] as List).cast<Map>().firstWhere((m) => m['name'] == mode);
      List kinds(int ch) => [for (final r in t['ranges'][m['ranges'][ch - 1]] as List) if (r.length > 3) r[3]['k']];
      expect(kinds(lamp), containsAll(['lampoff', 'lampon']), reason: mode);
      expect(kinds(reset), contains('reset'), reason: mode);
      expect(m['defaults'], {'Shutter1': 255 << 8});
      final s = slots('clf--aorun', mode);
      expect(s['Color1'], hasLength(15));
      expect(s['Gobo1']!.map((x) => x.$2), [for (var i = 0; i < 15; i++) i * 4]);
      expect(s['Prism1']!.map((x) => x.$2), [0, 64, 128, 192]);
      expect(s.keys, isNot(contains('Control2')));
    }
  });

  test('CLF Yara: channel 11 is the settings, not UV; Rush MH6: 36 colours', () {
    final yara = (lib['clf--yara']['modes'] as List).cast<Map>().firstWhere((m) => m['channels'] == 11);
    expect(yara['attrs'][10], 'Control1');
    expect(yara['attrs'], isNot(contains('ColorAdd_UV')));
    final c = slots('martin--rush-mh6-wash', 'Standard')['Color1']!;
    expect(c, hasLength(37));
    expect([c[1], c[36]], [('Colour 1', 11), ('Colour 36', 186)]);
  });

  test('a preset is not a reset, a real reset still is', () {
    final word = RegExp('(?<!p)reset', caseSensitive: false);
    var resets = 0;
    for (final e in lib.entries) {
      for (final r in ((e.value as Map)['ranges'] as List? ?? const []).cast<List>()) {
        for (final x in r.cast<List>()) {
          if (x.length < 4 || x[3]['k'] != 'reset') continue;
          resets++;
          final name = '${x[2]}';
          if (name.toLowerCase().contains('preset')) expect(name, matches(word), reason: e.key);
        }
      }
    }
    expect(resets, greaterThan(1500));
    final x5 = (lib['glp--impression-x5']['ranges'] as List).expand((r) => r as List).cast<List>();
    expect(x5.firstWhere((x) => '${x[2]}'.startsWith('Reset ALL'))[3]['k'], 'reset');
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
