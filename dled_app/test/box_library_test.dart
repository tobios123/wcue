// PERSONALITY's library against a fake box: the box's library (lib) and the
// show's types together, reading as needed, patching copies the type into
// the show, libChanged drops what changed (DLED2_PROTOCOL.md 5).

import 'dart:async';
import 'dart:convert';

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/app_library.dart';
import 'package:dled_app/proto/box_library.dart';
import 'package:flutter_test/flutter_test.dart';

/// A box with a fixture library: answers lib and set as the real one.
class FakeLink implements BoxLink {
  final ctl = StreamController<dynamic>();
  final sent = <Map<String, dynamic>>[];
  Map<String, Map<String, Map<String, dynamic>>> lib = {}; // maker -> id -> type
  bool answer = true;
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  Future<void> close() async {}
  void box(Map<String, dynamic> m) => ctl.add(jsonEncode(m));
  int count(String t, [String? what]) => sent.where((m) => m['t'] == t && (what == null || m['do'] == what)).length;

  @override
  void send(Object data) {
    final m = jsonDecode(data as String) as Map<String, dynamic>;
    sent.add(m);
    if (!answer) return;
    final id = m['id'];
    if (m['t'] == 'set') return box({'t': 'ok', 'id': id});
    if (m['t'] != 'lib') return;
    final types = lib['${m['maker'] ?? ''}'];
    switch (m['do']) {
      case 'makers':
        box({'t': 'lib', 'id': id, 'do': 'makers', 'rev': 1, 'makers': [for (final k in lib.keys) {'maker': k, 'n': lib[k]!.length}]});
      case 'models':
        if (types == null) return box({'t': 'err', 'id': id, 'code': 'missing'});
        box({
          't': 'lib', 'id': id, 'do': 'models', 'maker': m['maker'],
          'models': [
            for (final e in types.entries) {'id': e.key, 'model': e.value['model'], 'modes': (e.value['modes'] as List).length, 'hash': '0'}
          ]
        });
      case 'get':
        final want = [for (final i in (m['ids'] as List?) ?? const []) '$i'];
        final got = {for (final i in want) if (types?[i] != null) i: types![i]};
        if (got.isEmpty) return box({'t': 'err', 'id': id, 'code': 'missing'});
        box({'t': 'lib', 'id': id, 'do': 'get', 'maker': m['maker'], 'types': got});
      case 'add':
        box({'t': 'lib', 'id': id, 'do': 'add', 'added': 1, 'rev': 2, 'changed': []});
    }
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

Map<String, dynamic> par(String maker, String model, [String mode = '3 ch']) => {
      'maker': maker,
      'model': model,
      'source': 'converted',
      'modes': [
        {'name': mode, 'channels': 3, 'attrs': ['ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B']}
      ]
    };

void main() {
  late FakeLink link;
  late BoxClient c;

  Future<void> connect({List<String> caps = const ['dmx', 'lib'], Map<String, dynamic> showLib = const {}}) async {
    c = BoxClient(opener: (_) async => link, clientName: 'test');
    await c.connect('box');
    await settle();
    link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {}, 'caps': caps});
    link.box({'t': 'snapshot', 'rev': 1, 'state': {'library': showLib, 'fixtures': {}}});
    await settle();
  }

  setUp(() {
    link = FakeLink()
      ..lib = {
        'Chauvet': {'chauvet--b': par('Chauvet', 'B'), 'chauvet--a': par('Chauvet', 'A')},
        'Robe': {'robe--r': par('Robe', 'Robin')},
      };
  });
  tearDown(() => c.dispose());

  test('the client: lib replies by id, errors, libChanged, no answer', () async {
    await connect();
    expect(c.hasLib, isTrue);
    final r = await c.lib({'do': 'makers'});
    expect((r?['makers'] as List).length, 2);
    final e = await c.lib({'do': 'models', 'maker': 'Nobody'});
    expect(e?['t'], 'err');
    expect(e?['code'], 'missing');
    var told = 0;
    c.addListener(() => told++);
    link.box({'t': 'libChanged', 'rev': 7, 'makers': ['Chauvet']});
    await settle();
    expect(c.libRev, 7);
    expect(c.libChangedMakers, {'Chauvet'});
    expect(told, 1);
    link.answer = false;
    expect(await c.lib({'do': 'makers'}, secs: 1), isNull);
  });

  test('makers and models: the box and the show together, read once', () async {
    await connect(showLib: {'generic--rgbw': par('Generic', 'RGBW Par'), 'chauvet--own': par('Chauvet', 'Own')});
    final l = BoxLibrary(c, AppLibrary(persist: false));
    expect(l.makers(), ['Chauvet', 'Generic']); // the show's, before the box answers
    await l.loadMakers();
    expect(l.makers(), ['Chauvet', 'Generic', 'Robe']);
    await l.loadMakers();
    expect(link.count('lib', 'makers'), 1);
    expect(l.models('Chauvet').map((m) => m.model), ['Own']);
    await l.loadModels('Chauvet');
    expect(l.models('Chauvet').map((m) => m.model), ['A', 'B', 'Own']);
    await l.loadModels('Chauvet');
    expect(link.count('lib', 'models'), 1);
    await l.loadModels('Nobody'); // missing: no models, no error shown
    expect(l.models('Nobody'), isEmpty);
    expect(l.error, '');
    l.dispose();
  });

  test('a type from the box goes into the show when it is patched', () async {
    await connect(showLib: {'chauvet--own': par('Chauvet', 'Own')});
    final l = BoxLibrary(c, AppLibrary(persist: false));
    await l.loadModels('Chauvet');
    expect(l.type('chauvet--a'), isNull);
    expect((await l.loadType('Chauvet', 'chauvet--a'))?['model'], 'A');
    expect(l.type('chauvet--a')?['modes'], isNotEmpty);
    expect(await l.intoShow('Chauvet', 'chauvet--a'), '');
    final set = link.sent.lastWhere((m) => m['t'] == 'set');
    expect(set['path'], 'library/chauvet--a');
    expect(set['v']['model'], 'A');
    // the show has it already: nothing sent
    final n = link.sent.length;
    expect(await l.intoShow('Chauvet', 'chauvet--own'), '');
    expect(link.sent.length, n);
    expect(await l.intoShow('Chauvet', 'chauvet--nope'), 'not in the library');
    l.dispose();
  });

  test('libChanged: what changed is read again', () async {
    await connect();
    final l = BoxLibrary(c, AppLibrary(persist: false));
    await l.loadMakers();
    await l.loadModels('Chauvet');
    await l.loadModels('Robe');
    link.lib['Chauvet']!['chauvet--c'] = par('Chauvet', 'C');
    link.box({'t': 'libChanged', 'rev': 3, 'makers': ['Chauvet']});
    await settle();
    expect(link.count('lib', 'makers'), 2); // the makers again at once
    await l.loadModels('Chauvet');
    await l.loadModels('Robe');
    expect(link.count('lib', 'models'), 3); // Chauvet again, Robe kept
    expect(l.models('Chauvet').map((m) => m.model), ['A', 'B', 'C']);
    l.dispose();
  });

  test('a box without a library: only the show, nothing asked', () async {
    await connect(caps: ['dmx'], showLib: {'generic--rgbw': par('Generic', 'RGBW Par')});
    final l = BoxLibrary(c, AppLibrary(persist: false));
    await l.loadMakers();
    await l.loadModels('Generic');
    expect(l.makers(), ['Generic']);
    expect(l.models('Generic').single.id, 'generic--rgbw');
    expect(link.count('lib'), 0);
    expect(await l.intoShow('Generic', 'generic--rgbw'), '');
    l.dispose();
  });
}
