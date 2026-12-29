// Imports .gdtf files into a WCUE LED Box's library from the PC (the same as
// PATCH > PERSONALITY > IMPORT GDTF, for many files at once, e.g. the
// converted library in gdtf_out/).
//
//   dart run tool/import_gdtf.dart <box host[:port]> <file.gdtf | folder> ...
//   dart run tool/import_gdtf.dart localhost:8080 ../gdtf_out --only "Generic"

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:wcue_app/gdtf/gdtf.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('usage: dart run tool/import_gdtf.dart <box> <file.gdtf | folder> ... [--only <maker>]');
    exit(2);
  }
  final host = args.first;
  String? only;
  final paths = <String>[];
  for (var i = 1; i < args.length; i++) {
    if (args[i] == '--only' && i + 1 < args.length) {
      only = args[++i];
    } else {
      paths.add(args[i]);
    }
  }
  final files = <File>[
    for (final p in paths)
      if (FileSystemEntity.isDirectorySync(p))
        ...Directory(p).listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.gdtf'))
      else
        File(p),
  ];
  final ws = await WebSocket.connect('ws://$host/ws');
  final replies = <int, Completer<Map<String, dynamic>>>{};
  ws.listen((m) {
    if (m is! String) return;
    final msg = jsonDecode(m) as Map<String, dynamic>;
    final id = msg['id'];
    if (id is int) replies.remove(id)?.complete(msg);
    if (msg['t'] == 'ping') ws.add(jsonEncode({'t': 'pong'}));
  });
  ws.add(jsonEncode({'t': 'hello', 'app': 'import_gdtf', 'proto': 1, 'client': 'import_gdtf'}));
  var id = 1, ok = 0, bad = 0;
  for (final f in files) {
    final GdtfType t;
    try {
      t = readGdtf(f.readAsBytesSync());
    } on FormatException catch (e) {
      stderr.writeln('${f.path}: ${e.message}');
      bad++;
      continue;
    }
    if (only != null && t.maker != only) continue;
    final c = replies[id] = Completer();
    ws.add(jsonEncode({'t': 'set', 'id': id, 'path': 'library/${t.id}', 'v': t.toJson()}));
    id++;
    final r = await c.future.timeout(const Duration(seconds: 5), onTimeout: () => {'t': 'err', 'code': 'timeout'});
    if (r['t'] == 'ok') {
      ok++;
    } else {
      bad++;
      stderr.writeln('${f.path}: ${r['code']} ${r['field'] ?? ''}');
    }
  }
  await ws.close();
  stdout.writeln('$ok imported, $bad failed');
}
