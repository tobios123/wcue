// Uploads .gdtf files into a WCUE LED Box's fixture library on its flash
// (POST /api/lib, WCUE_PROTOCOL.md 5b), one maker at a time: e.g. the whole
// converted library in gdtf_out/ (6,081 files). Not into the show: PATCH
// takes a type from the library when a fixture uses it.
//
//   dart run tool/upload_library.dart <box host[:port]> <file.gdtf | folder> ... [--only <maker>]
//   dart run tool/upload_library.dart wcue.local ../gdtf_out
//
// Files the WCUE LED converter made ("Converted by DLED" in their description)
// go in as source "converted": a maker's own GDTF of the same model replaces
// them later, never the other way round.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:wcue_app/gdtf/gdtf.dart';

const _maxBody = 400 * 1024; // the box takes up to 1 MB per request

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('usage: dart run tool/upload_library.dart <box> <file.gdtf | folder> ... [--only <maker>]');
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
  ]..sort((a, b) => a.path.compareTo(b.path));

  // read every file, grouped by maker
  final byMaker = <String, Map<String, Map<String, dynamic>>>{};
  var bad = 0;
  for (final f in files) {
    final bytes = f.readAsBytesSync();
    final GdtfType t;
    try {
      t = readGdtf(bytes);
    } on FormatException catch (e) {
      stderr.writeln('${f.path}: ${e.message}');
      bad++;
      continue;
    }
    if (only != null && t.maker != only) continue;
    final json = t.toJson();
    if (_converted(bytes)) json['source'] = 'converted';
    (byMaker[t.maker] ??= {})[t.id] = json;
  }
  stdout.writeln('${byMaker.values.fold(0, (n, m) => n + m.length)} types of ${byMaker.length} makers read'
      '${bad > 0 ? ', $bad files not readable' : ''}');

  final http = HttpClient();
  final totals = <String, int>{'added': 0, 'same': 0, 'replaced': 0, 'kept': 0};
  var failed = 0, done = 0;
  final watch = Stopwatch()..start();
  for (final e in byMaker.entries) {
    // one request per maker, split when it is big
    final parts = <Map<String, dynamic>>[{}];
    var size = 0;
    for (final t in e.value.entries) {
      final n = jsonEncode(t.value).length;
      if (size + n > _maxBody && parts.last.isNotEmpty) {
        parts.add({});
        size = 0;
      }
      parts.last[t.key] = t.value;
      size += n;
    }
    for (final part in parts) {
      try {
        final req = await http.postUrl(Uri.parse('http://$host/api/lib'));
        final body0 = utf8.encode(jsonEncode({'types': part}));
        req.headers.contentType = ContentType.json;
        req.contentLength = body0.length; // not chunked: the box reads Content-Length
        req.add(body0);
        final res = await req.close().timeout(const Duration(seconds: 60));
        final body = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
        if (body['t'] != 'ok') throw HttpException('${body['code']}');
        for (final k in totals.keys) {
          totals[k] = totals[k]! + ((body[k] as num?)?.toInt() ?? 0);
        }
      } on Exception catch (x) {
        failed++;
        stderr.writeln('${e.key}: $x');
      }
    }
    done++;
    if (done % 50 == 0) stdout.writeln('  $done / ${byMaker.length} makers, ${watch.elapsed.inSeconds} s');
  }
  http.close();
  stdout.writeln('added ${totals['added']}, same ${totals['same']}, replaced ${totals['replaced']}, '
      'kept ${totals['kept']}, $failed requests failed, ${watch.elapsed.inSeconds} s');
  if (failed > 0) exit(1);
}

/// A file the WCUE LED converter made (tool/personalities_to_gdtf.py).
bool _converted(List<int> bytes) {
  try {
    final zip = ZipDecoder().decodeBytes(bytes);
    final d = zip.findFile('description.xml');
    if (d == null) return false;
    return utf8.decode(d.content as List<int>, allowMalformed: true).contains('Converted by DLED');
  } on Exception {
    return false;
  }
}
