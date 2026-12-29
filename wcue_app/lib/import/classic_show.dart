// classic_show.dart -- a DLED Classic / LPU .show as a WCUE LED show (R33, R34c,
// R94): OPTIONS > SHOW FILES > IMPORT. The .show is read by the shared
// reader (packages/wcue_core, the same code Classic uses).
//
//  - Fixtures: slot = Classic index + 1, universe 1. Their type comes from
//    the profile the .show carries (one function code per channel): when
//    the box's library already has that maker / model with a matching mode
//    it is used, otherwise a minimal library entry is made from the codes
//    ("convert on import", R34c).
//  - Cues: each recorded fixture's 50-byte record becomes 16-bit values
//    (intensity, pan / tilt, R G B A W, wheels ...) and its three FX slots
//    become `fx` entries (fixtures with the same FX share one).
//  - Playbacks: label, go mode, repeat, background, exclusive, intensity,
//    speed; cue label, fade, delay, follow.

import 'package:wcue_core/fixture_codes.dart';
import 'package:wcue_core/show_file.dart';

/// Classic's attribute keys to GDTF attribute names.
const kClassicToGdtf = {
  'In': 'Dimmer', 'Pan': 'Pan', 'Tilt': 'Tilt', 'R': 'ColorAdd_R', 'G': 'ColorAdd_G', 'B': 'ColorAdd_B',
  'A': 'ColorAdd_RY', 'W': 'ColorAdd_W', 'Col': 'Color1', 'Go': 'Gobo1', 'Rota': 'Gobo1PosRotate', 'Sh': 'Shutter1',
  'Iris': 'Iris', 'Frost': 'Frost1', 'Focus': 'Focus1', 'Prism': 'Prism1', 'Zoom': 'Zoom', 'Custom': 'Control1',
  'Custom2': 'Control2',
  'UV': 'ColorAdd_UV',
};

/// Classic FX waveform numbers to WCUE LED's FX names, per kind.
const _fxNames = {
  'intensity': {1: 'sine', 2: 'ramp', 3: 'invramp', 4: 'square', 5: 'random'},
  'position': {4: 'square', 5: 'random', 6: 'circle', 7: 'eight', 8: 'pan', 9: 'tilt'},
  'colour': {5: 'random', 10: 'rainbow', 11: 'sines', 12: 'twinkle'},
};

class ClassicImport {
  /// The show for PUT /api/show (with the whole library: the box's + new).
  final Map<String, dynamic> show;

  /// What the user should know (types made from codes, values left out).
  final List<String> notes;
  const ClassicImport(this.show, this.notes);
}

String _clean(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');

/// The library id WCUE LED gives maker + model (as GdtfType.id).
String libraryId(String maker, String model) {
  final s = '${_clean(maker)}--${_clean(model)}';
  return s.length <= 64 ? s : s.substring(0, 64);
}

/// A function code's Classic attribute for the import. Code 13 (and its fine
/// 33) is custom 2 with record offset 48, as measured on the LPU
/// (lpd/DMX_ENGINE.md 2); the shared table names it UV for Classic's faders.
String? _classicAttr(int c) => c == 0x13 || c == 0x33 ? 'Custom2' : attrForCode(c);

/// A Classic profile (function codes) as GDTF attributes in channel order.
List<String> attrsFromCodes(List<int> codes) => [
      for (final c in codes)
        if (_classicAttr(c) case final a?) kClassicToGdtf[a] == null ? '' : '${kClassicToGdtf[a]}${isFineCode(c) ? '.fine' : ''}' else '',
    ];

ClassicImport convertClassicShow(Show s, {required String name, Map<String, dynamic> library = const {}}) {
  final lib = <String, dynamic>{
    for (final e in library.entries) e.key: Map<String, dynamic>.from(e.value as Map),
  };
  final notes = <String>[];
  final made = <String>{};
  final fixtures = <String, dynamic>{};
  final keysOf = <int, Set<String>>{}; // Classic index -> Classic attr keys it has
  for (final f in s.fixtures) {
    final codes = f.codes;
    if (codes.isEmpty) continue;
    final attrs = attrsFromCodes(codes);
    final id = libraryId(f.manufacturer, f.model);
    final type = (lib[id] ??= <String, dynamic>{'maker': f.manufacturer, 'model': f.model, 'source': 'classic', 'modes': []})
        as Map<String, dynamic>;
    final modes = [for (final m in (type['modes'] as List)) Map<String, dynamic>.from(m as Map)];
    // a mode with the same channels and attributes, else one made from the codes
    var mode = modes.where((m) => m['channels'] == codes.length && _sameAttrs(m['attrs'], attrs)).firstOrNull;
    if (mode == null) {
      var modeName = f.mode.isNotEmpty ? f.mode : '${codes.length} ch';
      while (modes.any((m) => m['name'] == modeName)) {
        modeName = '$modeName (classic)';
      }
      final count = <String, int>{};
      for (final a in attrs) {
        // cells: repeated colour emitters (pixels); a code used twice (custom 2) is no cell
        if (a.startsWith('ColorAdd_') && !a.endsWith('.fine')) count[a] = (count[a] ?? 0) + 1;
      }
      mode = {
        'name': modeName,
        'channels': codes.length,
        'attrs': attrs,
        'cells': count.values.fold<int>(1, (a, b) => b > a ? b : a),
      };
      modes.add(mode);
      type['modes'] = modes;
      made.add('${f.manufacturer} ${f.model} ($modeName)');
    }
    fixtures['${f.index + 1}'] = {
      if (f.name.isNotEmpty) 'label': f.name,
      'type': id,
      'mode': mode['name'],
      'univ': 1,
      'addr': f.address < 1 ? 1 : f.address,
      if (f.invertPan) 'invPan': true,
      if (f.invertTilt) 'invTilt': true,
      if (f.swapPanTilt) 'swapPT': true,
      'virtDim': f.virtualDimmer, // as the LPU: without it the fader leaves a fixture without a dimmer alone
    };
    keysOf[f.index] = {for (final c in codes) ?_classicAttr(c)};
  }
  if (made.isNotEmpty) notes.add('${made.length} fixture type${made.length == 1 ? '' : 's'} made from the .show (no wheel names): ${made.join(', ')}');

  final playbacks = <String, dynamic>{};
  var uvLeft = false;
  for (final p in s.playbacks) {
    final cues = <Map<String, dynamic>>[];
    for (var i = 0; i < p.cues.length; i++) {
      final q = p.cues[i];
      final values = <String, dynamic>{};
      final fx = <String, Map<String, dynamic>>{}; // same FX -> one entry
      final recorded = <int>[];
      for (final f in s.fixtures) {
        final keys = keysOf[f.index];
        if (keys == null) continue;
        final r = q.record(f.index);
        if (r.empty) continue;
        recorded.add(f.index + 1);
        final v = <String, int>{};
        for (final k in keys) {
          if (k == 'UV') {
            uvLeft = true; // the LPU has no record slot for UV
            continue;
          }
          if (!kAttrRecordOffset.containsKey(k)) continue;
          // as the LPU: only the attributes in a cue take part, and 0 in the record
          // is "not in this cue" (the other playbacks keep theirs; pan / tilt
          // 0 is not the centre then); intensity always (its fades)
          if (k != 'In' && r.u16(kAttrRecordOffset[k]!) == 0) continue;
          v[kClassicToGdtf[k]!] = recordDmx(r.raw, 0, k);
        }
        if (!keys.contains('In') && f.virtualDimmer) v['Dimmer'] = r.intensity;
        values['${f.index + 1}'] = v;
        for (final (kind, slot) in [('intensity', r.fxIntensity), ('position', r.fxPosition), ('colour', r.fxColour)]) {
          final fxName = _fxNames[kind]![slot.wave];
          if (fxName == null) continue;
          final speed = (fxSpeedPercent(slot.speed).abs() / 100 * 65535).round().clamp(0, 65535);
          // the LPU keeps each fixture's own place in the cycle (phase 0-255 =
          // one cycle): one FX for the fixtures that share the rest, their
          // phases as offsets (WCUE LED's own phase spreads over the selection)
          final key = '$kind/$fxName/${slot.size}/${slot.speed}';
          final e = fx[key] ??= {
            'kind': kind,
            'fx': fxName,
            'size': slot.size * 257,
            'speed': speed,
            'phase': 0,
            // the LPU's own bytes: the box runs the FX with the LPU's maths
            'lpu': {'wave': slot.wave, 'size': slot.size, 'speed': slot.speed},
            'fixtures': <int>[],
            'offsets': <String, int>{},
          };
          (e['fixtures'] as List<int>).add(f.index + 1);
          (e['offsets'] as Map<String, int>)['${f.index + 1}'] = slot.phase * 256;
        }
      }
      cues.add({
        'n': i + 1,
        if (q.label.isNotEmpty) 'label': q.label,
        if (q.fadeMs > 0) 'fade': q.fadeMs,
        // the LPU's delay is a wait after the fade before a follow cue (not
        // before the fade, as WCUE LED's delay); without follow it does nothing
        'cond': !q.follow ? 'halt' : (q.delayMs > 0 ? 'wait' : 'follow'),
        if (q.follow && q.delayMs > 0) 'wait': q.delayMs,
        'values': values,
        'fx': [
          for (final e in fx.values)
            if ((e['offsets'] as Map).values.every((v) => v == 0)) ({...e}..remove('offsets')) else e
        ],
        'fixtures': recorded,
      });
    }
    playbacks['${p.index + 1}'] = {
      if (p.label.isNotEmpty) 'label': p.label,
      'go': p.goMode.toLowerCase(),
      'merge': 'htp', // every attribute HTP against the other playbacks, as the LPU
      'repeat': p.repeat.toLowerCase(),
      'background': p.background,
      'exclusive': p.exclusive,
      'intensity': (p.intensity.clamp(0.0, 1.0) * 65535).round(),
      'speed': (p.speed.clamp(-1.0, 1.0) * 32767).round(),
      'cues': cues,
    };
  }
  if (uvLeft) notes.add('UV: the LPU keeps no UV values in its cues; set UV again in EDIT');
  return ClassicImport({
    'name': name,
    'library': lib,
    'fixtures': fixtures,
    'playbacks': playbacks,
  }, notes);
}

bool _sameAttrs(dynamic a, List<String> b) {
  if (a is! List || a.length != b.length) return false;
  for (var i = 0; i < b.length; i++) {
    if ('${a[i]}' != b[i]) return false;
  }
  return true;
}
