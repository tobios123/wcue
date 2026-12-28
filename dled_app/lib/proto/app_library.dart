// The app's own fixture library: the one built into the user's own build
// (assets/library/library.local.json.gz, made by tool/make_app_library.dart
// from the converted library; never in Git, the public build has none)
// plus every type the app learned from a box or a GDTF import (kept on the
// device). It and a box's library keep each other complete (lib_sync.dart):
// an app brings its types to a new box, a box brings its types to the app.
//
// The same type has the same hash as on the box (FNV-1a over its JSON),
// and a maker's digest is worked out as the box does (fixlib.h), so the
// two see which makers differ without reading every type.
//
// Removals (lib_sums.dart libRemoval, DLED2_PROTOCOL.md 5): a type leaves by
// a removal under its maker and id, kept apart from the types (the same id
// may be another maker's type: the open library renamed makers and kept
// the ids). The open library's come with it (library.gone.json, made by
// tool/open_library.py); the rest are learned from boxes or made here
// (remove) and kept on the device. A removal wins by the same rule as a
// type, so a removed type does not come back from a box, an old app or a
// show; a newer version or a better source does.

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lib_sums.dart';

class AppLibrary extends ChangeNotifier {
  /// [keepTypes]: keep learned types on the device (not on the web: the app
  /// from the box reads the box's library there, lib_sync.dart).
  AppLibrary({this.persist = true, bool? keepTypes}) : keepTypes = keepTypes ?? !kIsWeb;

  /// The one library of the running app.
  static final instance = AppLibrary();

  // the open library (QLC+ and the Open Fixture Library, in every build:
  // tool/open_library.py) and your own build's converted one
  static const _assets = ['assets/library/library.open.json.gz', 'assets/library/library.local.json.gz'];
  // the open library's removals: [[id, removal], ...]
  static const _goneAsset = 'assets/library/library.gone.json';
  static const _prefsKey = 'dled.library.learned';
  static const _prefsGone = 'dled.library.gone';

  /// false in tests: nothing is read or written on the device.
  final bool persist;
  final bool keepTypes;

  final Map<String, Map<String, dynamic>> _types = {}; // id -> type
  final Map<String, String> _hash = {}; // id -> its hash
  final Set<String> _learned = {}; // ids not from the built-in file (kept on the device)
  final Map<String, (String, Map<String, dynamic>)> _gone = {}; // maker TAB id -> (id, removal)
  final Map<String, String> _goneHash = {}; // maker TAB id -> its hash
  final Set<String> _learnedGone = {}; // maker TAB id: not from the built-in list (kept on the device)
  bool loaded = false;

  int get length => _types.length;

  static String _slot(String maker, String id) => '$maker\t$id';

  Future<void>? _loading;

  /// Reads the built-in library and what was learned before (once). A call
  /// while it reads (the sync of a box that connected meanwhile) waits for it.
  Future<void> load() => loaded && _loading == null ? Future.value() : _loading ??= _load();

  Future<void> _load() async {
    loaded = true;
    // the web app: the page first. Read at the start, these 7,700 types kept
    // a first visit white for seconds after all was downloaded (2026-12-28)
    if (kIsWeb) await Future<void>.delayed(const Duration(seconds: 6));
    for (final asset in _assets) {
      try {
        final gz = await rootBundle.load(asset);
        final json = utf8.decode(unpack(gz.buffer.asUint8List(gz.offsetInBytes, gz.lengthInBytes)));
        await _breathe();
        final m = jsonDecode(json) as Map<String, dynamic>;
        var n = 0;
        for (final e in m.entries) {
          if (n++ % 50 == 0) await _breathe();
          final t = (e.value as Map).cast<String, dynamic>();
          final old = _types[e.key];
          if (old == null || libBetter(t, old)) _put(e.key, t);
        }
      } catch (_) {
        // the public build has no converted library of its own
      }
    }
    try {
      addBuiltInRemovals(jsonDecode(await rootBundle.loadString(_goneAsset)) as List);
    } catch (_) {}
    if (persist) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final g = prefs.getString(_prefsGone);
        if (g != null) {
          for (final e in jsonDecode(g) as List) {
            add('${(e as List)[0]}', (e[1] as Map).cast<String, dynamic>(), save: false);
          }
        }
        final s = prefs.getString(_prefsKey);
        if (!keepTypes && s != null) await prefs.remove(_prefsKey); // a copy from before
        if (keepTypes && s != null) {
          for (final e in (jsonDecode(s) as Map<String, dynamic>).entries) {
            add(e.key, (e.value as Map).cast<String, dynamic>(), save: false);
          }
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  /// The web app has one thread: a tap or a frame gets its turn here.
  static Future<void> _breathe() async {
    if (kIsWeb) await Future<void>.delayed(Duration.zero);
  }

  /// Unpacks gzip until none is left: the web app from the box gets its .gz
  /// files packed once more (dled_web.zip packs every file, and the box names
  /// no Content-Encoding for a path that ends in .gz), so the library read
  /// as nothing there and the box got the removals but no types.
  static List<int> unpack(List<int> data) {
    while (data.length > 2 && data[0] == 0x1f && data[1] == 0x8b) {
      data = GZipDecoder().decodeBytes(data);
    }
    return data;
  }

  /// The open library's removals ([[id, removal], ...]): built in, not kept
  /// on the device.
  void addBuiltInRemovals(List gone) {
    for (final e in gone) {
      final id = '${(e as List)[0]}';
      final g = (e[1] as Map).cast<String, dynamic>();
      if (_addGone(id, g)) _learnedGone.remove(_slot('${g['maker']}', id));
    }
  }

  void _put(String id, Map<String, dynamic> t) {
    _types[id] = t;
    _hash[id] = hashOf(t);
  }

  /// Adds a type or a removal by the box's rule: new: added; the same:
  /// nothing; a better one replaces it; else the one here stays. True when
  /// it changed.
  bool add(String id, Map<String, dynamic> t, {bool save = true}) {
    final maker = '${t['maker'] ?? ''}';
    if (maker.isEmpty) return false;
    if (libGone(t)) {
      if (!_addGone(id, t)) return false;
    } else {
      final old = _types[id];
      if (old != null && (_hash[id] == hashOf(t) || !libBetter(t, old))) return false;
      final slot = _slot(maker, id);
      final g = _gone[slot];
      if (g != null && !libBetter(t, g.$2)) return false; // removed: an older copy stays out
      _gone.remove(slot);
      _goneHash.remove(slot);
      _learnedGone.remove(slot);
      _put(id, t);
      _learned.add(id);
    }
    if (save) _save();
    notifyListeners();
    return true;
  }

  bool _addGone(String id, Map<String, dynamic> g) {
    final maker = '${g['maker'] ?? ''}';
    if (maker.isEmpty) return false;
    final slot = _slot(maker, id), h = hashOf(g);
    final had = _gone[slot];
    if (had != null && (_goneHash[slot] == h || !libBetter(g, had.$2))) return false;
    final t = _types[id];
    final mine = t != null && '${t['maker']}' == maker;
    if (mine && !libBetter(g, t)) return false; // the type here is newer than the removal
    if (mine) {
      _types.remove(id);
      _hash.remove(id);
      _learned.remove(id);
    }
    _gone[slot] = (id, g);
    _goneHash[slot] = h;
    _learnedGone.add(slot);
    return true;
  }

  /// Several at once (from a box); the ids that changed.
  List<String> addAll(Map<String, Map<String, dynamic>> types) {
    final out = [for (final e in types.entries) if (add(e.key, e.value, save: false)) e.key];
    if (out.isNotEmpty) _save();
    return out;
  }

  /// Removes [maker]'s type [id]: its removal, which the next sync gives
  /// every box; null when the app does not have that type.
  Map<String, dynamic>? remove(String maker, String id) {
    final t = _types[id];
    if (t == null || '${t['maker']}' != maker) return null;
    final g = libRemoval(t);
    return add(id, g) ? g : null;
  }

  /// [t] as a new import of [id] (IMPORT GDTF): when a removal here would
  /// keep it out (the user removed it before), a version past the removal's,
  /// so the import wins everywhere.
  Map<String, dynamic> revive(String id, Map<String, dynamic> t) {
    final g = _gone[_slot('${t['maker'] ?? ''}', id)]?.$2;
    if (g == null || libBetter(t, g)) return t;
    return {...t, 'ver': libVer(g) + 1};
  }

  Future<void> _save() async {
    if (!persist) return;
    try {
      final json = jsonEncode({for (final id in _learned) id: _types[id]});
      final gone = jsonEncode([
        for (final s in _learnedGone)
          if (_gone[s] != null) [_gone[s]!.$1, _gone[s]!.$2],
      ]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsGone, gone);
      if (!keepTypes) return;
      // a browser keeps ~5 MB per site: a whole library learned from a box
      // stays for this run only (the box has it anyway)
      if (json.length > 2000000) return;
      await prefs.setString(_prefsKey, json);
    } catch (_) {}
  }

  List<String> makers() {
    final s = {for (final t in _types.values) '${t['maker']}'};
    return s.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// A maker's types: id -> type; with [gone], its removals too.
  Map<String, Map<String, dynamic>> ofMaker(String maker, {bool gone = false}) => {
        if (gone)
          for (final g in _gone.entries)
            if ('${g.value.$2['maker']}' == maker) g.value.$1: g.value.$2,
        for (final e in _types.entries)
          if ('${e.value['maker']}' == maker) e.key: e.value,
      };

  Map<String, dynamic>? type(String id) => _types[id];
  String? hash(String id) => _hash[id];

  /// The hash of what this library has under [maker] and [id]: the type, or
  /// its removal; null: neither.
  String? hashIn(String maker, String id) {
    final t = _types[id];
    if (t != null && '${t['maker']}' == maker) return _hash[id];
    return _goneHash[_slot(maker, id)];
  }

  /// The removal of [maker]'s [id], if this library has one.
  Map<String, dynamic>? removal(String maker, String id) => _gone[_slot(maker, id)]?.$2;

  /// Every maker's digest, as the box works it out; with [gone], over its
  /// types and removals (the box's `all`).
  Map<String, String> digests({bool gone = false}) {
    final byMaker = <String, Map<String, String>>{};
    for (final e in _types.entries) {
      (byMaker['${e.value['maker']}'] ??= {})[e.key] = _hash[e.key]!;
    }
    if (gone) {
      for (final e in _gone.entries) {
        (byMaker['${e.value.$2['maker']}'] ??= {})[e.value.$1] = _goneHash[e.key]!;
      }
    }
    return {for (final e in byMaker.entries) e.key: digestOf(e.value)};
  }

  // --- the box's sums (lib_sums.dart) --------------------------------------

  static String hashOf(Map<String, dynamic> t) => libHash(t);
  static String digestOf(Map<String, String> hashes) => libDigest(hashes);
}
