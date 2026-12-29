// Makes the app's built-in fixture library (assets/library/library.local.json.gz)
// from .gdtf files: your own build then knows every fixture without a box
// (lib/proto/app_library.dart). The file is never in Git (your library is
// your own); the public build has none.
//
//   dart run tool/make_app_library.dart ../gdtf_out
//   dart run tool/make_app_library.dart ../gdtf_out --check <box library folder>
//
// The types are the same as tool/upload_library.dart sends a box (WCUE LED's
// converted files as source "converted"), so a box loaded from the same
// folder has the same hashes. --check compares with a box library folder
// (the PC box's --lib, or files read off a box): every type's hash must match.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:wcue_app/gdtf/gdtf.dart';
import 'package:wcue_app/proto/lib_sums.dart';

const out = 'assets/library/library.local.json.gz';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/make_app_library.dart <folder of .gdtf> [--check <box library folder>]');
    exit(2);
  }
  final check = args.indexOf('--check');
  final dir = Directory(args.first);
  final types = <String, Map<String, dynamic>>{};
  var bad = 0;
  final files = dir.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.gdtf')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final bytes = f.readAsBytesSync();
    try {
      final t = readGdtf(bytes);
      final json = t.toJson();
      if (_converted(bytes)) json['source'] = 'converted';
      types[t.id] = json;
    } on FormatException {
      bad++;
    }
  }
  final raw = utf8.encode(jsonEncode(types));
  final gz = GZipEncoder().encode(raw)!;
  File(out)
    ..createSync(recursive: true)
    ..writeAsBytesSync(gz);
  stdout.writeln('${types.length} types into $out (${gz.length ~/ 1024} kB, ${raw.length ~/ 1024} kB unpacked)'
      '${bad > 0 ? ', $bad files not readable' : ''}');

  if (check >= 0 && check + 1 < args.length) {
    // the box's model lists (firmware/wcue_box/lib/proto/fixlib.h): zm-NN.json,
    // packed (zfile.h: "\0DZ1", the length, zlib), lines
    // <file>/<id> TAB <hash> TAB <rank>[.<ver>] TAB {...}
    var same = 0, differ = 0, missing = 0;
    final box = <String, String>{};
    for (final f in Directory(args[check + 1]).listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.startsWith('zm-')) continue;
      List<int> bytes = f.readAsBytesSync();
      if (bytes.length >= 8 && bytes[0] == 0 && utf8.decode(bytes.sublist(1, 4)) == 'DZ1') {
        bytes = ZLibDecoder().decodeBytes(bytes.sublist(8));
      }
      for (final line in const LineSplitter().convert(utf8.decode(bytes))) {
        final p = line.split('\t');
        if (p.length >= 2) box[p[0].substring(p[0].indexOf('/') + 1)] = p[1];
      }
    }
    for (final e in types.entries) {
      final h = box[e.key];
      if (h == null) {
        missing++;
      } else if (h == libHash(e.value)) {
        same++;
      } else {
        differ++;
        if (differ <= 3) stderr.writeln('  differs: ${e.key} box $h app ${libHash(e.value)}');
      }
    }
    stdout.writeln('against the box: $same the same, $differ differ, $missing not on the box');
    if (differ > 0) exit(1);
  }
}

bool _converted(List<int> bytes) {
  try {
    final d = ZipDecoder().decodeBytes(bytes).findFile('description.xml');
    return d != null && utf8.decode(d.content as List<int>, allowMalformed: true).contains('Converted by DLED');
  } on Exception {
    return false;
  }
}
