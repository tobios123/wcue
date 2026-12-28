import 'dart:io';
import 'dart:typed_data';

import 'package:dled_app/import/classic_show.dart';
import 'package:dled_core/fixture_codes.dart';
import 'package:dled_core/show_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // An RGBW par with a dimmer (In R G B W) and a moving head (Pan Tilt +
  // fine, In, colour wheel); one playback with one cue.
  Show sample() {
    final block = Uint8List(blockSize);
    setRecordDmx(block, 0, 'In', 65535);
    setRecordDmx(block, 0, 'R', 65535);
    block.setAll(0, [1, 200, 40, 100]); // intensity FX: sine
    const head = recordSize;
    setRecordDmx(block, head, 'Pan', 49151);
    setRecordDmx(block, head, 'In', 32768);
    setRecordDmx(block, head, 'Col', 2560);
    return Show(
      fixtures: [
        ShowFixture(index: 0, address: 1, manufacturer: 'Gen', model: 'Par', mode: '5 ch', profile: '0104050608', name: 'PAR 1'),
        ShowFixture(index: 1, address: 10, manufacturer: 'Gen', model: 'Spot', profile: '020322230109', invertPan: true),
      ],
      playbacks: [
        ShowPlayback(index: 0, label: 'Intro', goMode: 'Toggle', repeat: 'Bounce', intensity: 0.5, cues: [
          ShowCue(label: 'Red', fadeMs: 2000, follow: true, blocks: [block, Uint8List(0), Uint8List(0), Uint8List(0)]),
        ]),
      ],
    );
  }

  test('codes become GDTF attributes, fine channels included', () {
    expect(attrsFromCodes([0x02, 0x03, 0x22, 0x23, 0x01, 0x09]),
        ['Pan', 'Tilt', 'Pan.fine', 'Tilt.fine', 'Dimmer', 'Color1']);
    expect(libraryId('American DJ', '15 Hex Bar IP'), 'american-dj--15-hex-bar-ip');
  });

  test('fixtures, library entries, cues and FX', () {
    final r = convertClassicShow(sample(), name: 'Old show');
    final s = r.show;
    expect(s['fixtures']['1'], {'label': 'PAR 1', 'type': 'gen--par', 'mode': '5 ch', 'univ': 1, 'addr': 1, 'virtDim': false});
    expect(s['fixtures']['2']['invPan'], true);
    expect(s['fixtures']['2']['mode'], '6 ch');
    final par = (s['library']['gen--par']['modes'] as List).single;
    expect(par['attrs'], ['Dimmer', 'ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B', 'ColorAdd_W']);
    final pb = s['playbacks']['1'];
    expect(pb['go'], 'toggle');
    expect(pb['repeat'], 'bounce');
    expect(pb['intensity'], 32768);
    final cue = (pb['cues'] as List).single;
    expect(cue['label'], 'Red');
    expect(cue['fade'], 2000);
    expect(cue['cond'], 'follow');
    expect(cue['fixtures'], [1, 2]);
    expect(cue['values']['1']['Dimmer'], 65535);
    expect(cue['values']['1']['ColorAdd_R'], 65535);
    expect(cue['values']['1']['ColorAdd_G'], isNull); // 0 in the record: not in the cue (the LPU)
    expect(cue['values']['2']['Pan'], 49151);
    expect(cue['values']['2']['Color1'], 2560);
    final fx = (cue['fx'] as List).single;
    expect(fx['kind'], 'intensity');
    expect(fx['fx'], 'sine');
    expect(fx['size'], 200 * 257);
    expect(fx['fixtures'], [1]);
    expect(r.notes.single, contains('2 fixture types made'));
  });

  test('a type already in the library is used, not made again', () {
    final lib = {
      'gen--par': {
        'maker': 'Gen',
        'model': 'Par',
        'modes': [
          {'name': 'Std', 'channels': 5, 'attrs': ['Dimmer', 'ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B', 'ColorAdd_W']},
        ],
      },
    };
    final r = convertClassicShow(sample(), name: 'x', library: lib);
    expect(r.show['fixtures']['1']['mode'], 'Std');
    expect((r.show['library']['gen--par']['modes'] as List).length, 1);
  });

  // Real .show files of the analysis (not everywhere): they all convert.
  final dir = Directory('../analysis/tests/data');
  test('the analysis .show files convert', () {
    var n = 0;
    for (final f in dir.listSync().whereType<File>().where((f) => f.path.endsWith('.show'))) {
      final show = parseShow(f.readAsStringSync());
      final r = convertClassicShow(show, name: 'x');
      expect((r.show['fixtures'] as Map).length, show.fixtures.where((x) => x.codes.isNotEmpty).length);
      n++;
    }
    expect(n, greaterThan(0));
  }, skip: dir.existsSync() ? false : 'no analysis/tests/data here');
}
