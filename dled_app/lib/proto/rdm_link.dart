// Which type in the fixture library an RDM fixture is, and which mode of it
// each of its RDM modes is (PATCH > RDM, DLED2_PROTOCOL.md 5).
//
// A fixture tells the maker's ESTA id (in its uid), its model id and names.
// The makers rarely publish the model ids, so the link is worked out from
// the names the first time; what the user patched is kept on the box by
// maker id + model id (`box` `rdmLinks`) and wins from then on. Only an
// exact name counts: "Yara XS" is not a Yara. No match: the user picks.

/// What the user chose for a model before: {"maker","type","modes":{"4":"11 ch"}}.
class RdmLink {
  final String maker, type;
  final Map<int, String> modes; // RDM mode (1-based) -> the type's mode name
  const RdmLink(this.maker, this.type, this.modes);

  static RdmLink? of(Object? v) {
    if (v is! Map || '${v['type'] ?? ''}'.isEmpty) return null;
    return RdmLink('${v['maker'] ?? ''}', '${v['type']}', {
      for (final e in ((v['modes'] as Map?) ?? const {}).entries)
        if (int.tryParse('${e.key}') != null) int.parse('${e.key}'): '${e.value}',
    });
  }

  /// This link after the user patched [type] in [mode] for RDM mode [rdmMode]
  /// (another type: the old type's modes go).
  static Map<String, dynamic> learned(RdmLink? old, String maker, String type, int rdmMode, String mode) => {
        'maker': maker,
        'type': type,
        'modes': {
          if (old != null && old.type == type)
            for (final e in old.modes.entries) '${e.key}': e.value,
          if (rdmMode > 0) '$rdmMode': mode,
        },
      };
}

/// The key a model is kept under: "02e2:0005"; null from a box that doesn't
/// tell the model id yet.
String? rdmKey(String uid, int? modelId) =>
    modelId == null || uid.length < 5 ? null : '${uid.substring(0, 4)}:${modelId.toRadixString(16).padLeft(4, '0')}';

/// ESTA ids whose fixtures the library has under another name than the maker
/// tells, or under several (ESTA's list; the CLF manuals show 02E2 too).
const _makersById = {
  '02e2': ['CLF'], // CLF Lighting BV
  '4d50': ['Martin'], // Martin Professional A/S
  '29b4': ['Showtec', 'Infinity'], // Highlite International B.V.
};

const _makerNoise = {
  'lighting', 'light', 'lights', 'professional', 'international', 'bv', 'gmbh', 'ltd', 'limited', 'inc', 'co', 'corp', //
  'aps', 'as', 'srl', 'spa', 'llc', 'kg', 'sa',
};

String _compact(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// A maker's name without its company words ("CLF Lighting B.V." -> "clf").
String _makerName(String s) {
  final words = s.toLowerCase().replaceAll('.', '').replaceAll('/', '').split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty);
  final kept = words.where((w) => !_makerNoise.contains(w)).join();
  return kept.isNotEmpty ? kept : words.join();
}

/// The library's makers this fixture may be under: by its ESTA id, else by name.
List<String> rdmMakers(String uid, String reported, Iterable<String> library) {
  final byId = _makersById[uid.length < 4 ? '' : uid.substring(0, 4)] ?? const [];
  final name = _makerName(reported);
  return [
    for (final m in library)
      if (byId.contains(m) || (name.isNotEmpty && _makerName(m) == name)) m
  ];
}

/// Whether the library's [model] is the [reported] one: the same letters and
/// digits, the maker's name in front or not.
bool rdmSameModel(String reported, String reportedMaker, String maker, String model) {
  final want = _compact(model);
  if (want.isEmpty) return false;
  final r = _compact(reported);
  return r == want || {_makerName(maker), _makerName(reportedMaker), _compact(maker)}.any((p) => p.isNotEmpty && r == '$p$want');
}

/// What a mode's name says beyond its channel count: "11 ch" -> "",
/// "3 ch HSI" -> "hsi", "16CH PLUS" -> "plus".
String _modeWord(String name, int channels) {
  final s = name
      .toLowerCase()
      .replaceAll(RegExp('(?<![0-9])0*$channels(?![0-9])'), ' ')
      .replaceAll(RegExp(r'\b(channels|channel|chan|ch|dmx|mode|modes|standard|default)\b'), ' ');
  return s.replaceAll(RegExp(r'[^a-z0-9+]'), '');
}

/// The one of [modes] (channel count, name) that is the mode [name] with
/// [channels], given [others]: how many modes on the asking side have that
/// count. One on both sides: that one. More: only where the names agree.
/// -1: none or not sure.
int _sameMode(List<(int, String)> modes, int channels, String name, int others) {
  final at = [for (var i = 0; i < modes.length; i++) if (modes[i].$1 == channels) i];
  if (at.length == 1 && others <= 1) return at.first;
  final word = _modeWord(name, channels);
  final same = [for (final i in at) if (_modeWord(modes[i].$2, channels) == word) i];
  return same.length == 1 ? same.first : -1;
}

int _count(List<(int, String)> modes, int channels) => modes.where((m) => m.$1 == channels).length;

List<(int, String)> typeModes(Map<String, dynamic>? type) => [
      for (final m in (type?['modes'] as List?) ?? const [])
        if (m is Map) ((m['channels'] as num?)?.toInt() ?? 0, '${m['name'] ?? ''}')
    ];

/// The library mode (channels, name) of [type] for the fixture's RDM mode
/// [rdmMode] (1-based): the one chosen before, else worked out; null: the
/// user has to say.
(int, String)? libraryMode(Map<String, dynamic>? type, List<(int, String)> rdmModes, int rdmMode, int footprint, RdmLink? link) {
  final modes = typeModes(type);
  final kept = link?.modes[rdmMode];
  for (final m in modes) {
    if (m.$2 == kept && m.$1 == footprint) return m;
  }
  final name = rdmMode >= 1 && rdmMode <= rdmModes.length ? rdmModes[rdmMode - 1].$2 : '';
  final i = _sameMode(modes, footprint, name, _count(rdmModes, footprint));
  return i < 0 ? null : modes[i];
}

/// The RDM mode (1-based) for the library mode [name] with [channels] of a
/// type with [modes]; null: the fixture has none with that count. Not sure
/// which of several: [now] when it has the count, else the first.
int? rdmModeFor(List<(int, String)> modes, int channels, String name, List<(int, String)> rdmModes, int now, RdmLink? link) {
  bool fits(int m) => m >= 1 && m <= rdmModes.length && rdmModes[m - 1].$1 == channels;
  for (final e in link?.modes.entries ?? const <MapEntry<int, String>>[]) {
    if (e.value == name && fits(e.key)) return e.key;
  }
  final i = _sameMode(rdmModes, channels, name, _count(modes, channels));
  if (i >= 0) return i + 1;
  if (fits(now)) return now;
  final first = rdmModes.indexWhere((m) => m.$1 == channels);
  return first < 0 ? null : first + 1;
}
