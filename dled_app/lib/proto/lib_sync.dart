// The app's library and the box's keep each other complete: when the app
// connects to a box with a library (caps `lib`), the makers whose digests
// differ are compared type by type; the app takes what the box has better
// or the app lacks, the box gets what the app has better or the box lacks
// (each side decides by the same rule: same / better source / its own
// stays). When the box says its library changed (libChanged), the changed
// makers are compared again. So an app brings its fixtures to a new box,
// and a box's fixtures (IMPORT GDTF on another app, a show's types) reach
// every app that connects.
//
// Removals (app_library.dart) travel the same way: with a box that knows
// them (its `makers` reply says "gone": true) the digests are over types
// and removals, and both are given and taken; a removal that wins drops
// the type on that side. A box from before gets types only, as before.
//
// Only what changed: after a sync the app remembers, per box, each compared
// maker's two digests (the box's and its own, kept on the device). The next
// connect reads the box's makers once and compares only the makers whose
// digests are not the ones remembered: an app that connects to a box it
// synced with before, and nothing changed, asks one question.
//
// The web app (pull: false) does not copy the box's types: a browser keeps
// no more than a few MB, so the copy was thrown away and fetched again on
// every load, and the app from the box has the box's library anyway
// (PERSONALITY reads it there, a show carries its own types). It still gives
// the box its types and removals, and takes the box's removals.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_library.dart';
import 'box_client.dart';

class LibSync extends ChangeNotifier {
  /// [pull]: copy the box's types into the app (default: not on the web).
  /// [memory]: what was synced with each box before (default: kept on the
  /// device when the library is).
  LibSync(this.client, this.lib, {bool? pull, Map<String, Map<String, String>>? memory})
      : pull = pull ?? !kIsWeb {
    _memory = memory;
    client.addListener(_onClient);
  }

  final BoxClient client;
  final AppLibrary lib;
  final bool pull;

  // box -> maker -> "<the box's digest>/<the app's>" after the last sync
  Map<String, Map<String, String>>? _memory;
  static const _prefsKey = 'dled.libsync.seen';

  /// Types the last run brought to the app / to the box.
  int toApp = 0, toBox = 0;
  bool running = false;

  bool _wasConnected = false;
  int _rev = 0;
  bool _again = false; // a sync was asked for while one ran
  final Set<String> _changed = {}; // makers changed meanwhile
  bool _all = false;
  String lastError = '';
  Completer<void>? _done; // the running sync and its reruns

  void _onClient() {
    final connected = client.linkState == LinkState.connected;
    if (connected && !_wasConnected && client.hasLib) {
      _rev = client.libRev;
      sync();
    } else if (connected && client.libRev != _rev) {
      _rev = client.libRev;
      sync(only: client.libChangedMakers);
    }
    _wasConnected = connected;
  }

  /// Brings the two libraries together ([only]: just these makers). One
  /// run at a time: what is asked for meanwhile runs once after it (the
  /// box's libChanged for this app's own adds: their digests match by then).
  Future<void> sync({Set<String>? only}) async {
    if (only == null) _all = true;
    _changed.addAll(only ?? const {});
    if (running) {
      _again = true;
      return _done!.future;
    }
    running = true;
    _done = Completer<void>();
    notifyListeners();
    try {
      do {
        _again = false;
        final all = _all;
        final makers = {..._changed};
        _all = false;
        _changed.clear();
        try {
          await _sync(all ? null : makers);
        } catch (e) {
          lastError = '$e';
          debugPrint('library sync: $e');
        }
      } while (_again && client.linkState == LinkState.connected);
    } finally {
      running = false;
      _done!.complete();
      notifyListeners();
    }
  }

  Future<Map<String, Map<String, String>>> _seen() async {
    if (_memory != null) return _memory!;
    _memory = {};
    if (!lib.persist) return _memory!;
    try {
      final s = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (s != null) {
        for (final e in (jsonDecode(s) as Map<String, dynamic>).entries) {
          _memory![e.key] = (e.value as Map).cast<String, String>();
        }
      }
    } catch (_) {}
    return _memory!;
  }

  Future<void> _remember() async {
    if (!lib.persist) return;
    try {
      await (await SharedPreferences.getInstance()).setString(_prefsKey, jsonEncode(_memory));
    } catch (_) {}
  }

  // each maker's digest in a `makers` reply: with removals ("all") when the box knows them
  static Map<String, String> _boxDigests(Map<String, dynamic> r, bool gone) => {
        for (final m in (r['makers'] as List?) ?? const [])
          '${(m as Map)['maker']}': '${(gone ? m['all'] : null) ?? m['digest'] ?? ''}',
      };

  Future<void> _sync(Set<String>? only) async {
    if (!client.hasLib) return;
    await lib.load();
    final seen = (await _seen())['${client.box['mac'] ?? client.host}'] ??= {};
    final r = await client.lib({'do': 'makers', 'gone': true});
    if (r == null || r['t'] != 'lib') return;
    final gone = r['gone'] == true; // the box knows removals
    final box = _boxDigests(r, gone);
    final mine = lib.digests(gone: gone);
    // the makers that differ, less the ones as they were after the last sync
    final makers = [
      for (final m in {...box.keys, ...mine.keys})
        if ((only == null || only.contains(m)) && box[m] != mine[m] && seen[m] != '${box[m]}/${mine[m]}') m,
    ];
    if (makers.isEmpty) return;
    for (final maker in makers) {
      if (client.linkState != LinkState.connected) return;
      await _syncMaker(maker, box.containsKey(maker), gone);
    }
    // how they are now (the box's after its adds): the next sync compares
    // these makers again only when one side changes
    final a = await client.lib({'do': 'makers', 'gone': true});
    if (a == null || a['t'] != 'lib') return;
    final box2 = _boxDigests(a, gone);
    final mine2 = lib.digests(gone: gone);
    for (final m in makers) {
      box2[m] == mine2[m] ? seen.remove(m) : seen[m] = '${box2[m]}/${mine2[m]}';
    }
    await _remember();
  }

  Future<void> _syncMaker(String maker, bool onBox, bool gone) async {
    final boxHash = <String, String>{};
    final boxGone = <String>{};
    if (onBox) {
      final m = await client.lib({'do': 'models', 'maker': maker, if (gone) 'gone': true});
      for (final x in (m?['models'] as List?) ?? const []) {
        boxHash['${(x as Map)['id']}'] = '${x['hash']}';
        if (x['gone'] == true) boxGone.add('${x['id']}');
      }
    }
    // to the app: what it lacks or has otherwise (without pull: the removals only)
    final want = [
      for (final e in boxHash.entries)
        if (lib.hashIn(maker, e.key) != e.value && (pull || boxGone.contains(e.key))) e.key,
    ];
    for (var i = 0; i < want.length; i += 25) {
      final g = await client.lib({'do': 'get', 'maker': maker, 'ids': want.sublist(i, i + 25 > want.length ? want.length : i + 25)});
      final types = (g?['types'] as Map?) ?? const {};
      toApp += lib.addAll({for (final e in types.entries) '${e.key}': (e.value as Map).cast<String, dynamic>()}).length;
    }
    // to the box: what it lacks or has otherwise (it keeps its own when that is as good)
    final give = {
      for (final e in lib.ofMaker(maker, gone: gone).entries)
        if (boxHash[e.key] != lib.hashIn(maker, e.key)) e.key: e.value,
    };
    // the box takes messages up to 64 kB: parts up to 40 kB, a type too big
    // for one message is left out
    const partMax = 40 * 1024, typeMax = 60 * 1024;
    var part = <String, Map<String, dynamic>>{};
    var size = 0;
    Future<void> send() async {
      if (part.isEmpty) return;
      final a = await client.lib({'do': 'add', 'types': part}, secs: 30);
      if (a == null || a['t'] != 'lib') {
        lastError = 'add ${part.length} of $maker: ${a?['code'] ?? 'no answer'}';
        debugPrint('library sync: $lastError');
      }
      toBox += ((a?['added'] as num?)?.toInt() ?? 0) + ((a?['replaced'] as num?)?.toInt() ?? 0);
      part = {};
      size = 0;
    }

    for (final e in give.entries) {
      final n = jsonEncode(e.value).length + e.key.length + 8;
      if (n > typeMax) {
        lastError = '${e.key}: too big for the box ($n bytes)';
        debugPrint('library sync: $lastError');
        continue;
      }
      if (size + n > partMax) await send();
      part[e.key] = e.value;
      size += n;
    }
    await send();
    notifyListeners();
  }

  @override
  void dispose() {
    client.removeListener(_onClient);
    super.dispose();
  }
}
