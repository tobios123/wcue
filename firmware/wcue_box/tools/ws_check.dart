// ws_check.dart -- talks the WCUE LED protocol to a WCUE LED Box and checks the
// basics (WCUE_PROTOCOL.md): hello -> welcome + snapshot, a set that comes
// back as a push, an error with its field, a GO, the ping. Only dart:io.
//
//   dart run tools/ws_check.dart wcue.local
//   dart run tools/ws_check.dart 192.168.1.40

import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final host = args.isEmpty ? 'wcue.local' : args.first;
  final ws = await WebSocket.connect('ws://$host/ws').timeout(const Duration(seconds: 5));
  final inbox = StreamController<Map<String, dynamic>>.broadcast();
  var binaries = 0;
  ws.listen((m) {
    if (m is String) {
      inbox.add(jsonDecode(m) as Map<String, dynamic>);
    } else {
      binaries++;
    }
  });
  Future<Map<String, dynamic>> next(bool Function(Map<String, dynamic>) test, {int seconds = 5}) =>
      inbox.stream.firstWhere(test).timeout(Duration(seconds: seconds), onTimeout: () => <String, dynamic>{});
  void send(Map<String, dynamic> m) => ws.add(jsonEncode(m));
  var failed = 0;
  void check(bool ok, String what) {
    stdout.writeln('${ok ? 'ok  ' : 'FAIL'} $what');
    if (!ok) failed++;
  }

  final welcome = next((m) => m['t'] == 'welcome');
  final snapshot = next((m) => m['t'] == 'snapshot');
  send({'t': 'hello', 'app': 'ws_check', 'ver': '0', 'proto': 1, 'client': 'ws_check'});
  final w = await welcome;
  check(w['proto'] == 1, 'welcome: proto ${w['proto']}, box ${w['box']}');
  final s = await snapshot;
  check(s['state'] is Map && (s['state'] as Map).containsKey('fixtures'), 'snapshot at rev ${s['rev']}');

  final pushed = next((m) => m['t'] == 'changed' && m['path'] == 'groups/64');
  send({'t': 'set', 'id': 1, 'path': 'groups/64', 'v': {'name': 'ws_check', 'fixtures': <int>[]}});
  final p = await pushed;
  check((p['v'] as Map?)?['name'] == 'ws_check', 'set came back as a push (rev ${p['rev']})');

  final err = next((m) => m['t'] == 'err' && m['id'] == 2);
  send({'t': 'set', 'id': 2, 'path': 'fixtures/1', 'v': {'addr': 999}});
  final e = await err;
  check(e['code'] == 'value' && e['field'] == 'addr', 'bad address refused: ${e['code']} / ${e['field']}');

  final gone = next((m) => m['t'] == 'changed' && m['path'] == 'groups/64');
  send({'t': 'del', 'path': 'groups/64'});
  final g = await gone;
  check(g.isNotEmpty && g['v'] == null, 'del came back as null');

  send({'t': 'sub', 'dmx': [1]});
  await Future<void>.delayed(const Duration(seconds: 1));
  check(binaries > 0, 'binary frames after sub (DMX monitor): $binaries in 1 s');

  stdout.writeln('waiting for the ping (5 s) ...');
  final ping = await next((m) => m['t'] == 'ping', seconds: 7);
  check(ping['t'] == 'ping', 'ping');
  send({'t': 'pong'});

  await ws.close();
  stdout.writeln(failed == 0 ? 'all checks passed' : '$failed check(s) failed');
  exit(failed == 0 ? 0 : 1);
}
