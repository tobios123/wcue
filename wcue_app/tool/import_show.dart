// Imports a DLED Classic / LPU .show into a WCUE LED Box from the PC, as
// OPTIONS > SHOW FILES > IMPORT does (replaces the box's show; the box's
// fixture library is kept and gets the types the .show needs).
//
//   dart run tool/import_show.dart <box host[:port]> <file.show>

import 'dart:convert';
import 'dart:io';

import 'package:wcue_app/import/classic_show.dart';
import 'package:wcue_core/show_file.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dart run tool/import_show.dart <box> <file.show>');
    exit(2);
  }
  final host = args[0], file = File(args[1]);
  final http = HttpClient();
  // the box's library, so types it already has are used
  final get = await (await http.getUrl(Uri.parse('http://$host/api/show'))).close();
  final current = jsonDecode(await get.transform(utf8.decoder).join()) as Map<String, dynamic>;
  final name = file.uri.pathSegments.last.replaceAll(RegExp(r'\.show$'), '');
  final r = convertClassicShow(parseShow(file.readAsStringSync()),
      name: name.length > 32 ? name.substring(0, 32) : name,
      library: (current['library'] as Map?)?.cast<String, dynamic>() ?? const {});
  final put = await http.putUrl(Uri.parse('http://$host/api/show'));
  final body = utf8.encode(jsonEncode(r.show));
  put.headers.contentType = ContentType.json;
  put.contentLength = body.length; // the box reads a plain body, not chunks
  put.add(body);
  final res = await put.close();
  await res.drain<void>();
  stdout.writeln('${res.statusCode == 200 ? 'imported' : 'FAILED (${res.statusCode})'}: '
      '${(r.show['fixtures'] as Map).length} fixtures, ${(r.show['playbacks'] as Map).length} playbacks');
  for (final n in r.notes) {
    stdout.writeln('  $n');
  }
  http.close();
}
