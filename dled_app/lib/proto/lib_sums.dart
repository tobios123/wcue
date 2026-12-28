// The fixture library's sums, as the box works them out (fixlib.h): a
// type's hash, a maker's digest, how good a type's source is. No Flutter
// here: the PC tools use it too.

import 'dart:convert';

// FNV-1a, 32 bits. Exact on the web too, where ints are doubles: the
// multiply by 0x01000193 split so no step goes past 2^53.
int _fnv(List<int> bytes, [int h = 0x811c9dc5]) {
  for (final b in bytes) {
    h = (h ^ b) % 0x100000000;
    h = (h * 0x193 + (h % 0x100) * 0x1000000) % 0x100000000;
  }
  return h;
}

String _hex8(int v) => v.toRadixString(16).padLeft(8, '0');

/// A type's hash: FNV-1a over its JSON (as the box writes it).
String libHash(Map<String, dynamic> t) => _hex8(_fnv(utf8.encode(jsonEncode(t))));

/// A maker's digest from its types' hashes (id -> hash): FNV-1a over
/// `id TAB hash LF` per type, ids sorted.
String libDigest(Map<String, String> hashes) {
  final ids = hashes.keys.toList()..sort();
  var h = 0x811c9dc5;
  for (final id in ids) {
    h = _fnv(utf8.encode('$id\t${hashes[id]}\n'), h);
  }
  return _hex8(h);
}

/// How good a type's source is: 3 a maker's GDTF, 2 the open library
/// (QLC+ / OFL), 1 converted, 0 a Classic import.
int libRank(Map t) => switch ('${t['source'] ?? ''}') { 'classic' => 0, 'converted' => 1, 'qlcplus' || 'ofl' => 2, _ => 3 };

/// A type's version (`ver`, e.g. 20261201; none: 0).
int libVer(Map t) => (t['ver'] as num?)?.toInt() ?? 0;

/// Whether [t] is a removal (`"gone": true`, DLED2_PROTOCOL.md 5): a type
/// leaves a library by one under its maker and id.
bool libGone(Map t) => t['gone'] == true;

/// Whether [t] replaces [old]: a better source, or the same source rank
/// and a newer version (a better made open library); of the same rank and
/// version a type beats a removal. As the box (FixLib::better).
bool libBetter(Map t, Map old) {
  final r = libRank(t), o = libRank(old);
  final v = libVer(t), ov = libVer(old);
  return r > o || (r == o && (v > ov || (v == ov && libGone(old) && !libGone(t))));
}

/// The removal of [t]: its maker, model and source (so the same rank) and
/// its version + 1, so it beats [t] and every older copy, and a newer
/// version or a better source brings the type back. The same type, the
/// same removal (keys in this order: the hash is over the JSON).
Map<String, dynamic> libRemoval(Map t) => {
      'maker': '${t['maker'] ?? ''}',
      if (t['model'] is String) 'model': t['model'],
      if (t['source'] is String) 'source': t['source'],
      'ver': libVer(t) + 1,
      'gone': true,
    };
