// The shows published on GitHub, in a repository with only shows (OPTIONS > SHOW FILES > SYNCED SHOWS): one
// list, by place, made by show_publish.py. The app fetches it, not the box: the
// box needs no internet for it and its lights never wait for a download.
// Nothing loads by itself; no internet is no error, there is just no list.
//
//   {"v":1,"places":[{"name":"Bar","shows":[
//     {"name":"Friday","group":"Christmas","file":"Bar/Christmas/Friday-1a2b3c4d.json",
//      "size":2048,"date":1798000000,"sha256":"<64 hex>"}]}]}
//
// "group" (an event, a room) is left out when a show is right under its place.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'box_client.dart';

const _url = String.fromEnvironment(
  'WCUE_SHOWS',
  defaultValue: 'https://raw.githubusercontent.com/tobios123/wcue-shows/main/',
);
const _maxShow = 512 * 1024; // what the box takes (PUT /api/show)

class SyncedShow {
  final String place, group, name, file, sha256; // group "": none
  final int size, date; // bytes; when published, s since 1970 (UTC)
  const SyncedShow({
    required this.place,
    this.group = '',
    required this.name,
    required this.file,
    required this.sha256,
    this.size = 0,
    this.date = 0,
  });
}

class SyncedPlace {
  final String name;
  final List<SyncedShow> shows; // the newest first
  const SyncedPlace(this.name, this.shows);

  /// The shows by group: those without one first, then the group with the newest show.
  Map<String, List<SyncedShow>> get groups {
    final out = <String, List<SyncedShow>>{};
    if (shows.any((s) => s.group.isEmpty)) out[''] = [];
    for (final s in shows) {
      (out[s.group] ??= []).add(s);
    }
    return out;
  }
}

// a show name the box takes (shows.cpp validShowName)
final _okName = RegExp(r'^[A-Za-z0-9\-_()][A-Za-z0-9 \-_.()]{0,31}$');

/// Reads the list; an entry that is not right is left out.
List<SyncedPlace> readSyncedList(String json) {
  final m = jsonDecode(json);
  if (m is! Map || m['v'] != 1 || m['places'] is! List) return const [];
  final out = <SyncedPlace>[];
  for (final p in m['places'] as List) {
    if (p is! Map || p['name'] is! String || p['shows'] is! List) continue;
    final place = p['name'] as String;
    final shows = <SyncedShow>[];
    for (final s in p['shows'] as List) {
      if (s is! Map) continue;
      final name = s['name'], file = s['file'], sha = s['sha256'];
      if (name is! String || !_okName.hasMatch(name) || file is! String || sha is! String) continue;
      if (!RegExp(r'^([\w ().-]+/){1,2}[\w ().-]+\.json$').hasMatch(file) || file.contains('..')) continue;
      final size = s['size'], date = s['date'], group = s['group'];
      shows.add(
        SyncedShow(
          place: place,
          group: group is String ? group : '',
          name: name,
          file: file,
          sha256: sha,
          size: size is int ? size : 0,
          date: date is int ? date : 0,
        ),
      );
    }
    shows.sort((a, b) => b.date.compareTo(a.date));
    if (shows.isNotEmpty) out.add(SyncedPlace(place, shows));
  }
  return out;
}

class SyncedShows {
  final http.Client Function() _client;
  SyncedShows({http.Client Function()? client}) : _client = client ?? http.Client.new;

  /// The app's own; a test gives another.
  static SyncedShows instance = SyncedShows();

  Future<List<int>> _get(String path, Duration wait) async {
    final h = _client();
    try {
      final r = await h.get(Uri.parse(_url).resolveUri(Uri(path: path))).timeout(wait);
      if (r.statusCode != 200) throw Exception('${r.statusCode}');
      return r.bodyBytes;
    } finally {
      h.close();
    }
  }

  /// The list; null without internet (or whatever else went wrong).
  Future<List<SyncedPlace>?> list() async {
    try {
      return readSyncedList(utf8.decode(await _get('index.json', const Duration(seconds: 8))));
    } catch (_) {
      return null;
    }
  }

  /// Puts [s] on the box as its show, in place of the one that is open there
  /// (changes not saved are gone, as with OPEN of a show file); no show file
  /// is written over. [step] hears when it is loaded and is being saved.
  /// Returns "" or why it didn't go.
  Future<String> open(BoxClient c, SyncedShow s, {void Function()? step}) async {
    final Map<String, dynamic> show;
    try {
      final raw = await _get(s.file, const Duration(seconds: 30));
      if (raw.length > _maxShow || '${sha256.convert(raw)}' != s.sha256) {
        return '${s.name} could not be read, try again in a few minutes. Nothing has changed.';
      }
      show = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    } catch (_) {
      return '${s.name} needs internet to load. Nothing has changed.';
    }
    // `free` below: the box itself takes another name when a different show
    // has this one; a box from before 2.1.5 would write over it
    final name = c.isLocal || _knowsFree('${c.state.get('box/fw') ?? ''}')
        ? s.name
        : freeShowName(s.name, {for (final n in c.state.list('box/shows')) '$n'});
    final int code;
    try {
      (code, _) = await c.api('PUT', '/api/show', body: jsonEncode({...show, 'name': name}));
    } catch (_) {
      return 'The box did not answer: look at LOADED NOW before trying again.';
    }
    if (code == 403) return 'The box has a PIN: unlock it first.';
    if (code != 200) return 'The box did not take ${s.name} ($code).';
    step?.call();
    // a file on the box too: from now on it opens without internet
    final r = await c.command({'t': 'show', 'do': 'save_as', 'name': name, 'free': true});
    if (r.ok) return '';
    return r.noAnswer
        ? '${s.name} is loaded. The box did not answer whether it is saved too: look at the list.'
        : '${s.name} is loaded, but could not be saved as a show file on the box (${r.code}).';
  }
}

bool _knowsFree(String fw) {
  final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(fw);
  if (m == null) return false;
  final v = [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
  return v[0] * 1000000 + v[1] * 1000 + v[2] >= 2001005;
}

/// [name] when no show has it, else with a number, at most 32 characters:
/// "Friday", "Friday (2)".
String freeShowName(String name, Set<String> taken) {
  var out = name;
  for (var i = 2; taken.contains(out); i++) {
    final end = ' ($i)', room = 32 - end.length;
    out = '${name.length > room ? name.substring(0, room).trimRight() : name}$end';
  }
  return out;
}
