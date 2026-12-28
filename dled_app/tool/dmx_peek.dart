// Prints a box's DMX output (the 0x03 monitor frames) a few times: a quick
// check that the engine drives the channels.
//
//   dart run tool/dmx_peek.dart <box host[:port]> [universe] [channels] [--edit '<json command>' ...]

import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final host = args.isEmpty ? 'localhost:8080' : args[0];
  final univ = args.length > 1 ? int.parse(args[1]) : 1;
  final count = args.length > 2 ? int.parse(args[2]) : 40;
  final ws = await WebSocket.connect('ws://$host/ws');
  var frames = 0;
  ws.listen((m) {
    if (m is String) {
      final j = jsonDecode(m);
      if (j['t'] == 'ping') ws.add(jsonEncode({'t': 'pong'}));
      return;
    }
    final d = m as List<int>;
    if (d.isNotEmpty && d[0] == 3 && d[1] == univ && frames++ % 5 == 0) {
      stdout.writeln(d.sublist(2, 2 + count).join(' '));
    }
  });
  ws.add(jsonEncode({'t': 'hello', 'app': 'dmx_peek', 'proto': 1, 'client': 'dmx_peek'}));
  for (var i = 3; i + 1 < args.length; i += 2) {
    if (args[i] == '--cmd') ws.add(args[i + 1]);
  }
  ws.add(jsonEncode({'t': 'sub', 'live': false, 'dmx': [univ]}));
  await Future<void>.delayed(const Duration(seconds: 3));
  await ws.close();
}
