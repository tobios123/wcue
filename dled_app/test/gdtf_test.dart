import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dled_app/gdtf/gdtf.dart';
import 'package:flutter_test/flutter_test.dart';

// A description.xml like the converter (personalities_to_gdtf.py) and the
// makers write: a 16-bit pan, a NoFeature channel, a bar with 2 RGB cells.
const _xml = '''<?xml version="1.0" encoding="UTF-8"?>
<GDTF DataVersion="1.2">
  <FixtureType Name="Spot 1" Manufacturer="Generic" FixtureTypeID="ABC-1">
    <DMXModes>
      <DMXMode Name="16 ch" Geometry="Body">
        <DMXChannels>
          <DMXChannel Offset="1,2" Geometry="Body"><LogicalChannel Attribute="Pan"/></DMXChannel>
          <DMXChannel Offset="3" Geometry="Body"><LogicalChannel Attribute="Dimmer"/></DMXChannel>
          <DMXChannel Offset="4" Geometry="Body"><LogicalChannel Attribute="NoFeature"/></DMXChannel>
          <DMXChannel Offset="None" Geometry="Body"><LogicalChannel Attribute="Shutter1"/></DMXChannel>
        </DMXChannels>
      </DMXMode>
      <DMXMode Name="bar" Geometry="Body">
        <DMXChannels>
          <DMXChannel Offset="1" Geometry="Body"><LogicalChannel Attribute="ColorAdd_R"/></DMXChannel>
          <DMXChannel Offset="2" Geometry="Body"><LogicalChannel Attribute="ColorAdd_G"/></DMXChannel>
          <DMXChannel Offset="3" Geometry="Body"><LogicalChannel Attribute="ColorAdd_B"/></DMXChannel>
          <DMXChannel Offset="4" Geometry="Part2"><LogicalChannel Attribute="ColorAdd_R"/></DMXChannel>
          <DMXChannel Offset="5" Geometry="Part2"><LogicalChannel Attribute="ColorAdd_G"/></DMXChannel>
          <DMXChannel Offset="6" Geometry="Part2"><LogicalChannel Attribute="ColorAdd_B"/></DMXChannel>
        </DMXChannels>
      </DMXMode>
    </DMXModes>
  </FixtureType>
</GDTF>''';

Uint8List _zip(String xml) {
  final a = Archive()..addFile(ArchiveFile('description.xml', xml.length, utf8.encode(xml)));
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

void main() {
  test('reads maker, model and modes from a .gdtf', () {
    final t = readGdtf(_zip(_xml));
    expect(t.maker, 'Generic');
    expect(t.model, 'Spot 1');
    expect(t.id, 'generic--spot-1');
    expect(t.modes.map((m) => m.name), ['16 ch', 'bar']);
  });

  test('channels in order, 16 bit as .fine, no-feature and virtual channels', () {
    final m = readGdtf(_zip(_xml)).modes.first;
    expect(m.channels, 4);
    expect(m.attrs, ['Pan', 'Pan.fine', 'Dimmer', '']);
    expect(m.cells, 1);
  });

  test('repeated attributes count as cells', () {
    final m = readGdtf(_zip(_xml)).modes[1];
    expect(m.channels, 6);
    expect(m.cells, 2);
    expect(m.toJson()['attrs'], ['ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B', 'ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B']);
  });

  test('not a GDTF file', () {
    expect(() => readGdtf(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    expect(() => readGdtf(_zip('<x/>')), throwsFormatException);
  });

  test('wheel slots with names, levels and colours; defaults', () {
    const xml = '''<GDTF><FixtureType Name="Head" Manufacturer="T" FixtureTypeID="X">
      <Wheels><Wheel Name="Colors"><Slot Name="Open" Color="0.3127,0.3290,100"/><Slot Name="Red" Color="0.64,0.33,21.3"/></Wheel></Wheels>
      <DMXModes><DMXMode Name="m"><DMXChannels>
        <DMXChannel Offset="1" Default="255/1"><LogicalChannel Attribute="Shutter1"/></DMXChannel>
        <DMXChannel Offset="2"><LogicalChannel Attribute="Color1">
          <ChannelFunction Attribute="Color1" DMXFrom="0/1" Wheel="Colors">
            <ChannelSet Name="Open" DMXFrom="0/1" WheelSlotIndex="1"/>
            <ChannelSet Name="Red" DMXFrom="10/1" WheelSlotIndex="2"/>
          </ChannelFunction></LogicalChannel></DMXChannel>
      </DMXChannels></DMXMode></DMXModes></FixtureType></GDTF>''';
    final m = readDescription(xml).modes.single.toJson();
    expect(m['defaults'], {'Shutter1': 65280});
    final sets = (m['sets'] as Map)['Color1'] as List;
    expect(sets.map((s) => s['name']), ['Open', 'Red']);
    expect(sets[1]['v'], 2560);
    expect(sets[1]['rgb'], 'ff0000');
    expect(sets[0]['rgb'], 'ffffff');
  });

  test('labels as EDIT shows them', () {
    expect(attrLabel('Dimmer'), 'In');
    expect(attrLabel('ColorAdd_RY'), 'A');
    expect(attrLabel('ColorAdd_UV'), 'UV');
  });

  // Every file the converter made from the local library (gdtf_out/, not in
  // Git): skipped where the folder isn't there.
  final out = Directory('../gdtf_out');
  test('reads every converted library file', () {
    var n = 0;
    for (final f in out.listSync().whereType<File>().where((f) => f.path.endsWith('.gdtf'))) {
      final t = readGdtf(f.readAsBytesSync());
      expect(t.modes, isNotEmpty, reason: f.path);
      n++;
    }
    expect(n, greaterThan(0));
  }, skip: out.existsSync() ? false : 'no gdtf_out folder');

  test('an open-library mode gets its slots from the ranges, as the engine', () {
    final type = {
      'maker': 'T',
      'model': 'Wheel',
      'source': 'qlcplus',
      'ranges': [
        [
          [0, 9, 'Open', {'k': 'slot', 'rgb': 'ffffff'}],
          [10, 19, 'Red', {'k': 'slot', 'rgb': 'ff0000'}],
          [20, 29, 'Red', {'k': 'shake'}],
          [30, 39, 'Wheel rotation', {'k': 'rotate'}],
          [40, 255, 'No function', {'k': 'none'}],
        ],
        [
          [0, 127, 'Gobo 1', {'rgb': 'ff0000'}],
        ],
      ],
    };
    final mode = <String, dynamic>{
      'name': '3 ch',
      'attrs': ['Dimmer', 'Color1', 'Gobo1'],
      'ranges': [null, 0, 1],
    };
    final m = withSlots(type, mode);
    expect(m['sets'], {
      'Color1': [
        {'name': 'Open', 'v': 0, 'rgb': 'ffffff'},
        {'name': 'Red', 'v': 2560, 'rgb': 'ff0000'},
      ],
      'Gobo1': [
        {'name': 'Gobo 1', 'v': 0},
      ],
    });
    final own = {...mode, 'sets': {'Color1': []}};
    expect(withSlots(type, own), same(own)); // its own sets stay
  });
}
