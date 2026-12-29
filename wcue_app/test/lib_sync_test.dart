// The app's own library and a box's keep each other complete (lib_sync.dart),
// against a fake box that keeps its library as the real one (fixlib.h):
// by maker and id, hashes, digests, the merge rule, removals, libChanged.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:wcue_app/proto/app_library.dart';
import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/box_library.dart';
import 'package:wcue_app/proto/lib_sums.dart';
import 'package:wcue_app/proto/lib_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeBox implements BoxLink {
  FakeBox({this.knowsGone = true});

  /// false: a box from before removals (its replies have no "gone").
  final bool knowsGone;
  final ctl = StreamController<dynamic>();
  final sent = <Map<String, dynamic>>[];
  final libs = <String, Map<String, Map<String, dynamic>>>{}; // maker -> id -> type or removal
  int rev = 1;
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  Future<void> close() async {}
  void box(Map<String, dynamic> m) => ctl.add(jsonEncode(m));
  int count(String what) => sent.where((m) => m['t'] == 'lib' && m['do'] == what).length;

  void put(String id, Map<String, dynamic> t) => (libs['${t['maker']}'] ??= {})[id] = t;

  /// The same box for a new connection (a reload): its library, a new link.
  FakeBox again() => FakeBox(knowsGone: knowsGone)
    ..libs.addAll(libs)
    ..rev = rev;

  /// [id]'s type (of any maker, the first found), not a removal.
  Map<String, dynamic>? type(String id) {
    for (final m in libs.values) {
      final t = m[id];
      if (t != null && !libGone(t)) return t;
    }
    return null;
  }

  Map<String, dynamic>? at(String maker, String id) => libs[maker]?[id];

  /// id -> hash of every type (not removals)
  Map<String, String> typeHashes() => {
        for (final m in libs.values)
          for (final e in m.entries)
            if (!libGone(e.value)) e.key: libHash(e.value),
      };

  @override
  void send(Object data) {
    final m = jsonDecode(data as String) as Map<String, dynamic>;
    sent.add(m);
    if (m['t'] != 'lib') return;
    final id = m['id'];
    final maker = '${m['maker'] ?? ''}';
    final withGone = knowsGone && m['gone'] == true;
    switch (m['do']) {
      case 'makers':
        final out = [];
        for (final e in libs.entries) {
          final types = {for (final t in e.value.entries) if (!libGone(t.value)) t.key: libHash(t.value)};
          final all = {for (final t in e.value.entries) t.key: libHash(t.value)};
          if (types.isEmpty && !withGone) continue;
          out.add({
            'maker': e.key,
            'n': types.length,
            'digest': libDigest(types),
            if (knowsGone && all.length > types.length) ...{'gone': all.length - types.length, 'all': libDigest(all)},
          });
        }
        box({'t': 'lib', 'id': id, 'do': 'makers', 'rev': rev, if (withGone) 'gone': true, 'makers': out});
      case 'models':
        final t = {
          for (final e in (libs[maker] ?? const {}).entries)
            if (withGone || !libGone(e.value)) e.key: e.value,
        };
        if (t.isEmpty) return box({'t': 'err', 'id': id, 'code': 'missing'});
        box({
          't': 'lib',
          'id': id,
          'do': 'models',
          'maker': maker,
          if (withGone) 'gone': true,
          'models': [
            for (final e in t.entries)
              {'id': e.key, 'model': e.value['model'], 'modes': 1, 'hash': libHash(e.value), if (libGone(e.value)) 'gone': true},
          ],
        });
      case 'get':
        final got = {
          for (final i in (m['ids'] as List))
            if (libs[maker]?['$i'] != null) '$i': libs[maker]!['$i'],
        };
        box({'t': 'lib', 'id': id, 'do': 'get', 'maker': maker, 'types': got});
      case 'add':
        var added = 0, replaced = 0, kept = 0, same = 0;
        final changed = <String>{};
        final types = (m['types'] as Map).cast<String, dynamic>();
        if (!knowsGone && types.values.any((t) => libGone(t as Map))) {
          return box({'t': 'err', 'id': id, 'code': 'value'}); // a box from before: no modes
        }
        for (final e in types.entries) {
          final t = (e.value as Map).cast<String, dynamic>();
          final old = at('${t['maker']}', e.key);
          if (old != null && libHash(old) == libHash(t)) {
            same++;
            continue;
          }
          if (old != null && !libBetter(t, old)) {
            kept++;
            continue;
          }
          old == null ? added++ : replaced++;
          put(e.key, t);
          changed.add('${t['maker']}');
        }
        box({
          't': 'lib',
          'id': id,
          'do': 'add',
          'added': added,
          'same': same,
          'replaced': replaced,
          'kept': kept,
          'rev': rev,
          'changed': changed.toList(),
        });
        if (changed.isNotEmpty) {
          box({'t': 'libChanged', 'rev': ++rev, 'makers': changed.toList()});
        }
    }
  }
}

Future<void> settle([int ms = 20]) => Future<void>.delayed(Duration(milliseconds: ms));

Map<String, dynamic> type(String maker, String model, {String? source, int ch = 3, int? ver}) => {
      'maker': maker,
      'model': model,
      'source': ?source,
      'ver': ?ver,
      'modes': [
        {'name': '$ch ch', 'channels': ch},
      ],
    };

void main() {
  test('unpack: packed once (the apps) and twice (the web app from the box)', () {
    final json = utf8.encode('{"a--b":{"maker":"A","model":"B"}}');
    final once = GZipEncoder().encode(json)!, twice = GZipEncoder().encode(once)!;
    for (final d in [json, once, twice]) {
      expect(AppLibrary.unpack(d), json);
    }
  });

  test('the sums are the box\'s: FNV-1a over the JSON, the digest over id TAB hash LF', () {
    // FNV-1a 32 of "" and "a" (the published test values)
    expect(libHash(const {}), isNot('811c9dc5')); // "{}" is not empty
    expect(libDigest(const {}), '811c9dc5');
    // order of the ids does not matter, the hashes do
    expect(libDigest({'b': '1', 'a': '2'}), libDigest({'a': '2', 'b': '1'}));
    expect(libDigest({'a': '1'}), isNot(libDigest({'a': '2'})));
    // a big value stays exact (the web's doubles): known FNV-1a 32 of "foobar"
    var h = 0x811c9dc5;
    for (final b in utf8.encode('foobar')) {
      h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF; // fine on the VM
    }
    expect(h.toRadixString(16), 'bf9cf968');
  });

  test('the app library: the box\'s merge rule', () {
    final a = AppLibrary(persist: false);
    expect(a.add('x--a', type('X', 'A', source: 'converted')), isTrue);
    expect(a.add('x--a', type('X', 'A', source: 'converted')), isFalse); // the same
    expect(a.add('x--a', type('X', 'A', source: 'classic', ch: 4)), isFalse); // worse: kept
    expect(a.add('x--a', type('X', 'A', ch: 5)), isTrue); // a maker's GDTF: replaces
    expect(a.type('x--a')?['modes'][0]['channels'], 5);
    expect(a.add('nomaker', {'model': 'Y'}), isFalse);
    expect(a.makers(), ['X']);

    // the open library: a newer version of the same rank replaces, an older one not
    Map<String, dynamic> open(int ch, [int? ver]) => type('O', 'B', source: 'ofl', ch: ch, ver: ver);
    expect(a.add('o--b', open(1)), isTrue);
    expect(a.add('o--b', open(2, 20261201)), isTrue);
    expect(a.add('o--b', open(3, 20261130)), isFalse);
    expect(a.add('o--b', type('O', 'B', source: 'converted', ch: 4, ver: 30000000)), isFalse);
    expect(a.type('o--b')?['modes'][0]['channels'], 2);
    expect(libBetter({'source': 'qlcplus', 'ver': 2}, {'source': 'ofl', 'ver': 1}), isTrue);
    expect(libBetter({'source': 'ofl'}, {'source': 'ofl'}), isFalse);
  });

  test('removals in the app: by maker and id, older copies stay out, newer ones come back', () {
    final a = AppLibrary(persist: false);
    a.add('cameo--flat', type('cameo', 'Flat', source: 'qlcplus', ver: 20261201));
    a.add('cameo--spot', type('cameo', 'Spot', source: 'qlcplus', ver: 20261201));
    final g = a.remove('cameo', 'cameo--flat')!;
    // the removal: maker, model, source, ver + 1, in that order (the hash is over the JSON)
    expect(jsonEncode(g), '{"maker":"cameo","model":"Flat","source":"qlcplus","ver":20261202,"gone":true}');
    expect(a.type('cameo--flat'), isNull);
    expect(a.removal('cameo', 'cameo--flat'), g);
    expect(a.remove('cameo', 'cameo--flat'), isNull); // gone already
    expect(a.ofMaker('cameo').keys, ['cameo--spot']);
    expect(a.ofMaker('cameo', gone: true).keys.toSet(), {'cameo--spot', 'cameo--flat'});
    // the digests: types only, or with the removals
    expect(a.digests()['cameo'], libDigest({'cameo--spot': a.hash('cameo--spot')!}));
    expect(a.digests(gone: true)['cameo'],
        libDigest({'cameo--spot': a.hash('cameo--spot')!, 'cameo--flat': libHash(g)}));
    expect(a.hashIn('cameo', 'cameo--flat'), libHash(g));

    // an older copy (a box, an old app): stays out
    expect(a.add('cameo--flat', type('cameo', 'Flat', source: 'qlcplus', ver: 20261201)), isFalse);
    expect(a.add('cameo--flat', type('cameo', 'Flat', source: 'ofl')), isFalse);
    // another maker's type under the same id (the new spelling): not touched
    expect(a.add('cameo--flat', type('Cameo', 'Flat', source: 'qlcplus', ver: 20261202)), isTrue);
    expect(a.type('cameo--flat')?['maker'], 'Cameo');
    expect(a.removal('cameo', 'cameo--flat'), isNotNull);
    expect(a.hashIn('Cameo', 'cameo--flat'), a.hash('cameo--flat'));
    // a removal of cameo's does not remove Cameo's
    expect(a.add('cameo--flat', {...g, 'ver': 20261209}), isTrue); // a newer removal replaces the older
    expect(a.type('cameo--flat')?['maker'], 'Cameo');

    // the same rank and version: a type beats a removal; a newer one too
    final b = AppLibrary(persist: false);
    b.add('z--t', type('Zz Test', 'T'));
    final r = b.remove('Zz Test', 'z--t')!;
    expect(r['ver'], 1);
    expect(b.add('z--t', type('Zz Test', 'T')), isFalse); // the same type again (a re-sync)
    expect(b.add('z--t', type('Zz Test', 'T', ver: 1)), isTrue);
    expect(b.removal('Zz Test', 'z--t'), isNull);
    // a removal older than the type here: the type stays
    expect(b.add('z--t', r), isFalse);
    expect(b.type('z--t'), isNotNull);

    // IMPORT GDTF of a type removed before: a version past the removal, so it wins
    final c = AppLibrary(persist: false);
    c.add('g--x', type('G', 'X'));
    c.remove('G', 'g--x');
    final again = c.revive('g--x', type('G', 'X'));
    expect(again['ver'], 2);
    expect(c.add('g--x', again), isTrue);
    expect(c.revive('n--y', type('N', 'Y')), type('N', 'Y')); // nothing removed: as it is
  });

  test('the open library\'s removals (library.gone.json): removals of pairs the library no longer has', () {
    final gone = jsonDecode(File('assets/library/library.gone.json').readAsStringSync()) as List;
    final open = jsonDecode(utf8.decode(gzip.decode(File('assets/library/library.open.json.gz').readAsBytesSync())))
        as Map<String, dynamic>;
    expect(gone, isNotEmpty);
    final a = AppLibrary(persist: false);
    for (final e in open.entries) {
      a.add(e.key, (e.value as Map).cast<String, dynamic>());
    }
    final types = a.length;
    a.addBuiltInRemovals(gone);
    expect(a.length, types); // none of the library's own types removed
    for (final e in gone) {
      final id = (e as List)[0] as String, g = (e[1] as Map).cast<String, dynamic>();
      expect(libGone(g), isTrue);
      expect(g.keys.toList()..removeWhere(['maker', 'model', 'source', 'ver', 'gone'].contains), isEmpty);
      expect(libRank(g), 2);
      expect(libVer(g), greaterThanOrEqualTo(20261202));
      expect(open[id]?['maker'], isNot(g['maker']));
      expect(a.removal('${g['maker']}', id), g);
    }
    // the old spelling's copy (an older build, a box) stays out
    final e = gone.first as List;
    final g = (e[1] as Map).cast<String, dynamic>();
    expect(a.add(e[0] as String, {...type('${g['maker']}', 'Old', source: 'qlcplus', ver: 20261201)}), isFalse);
  });

  test('removals are kept on the device', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final a = AppLibrary();
    await a.load();
    a.add('zz--a', type('Zz Test', 'A'));
    a.add('zz--b', type('Zz Test', 'B'));
    a.remove('Zz Test', 'zz--a');
    await settle();
    final b = AppLibrary();
    await b.load();
    expect(b.type('zz--a'), isNull);
    expect(b.type('zz--b'), isNotNull);
    expect(b.removal('Zz Test', 'zz--a'), isNotNull);
    // the open library's removals are there, and not kept on the device
    final gone = jsonDecode(File('assets/library/library.gone.json').readAsStringSync()) as List;
    final first = gone.first as List;
    expect(b.removal('${(first[1] as Map)['maker']}', first[0] as String), isNotNull);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('wcue.library.gone')!), hasLength(1));
 
    // the web app keeps no types (the box has them): a copy from before goes, the removals stay
    final w = AppLibrary(keepTypes: false);
    await w.load();
    expect(w.type('zz--b'), isNull);
    expect(w.removal('Zz Test', 'zz--a'), isNotNull);
    expect(prefs.getString('wcue.library.learned'), isNull);
  });

  test('a second load (a sync started meanwhile) waits for the first', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final a = AppLibrary(persist: false);
    final first = a.load();
    await a.load();
    expect(a.length, greaterThan(1000)); // the open library is there
    final gone = jsonDecode(File('assets/library/library.gone.json').readAsStringSync()) as List;
    final e = gone.first as List;
    expect(a.removal('${(e[1] as Map)['maker']}', e[0] as String), isNotNull);
    await first;
  });

  group('with a box', () {
    late FakeBox box;
    late BoxClient c;
    late AppLibrary app;
    late LibSync sync;

    Future<void> connect({bool pull = true, Map<String, Map<String, String>>? memory}) async {
      c = BoxClient(opener: (_) async => box, clientName: 'test');
      sync = LibSync(c, app, pull: pull, memory: memory);
      await c.connect('box');
      await settle();
      box.box({
        't': 'welcome',
        'proto': 1,
        'rev': 1,
        'box': {},
        'caps': ['dmx', 'lib'],
      });
      box.box({'t': 'snapshot', 'rev': 1, 'state': {}});
      await settle(50);
      await sync.sync(); // the run that the connect started, done
    }

    // both sides have the same types and removals, by maker and id
    void same() {
      final mine = {
        for (final m in {...app.makers(), ...box.libs.keys})
          for (final e in app.ofMaker(m, gone: true).entries) '$m\t${e.key}': libHash(e.value),
      };
      final theirs = {
        for (final m in box.libs.entries)
          for (final e in m.value.entries) '${m.key}\t${e.key}': libHash(e.value),
      };
      expect(mine, theirs);
    }

    setUp(() {
      box = FakeBox();
      app = AppLibrary(persist: false)..loaded = true;
    });
    tearDown(() {
      sync.dispose();
      c.dispose();
    });

    test('connect: each side gets what it lacks, the better one wins, the same is left alone', () async {
      box.put('robe--robin', type('Robe', 'Robin', source: 'converted'));
      box.put('chauvet--a', type('Chauvet', 'A', source: 'converted'));
      box.put('chauvet--b', type('Chauvet', 'B')); // a maker's GDTF on the box
      box.put('same--s', type('Same', 'S', source: 'converted'));
      app.add('same--s', type('Same', 'S', source: 'converted'));
      app.add('chauvet--b', type('Chauvet', 'B', source: 'converted', ch: 9)); // worse here
      app.add('chauvet--c', type('Chauvet', 'C', source: 'converted')); // the box lacks it
      app.add('martin--m', type('Martin', 'M', ch: 7)); // a maker the box lacks
      app.add('robe--robin', type('Robe', 'Robin', ch: 12)); // better here
      await connect();

      expect(app.type('robe--robin')?['modes'][0]['channels'], 12); // the app's better one stays
      expect(box.type('robe--robin')?['modes'][0]['channels'], 12); // and the box takes it
      expect(app.type('chauvet--a'), isNotNull);
      expect(app.type('chauvet--b')?['source'], isNull); // the box's better one
      expect(box.type('chauvet--c'), isNotNull);
      expect(box.type('martin--m'), isNotNull);
      expect(sync.toApp, 2);
      expect(sync.toBox, 3);
      // the same maker was not read at all
      expect(box.sent.where((m) => m['do'] == 'models' && m['maker'] == 'Same'), isEmpty);
      // the same again: makers only
      final models = box.count('models');
      await sync.sync();
      expect(box.count('models'), models);
      // both have every type, with the same hashes
      expect(box.typeHashes(), {for (final id in box.typeHashes().keys) id: app.hash(id)});
      same();
    });

    test('libChanged: another app added a type, this app gets it', () async {
      box.put('robe--robin', type('Robe', 'Robin', source: 'converted'));
      await connect();
      expect(app.type('robe--robin'), isNotNull);
      box.put('robe--new', type('Robe', 'New'));
      box.box({
        't': 'libChanged',
        'rev': ++box.rev,
        'makers': ['Robe'],
      });
      await settle(50);
      await sync.sync(only: {'Robe'});
      expect(app.type('robe--new'), isNotNull);
    });

    test('a removal made in the app reaches the box, and stays there', () async {
      box.put('zz--a', type('Zz Test', 'A'));
      box.put('zz--b', type('Zz Test', 'B'));
      box.put('t--x', type('T', 'X'));
      await connect();
      expect(app.type('zz--a'), isNotNull);
      app.remove('Zz Test', 'zz--a');
      app.remove('T', 't--x');
      await sync.sync();
      expect(box.type('zz--a'), isNull);
      expect(libGone(box.at('Zz Test', 'zz--a')!), isTrue);
      expect(box.type('zz--b'), isNotNull);
      expect(box.type('t--x'), isNull);
      same();
      // an old build (or a show) gives the box its copy again: kept
      final before = box.at('Zz Test', 'zz--a');
      final r = await c.lib({'do': 'add', 'types': {'zz--a': type('Zz Test', 'A')}});
      expect(r?['kept'], 1);
      expect(box.at('Zz Test', 'zz--a'), before);
      // and the box lists the type no more to an app from before
      final old = await c.lib({'do': 'models', 'maker': 'Zz Test'});
      expect([for (final m in old!['models'] as List) m['id']], ['zz--b']);
      final makers = await c.lib({'do': 'makers'});
      expect([for (final m in makers!['makers'] as List) m['maker']], isNot(contains('T')));
      // the same again: makers only
      final models = box.count('models');
      await sync.sync();
      expect(box.count('models'), models);
    });

    test('a removal on the box (another app) reaches this app', () async {
      app.add('zz--a', type('Zz Test', 'A'));
      app.add('zz--b', type('Zz Test', 'B'));
      box.put('zz--a', libRemoval(type('Zz Test', 'A')));
      box.put('zz--b', type('Zz Test', 'B'));
      await connect();
      expect(app.type('zz--a'), isNull);
      expect(app.removal('Zz Test', 'zz--a'), isNotNull);
      expect(app.type('zz--b'), isNotNull);
      same();
    });

    test('the open library renamed a maker: the old spelling\'s types leave the box, the new stay', () async {
      // the box from before: both spellings, the same ids
      box.put('cameo--flat', type('cameo', 'Flat', source: 'qlcplus', ver: 20261201));
      box.put('cameo--flat2', type('cameo', 'Flat 2', source: 'ofl', ver: 20261201));
      box.put('cameo--flat', type('Cameo', 'Flat', source: 'qlcplus', ver: 20261202));
      // this app: the new open library and its removals
      app.add('cameo--flat', type('Cameo', 'Flat', source: 'qlcplus', ver: 20261202));
      app.add('cameo--flat2', type('Cameo', 'Flat 2', source: 'ofl', ver: 20261202));
      app.addBuiltInRemovals([
        ['cameo--flat', libRemoval(type('cameo', 'Flat', source: 'qlcplus', ver: 20261201))],
        ['cameo--flat2', libRemoval(type('cameo', 'Flat 2', source: 'ofl', ver: 20261201))],
      ]);
      await connect();
      expect(box.type('cameo--flat')?['maker'], 'Cameo');
      expect(libGone(box.at('cameo', 'cameo--flat')!), isTrue);
      expect(libGone(box.at('cameo', 'cameo--flat2')!), isTrue);
      expect(box.at('Cameo', 'cameo--flat2'), isNotNull);
      expect(app.type('cameo--flat')?['maker'], 'Cameo');
      same();
      final models = box.count('models');
      await sync.sync();
      expect(box.count('models'), models);
    });

    test('PERSONALITY REMOVE: a model, or a whole maker, from the app and the box', () async {
      box.put('zz--a', type('Zz Test', 'A'));
      box.put('zz--b', type('Zz Test', 'B'));
      box.put('robe--r', type('Robe', 'R'));
      app.add('zz--c', type('Zz Test', 'C')); // the app's only
      await connect();
      sync.dispose(); // just the box library's own messages
      sync = LibSync(c, AppLibrary(persist: false)..loaded = true);
      final lib = BoxLibrary(c, app);
      expect(await lib.remove('Robe', 'robe--r'), '');
      expect(box.type('robe--r'), isNull);
      expect(app.type('robe--r'), isNull);
      expect(await lib.remove('Zz Test'), '');
      expect(box.libs['Zz Test']!.values.every(libGone), isTrue);
      expect(box.libs['Zz Test']!.length, 3);
      expect(app.ofMaker('Zz Test'), isEmpty);
      expect(app.makers(), isNot(contains('Zz Test')));
      expect(await lib.remove('Nobody', 'x'), 'not in the library');
      lib.dispose();
    });

    test('the web app: gives the box its types and removals, takes only the box\'s removals', () async {
      for (var i = 0; i < 30; i++) {
        box.put('robe--m$i', type('Robe', 'M$i', source: 'converted'));
      }
      box.put('chauvet--a', type('Chauvet', 'A'));
      box.put('zz--a', libRemoval(type('Zz Test', 'A'))); // removed on the box (another app)
      app.add('zz--a', type('Zz Test', 'A'));
      app.add('martin--m', type('Martin', 'M')); // the box lacks it
      app.add('chauvet--b', type('Chauvet', 'B'));
      app.add('old--x', type('old', 'X', source: 'qlcplus', ver: 1));
      app.remove('old', 'old--x');
      await connect(pull: false);
      expect(box.count('get'), 1); // the removal of zz--a, no types
      expect(app.type('robe--m0'), isNull);
      expect(app.type('chauvet--a'), isNull);
      expect(app.type('zz--a'), isNull);
      expect(app.removal('Zz Test', 'zz--a'), isNotNull);
      expect(box.type('martin--m'), isNotNull);
      expect(box.type('chauvet--b'), isNotNull);
      expect(libGone(box.at('old', 'old--x')!), isTrue);
    });

    test('connect again: only the makers that changed since the last sync are compared', () async {
      final memory = <String, Map<String, String>>{};
      for (final m in ['Robe', 'Chauvet', 'Martin']) {
        box.put('${m.toLowerCase()}--a', type(m, 'A'));
      }
      app.add('own--x', type('Own', 'X'));
      await connect(pull: false, memory: memory);
      expect(box.count('models'), 3); // the box's makers the app lacks (Own: not on the box)
      expect(box.type('own--x'), isNotNull);
      sync.dispose();
      c.dispose();
      box = box.again();

      // a reload: the same box, nothing changed: the makers once, nothing else
      await connect(pull: false, memory: memory);
      expect(box.sent.where((m) => m['t'] == 'lib').map((m) => m['do']), allOf(isNotEmpty, everyElement('makers'))); // per sync: one question
      sync.dispose();
      c.dispose();
      box = box.again();

      // another app added a Robe type, this app a Martin one: those two only
      box.put('robe--b', type('Robe', 'B'));
      app.add('martin--b', type('Martin', 'B'));
      await connect(pull: false, memory: memory);
      expect({for (final m in box.sent) if (m['do'] == 'models') m['maker']}, {'Robe', 'Martin'});
      expect(box.type('martin--b'), isNotNull);
      expect(app.type('robe--b'), isNull); // the web app: no copy
      sync.dispose();
      c.dispose();
      box = box.again();

      // an app that copies (pull): the same memory, nothing changed since
      await connect(memory: memory);
      expect(box.sent.where((m) => m['t'] == 'lib').map((m) => m['do']), allOf(isNotEmpty, everyElement('makers'))); // per sync: one question
    });

    test('a box from before removals: types only, as before', () async {
      box = FakeBox(knowsGone: false);
      box.put('zz--a', type('Zz Test', 'A'));
      box.put('robe--r', type('Robe', 'R'));
      app.add('zz--a', type('Zz Test', 'A'));
      app.add('zz--b', type('Zz Test', 'B'));
      app.remove('Zz Test', 'zz--a');
      await connect();
      expect(sync.lastError, '');
      expect(box.libs['Zz Test']!.values.where(libGone), isEmpty); // no removal sent
      expect(box.type('zz--b'), isNotNull);
      expect(app.type('zz--a'), isNull); // the box's copy stays out of the app
      expect(app.type('robe--r'), isNotNull);
    });

    test('a box without a library: nothing asked', () async {
      c = BoxClient(opener: (_) async => box, clientName: 'test');
      sync = LibSync(c, app);
      await c.connect('box');
      await settle();
      box.box({
        't': 'welcome',
        'proto': 1,
        'rev': 1,
        'box': {},
        'caps': ['dmx'],
      });
      await settle(50);
      await sync.sync();
      expect(box.sent.where((m) => m['t'] == 'lib'), isEmpty);
    });
  });
}
