// PATCH > RDM against a fake box: how each fixture stands to the patch (and
// the grid's dots), tap a fixture then its tile (address, mode, the tile
// keeps it), WALK to the next of that model, tiles that can't take it,
// APPLY PATCH, by hand, an empty list searches, leaving stops the flashing.

import 'dart:async';
import 'dart:convert';

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/screens/page_buttons.dart';
import 'package:dled_app/screens/rdm_screen.dart';
import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/fixture_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A box with RDM and a patch: answers `rdm` (with [devices]) and `set`.
class RdmBox implements BoxLink {
  final ctl = StreamController<dynamic>();
  final sent = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> devices;
  final Map<String, dynamic> fixtures;
  int rev = 1;
  final Map<String, List<Map<String, dynamic>>> settings = {
    '7ff1:00000001': [
      {'pid': 130, 'name': 'Name', 'kind': 'text', 'value': 'Par 1', 'set': true},
      {'pid': 835, 'name': 'Dimmer curve', 'kind': 'choice', 'value': 1, 'first': 1,
       'options': ['Linear', 'Square', 'Inverse square', 'S-curve'], 'set': true},
      {'pid': 839, 'name': 'PWM frequency', 'kind': 'choice', 'value': 2, 'first': 1,
       'options': ['600 Hz', '1200 Hz', '2400 Hz', '25 kHz', '30 kHz'], 'set': true},
      {'pid': 32769, 'name': 'Fan mode', 'kind': 'number', 'value': 1, 'min': 0, 'max': 2, 'set': true},
      {'pid': 1024, 'name': 'Device hours', 'kind': 'number', 'value': 1234, 'min': 0, 'max': 4294967295, 'set': false},
      {'pid': 192, 'name': 'Software', 'kind': 'text', 'value': '1.4.2', 'set': false},
    ],
    '7ff2:00000003': [
      {'pid': 1536, 'name': 'Pan invert', 'kind': 'bool', 'value': 0, 'set': true},
      {'pid': 32771, 'name': 'Head temperature', 'kind': 'number', 'value': 41, 'min': -40, 'max': 125,
       'unit': '°C', 'set': false},
    ],
  };
  RdmBox(this.devices, this.fixtures);
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  void send(Object data) {
    if (data is! String) return;
    final m = jsonDecode(data) as Map<String, dynamic>;
    sent.add(m);
    if (m['t'] == 'rdm') {
      for (final d in devices) {
        if (d['uid'] != m['uid']) continue;
        if (m['do'] == 'identify') d['identify'] = m['on'];
        if (m['do'] == 'set') {
          if (m['addr'] != null) d['addr'] = m['addr'];
          if (m['mode'] != null) {
            d['mode'] = m['mode'];
            d['footprint'] = (d['modes'] as List)[(m['mode'] as int) - 1]['footprint'];
          }
        }
      }
      if (m['do'] == 'read') {
        for (final d in devices) {
          if (d['uid'] == m['uid']) d['params'] = [...(settings[d['uid']] ?? const <Map<String, dynamic>>[])];
        }
      }
      if (m['do'] == 'param') {
        for (final d in devices) {
          if (d['uid'] != m['uid']) continue;
          for (final p in (d['params'] as List? ?? const [])) {
            if (p['pid'] == m['pid']) p['value'] = m['value'];
          }
        }
      }
      if (m['do'] == 'identify' && m['on'] == true) {
        for (final d in devices) {
          if (d['uid'] != m['uid']) d['identify'] = false;
        }
      }
      ctl.add(jsonEncode({'t': 'rdm', 'id': m['id'], 'busy': false, 'devices': devices}));
    }
    if (m['t'] == 'set' && !'${m['path']}'.startsWith('fixtures/')) {
      ctl.add(jsonEncode({'t': 'ok', 'id': m['id']}));
      ctl.add(jsonEncode({'t': 'changed', 'rev': ++rev, 'path': m['path'], 'v': m['v']}));
    } else if (m['t'] == 'set') {
      final path = '${m['path']}';
      final slot = path.split('/')[1];
      final f = {...(fixtures[slot] as Map<String, dynamic>? ?? {}), ...(m['v'] as Map<String, dynamic>)};
      fixtures[slot] = f;
      ctl.add(jsonEncode({'t': 'ok', 'id': m['id']}));
      ctl.add(jsonEncode({'t': 'changed', 'rev': ++rev, 'path': path, 'v': f}));
    }
  }

  @override
  Future<void> close() async {}
  void box(Map<String, dynamic> m) => ctl.add(jsonEncode(m));
  List<Map<String, dynamic>> rdm(String what) => [for (final m in sent) if (m['t'] == 'rdm' && m['do'] == what) m];
  List<Map<String, dynamic>> sets() => [for (final m in sent) if (m['t'] == 'set') m];
}

Map<String, dynamic> dev(String uid, String model, int addr, int mode, List<(int, String)> modes,
        {bool missing = false, int? modelId}) =>
    {
      'uid': uid,
      'modelId': ?modelId,
      'maker': 'Sim',
      'model': model,
      'footprint': modes[mode - 1].$1,
      'addr': addr,
      'mode': mode,
      'modes': [for (final m in modes) {'footprint': m.$1, 'name': m.$2}],
      if (missing) 'missing': true,
    };

final parModes = [(4, '4 ch RGBW'), (8, '8 ch')];
final spotModes = [(11, '11 ch basic'), (16, '16 ch extended')];
final barModes = [(3, '3 ch RGB'), (24, '24 ch')];

// tiles: 1 Par (4 ch at 1, keeps par A), 2 Par (at 5, keeps par B), 3 Bar
// (keeps the missing bar), 6 / 7 Spot (16 ch at 120 / 136), 8 Spot on DMX 2,
// 9 Bar 5 ch (no such mode)
Map<String, dynamic> patch() => {
      '1': {'label': 'Par 1', 'type': 'par', 'mode': '4ch', 'univ': 1, 'addr': 1, 'rdm': '7ff1:00000001'},
      '2': {'label': 'Par 2', 'type': 'par', 'mode': '4ch', 'univ': 1, 'addr': 5, 'rdm': '7ff1:00000002'},
      '3': {'label': 'Bar', 'type': 'bar', 'mode': '3ch', 'univ': 1, 'addr': 40, 'rdm': '7ff3:00000009'},
      '6': {'label': 'Spot L', 'type': 'spot', 'mode': '16ch', 'univ': 1, 'addr': 120},
      '7': {'label': 'Spot R', 'type': 'spot', 'mode': '16ch', 'univ': 1, 'addr': 136},
      '8': {'label': 'Spot X', 'type': 'spot', 'mode': '16ch', 'univ': 2, 'addr': 1},
      '9': {'label': 'Odd', 'type': 'odd', 'mode': '5ch', 'univ': 1, 'addr': 300},
    };

List<Map<String, dynamic>> line() => [
      dev('7ff1:00000001', 'Par', 1, 1, parModes),
      dev('7ff1:00000002', 'Par', 9, 1, parModes),
      dev('7ff2:00000003', 'Spot 60', 2, 1, spotModes),
      dev('7ff2:00000004', 'Spot 60', 2, 1, spotModes),
      dev('7ff3:00000009', 'Bar', 40, 1, barModes, missing: true),
    ];

Future<(BoxClient, RdmBox)> open(WidgetTester t, List<Map<String, dynamic>> devices,
    {List<String> caps = const ['dmx', 'rdm']}) async {
  t.view.physicalSize = const Size(1500, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  forgetOpenedPages();
  final box = RdmBox(devices, patch());
  final c = BoxClient(opener: (_) async => box, clientName: 'test');
  await c.connect('box');
  box.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': caps});
  box.box({
    't': 'snapshot',
    'rev': 1,
    'state': {
      'library': {
        for (final (id, n) in [('par', 4), ('spot', 16), ('bar', 3), ('odd', 5)])
          id: {
            'maker': 'Sim',
            'model': id,
            'modes': [
              {'name': '${n}ch', 'channels': n}
            ]
          },
        'clf--yara': {
          'maker': 'CLF',
          'model': 'Yara',
          'modes': [
            {'name': 'HSV', 'channels': 3},
            {'name': 'HSI', 'channels': 3},
            {'name': '11 ch', 'channels': 11},
          ]
        },
      },
      'fixtures': box.fixtures,
      'live': {},
    }
  });
  await t.pumpWidget(MaterialApp(home: RdmScreen(client: c)));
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

Future<void> tapTile(WidgetTester t, int slot) async {
  t.widget<FixtureGrid>(find.byType(FixtureGrid)).onToggle(slot - 1);
  for (var i = 0; i < 6; i++) {
    await t.pump();
  }
}

Map<int, Color> marks(WidgetTester t) => t.widget<FixtureGrid>(find.byType(FixtureGrid)).marks;

void main() {
  testWidgets('how each fixture stands to the patch, and the grid\'s dots', (t) async {
    final (c, box) = await open(t, line());
    expect(find.text('4 on DMX 1, 1 missing'), findsOneWidget);
    expect(find.text('1 ✓'), findsOneWidget);
    expect(find.text('2: PATCH 5'), findsOneWidget);
    expect(find.text('3: missing'), findsOneWidget);
    expect(find.text('overlaps 1'), findsNWidgets(2)); // the spots at 2: over tile 1's 1-4
    expect(marks(t), {0: const Color(0xFF6FD46F), 1: const Color(0xFFE7B94A), 2: const Color(0xFFFF5050)});
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, 'FORGET MISSING')).onTap, isNotNull);
    expect(box.rdm('find'), isEmpty); // a list was there: no search
    await close(t, c);
  });

  testWidgets('a fixture, then its tile: address, mode, the tile keeps it; WALK goes on', (t) async {
    final (c, box) = await open(t, line());
    await t.tap(find.text('Sim Spot 60').first);
    await t.pump();
    await t.pump();
    expect(box.rdm('identify').last, allOf(containsPair('uid', '7ff2:00000003'), containsPair('on', true)));

    await tapTile(t, 6);
    expect(box.sets().last, allOf(containsPair('path', 'fixtures/6'), containsPair('v', {'rdm': '7ff2:00000003'})));
    final set = box.rdm('set').single;
    expect((set['uid'], set['addr'], set['mode']), ('7ff2:00000003', 120, 2));
    expect(find.text('6 ✓'), findsOneWidget);
    // WALK: the other spot flashes now
    expect(box.rdm('identify').last, allOf(containsPair('uid', '7ff2:00000004'), containsPair('on', true)));

    await tapTile(t, 7);
    expect(box.rdm('set').last, allOf(containsPair('addr', 136), containsPair('mode', 2)));
    expect(find.text('7 ✓'), findsOneWidget);
    expect(find.textContaining('has a tile'), findsOneWidget); // no more spots
    expect(box.rdm('identify').last, containsPair('on', false));

    // moving a fixture to another tile: the old tile lets it go
    await t.tap(find.text('Sim Par').last);
    await t.pump();
    await tapTile(t, 1);
    expect(box.fixtures['2']['rdm'], '');
    expect(box.fixtures['1']['rdm'], '7ff1:00000002');
    await close(t, c);
  });

  testWidgets('tiles that can\'t take it say why; nothing chosen says what to do', (t) async {
    final (c, box) = await open(t, line());
    await tapTile(t, 6);
    expect(find.text('Tap a fixture in the list first, then its tile.'), findsOneWidget);
    await t.tap(find.text('Sim Spot 60').first);
    await t.pump();
    await tapTile(t, 5);
    expect(find.text('PERSONALITY LIBRARY'), findsOneWidget); // an empty one: its type from the library
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    await tapTile(t, 8);
    expect(find.text('Tile 8 is on DMX 2: RDM reaches DMX 1 only.'), findsOneWidget);
    await tapTile(t, 9);
    expect(find.text('Spot 60 has no mode with 5 ch (tile 9).'), findsOneWidget);
    expect(box.rdm('set'), isEmpty);
    expect(box.sets(), isEmpty);
    await close(t, c);
  });

  // two Yaras (maker and model as a real one may tell them) and one the library has no name for
  List<Map<String, dynamic>> unpatched() => [
        for (final n in [1, 2])
          {...dev('02e2:0002000$n', 'YARA', 1, 3, [(3, 'HSV'), (3, 'HSI'), (11, '11CH')], modelId: 7), 'maker': 'CLF Lighting'},
        {...dev('7ff4:00000009', 'LED PAR 7in1', 1, 1, [(4, 'Mode A'), (5, 'Mode B')], modelId: 9), 'maker': 'OEM'},
      ];

  testWidgets('an empty tile is patched from the library: asked once, free addresses, remembered', (t) async {
    final (c, box) = await open(t, unpatched());
    expect(find.text('library: CLF Yara, 11 ch'), findsNWidgets(2));
    expect(find.text('not in the library by this name'), findsOneWidget);
    await t.tap(find.text('CLF Lighting YARA').first);
    await t.pump();
    await tapTile(t, 20);
    expect(find.text('Tile 20 becomes'), findsOneWidget);
    expect(find.textContaining('11 ch, address 1-'), findsOneWidget);
    expect(box.sets(), isEmpty); // nothing before Ok
    await t.tap(find.text('Ok'));
    await t.pumpAndSettle();
    final one = box.fixtures['20'] as Map;
    expect((one['type'], one['mode'], one['rdm']), ('clf--yara', '11 ch', '02e2:00020001'));
    expect(box.rdm('set').last, allOf(containsPair('addr', one['addr']), isNot(contains('mode'))));
    final links = box.sets().last;
    expect(links['path'], 'box');
    expect(links['v'], {
      'rdmLinks': {
        '02e2:0007': {'maker': 'CLF', 'type': 'clf--yara', 'modes': {'3': '11 ch'}}
      }
    });
    // WALK chose the other one: the same model and mode is not asked again
    await tapTile(t, 21);
    await t.pumpAndSettle();
    expect(find.text('Tile 21 becomes'), findsNothing);
    final two = box.fixtures['21'] as Map;
    expect((two['type'], two['rdm'], two['addr']), ('clf--yara', '02e2:00020002', (one['addr'] as int) + 11));
    expect(find.text('20 ✓'), findsOneWidget);
    expect(find.text('21 ✓'), findsOneWidget);
    expect(box.sets().where((m) => m['path'] == 'box'), hasLength(1));
    await close(t, c);
  });

  testWidgets('Cancel patches nothing; a name not in the library: picked once, then known', (t) async {
    final (c, box) = await open(t, unpatched());
    await t.tap(find.text('CLF Lighting YARA').first);
    await t.pump();
    await tapTile(t, 20);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(box.sets(), isEmpty);

    await t.tap(find.text('OEM LED PAR 7in1'));
    await t.pump();
    await tapTile(t, 20);
    for (final pick in ['Sim', 'par', '4ch']) {
      await t.tap(find.descendant(of: find.byType(Dialog), matching: find.text(pick)).last);
      await t.pumpAndSettle();
    }
    await t.tap(find.text('Ok'));
    await t.pumpAndSettle();
    expect((box.fixtures['20'] as Map)['type'], 'par');
    expect(find.text('library: Sim par, 4ch'), findsOneWidget);
    expect(c.state.get('box/rdmLinks/7ff4:0009/type'), 'par');
    await close(t, c);
  });

  testWidgets('a picked mode the fixture does not have patches nothing', (t) async {
    final (c, box) = await open(t, unpatched());
    await t.tap(find.text('OEM LED PAR 7in1'));
    await t.pump();
    await tapTile(t, 20);
    for (final pick in ['Sim', 'spot', '16ch']) {
      await t.tap(find.descendant(of: find.byType(Dialog), matching: find.text(pick)).last);
      await t.pumpAndSettle();
    }
    await t.tap(find.text('Ok'));
    await t.pumpAndSettle();
    expect(find.text('LED PAR 7in1 has no mode with 16 ch: nothing patched.'), findsOneWidget);
    expect(box.fixtures['20'], isNull);
    expect(box.rdm('set'), isEmpty);
    await close(t, c);
  });

  testWidgets('two modes with the same channel count: a tile gets its own one', (t) async {
    final (c, box) = await open(t, unpatched());
    box.fixtures['30'] = {'type': 'clf--yara', 'mode': 'HSI', 'univ': 1, 'addr': 300};
    box.box({'t': 'changed', 'rev': ++box.rev, 'path': 'fixtures/30', 'v': box.fixtures['30']});
    await t.pump();
    await t.pump();
    await t.tap(find.text('CLF Lighting YARA').first);
    await t.pump();
    await tapTile(t, 30);
    expect(box.rdm('set').last, allOf(containsPair('addr', 300), containsPair('mode', 2)));
    expect(find.text('30 ✓'), findsOneWidget);
    await close(t, c);
  });

  testWidgets('a box with two XLRs: each fixture on its own DMX', (t) async {
    final devices = [
      {...dev('7ff1:00000001', 'Par', 1, 1, parModes), 'univ': 1},
      {...dev('7ff2:00000003', 'Spot 60', 2, 1, spotModes), 'univ': 2}, // (tile 8 is over 1-16 there)
      {...dev('7ff3:00000005', 'Dim', 100, 1, barModes), 'univ': 1},
      {...dev('7ff3:00000006', 'Dim', 100, 1, barModes), 'univ': 2}, // the same address, the other line: fine
    ];
    final (c, box) = await open(t, devices, caps: ['dmx', 'xlr:2', 'rdm']);
    expect(find.text('2 on DMX 1, 2 on DMX 2'), findsOneWidget);
    expect(find.text('1-1'), findsNWidgets(2));
    expect(find.text('2-2'), findsOneWidget);
    expect(find.text('overlaps 8'), findsOneWidget);
    expect(find.text('overlaps another'), findsNothing);
    await t.tap(find.text('Sim Spot 60'));
    await t.pump();
    await tapTile(t, 6); // on DMX 1: the fixture hangs on 2
    expect(find.text('Tile 6 is on DMX 1, this fixture hangs on DMX 2.'), findsOneWidget);
    expect(box.rdm('set'), isEmpty);
    await tapTile(t, 8);
    expect(box.rdm('set').single, allOf(containsPair('addr', 1), containsPair('mode', 2)));
    expect(find.text('8 ✓'), findsOneWidget);
    await close(t, c);
  });

  testWidgets('APPLY PATCH: every linked fixture that differs; by hand: an address', (t) async {
    final (c, box) = await open(t, line());
    await t.tap(find.widgetWithText(AppButton, 'APPLY PATCH'));
    for (var i = 0; i < 6; i++) {
      await t.pump();
    }
    final sets = box.rdm('set');
    expect(sets, hasLength(1)); // par B to 5; par A matches, the bar is missing
    expect((sets.single['uid'], sets.single['addr']), ('7ff1:00000002', 5));
    expect(find.text('2 ✓'), findsOneWidget);

    await t.tap(find.text('Sim Par').first);
    await t.pump();
    await t.enterText(find.byType(TextField), '77');
    await t.pump();
    await t.tap(find.widgetWithText(AppButton, 'SET'));
    await t.pump();
    expect(box.rdm('set').last, allOf(containsPair('addr', 77), isNot(contains('mode'))));

    box.sent.clear();
    await close(t, c);
    expect(box.rdm('identify').single, containsPair('on', false)); // leaving: it stops flashing
  });

  testWidgets('SETTINGS: read once, switches, choices, numbers, texts; shown-only grey', (t) async {
    final (c, box) = await open(t, line());
    await t.tap(find.widgetWithText(AppButton, 'SETTINGS'));
    await t.pump();
    expect(find.text('Tap a fixture in the list to see its settings.'), findsOneWidget);
    await t.tap(find.text('Sim Par').first);
    for (var i = 0; i < 4; i++) {
      await t.pump();
    }
    expect(box.rdm('read').single['uid'], '7ff1:00000001');
    expect(find.textContaining('software 1.4.2 · 1234 device hours'), findsOneWidget);
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, 'Linear')).lit, isTrue);
    expect(find.byType(DropdownButton<int>), findsWidgets); // PWM: 5 choices, a list
    expect(find.text('0-2'), findsOneWidget);

    await t.tap(find.widgetWithText(AppButton, 'Square'));
    await t.pump();
    expect(box.rdm('param').last, allOf(containsPair('pid', 835), containsPair('value', 2)));
    await t.pump();
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, 'Square')).lit, isTrue);

    // Fan mode: out of range can't be set, in range can
    final fanRow = find.ancestor(of: find.text('0-2'), matching: find.byType(Wrap)).first;
    final fanField = find.descendant(of: fanRow, matching: find.byType(TextField));
    AppButton fanSet() => t.widget<AppButton>(find.descendant(of: fanRow, matching: find.byType(AppButton)));
    await t.enterText(fanField, '5');
    await t.pump();
    expect(fanSet().onTap, isNull);
    await t.enterText(fanField, '2');
    await t.pump();
    fanSet().onTap!();
    await t.pump();
    expect(box.rdm('param').where((m) => m['pid'] == 32769).single['value'], 2);
    final nameRow = find.ancestor(of: find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Par 1'),
        matching: find.byType(Wrap)).first;
    t.widget<AppButton>(find.descendant(of: nameRow, matching: find.byType(AppButton))).onTap!();
    await t.pump();
    expect(box.rdm('param').where((m) => m['pid'] == 130).single['value'], 'Par 1'); // the name's SET too

    // leaving and coming back to the same fixture: not read again; READ AGAIN does
    await t.tap(find.widgetWithText(AppButton, 'PATCH GRID'));
    await t.pump();
    await t.tap(find.widgetWithText(AppButton, 'SETTINGS'));
    await t.pump();
    expect(box.rdm('read'), hasLength(1));
    await t.tap(find.widgetWithText(AppButton, 'READ AGAIN'));
    await t.pump();
    expect(box.rdm('read'), hasLength(2));

    // the spot: a switch, a sensor shown only
    await t.tap(find.text('Sim Spot 60').first);
    for (var i = 0; i < 4; i++) {
      await t.pump();
    }
    expect(find.text('41 °C'), findsOneWidget);
    await t.tap(find.widgetWithText(AppButton, 'ON'));
    await t.pump();
    expect(box.rdm('param').last, allOf(containsPair('pid', 1536), containsPair('value', 1)));
    await close(t, c);
  });

  testWidgets('an empty list: it searches; nothing found says why', (t) async {
    final (c, box) = await open(t, []);
    expect(box.rdm('find'), hasLength(1));
    expect(find.textContaining('No RDM fixtures found'), findsOneWidget);
    await close(t, c);
  });
}
