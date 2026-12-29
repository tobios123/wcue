// gdtf.dart -- reads a .gdtf file (a zip with description.xml, GDTF 1.x)
// into the summary WCUE LED needs (WCUE_REQUIREMENTS.md R34, R34f): maker,
// model, and per mode its channel count and which attribute sits on each
// channel (GDTF attribute names: Dimmer, Pan, ColorAdd_R ...), the named
// slots of wheels, gobos, prisms and shutters (with their DMX value and, for
// colour wheels, their colour), and the channels' default values. 3D models
// stay in the file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

class GdtfMode {
  final String name;

  /// DMX footprint.
  final int channels;

  /// One entry per DMX channel, in order: the attribute, the attribute + '.fine' for
  /// the low byte of a 16-bit attribute (written attr.fine), '' for a channel with no function.
  final List<String> attrs;

  /// How often the most repeated attribute occurs (8 for a bar of 8 RGB cells).
  final int cells;

  /// Named slots per attribute (Color1, Gobo1, Prism1, Shutter1 ...): the
  /// BEAM page's buttons and the colour wheel match (R22d, R22f).
  final Map<String, List<GdtfSet>> sets;

  /// Default levels (0-65535) of the attributes that don't start at 0.
  final Map<String, int> defaults;

  const GdtfMode(this.name, this.channels, this.attrs, this.cells, {this.sets = const {}, this.defaults = const {}});

  Map<String, dynamic> toJson() => {
        'name': name,
        'channels': channels,
        'attrs': attrs,
        'cells': cells,
        if (sets.isNotEmpty) 'sets': {for (final e in sets.entries) e.key: [for (final s in e.value) s.toJson()]},
        if (defaults.isNotEmpty) 'defaults': defaults,
      };
}

/// One named slot of a channel: its level (0-65535) and, on a colour wheel,
/// its colour as 'rrggbb'.
class GdtfSet {
  final String name;
  final int v;
  final String? rgb;
  const GdtfSet(this.name, this.v, [this.rgb]);
  Map<String, dynamic> toJson() => {'name': name, 'v': v, if (rgb != null) 'rgb': rgb};
}

/// GDTF's DMX value "n/b" (b bytes) as 16 bits.
int _dmx16(String? s) {
  if (s == null || s.isEmpty) return 0;
  final p = s.split('/');
  final n = int.tryParse(p[0]) ?? 0;
  final b = p.length > 1 ? int.tryParse(p[1]) ?? 1 : 1;
  if (b <= 1) return (n << 8).clamp(0, 65535);
  if (b == 2) return n.clamp(0, 65535);
  return (n >> (8 * (b - 2))).clamp(0, 65535);
}

/// CIE "x,y,Y" (GDTF ColorCIE) to 'rrggbb' (sRGB, brightest channel full).
String? _cieToHex(String? cie) {
  if (cie == null) return null;
  final p = cie.split(',').map((s) => double.tryParse(s.trim()) ?? 0).toList();
  if (p.length < 2 || p[1] <= 0) return null;
  final x = p[0], y = p[1];
  final bigX = x / y, bigZ = (1 - x - y) / y;
  var r = 3.2406 * bigX - 1.5372 - 0.4986 * bigZ;
  var g = -0.9689 * bigX + 1.8758 + 0.0415 * bigZ;
  var b = 0.0557 * bigX - 0.2040 + 1.0570 * bigZ;
  r = math.max(r, 0);
  g = math.max(g, 0);
  b = math.max(b, 0);
  final m = [r, g, b].reduce(math.max);
  if (m <= 0) return '000000';
  String c(double v) {
    v /= m;
    v = v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
    return (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  }

  return '${c(r)}${c(g)}${c(b)}';
}

/// The attributes whose named slots WCUE LED keeps.
final _slotAttr = RegExp(r'^(Color\d|Gobo\d|Prism\d|Shutter\d|Frost\d|Effects\d)$');

/// A mode with its named slots: its own `sets`, or for an open-library type
/// (WCUE_PROTOCOL.md 4) the slots read from the type's `ranges` as the box's
/// engine reads them: each named range of a slot attribute (not "none"; on a
/// colour or gobo wheel only kind slot / open / none given), the first of a
/// name, at its lowest value; colour wheels with their `rgb`.
Map<String, dynamic> withSlots(Map type, Map<String, dynamic> mode) {
  if (mode['sets'] != null || type['ranges'] is! List || mode['ranges'] is! List) return mode;
  final table = type['ranges'] as List, refs = mode['ranges'] as List, attrs = (mode['attrs'] as List?) ?? const [];
  final sets = <String, List<Map<String, dynamic>>>{};
  for (var i = 0; i < attrs.length && i < refs.length; i++) {
    final a = '${attrs[i]}', ref = refs[i];
    if (!_slotAttr.hasMatch(a) || sets.containsKey(a) || ref is! int || ref < 0 || ref >= table.length) continue;
    final list = <Map<String, dynamic>>[];
    for (final r in (table[ref] as List).cast<List>()) {
      final name = r.length > 2 ? '${r[2]}' : '';
      final x = r.length > 3 && r[3] is Map ? r[3] as Map : const {};
      final k = '${x['k'] ?? ''}';
      final wheel = a.startsWith('Color') || a.startsWith('Gobo');
      // a colour / gobo wheel keeps its slots only, not its rotation, shake or random ranges
      if (name.isEmpty || k == 'none' || (wheel && k.isNotEmpty && k != 'slot' && k != 'open')) continue;
      if (list.any((s) => s['name'] == name)) continue;
      list.add({
        'name': name,
        'v': ((r[0] as num).toInt() << 8),
        if (a.startsWith('Color') && x['rgb'] is String && (x['rgb'] as String).length == 6) 'rgb': x['rgb'],
        if (a.startsWith('Gobo') && x['gobo'] is String) 'gobo': x['gobo'],
      });
    }
    if (list.isNotEmpty) sets[a] = list;
  }
  return sets.isEmpty ? mode : {...mode, 'sets': sets};
}

class GdtfType {
  final String maker, model, typeId;
  final List<GdtfMode> modes;
  const GdtfType(this.maker, this.model, this.typeId, this.modes);

  /// The library id on the box: short, stable, readable.
  String get id {
    String clean(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
    final s = '${clean(maker)}--${clean(model)}';
    return s.length <= 64 ? s : s.substring(0, 64);
  }

  /// What `set library/<id>` sends to the box (WCUE_PROTOCOL.md 4).
  Map<String, dynamic> toJson() => {
        'maker': maker,
        'model': model,
        'gdtfId': typeId,
        'modes': [for (final m in modes) m.toJson()],
      };
}

/// Reads a .gdtf file. Throws [FormatException] when it isn't one.
GdtfType readGdtf(Uint8List bytes) {
  final Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw const FormatException('not a zip file');
  }
  final entry = zip.findFile('description.xml');
  if (entry == null) throw const FormatException('no description.xml in the file');
  return readDescription(String.fromCharCodes(entry.content as List<int>));
}

/// Reads GDTF's description.xml.
GdtfType readDescription(String xml) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xml);
  } catch (_) {
    throw const FormatException('description.xml is not XML');
  }
  final ft = doc.findAllElements('FixtureType').firstOrNull;
  if (ft == null) throw const FormatException('no FixtureType');
  // wheel slots' colours, by wheel name
  final wheels = <String, List<String?>>{
    for (final w in ft.findAllElements('Wheel'))
      w.getAttribute('Name') ?? '': [for (final s in w.findElements('Slot')) _cieToHex(s.getAttribute('Color'))],
  };
  final modes = <GdtfMode>[];
  for (final m in ft.findAllElements('DMXMode')) {
    final byOffset = <int, String>{};
    final count = <String, int>{};
    final sets = <String, List<GdtfSet>>{};
    final defaults = <String, int>{};
    for (final ch in m.findAllElements('DMXChannel')) {
      final offset = ch.getAttribute('Offset') ?? '';
      if (offset.isEmpty || offset == 'None') continue; // virtual channel
      final logical = ch.findElements('LogicalChannel').firstOrNull;
      final attr = logical?.getAttribute('Attribute') ?? '';
      final offs = offset.split(',').map((s) => int.tryParse(s.trim()) ?? 0).where((o) => o > 0).toList();
      if (offs.isEmpty) continue;
      final name = attr == 'NoFeature' ? '' : attr;
      byOffset[offs.first] = name;
      for (var i = 1; i < offs.length; i++) {
        byOffset[offs[i]] = name.isEmpty ? '' : '$name.fine';
      }
      if (name.isEmpty) continue;
      count[name] = (count[name] ?? 0) + 1;
      if (count[name]! > 1) continue; // cells: the first one speaks for all
      final functions = logical?.findElements('ChannelFunction').toList() ?? const [];
      final def = _dmx16(ch.getAttribute('Default') ?? functions.firstOrNull?.getAttribute('Default'));
      if (def != 0 && name != 'Pan' && name != 'Tilt') defaults[name] = def;
      if (_slotAttr.hasMatch(name)) {
        final list = <GdtfSet>[];
        for (final f in functions) {
          final wheel = wheels[f.getAttribute('Wheel') ?? ''];
          for (final cs in f.findElements('ChannelSet')) {
            final label = (cs.getAttribute('Name') ?? '').trim();
            if (label.isEmpty || list.any((s) => s.name == label)) continue;
            final slot = int.tryParse(cs.getAttribute('WheelSlotIndex') ?? '') ?? 0;
            final rgb =
                wheel != null && slot >= 1 && slot <= wheel.length && name.startsWith('Color') ? wheel[slot - 1] : null;
            list.add(GdtfSet(label, _dmx16(cs.getAttribute('DMXFrom') ?? f.getAttribute('DMXFrom')), rgb));
          }
        }
        if (list.isNotEmpty) sets[name] = list;
      }
    }
    final channels = byOffset.keys.fold<int>(0, (a, b) => b > a ? b : a);
    if (channels == 0) continue;
    final attrs = [for (var i = 1; i <= channels; i++) byOffset[i] ?? ''];
    final cells = count.values.fold<int>(1, (a, b) => b > a ? b : a);
    modes.add(GdtfMode(m.getAttribute('Name') ?? 'Mode ${modes.length + 1}', channels, attrs, cells,
        sets: sets, defaults: defaults));
  }
  if (modes.isEmpty) throw const FormatException('no DMX modes');
  // trimmed: a maker "GTD " is another maker than "GTD" on a box (fixlib.h)
  return GdtfType((ft.getAttribute('Manufacturer') ?? '').trim(), (ft.getAttribute('Name') ?? '').trim(),
      ft.getAttribute('FixtureTypeID') ?? '', modes);
}

/// The fader label of a GDTF attribute, as Classic's EDIT shows them.
String attrLabel(String attr) => switch (attr) {
      'Dimmer' => 'In',
      'Pan' => 'Pan',
      'Tilt' => 'Tilt',
      'ColorAdd_R' => 'R',
      'ColorAdd_G' => 'G',
      'ColorAdd_B' => 'B',
      'ColorAdd_W' => 'W',
      'ColorAdd_WW' => 'WW',
      'ColorAdd_CW' => 'CW',
      'ColorAdd_RY' => 'A',
      'ColorAdd_GY' => 'Lime',
      'ColorAdd_C' || 'ColorSub_C' => 'C',
      'ColorAdd_M' || 'ColorSub_M' => 'M',
      'ColorAdd_Y' || 'ColorSub_Y' => 'Y',
      'ColorAdd_UV' => 'UV',
      'PositionMSpeed' => 'Speed',
      'PositionMTime' => 'Time',
      'Color1' => 'Col',
      'Gobo1' => 'Go',
      'Gobo1PosRotate' || 'Gobo1Pos' => 'Rota',
      'Shutter1' => 'Sh',
      'Iris' => 'Iris',
      'Frost1' => 'Frost',
      'Focus1' => 'Focus',
      'Prism1' => 'Prism',
      'Zoom' => 'Zoom',
      _ => attr.length > 6 ? attr.substring(0, 6) : attr,
    };

/// The order EDIT shows the faders in (Classic's order, colours first).
const kAttrOrder = [
  'Dimmer', 'Shutter1', 'ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B', 'ColorAdd_W', 'ColorAdd_WW', 'ColorAdd_CW',
  'ColorAdd_RY', 'ColorAdd_GY', 'ColorAdd_C', 'ColorAdd_M', 'ColorAdd_Y', 'ColorSub_C', 'ColorSub_M', 'ColorSub_Y',
  'ColorAdd_UV', 'Pan', 'Tilt', 'Color1', 'Gobo1', 'Gobo1PosRotate', 'Prism1', 'Iris', 'Focus1', 'Zoom', 'Frost1',
];
