// Which library type and mode an RDM fixture is (rdm_link.dart): by the
// names it tells, two modes with the same channel count, what was chosen
// before, and no guess where it is not sure.

import 'package:dled_app/proto/rdm_link.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> type(List<(int, String)> modes) => {
      'modes': [for (final m in modes) {'name': m.$2, 'channels': m.$1}]
    };

void main() {
  test('the maker: by its ESTA id or its name without the company words', () {
    const lib = ['CLF', 'Color Martin', 'Infinity', 'Martin', 'Showtec'];
    expect(rdmMakers('02e2:00020001', '', lib), ['CLF']);
    expect(rdmMakers('7ff4:00020001', 'CLF Lighting B.V.', lib), ['CLF']);
    expect(rdmMakers('4d50:00000001', 'Martin Professional A/S', lib), ['Martin']);
    expect(rdmMakers('29b4:00000001', 'Highlite', lib), ['Infinity', 'Showtec']);
    expect(rdmMakers('7ff4:00000001', 'OEM', lib), isEmpty);
    expect(rdmMakers('7ff4:00000001', '', lib), isEmpty);
  });

  test('the model: the same letters and digits only', () {
    bool same(String r, String m, [String maker = 'CLF']) => rdmSameModel(r, '$maker Lighting', maker, m);
    expect(same('YARA', 'Yara'), isTrue);
    expect(same('CLF Yara', 'Yara'), isTrue);
    expect(same('RUSH MH 6 Wash', 'Rush MH6 Wash', 'Martin'), isTrue);
    expect(same('Yara XS', 'Yara'), isFalse);
    expect(same('Yara', 'Yara XS'), isFalse);
    expect(same('RUSH MH 6 Wash CT', 'Rush MH6 Wash', 'Martin'), isFalse);
    expect(same('', 'Yara'), isFalse);
  });

  final hera = type([(3, 'HSV'), (3, 'HSI'), (4, '4 ch'), (11, '11 ch'), (13, '13 ch')]);
  const heraRdm = [(4, '4CH'), (11, '11CH'), (13, '13CH'), (3, 'HSV'), (3, 'HSI')];

  test('the mode: by its channel count, two with the same count by their names', () {
    expect(libraryMode(hera, heraRdm, 3, 13, null), (13, '13 ch'));
    expect(libraryMode(hera, heraRdm, 4, 3, null), (3, 'HSV'));
    expect(libraryMode(hera, heraRdm, 5, 3, null), (3, 'HSI'));
    expect(libraryMode(hera, [(3, 'Mode 1'), (3, 'Mode 2')], 1, 3, null), isNull); // not sure: no guess
    expect(libraryMode(hera, [(7, '7CH')], 1, 7, null), isNull);
    expect(libraryMode(null, heraRdm, 3, 13, null), isNull);
    // 16 and 16 plus on the fixture, only one 16 in the library
    const aorun = [(14, '14CH'), (16, 'Standard 16CH'), (16, '16CH PLUS')];
    expect(libraryMode(type([(14, '14 ch'), (16, '16 ch')]), aorun, 2, 16, null), (16, '16 ch'));
    expect(libraryMode(type([(14, '14 ch'), (16, '16 ch')]), aorun, 3, 16, null), isNull);
  });

  test('back: the RDM mode for a tile\'s mode', () {
    final ms = typeModes(hera);
    expect(rdmModeFor(ms, 3, 'HSI', heraRdm, 4, null), 5);
    expect(rdmModeFor(ms, 13, '13 ch', heraRdm, 4, null), 3);
    expect(rdmModeFor(ms, 5, '5 ch', heraRdm, 4, null), isNull);
    const unclear = [(3, 'A'), (3, 'B')];
    expect(rdmModeFor(ms, 3, 'HSI', unclear, 2, null), 2); // not sure: it stays in the one that fits
    expect(rdmModeFor(ms, 3, 'HSI', unclear, 2, const RdmLink('CLF', 'clf--hera', {1: 'HSI'})), 1); // chosen before
  });

  test('what was chosen is kept per model, a new type drops the old modes', () {
    expect(rdmKey('02e2:00020001', 5), '02e2:0005');
    expect(rdmKey('02e2:00020001', null), isNull); // an older box
    final one = RdmLink.of(RdmLink.learned(null, 'CLF', 'clf--hera', 4, 'HSV'))!;
    final two = RdmLink.of(RdmLink.learned(one, 'CLF', 'clf--hera', 5, 'HSI'))!;
    expect(two.modes, {4: 'HSV', 5: 'HSI'});
    expect(RdmLink.of(RdmLink.learned(two, 'CLF', 'clf--yara', 1, '4 ch'))!.modes, {1: '4 ch'});
    expect(libraryMode(hera, [(3, 'Mode 1'), (3, 'Mode 2')], 1, 3, const RdmLink('CLF', 'clf--hera', {1: 'HSI'})), (3, 'HSI'));
    // the library's mode has another name now: worked out again, not lost
    expect(libraryMode(hera, heraRdm, 3, 13, const RdmLink('CLF', 'clf--hera', {3: 'gone'})), (13, '13 ch'));
    expect(RdmLink.of(null), isNull);
    expect(RdmLink.of({'type': ''}), isNull);
  });
}
