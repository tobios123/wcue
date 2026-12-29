// HELP: every button and setting has a topic, people find it with their own
// words, and it opens in END USER mode too.

import 'dart:io';

import 'package:wcue_app/help/help_text.dart';
import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/end_user_mode.dart';
import 'package:wcue_app/screens/help_screen.dart';
import 'package:wcue_app/screens/playback_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_screen_test.dart' show FakeLink;

/// The page of the app in each source file, as HELP calls it (OPTIONS: all its tabs).
const _pageOf = {
  'playback_screen': 'PLAYBACK',
  'edit_screen': 'EDIT',
  'fx_panel': 'FX',
  'colour_screen': 'COLOUR',
  'positions_screen': 'POSITIONS',
  'beam_screen': 'BEAM',
  'groups_screen': 'GROUPS',
  'patch_screen': 'PATCH',
  'layout_screen': 'LAYOUT',
  'matrix_screen': 'MATRIX',
  'rdm_screen': 'RDM',
  'options_screen': 'OPTIONS',
  'connect_screen': 'OPTIONS',
};
const _noLabels = {'help_screen', 'page_buttons', 'gobo_icon', 'palette_view'};

/// What looks like a button or setting in the source but is none (headings,
/// titles of dialogs, words of the protocol) or needs no words. A new button or
/// setting is NOT to be added here: write its topic.
const _notExplained = {
  '': {'Ok', 'Cancel', 'PATCH', 'OPTIONS', 'PAGE', 'ON', 'OFF', 'On', 'Off', 'NAME', 'SIZE', 'STATUS'},
  'playback_screen': {'HELP', 'RENAME PLAYBACK', 'PLAYBACK PROPERTIES', 'The sound comes from the box'},
  'edit_screen': {'RENAME CUE', 'ENTER DELAY', 'ENTER FADE', 'Select fixtures', ..._attrs},
  'colour_screen': {
    'COLOUR', 'COLOUR - EFFECTS', 'Select fixtures or screens', 'Own', 'Option', 'RGB', 'UV', 'CMY', '1PX', '1D', '2D', //
    'PAL', ..._attrs,
  },
  'positions_screen': {'RENAME POSITION', ..._attrs},
  'beam_screen': {'BEAM', ..._attrs},
  'groups_screen': {'RENAME GROUP'},
  'patch_screen': {
    'FIXTURES', 'RENAME FIXTURE', 'SET START ADDRESS', 'PERSONALITY LIBRARY', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'Emitters', //
    'UV', ..._attrs,
  },
  'matrix_screen': {
    // the kinds of LED and their colour orders
    'WS2812B', 'WS2815', 'WS2811', 'SK6812 RGBW', 'WS2814 RGBW', 'WS2805 RGB-CCT', 'APA102', //
    'GRB', 'RGB', 'BRG', 'RBG', 'GBR', 'BGR',
    'TOP LEFT', 'TOP RIGHT', 'BOTTOM LEFT', 'BOTTOM RIGHT',
    'Matrix', 'PATCHED', 'RENAME MATRIX', 'LED OUTPUTS', 'OUT', 'START', 'COLOUR AND POWER', 'ID', 'GROUP', //
    'ON THE PATCH GRID', 'TEST: WIRING ORDER',
    // what a value is asked with
    'CLOCK GPIO', 'SUPPLY mA', 'BRIGHTNESS (0-255)', 'BRIGHTNESS %', 'FROM UNIVERSE', 'PANEL WIDTH', 'PANEL HEIGHT', //
    'PANELS ACROSS', 'PANELS DOWN', 'SEGMENT NAME', 'X FROM', 'X TO', 'Y FROM', 'Y TO', 'GROUPING', 'SPACING', //
    'OFFSET', 'FIRST SLOT',
  },
  'rdm_screen': {'FIXTURE', 'TILE', 'Mode', 'Software', 'Device hours'},
  'options_screen': {
    'GET', 'POST', 'PUT', 'X-DLED-PIN', 'X-WCUE-PIN', 'Untitled', 'WCUE LED Box', 'PLAYBACK', 'MATRIX', //
    'SAVED', 'IN USE', 'CONNECTING', 'NO ANSWER', 'WORK ON', 'THIS BOX', 'IP', 'LINK', 'FPS', 'FW', 'UNIVERSES', //
    'XLR', 'ART-NET', 'PATCHED', 'USED', 'LIVE', 'THIS DEVICE (THE BOX BUILT INTO THE APP)', 'INTERFACE ON THIS DEVICE',
    'XLRs for universes 1 and 2',
    'BOX PIN (EMPTY: NONE)', 'NEW SHOW', 'SAVE SHOW AS', 'RENAME SHOW', 'BOX NAME', 'NODE NAME', //
    'RANDOM PALETTE: SECONDS (1-255)', 'ART-NET UNIVERSE (0-32767)', 'ART-NET TO (IP ADDRESS)', 'INPUT UNIVERSE', //
    'CHANNEL (1-512)',
  },
  'connect_screen': {'WCUE LED BOX', 'NOT A WCUE LED BOX', 'FOUND ON THE NETWORK', 'Not connected'},
};

// the names of channels
const _attrs = {
  'Dimmer', 'Pan', 'Tilt', 'PositionM', 'PositionMSpeed', 'PositionMTime', 'Color', 'ColorAdd', 'ColorSub', 'Color1', //
  'Color2', 'Gobo1', 'Gobo2', 'Prism1', 'Shutter1', 'Frost1', 'Effects1',
};

void main() {
  test('every button and setting has a topic', () {
    final missing = <String>[];
    for (final dir in ['lib/screens', 'lib/widgets']) {
      for (final f in Directory(dir).listSync().whereType<File>()) {
        final name = f.uri.pathSegments.last.replaceAll('.dart', '');
        if (_noLabels.contains(name)) continue;
        final page = _pageOf[name];
        expect(page, isNotNull, reason: '$name: which page of HELP is it?');
        final topics = [for (final t in helpTopics) if (t.page == page || t.page.startsWith('$page:')) t];
        final named = {
          for (final t in topics)
            for (final m in RegExp(r'\[([^\]]+)\]').allMatches(t.text)) m[1]!
        };
        final titles = [for (final t in topics) '${t.title} ${t.page}'].join('\n');
        for (final l in _labels(f.readAsStringSync())) {
          if (_notExplained['']!.contains(l) || (_notExplained[name]?.contains(l) ?? false)) continue;
          if (!named.contains(l) && !RegExp('\\b${RegExp.escape(l)}\\b').hasMatch(titles)) missing.add('$name: $l');
        }
      }
    }
    expect(missing, isEmpty, reason: 'no topic in lib/help/help_text.dart:\n${missing.join('\n')}');
  });

  test('the topics are complete and each is there once', () {
    for (final t in helpTopics) {
      expect('['.allMatches(t.text).length, ']'.allMatches(t.text).length, reason: t.title);
      expect(t.text.length, inInclusiveRange(20, 640), reason: '${t.title}: ${t.text.length}');
    }
    final keys = [for (final t in helpTopics) '${t.page} ${t.title}'];
    expect(keys.toSet().length, keys.length);
  });

  // what people type, and the topic that is to be among the first three
  const questions = {
    'how do I make it brighter': 'Faders: brightness',
    'dim the lights': 'Faders: brightness',
    'licht helderder': 'Faders: brightness',
    'alles uit': 'Stop everything',
    'turn everything off': 'Stop everything',
    'no light': 'The lights stay dark',
    'geen licht': 'The lights stay dark',
    'effect sneller': 'Speed knob',
    'react to the music': 'PROPS: play along with the music (SOUND)',
    'lampen reageren niet op muziek': 'The lights do not react to the music',
    'forgot pin': 'The app asks for a PIN',
    'pincode vergeten': 'The app asks for a PIN',
    'buttons are grey': 'Buttons are grey: end user mode',
    'knoppen zijn grijs': 'Buttons are grey: end user mode',
    'save my show': 'Is my show saved?',
    'show opslaan': 'Is my show saved?',
    'backup': 'BACKUP and RESTORE everything',
    'add a new lamp': 'Add a lamp',
    'nieuwe lamp toevoegen': 'Add a lamp',
    'dmx address': 'ADDRESS: the DMX number',
    'dmx adres': 'ADDRESS: the DMX number',
    'fade time': 'FADE: how slowly the light changes',
    'langzamer overgaan': 'FADE: how slowly the light changes',
    'rename playback': 'RENAME: another name on a tile',
    'naam van een tegel veranderen': 'RENAME: another name on a tile',
    'strobe': 'Patterns, prism, strobe',
    'rainbow': 'Colour effects',
    'regenboog': 'Colour effects',
    'no dmx output': 'No DMX output: no lamp does anything',
    'geen dmx signaal': 'No DMX output: no lamp does anything',
    'sliders not working': 'The faders or knobs do nothing',
    'the knobs do not work': 'The faders or knobs do nothing',
    'schuiven werken niet': 'The faders or knobs do nothing',
    'scroll wheel': 'Mouse wheel on a fader or knob',
    'muiswiel': 'Mouse wheel on a fader or knob',
    'lights on after power cut': 'PROPS: light by itself after power-on (On at start)',
    'automatisch aan na stroomuitval': 'PROPS: light by itself after power-on (On at start)',
    'always start in end user': 'Start in: the mode when the app opens',
    'dim everything': 'Master: all lights brighter or darker together',
    'orange number': 'Master: all lights brighter or darker together',
    'alles dimmen': 'Master: all lights brighter or darker together',
    'red dot': 'The dot next to the logo',
    'geen verbinding': 'No connection',
    'cannot find the box': 'Connect to the box',
    'chase': 'CONDITION: go to the next cue by itself',
    'looplicht': 'CONDITION: go to the next cue by itself',
    'scrolling text': 'Text on a screen',
    'moving head wrong direction': 'INVERT and SWAP PAN/TILT',
    'update the box': 'New versions for the box',
    'make a group': 'Make a group',
    'groep maken': 'Make a group',
    // typing errors
    'brigthness': 'Faders: brightness',
    'blakout': 'BLACKOUT',
    'conection': 'Connect to the box',
    'pallete': 'Palettes',
    'helderhied': 'Faders: brightness',
  };
  for (final MapEntry(key: q, value: title) in questions.entries) {
    test('"$q" finds "$title"', () {
      expect(helpTopics.map((t) => t.title), contains(title));
      expect(helpIndex.find(q).take(3).map((t) => t.title), contains(title));
    });
  }

  test('END USER: only what end users can do', () {
    expect(userTopics, isNotEmpty);
    expect({for (final t in userTopics) t.page}, {'PLAYBACK'});
    final text = [for (final t in userTopics) '${t.title} ${t.text}'].join('\n');
    // off in END USER (OPTIONS: held, to get out)
    for (final b in ['PATCH', 'EDIT', 'RENAME', 'SWAP', 'PROPS', 'DMX OUTPUTS', '+']) {
      expect(text, isNot(contains(b)));
    }
    for (final (q, title) in const [
      ('sliders not working', 'The faders or knobs do nothing'),
      ('geen licht', 'The lights stay dark'),
      ('no dmx output', 'No DMX output: no lamp does anything'),
    ]) {
      expect(userIndex.find(q).take(3).map((t) => t.title), contains(title));
    }
    expect(userIndex.find('universe'), isEmpty);
  });

  test('nothing for nothing', () {
    expect(helpIndex.find(''), isEmpty);
    expect(helpIndex.find('xqzzy'), isEmpty);
  });

  for (final (size, user) in const [(Size(1024, 768), false), (Size(1024, 768), true), (Size(740, 360), true)]) {
    testWidgets('the ? opens HELP${user ? ' in END USER' : ''} at ${size.width} x ${size.height}', (t) async {
      SharedPreferences.setMockInitialValues({});
      endUserMode.value = user;
      addTearDown(() => endUserMode.value = false);
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final link = FakeLink();
      final c = BoxClient(opener: (_) async => link);
      await c.connect('box');
      link.box({'t': 'welcome', 'box': {'name': 'B'}, 'caps': []});
      link.box({'t': 'snapshot', 'rev': 1, 'state': <String, dynamic>{}});
      await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: c)));
      await t.pump();
      await t.tap(find.byIcon(Icons.help_outline));
      await t.pumpAndSettle();
      expect(find.byType(HelpScreen), findsOneWidget);
      expect(find.text('Start a light look'), findsOneWidget);
      if (user) expect(find.text('PATCH'), findsNothing);
      await t.enterText(find.byType(TextField), 'alles uit');
      await t.pump();
      expect(find.text('Stop everything'), findsOneWidget);
      expect(find.textContaining('every playback that runs', findRichText: true), findsOneWidget); // open at once
      await t.tap(find.byIcon(Icons.close));
      await t.pump();
      expect(find.text('Start a light look'), findsOneWidget);
      await t.tap(find.text('‹'));
      await t.pumpAndSettle();
      expect(find.byType(PlaybackScreen), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      c.dispose();
    });
  }
}

/// The texts in [source] that look like a button or a setting: short, in
/// capitals or starting with one.
Set<String> _labels(String source) {
  final code = source.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');
  return {
    for (final m in RegExp(r"'([^'$\n]*)'").allMatches(code))
      if (m[1]!.replaceAll(r'\n', ' ').trim() case final s
          when RegExp(r'^([A-Z0-9][A-Z0-9 /&+().:›-]*[A-Z+›)-]|[A-Z][A-Za-z0-9 /&()%-]{1,28})$').hasMatch(s))
        s
  };
}
