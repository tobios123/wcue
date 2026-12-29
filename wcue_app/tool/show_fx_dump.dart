// Prints what a Classic / LPU .show keeps per cue and recorded fixture: the
// FX slots (wave, size, speed, phase) and, with --values, the values
// (intensity, R G B A W, the other faders) and the playback / cue settings.
//
//   dart run tool/show_fx_dump.dart <file.show> [--values] [playback index ...]

import 'dart:io';

import 'package:wcue_core/show_file.dart';

void main(List<String> args) {
  final s = parseShow(File(args.first).readAsStringSync());
  final values = args.contains('--values');
  final only = args.skip(1).where((a) => !a.startsWith('--')).map(int.parse).toSet();
  for (final p in s.playbacks) {
    if (only.isNotEmpty && !only.contains(p.index)) continue;
    stdout.writeln('playback ${p.index} "${p.label}"  go ${p.goMode}, repeat ${p.repeat}');
    for (var c = 0; c < p.cues.length; c++) {
      final q = p.cues[c];
      stdout.writeln('  cue ${c + 1} "${q.label}"  fade ${q.fadeMs} ms, delay ${q.delayMs} ms${q.follow ? ', follow' : ''}');
      for (final f in s.fixtures) {
        final r = q.record(f.index);
        if (r.empty) continue;
        String slot(FxSlot x) => x.active ? 'wave ${x.wave} size ${x.size} speed ${x.speed} phase ${x.phase}' : '-';
        final fx = 'intensity [${slot(r.fxIntensity)}]  colour [${slot(r.fxColour)}]  position [${slot(r.fxPosition)}]';
        final v = values ? '  In ${r.intensity >> 8}  RGBAW ${r.rgbaw.map((x) => x >> 8).join(' ')}  ${r.attrs.map((k, x) => MapEntry(k, x >> 8))}' : '';
        stdout.writeln('    fixture ${f.index + 1} ${f.model}:$v  $fx');
      }
    }
  }
}
