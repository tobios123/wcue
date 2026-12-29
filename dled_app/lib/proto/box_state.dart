// box_state.dart -- the app's copy of the box's state (DLED2_PROTOCOL.md 4):
// one JSON tree, addressed by paths like "fixtures/12" or
// "playbacks/1/cues/2" (lists take 1-based indexes, as on the box).

class BoxState {
  Map<String, dynamic> root = {};
  int rev = 0;

  /// The value at [path], or null.
  dynamic get(String path) {
    dynamic v = root;
    for (final k in _split(path)) {
      if (v is Map) {
        v = v[k];
      } else if (v is List) {
        final i = int.tryParse(k);
        v = (i != null && i >= 1 && i <= v.length) ? v[i - 1] : null;
      } else {
        return null;
      }
      if (v == null) return null;
    }
    return v;
  }

  /// A push from the box: [v] is the whole new value at [path] (null:
  /// removed). Missing objects on the way are created.
  void apply(String path, dynamic v) {
    final keys = _split(path);
    if (keys.isEmpty) {
      if (v is Map<String, dynamic>) root = v;
      return;
    }
    dynamic parent = root;
    for (var n = 0; n < keys.length - 1; n++) {
      final k = keys[n];
      dynamic next;
      if (parent is Map) {
        next = parent[k];
        if (next == null) {
          next = <String, dynamic>{};
          parent[k] = next;
        }
      } else if (parent is List) {
        final i = int.tryParse(k);
        if (i == null || i < 1 || i > parent.length) return;
        next = parent[i - 1];
      } else {
        return;
      }
      parent = next;
    }
    final last = keys.last;
    if (parent is Map) {
      if (v == null) {
        parent.remove(last);
      } else {
        parent[last] = v;
      }
    } else if (parent is List) {
      final i = int.tryParse(last);
      if (i == null || i < 1) return;
      if (v == null) {
        if (i <= parent.length) parent.removeAt(i - 1);
      } else if (i <= parent.length) {
        parent[i - 1] = v;
      } else if (i == parent.length + 1) {
        parent.add(v);
      }
    }
  }

  // --- typed helpers for the pages ---------------------------------------------

  Map<String, dynamic> obj(String path) {
    final v = get(path);
    return v is Map<String, dynamic> ? v : const {};
  }

  List<dynamic> list(String path) {
    final v = get(path);
    return v is List ? v : const [];
  }

  bool get locked => get('live/locked') == true;
  bool get blackout => get('live/blackout') == true;

  /// The master, the level of all output, 0..1; null: the box's firmware has none.
  double? get master => switch (get('live/master')) {
        final num v => (v / 65535).clamp(0.0, 1.0),
        _ => null,
      };

  static List<String> _split(String path) => path.split('/').where((s) => s.isNotEmpty).toList();
}
