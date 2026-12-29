// The app side of the WCUE LED protocol against a fake box (WCUE_PROTOCOL.md).

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/box_state.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeLink implements BoxLink {
  final ctl = StreamController<dynamic>();
  final sent = <Object>[];
  bool closed = false;
  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  void send(Object data) => sent.add(data);
  @override
  Future<void> close() async => closed = true;
  void box(Map<String, dynamic> m) => ctl.add(jsonEncode(m));
  List<Map<String, dynamic>> get json =>
      sent.whereType<String>().map((s) => jsonDecode(s) as Map<String, dynamic>).toList();
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeLink link;
  late BoxClient client;

  setUp(() async {
    link = FakeLink();
    client = BoxClient(opener: (_) async => link, clientName: 'test');
    await client.connect('box');
    await settle();
  });
  tearDown(() => client.dispose());

  Future<void> welcome({int rev = 10}) async {
    link.box({
      't': 'welcome',
      'proto': 1,
      'rev': rev,
      'box': {'name': 'Main stage'},
      'caps': ['dmx']
    });
    link.box({
      't': 'snapshot',
      'rev': rev,
      'state': {
        'fixtures': {
          '1': {'label': 'PAR 1', 'addr': 1}
        },
        'live': {'locked': false, 'blackout': false},
        'playbacks': {
          '1': {
            'label': 'Intro',
            'cues': [
              {'n': 1, 'label': 'Blue'}
            ]
          }
        },
      }
    });
    await settle();
  }

  test('hello first, then welcome and snapshot', () async {
    expect(link.json.first['t'], 'hello');
    expect(link.json.first['proto'], kProtoVersion);
    await welcome();
    expect(client.connected, isTrue);
    expect(client.box['name'], 'Main stage');
    expect(client.state.get('fixtures/1/label'), 'PAR 1');
    expect(client.state.get('playbacks/1/cues/1/label'), 'Blue');
    expect(client.state.rev, 10);
  });

  test('pushes are applied in order; null removes', () async {
    await welcome();
    link.box({
      't': 'changed',
      'rev': 11,
      'path': 'fixtures/2',
      'v': {'label': 'PAR 2'}
    });
    link.box({'t': 'changed', 'rev': 12, 'path': 'fixtures/1', 'v': null});
    await settle();
    expect(client.state.get('fixtures/2/label'), 'PAR 2');
    expect(client.state.get('fixtures/1'), isNull);
    expect(client.state.rev, 12);
  });

  test('a missing push asks for a new snapshot', () async {
    await welcome();
    link.box({'t': 'changed', 'rev': 14, 'path': 'fixtures/9', 'v': {}});
    await settle();
    expect(link.json.last, {'t': 'get', 'what': 'snapshot'});
    expect(client.state.get('fixtures/9'), isNull);
  });

  test('commands get their reply by id; errors name the field', () async {
    await welcome();
    final f = client.set('fixtures/1', {'addr': 999});
    await settle();
    final id = link.json.last['id'];
    link.box({'t': 'err', 'id': id, 'code': 'value', 'field': 'addr'});
    final r = await f;
    expect(r.ok, isFalse);
    expect(r.code, 'value');
    expect(r.field, 'addr');
    expect(client.lastError, isNull); // it had a command waiting
  });

  test('ping is answered', () async {
    await welcome();
    link.box({'t': 'ping'});
    await settle();
    expect(link.json.last, {'t': 'pong'});
  });

  test('faders are coalesced into one binary frame', () async {
    await welcome();
    client.fader(3, 0.2);
    client.fader(3, 0.5);
    client.fader(4, 1.0, kind: 1);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final frames = link.sent.whereType<Uint8List>().toList();
    expect(frames, hasLength(1));
    final b = ByteData.sublistView(frames.single);
    expect(frames.single[0], 0x01);
    expect(b.getUint16(1, Endian.little), 2);
    expect(b.getUint16(3, Endian.little), 3); // pb 3
    expect(frames.single[5], 0); // fader
    expect(b.getUint16(6, Endian.little), 32768); // the newest value only
    expect(b.getUint16(8, Endian.little), 4); // pb 4
    expect(frames.single[10], 1); // speed knob
    expect(b.getUint16(11, Endian.little), 65535);
  });

  test('live frames update the playback levels', () async {
    await welcome();
    final d = ByteData(7 + 9)
      ..setUint8(0, 0x02)
      ..setUint32(1, 12, Endian.little)
      ..setUint16(5, 1, Endian.little)
      ..setUint16(7, 1, Endian.little)
      ..setUint16(9, 40000, Endian.little)
      ..setInt16(11, -100, Endian.little)
      ..setUint16(13, 1, Endian.little)
      ..setUint8(15, 1 | 4);
    link.ctl.add(d.buffer.asUint8List());
    await settle();
    final l = client.live[1]!;
    expect(l.level, 40000);
    expect(l.speed, -100);
    expect(l.running, isTrue);
    expect(l.fading, isTrue);
    expect(l.flashing, isFalse);
  });

  test('a lost link reconnects by itself and says hello again', () async {
    final first = FakeLink(), second = FakeLink();
    var opens = 0;
    final c2 = BoxClient(opener: (_) async => ++opens == 1 ? first : second);
    await c2.connect('box');
    await settle();
    await first.ctl.close(); // the box went away
    await settle();
    expect(c2.linkState, LinkState.lost);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(opens, 2);
    expect(second.json.first['t'], 'hello');
    c2.dispose();
  });

  test('a silent link (Wi-Fi gone, no close) counts as lost and is opened again', () async {
    final first = FakeLink(), second = FakeLink();
    var opens = 0;
    final c2 = BoxClient(
        opener: (_) async => ++opens == 1 ? first : second, silence: const Duration(milliseconds: 300));
    await c2.connect('box');
    first.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'epoch': 7, 'box': {'name': 'A'}, 'caps': []});
    await settle();
    expect(c2.linkState, LinkState.connected);
    // nothing more from the box: the 2 s check finds it silent
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(c2.linkState, isNot(LinkState.connected));
    expect(first.closed, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(opens, 2);
    c2.dispose();
  });

  test('back on the same box start: hello asks to resume, the missed changes apply', () async {
    final first = FakeLink(), second = FakeLink(), third = FakeLink();
    var opens = 0;
    final c2 = BoxClient(opener: (u) async => switch (++opens) { 1 => first, 2 => second, _ => third });
    await c2.connect('box');
    await settle();
    expect(first.json.first.containsKey('resume'), isFalse); // first time: the whole state
    first.box({'t': 'welcome', 'proto': 1, 'rev': 4, 'epoch': 7, 'box': {'name': 'A'}, 'caps': []});
    first.box({'t': 'snapshot', 'rev': 4, 'state': {'playbacks': {'1': {'name': 'A'}}}});
    await settle();
    await first.ctl.close(); // dropped
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(second.json.first['resume'], {'epoch': 7, 'rev': 4});
    second.box({'t': 'welcome', 'proto': 1, 'rev': 5, 'epoch': 7, 'resume': true, 'box': {'name': 'A'}, 'caps': []});
    second.box({'t': 'changed', 'rev': 5, 'path': 'playbacks/2', 'v': {'name': 'B'}});
    await settle();
    expect(c2.state.get('playbacks/1/name'), 'A'); // kept
    expect(c2.state.get('playbacks/2/name'), 'B'); // what was missed
    expect(second.json.where((m) => m['t'] == 'get'), isEmpty); // no snapshot asked
    // another box: no resume
    await c2.connect('other');
    await settle();
    expect(third.json.first.containsKey('resume'), isFalse);
    c2.dispose();
  });

  test('connect while connected: the old link is closed and heard no more', () async {
    final a = FakeLink(), b = FakeLink();
    final c2 = BoxClient(opener: (u) async => u.host == 'a' ? a : b);
    await c2.connect('a');
    await settle();
    a.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'A'}, 'caps': []});
    a.box({'t': 'snapshot', 'rev': 1, 'state': {'box': {'name': 'A'}}});
    await settle();
    await c2.connect('b');
    await settle();
    expect(a.closed, isTrue);
    b.box({'t': 'welcome', 'proto': 1, 'rev': 5, 'box': {'name': 'B'}, 'caps': []});
    b.box({'t': 'snapshot', 'rev': 5, 'state': {'box': {'name': 'B'}}});
    await settle();
    // the old box's push and its end change nothing
    a.box({'t': 'changed', 'rev': 6, 'path': 'box/name', 'v': 'A again'});
    await a.ctl.close();
    await settle();
    expect(c2.state.get('box/name'), 'B');
    expect(c2.linkState, LinkState.connected);
    c2.dispose();
  });

  test('a gap in the revisions asks for one snapshot, not one per push', () async {
    await welcome(rev: 10);
    link.box({'t': 'changed', 'rev': 13, 'path': 'live/blackout', 'v': true});
    link.box({'t': 'changed', 'rev': 14, 'path': 'live/blackout', 'v': false});
    await settle();
    expect(link.json.where((m) => m['t'] == 'get' && m['what'] == 'snapshot'), hasLength(1));
  });

  test('BoxState: paths, lists with 1-based indexes', () {
    final s = BoxState()
      ..root = {
        'playbacks': {
          '1': {
            'cues': [
              {'n': 1},
              {'n': 2}
            ]
          }
        }
      };
    expect(s.get('playbacks/1/cues/2/n'), 2);
    s.apply('playbacks/1/cues/3', {'n': 3});
    expect(s.list('playbacks/1/cues'), hasLength(3));
    s.apply('playbacks/1/cues/1', null);
    expect(s.get('playbacks/1/cues/1/n'), 2);
    s.apply('groups/4', {'name': 'G'});
    expect(s.get('groups/4/name'), 'G');
  });
}
