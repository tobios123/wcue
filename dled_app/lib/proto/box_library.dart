// PERSONALITY's fixture library: the box's own library on its flash (the
// `lib` command, DLED2_PROTOCOL.md 5) together with the show's types
// (library/<id>) and the app's own library (app_library.dart: on a box
// without a library, PERSONALITY still knows every fixture). The box's is read as it is needed (the makers, then one
// maker's models, then one type) and kept until the box says it changed
// (libChanged). Patching a type the show doesn't have yet copies it into
// the show first (intoShow).

import 'package:flutter/foundation.dart';

import 'app_library.dart';
import 'box_client.dart';
import 'lib_sums.dart';

class LibModel {
  final String id, model;
  final int modes;
  const LibModel(this.id, this.model, this.modes);
}

class BoxLibrary extends ChangeNotifier {
  BoxLibrary(this.client, [AppLibrary? app])
      : app = app ?? AppLibrary.instance,
        _rev = client.libRev {
    client.addListener(_onClient);
    this.app.addListener(notifyListeners);
  }

  final BoxClient client;
  final AppLibrary app;
  int _rev;
  List<String>? _boxMakers; // null: not read (yet)
  final Map<String, List<LibModel>> _models = {}; // maker -> its models on the box
  final Map<String, Map<String, dynamic>> _types = {}; // id -> a type read from the box
  final Map<String, String> _makerOf = {}; // id -> maker, for what was read
  final Set<String> _busy = {};

  /// What went wrong reading the box's library ('' = nothing).
  String error = '';

  /// True while something is being read from the box.
  bool get loading => _busy.isNotEmpty;

  Map<String, dynamic> get _show => client.state.obj('library');

  /// Every maker: the box's and the show's, A-Z.
  List<String> makers() {
    final s = <String>{
      ...?_boxMakers,
      ...app.makers(),
      for (final v in _show.values) '${(v as Map)['maker'] ?? ''}',
    }..remove('');
    return s.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// A maker's models: the show's and the box's (read with [loadModels]), A-Z.
  List<LibModel> models(String maker) {
    final out = <String, LibModel>{
      for (final e in app.ofMaker(maker).entries)
        e.key: LibModel(e.key, '${e.value['model'] ?? e.key}', (e.value['modes'] as List?)?.length ?? 0),
      for (final m in _models[maker] ?? const <LibModel>[]) m.id: m,
    };
    for (final e in _show.entries) {
      final v = e.value as Map;
      if ('${v['maker'] ?? ''}' == maker) out[e.key] = LibModel(e.key, '${v['model'] ?? e.key}', (v['modes'] as List?)?.length ?? 0);
    }
    return out.values.toList()..sort((a, b) => a.model.toLowerCase().compareTo(b.model.toLowerCase()));
  }

  /// A type: the show's when it has it, else the one read from the box.
  Map<String, dynamic>? type(String id) {
    final s = _show[id];
    if (s is Map) return s.cast<String, dynamic>();
    return _types[id] ?? app.type(id);
  }

  Future<Map<String, dynamic>?> _ask(String what, Map<String, dynamic> m) async {
    _busy.add(what);
    notifyListeners();
    final r = await client.lib(m);
    _busy.remove(what);
    if (r == null) {
      error = 'no answer from the box';
    } else if (r['t'] == 'err') {
      error = r['code'] == 'missing' ? '' : 'the box: ${r['code']}';
      notifyListeners();
      return null;
    } else {
      error = '';
    }
    notifyListeners();
    return r;
  }

  /// Reads the box's makers (once, and again after the box changed them).
  Future<void> loadMakers() async {
    if (!client.hasLib || _boxMakers != null || _busy.contains('makers')) return;
    final r = await _ask('makers', {'do': 'makers'});
    if (r == null) return;
    _boxMakers = [for (final m in (r['makers'] as List?) ?? const []) '${(m as Map)['maker']}'];
    notifyListeners();
  }

  /// Reads a maker's models from the box (once).
  Future<void> loadModels(String maker) async {
    if (!client.hasLib || _models.containsKey(maker) || _busy.contains('models $maker')) return;
    final r = await _ask('models $maker', {'do': 'models', 'maker': maker});
    if (r == null && error.isNotEmpty) return; // no answer (a busy box): asked again the next time, not kept as empty
    _models[maker] = [
      for (final m in (r?['models'] as List?) ?? const [])
        LibModel('${(m as Map)['id']}', '${m['model'] ?? m['id']}', (m['modes'] as num?)?.toInt() ?? 0),
    ];
    notifyListeners();
  }

  /// Reads one type from the box (when the show doesn't have it).
  Future<Map<String, dynamic>?> loadType(String maker, String id) async {
    if (type(id) != null) return type(id);
    if (!client.hasLib || _busy.contains('get $id')) return null;
    final r = await _ask('get $id', {'do': 'get', 'maker': maker, 'ids': [id]});
    final t = (r?['types'] as Map?)?[id];
    if (t is! Map) return null;
    _types[id] = t.cast<String, dynamic>();
    _makerOf[id] = maker;
    notifyListeners();
    return _types[id];
  }

  /// The show gets the type [id] (from the box's library) before a fixture
  /// uses it: '' when it has it, else what went wrong.
  Future<String> intoShow(String maker, String id) async {
    if (_show[id] is Map) return '';
    final t = await loadType(maker, id);
    if (t == null) return error.isEmpty ? 'not in the library' : error;
    final r = await client.set('library/$id', t);
    return r.ok ? '' : r.code;
  }

  /// Removes [maker]'s type [id], or every type of [maker] (no [id]), from
  /// the app's library and the box's, by removals (app_library.dart), so no
  /// other app, old build or show brings them back. The show keeps its own
  /// types. '' when done, else what went wrong.
  Future<String> remove(String maker, [String? id]) async {
    if (id == null) await loadModels(maker);
    final ids = id != null ? [id] : [for (final m in models(maker)) m.id];
    final gone = <String, Map<String, dynamic>>{};
    for (final i in ids) {
      var t = app.type(i);
      if (t == null || '${t['maker']}' != maker) {
        t = (_makerOf[i] == maker ? _types[i] : null) ?? (client.hasLib ? await _get(maker, i) : null);
      }
      if (t != null && !libGone(t)) app.add(i, libRemoval(t));
      final g = app.removal(maker, i); // this one, or one here already that beats it
      if (g != null) gone[i] = g;
      _types.remove(i);
    }
    if (gone.isEmpty) return 'not in the library';
    if (!client.hasLib) return '';
    final list = gone.entries.toList();
    for (var i = 0; i < list.length; i += 200) {
      final part = list.sublist(i, i + 200 > list.length ? list.length : i + 200);
      final r = await client.lib({'do': 'add', 'types': Map.fromEntries(part)}, secs: 30);
      if (r == null) return 'no answer from the box';
      if (r['t'] != 'lib') return 'the box: ${r['code']}';
    }
    return '';
  }

  Future<Map<String, dynamic>?> _get(String maker, String id) async {
    final r = await client.lib({'do': 'get', 'maker': maker, 'ids': [id]});
    final t = (r?['types'] as Map?)?[id];
    return t is Map ? t.cast<String, dynamic>() : null;
  }

  /// A new type (IMPORT GDTF) into the app's library and the box's too, so
  /// every app on it has it.
  Future<void> addToBox(String id, Map<String, dynamic> t) async {
    app.add(id, t);
    if (!client.hasLib) return;
    await client.lib({'do': 'add', 'types': {id: t}});
  }

  void _onClient() {
    if (client.libRev == _rev) return;
    _rev = client.libRev;
    // what the change touched is read again when it is needed
    final changed = client.libChangedMakers;
    _boxMakers = null;
    for (final m in changed) {
      _models.remove(m);
    }
    _types.removeWhere((id, _) => changed.contains(_makerOf[id]));
    notifyListeners();
    loadMakers();
  }

  bool _disposed = false;

  // a read still under way when PERSONALITY closes ends quietly
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    client.removeListener(_onClient);
    app.removeListener(notifyListeners);
    super.dispose();
  }
}
