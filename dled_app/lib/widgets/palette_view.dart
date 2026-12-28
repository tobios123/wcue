// palette_view.dart -- the palettes as the pages draw them: WLED's 73 by id
// (data/palettes.dart), the slot palettes 0-5 from C1 / C2 / C3, and the
// show's own palettes (palettes/<id>, 201 and up).

import 'package:flutter/material.dart';

import '../data/palettes.dart';
import '../proto/box_state.dart';

/// WLED's default colour slots (C1 orange, C2 / C3 black).
const _slotDefaults = [Color(0xFFFFAA00), Color(0xFF000000), Color(0xFF000000)];

/// Whether slot C1 / C2 / C3 (0-2) was emptied (it holds no colour).
bool slotEmpty(BoxState st, int i) => st.get('programmer/colours/C${i + 1}/empty') == true;

/// The colour of slot C1 / C2 / C3 (0-2) in the programmer (emptied: black).
Color slotColour(BoxState st, int i) {
  if (slotEmpty(st, i)) return const Color(0xFF000000);
  final rgb = st.get('programmer/colours/C${i + 1}/rgb');
  if (rgb is! List || rgb.length < 3) return _slotDefaults[i];
  int c(dynamic v) => (((v as num?) ?? 0) / 257).round().clamp(0, 255);
  return Color.fromARGB(255, c(rgb[0]), c(rgb[1]), c(rgb[2]));
}

/// The sound palettes on the box (after WLED AudioReactive's): they follow the mic.
const Map<int, String> kSoundPalettes = {190: 'Sound Ratio', 191: 'Sound Hue', 192: 'Sound Spectrum'};

/// Every palette id the COLOUR page lists, in WLED's order, the sound ones, then the own ones.
List<int> paletteIds(BoxState st) => [
      ...List.generate(6, (i) => i),
      ...kBuiltinPalettes.keys,
      ...kSoundPalettes.keys,
      ...ownPaletteIds(st),
    ];

List<int> ownPaletteIds(BoxState st) =>
    [for (final k in st.obj('palettes').keys) if (int.tryParse(k) != null) int.parse(k)]..sort();

String paletteName(BoxState st, int id) {
  if (id < 6) return kSlotPalettes[id] ?? '';
  if (kBuiltinPalettes.containsKey(id)) return kBuiltinPalettes[id]!.$1;
  if (kSoundPalettes.containsKey(id)) return kSoundPalettes[id]!;
  return '${st.get('palettes/$id/name') ?? 'Own $id'}';
}

/// The palette's stops (position 0-1, colour) for drawing.
List<(double, Color)> paletteStops(BoxState st, int id) {
  Color hex(int v) => Color(0xFF000000 | v);
  final c1 = slotColour(st, 0), c2 = slotColour(st, 1), c3 = slotColour(st, 2);
  switch (id) {
    case 0:
      return paletteStops(st, 11);
    case 1: // Random Cycle: changes on the box every few seconds
      return const [(0, Color(0xFFFF4081)), (0.33, Color(0xFF7C4DFF)), (0.66, Color(0xFF00E5FF)), (1, Color(0xFFFFD740))];
    case 2:
      return [(0, c1), (1, c1)];
    case 190: // Ratio: the bands, red to violet
      return const [(0, Color(0xFFFF0000)), (0.33, Color(0xFF66FF00)), (0.66, Color(0xFF0066FF)), (1, Color(0xFFCC00FF))];
    case 191: // Hue: the pitch's colour
      return const [(0, Color(0xFFFF6600)), (1, Color(0xFF00CCFF))];
    case 192: // Spectrum: dark to the pitch's colour
      return const [(0, Color(0xFF000000)), (1, Color(0xFF00CCFF))];
    case 3:
      return [(0, c1), (0.5, c1), (0.5, c2), (1, c2)];
    case 4:
      return [(0, c3), (0.5, c2), (1, c1)];
    case 5:
      return [(0, c1), (0.33, c1), (0.33, c2), (0.66, c2), (0.66, c3), (1, c3)];
  }
  final b = kBuiltinPalettes[id];
  if (b != null) {
    if (id >= 6 && id <= 12) {
      // FastLED's 16 entries, evenly spread
      return [for (var i = 0; i < b.$3.length; i++) (i / (b.$3.length - 1), hex(b.$3[i].$2))];
    }
    return [for (final s in b.$3) (s.$1 / 255, hex(s.$2))];
  }
  final own = st.list('palettes/$id/stops');
  final out = <(double, Color)>[];
  for (final s in own) {
    if (s is! List || s.length < 2) continue;
    final v = int.tryParse('${s[1]}', radix: 16) ?? 0;
    out.add((((s[0] as num?) ?? 0) / 255, hex(v)));
  }
  return out.isEmpty ? [(0, Colors.black), (1, Colors.black)] : out;
}

/// A palette as a horizontal gradient.
class PaletteBar extends StatelessWidget {
  final List<(double, Color)> stops;
  final double radius;
  const PaletteBar({super.key, required this.stops, this.radius = 4});

  @override
  Widget build(BuildContext context) {
    final s = stops.length == 1 ? [stops.first, stops.first] : stops;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(colors: [for (final x in s) x.$2], stops: [for (final x in s) x.$1]),
      ),
    );
  }
}

/// A palette tile of the COLOUR page: the gradient and its name.
class PaletteTile extends StatelessWidget {
  final String name;
  final List<(double, Color)> stops;
  final bool lit, sound, own;
  final VoidCallback? onTap;
  const PaletteTile(
      {super.key, required this.name, required this.stops, this.lit = false, this.sound = false, this.own = false, this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.all(2),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: const Color(0xFF1B232D),
            border: Border.all(color: lit ? Colors.white : const Color(0xFF5A5E66), width: lit ? 2 : 1),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: PaletteBar(stops: stops)),
            const SizedBox(height: 3),
            Row(children: [
              if (sound) const Text('♪ ', style: TextStyle(color: Color(0xFF29B6F6), fontSize: 11)),
              Expanded(
                child: Text(name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: own ? const Color(0xFFFFD740) : const Color(0xFFD8D8D8), fontSize: 11)),
              ),
            ]),
          ]),
        ),
      );
}
