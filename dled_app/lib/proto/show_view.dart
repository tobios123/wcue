// show_view.dart -- what the pages read from the box's state: fixtures as
// grid tiles (per page of 64), their fixture type and mode from the library,
// the attributes of a selection. Slots on the box count from 1; the grid's
// tiles count 0-63 within the page.

import 'package:dled_ui/fixture_grid.dart';

import '../gdtf/gdtf.dart';
import 'box_state.dart';

/// One patched slot, as the shared fixture grid shows it.
class BoxFixture implements GridFixture {
  @override
  final int slot; // 0-63 on the shown page
  final int boxSlot; // 1-based on the box
  final Map<String, dynamic> raw;
  final Map<String, dynamic> type;
  BoxFixture(this.slot, this.boxSlot, this.raw, this.type);

  /// A matrix tile (PATCH AS, DLED2_UX_FLOW.md 2.3): no DMX address.
  int? get matrix => (raw['matrix'] as num?)?.toInt();

  @override
  bool get isPatched => (raw['type'] ?? '').toString().isNotEmpty;
  @override
  String get label => '${raw['label'] ?? ''}';
  @override
  String get manufacturer => matrix != null ? 'MATRIX' : '${type['maker'] ?? ''}';
  @override
  String get model => matrix != null
      ? 'M${raw['matrix']}${raw['seg'] != null ? ' seg ${raw['seg']}' : ''}'
      : '${type['model'] ?? ''}';
  @override
  String get mode => '${raw['mode'] ?? ''}';
  @override
  int get address => (raw['addr'] as num?)?.toInt() ?? 1;
  int get universe => (raw['univ'] as num?)?.toInt() ?? 1;

  /// The patch as a tile shows it: universe-address, `2-30` (a matrix tile has none).
  String get patchText => matrix != null ? '' : '$universe-$address';
  @override
  bool get invertPan => raw['invPan'] == true;
  @override
  bool get invertTilt => raw['invTilt'] == true;
  @override
  bool get swapPanTilt => raw['swapPT'] == true;
  @override
  bool get virtualDimmer => raw['virtDim'] == true;

  Map<String, dynamic> get modeInfo {
    for (final m in (type['modes'] as List?) ?? const []) {
      if (m is Map && m['name'] == mode) return withSlots(type, m.cast<String, dynamic>());
    }
    return const {};
  }

  int get channels => (modeInfo['channels'] as num?)?.toInt() ?? 1;

  /// The attributes of its mode, coarse ones only, in channel order.
  List<String> get attrs => [
        for (final a in (modeInfo['attrs'] as List?) ?? const [])
          if ('$a'.isNotEmpty && !'$a'.endsWith('.fine')) '$a'
      ];
}

extension ShowView on BoxState {
  /// The fixtures on page [page] (0-based) of the 64-slot grid.
  List<BoxFixture> fixturesOnPage(int page) {
    final out = <BoxFixture>[];
    final lib = obj('library');
    obj('fixtures').forEach((k, v) {
      final n = int.tryParse(k);
      if (n == null || v is! Map) return;
      if ((n - 1) ~/ 64 != page) return;
      final raw = v.cast<String, dynamic>();
      final type = (lib['${raw['type'] ?? ''}'] as Map?)?.cast<String, dynamic>() ?? const {};
      out.add(BoxFixture((n - 1) % 64, n, raw, type));
    });
    return out;
  }

  BoxFixture? fixture(int boxSlot) {
    for (final f in fixturesOnPage((boxSlot - 1) ~/ 64)) {
      if (f.boxSlot == boxSlot) return f;
    }
    return null;
  }

  /// The highest page with something patched, at least 1 page.
  int get fixturePages {
    var last = 0;
    for (final k in obj('fixtures').keys) {
      final n = int.tryParse(k) ?? 0;
      if (n > last) last = n;
    }
    return ((last + 63) ~/ 64).clamp(1, 99);
  }

  /// The clashing slots (1-based), from the box.
  Set<int> get clashes => {for (final v in list('live/clashes')) (v as num).toInt()};

  List<int> get selection => [for (final v in list('programmer/selection/fixtures')) (v as num).toInt()];

  /// The attributes the selected fixtures have, in EDIT's order.
  List<String> attrsOf(Iterable<int> boxSlots) {
    final have = <String>{};
    for (final s in boxSlots) {
      have.addAll(fixture(s)?.attrs ?? const []);
    }
    return [
      for (final a in kAttrOrder)
        if (have.contains(a)) a,
      for (final a in have)
        if (!kAttrOrder.contains(a)) a,
    ];
  }

  /// The first free address on [universe] for [count] channels from [from].
  int freeAddress(int universe, int count, {int from = 1, Set<int> ignore = const {}}) =>
      findFree(universe, count, from: from, ignore: ignore) ?? (from < 1 ? 1 : from);

  /// The same, null when there is no room left.
  int? findFree(int universe, int count, {int from = 1, Set<int> ignore = const {}}) {
    final used = <(int, int)>[];
    obj('fixtures').forEach((k, v) {
      final n = int.tryParse(k) ?? 0;
      if (ignore.contains(n) || v is! Map || '${v['type'] ?? ''}'.isEmpty || v['matrix'] != null) return;
      if (((v['univ'] as num?)?.toInt() ?? 1) != universe) return;
      final f = fixture(n);
      final a = (v['addr'] as num?)?.toInt() ?? 1;
      used.add((a, a + (f?.channels ?? 1) - 1));
    });
    for (var s = from < 1 ? 1 : from; s + count - 1 <= 512; s++) {
      if (!used.any((u) => s <= u.$2 && u.$1 <= s + count - 1)) return s;
    }
    return null;
  }
}
