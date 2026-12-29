// THIS DEVICE and a box (box_session.dart): the start, the box used last,
// KEEP BOX SHOW / SEND MY SHOW, DISCONNECT.

import 'dart:async';
import 'dart:convert';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/box_session.dart';
import 'package:wcue_app/proto/local_box.dart';
import 'package:flutter_test/flutter_test.dart';

// a box (or the built-in one): welcome + snapshot on hello, ok on commands
class Fake implements BoxLink {
  Fake(this.name, this.show);
  final String name;
  Map<String, dynamic> show;
  final sent = <Map<String, dynamic>>[];
  StreamController<dynamic> ctl = StreamController<dynamic>();
  int opens = 0;

  Fake open() {
    opens++;
    ctl = StreamController<dynamic>();
    return this;
  }

  @override
  Stream<dynamic> get incoming => ctl.stream;
  @override
  Future<void> close() async {}
  @override
  void send(Object data) {
    if (data is! String) return;
    final m = jsonDecode(data) as Map<String, dynamic>;
    sent.add(m);
    if (m['t'] == 'hello') {
      ctl.add(jsonEncode({'t': 'welcome', 'box': {'name': name}, 'caps': <String>[]}));
      ctl.add(jsonEncode({'t': 'snapshot', 'rev': 1, 'state': {'show': show}}));
    } else if (m['id'] != null) {
      ctl.add(jsonEncode({'t': 'ok', 'id': m['id']}));
    }
  }

  List<String> did(String t) => [for (final m in sent) if (m['t'] == t) '${m['do'] ?? ''}'];
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late Fake device, box;
  late BoxClient c;
  late BoxSession ses;
  final puts = <String>[];
  var boxThere = true;

  BoxSession session() => BoxSession(c, persist: false, probe: (_) async => boxThere);

  setUp(() {
    device = Fake('This device', {'name': 'Untitled'});
    box = Fake('Box A', {'name': 'Gig'});
    puts.clear();
    boxThere = true;
    c = BoxClient(
      opener: (_) async => box.open(),
      localOpener: () async => device.open(),
      localApi: (m, p, b) async => (200, jsonEncode(device.show)),
      boxApi: (m, p, b) async {
        if (m == 'PUT') puts.add(b ?? '');
        return (200, '');
      },
    );
    ses = session();
  });

  tearDown(() {
    ses.dispose();
    c.dispose();
  });

  test('the start: THIS DEVICE at once, no box known: it stays there', () async {
    await ses.start();
    await settle();
    expect(c.isLocal, isTrue);
    expect(c.connected, isTrue);
    expect(c.box['name'], 'This device');
    expect(box.opens, 0);
  });

  test('the box used last answers, nothing to ask: the app goes to it', () async {
    ses.lastHost = 'box-a';
    await ses.start().then((_) => settle());
    // (start loads nothing without persist: lastHost set before it stays)
    expect(c.host, 'box-a');
    expect(c.connected, isTrue);
    expect(c.box['name'], 'Box A');
    expect(ses.lastName, 'Box A');
  });

  test('the box used last is not there: THIS DEVICE', () async {
    ses.lastHost = 'box-a';
    boxThere = false;
    await ses.start().then((_) => settle());
    expect(c.isLocal, isTrue);
    expect(box.opens, 0);
  });

  test('a show on this device: no going to the box by itself, CONNECT asks', () async {
    device.show = {
      'name': 'Club',
      'fixtures': {'1': {'type': 'x'}},
    };
    ses.lastHost = 'box-a';
    await ses.start().then((_) => settle());
    expect(c.isLocal, isTrue); // waits in OPTIONS
    await ses.useBox('box-a');
    expect(ses.asking, 'box-a');
    expect(c.isLocal, isTrue);
    ses.cancelAsk();
    expect(ses.asking, isNull);
    expect(c.isLocal, isTrue);
  });

  test('KEEP BOX SHOW: on the box, nothing sent; the same show is not asked about again', () async {
    device.show = {
      'name': 'Club',
      'playbacks': {'1': {'name': 'A'}},
    };
    await ses.start().then((_) => settle());
    await ses.useBox('box-a');
    expect(ses.asking, 'box-a');
    await ses.useBox('box-a', send: false);
    await settle();
    expect(c.host, 'box-a');
    expect(c.connected, isTrue);
    expect(puts, isEmpty);
    expect(box.did('show'), isEmpty);

    await ses.useDevice();
    await settle();
    expect(c.isLocal, isTrue);
    await ses.useBox('box-a'); // the same show: no question
    await settle();
    expect(ses.asking, isNull);
    expect(c.host, 'box-a');

    await ses.useDevice();
    await settle();
    device.show = {
      'name': 'Club',
      'playbacks': {'1': {'name': 'B'}},
    }; // changed on this device
    await ses.useBox('box-a');
    expect(ses.asking, 'box-a');
  });

  test('SEND MY SHOW: the box keeps its own show as a file first, then gets this device\'s', () async {
    device.show = {
      'name': 'Club',
      'fixtures': {'1': {'type': 'x'}},
    };
    await ses.start().then((_) => settle());
    await ses.useBox('box-a');
    await ses.useBox('box-a', send: true);
    await settle();
    await settle();
    expect(c.host, 'box-a');
    expect(box.did('show'), ['save']);
    expect(puts.length, 1);
    expect(jsonDecode(puts.single)['name'], 'Club');
    expect(ses.status, '');

    // sent: the same show again is not asked about
    await ses.useDevice();
    await settle();
    await ses.useBox('box-a');
    expect(ses.asking, isNull);
  });

  test('DISCONNECT: back to THIS DEVICE and its own show', () async {
    await ses.start().then((_) => settle());
    await ses.useBox('box-a');
    await settle();
    expect(c.isLocal, isFalse);
    await ses.useDevice();
    await settle();
    expect(c.isLocal, isTrue);
    expect(c.host, kThisDevice);
    expect(c.box['name'], 'This device');
    expect(device.opens, 2);
  });

  test('--box: that box at once, not THIS DEVICE', () async {
    await ses.start(box: 'box-b');
    await settle();
    expect(c.host, 'box-b');
    expect(device.opens, 0);
  });
}
