// PLAYBACK: the faders' row follows a 3-finger slide; the PAGE buttons keep
// every page opened, + up to 10; the speed knob turns with up / right and
// down / left, a double tap is normal speed, fine around normal speed; a
// fader or knob follows the box again once this app lets it go.

import 'dart:async';
import 'dart:convert';

import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/end_user_mode.dart';
import 'package:wcue_app/proto/knob_curve.dart';
import 'package:wcue_app/screens/page_buttons.dart';
import 'package:wcue_app/screens/playback_screen.dart';
import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/playback_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

int activeRow(WidgetTester t) =>
    t.widgetList<PlaybackTile>(find.byType(PlaybackTile)).firstWhere((w) => w.activeRow).slot % 64 ~/ 8;

List<String> pageButtons(WidgetTester t) => [
      for (final b in t.widgetList<AppButton>(find.byType(AppButton)))
        if (b.label == '+' || int.tryParse(b.label) != null) b.label
    ];

Future<void> pumpPlayback(WidgetTester t) async {
  t.view.physicalSize = const Size(1200, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: BoxClient())));
}

class FakeLink implements BoxLink {
  final ctl = StreamController<dynamic>();
  @override
  Stream<dynamic> get incoming => ctl.stream;
  final sent = <Object>[];
  @override
  void send(Object data) => sent.add(data);
  @override
  Future<void> close() async {}
  void box(Map<String, dynamic> m) => ctl.add(jsonEncode(m));

  /// A live frame: playback [pb]'s fader [level] and knob [speed] (another app moved them).
  void live(int pb, int level, int speed) => ctl.add((ByteData(16)
        ..setUint8(0, 0x02)
        ..setUint32(1, 1, Endian.little)
        ..setUint16(5, 1, Endian.little)
        ..setUint16(7, pb, Endian.little)
        ..setUint16(9, level, Endian.little)
        ..setInt16(11, speed, Endian.little))
      .buffer
      .asUint8List());
}

void main() {
  setUp(forgetOpenedPages);

  testWidgets('a 3-finger slide down moves the row down, up moves it up', (t) async {
    await pumpPlayback(t);
    expect(activeRow(t), 0);
    final grid = t.getCenter(find.byType(PlaybackTile).first);
    Future<void> slide(double dy) async {
      final fingers = [for (var i = 0; i < 3; i++) await t.startGesture(grid + Offset(i * 30.0, 0), pointer: 10 + i)];
      for (var s = 0; s < 10; s++) {
        for (final f in fingers) {
          await f.moveBy(Offset(0, dy / 10));
        }
        await t.pump();
      }
      for (final f in fingers) {
        await f.up();
      }
      await t.pump();
    }

    await slide(130); // ~2 rows down
    expect(activeRow(t), 2);
    await slide(-70); // ~1 row up
    expect(activeRow(t), 1);
  });

  testWidgets('+ goes one page further each time; opened pages stay; 10 at most', (t) async {
    await pumpPlayback(t);
    expect(pageButtons(t), ['1', '+']);
    await t.tap(find.widgetWithText(AppButton, '+'));
    await t.pump();
    expect(pageButtons(t), ['1', '2', '+']);
    await t.tap(find.widgetWithText(AppButton, '+'));
    await t.pump();
    expect(pageButtons(t), ['1', '2', '3', '+']);
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, '3')).lit, isTrue);
    await t.tap(find.widgetWithText(AppButton, '1'));
    await t.pump();
    expect(pageButtons(t), ['1', '2', '3', '+']); // the empty pages stay
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, '1')).lit, isTrue);
    for (var i = 0; i < 9; i++) {
      final plus = t.widget<AppButton>(find.widgetWithText(AppButton, '+'));
      if (plus.onTap == null) break;
      await t.tap(find.widgetWithText(AppButton, '+'));
      await t.pump();
    }
    expect(pageButtons(t), [for (var p = 1; p <= 10; p++) '$p', '+']);
    expect(t.widget<AppButton>(find.widgetWithText(AppButton, '+')).onTap, isNull); // greyed at 10
  });

  testWidgets('the knob: up / right turns it up, down / left down, a double tap is the top', (t) async {
    var v = 0.5;
    await t.pumpWidget(MaterialApp(
        home: Center(
            child: StatefulBuilder(
                builder: (_, set) => RotaryKnob(value: v, size: 60, onChanged: (x) => set(() => v = x))))));
    final knob = find.byType(RotaryKnob);
    await t.drag(knob, const Offset(0, -60)); // up
    expect(v, greaterThan(0.7));
    await t.drag(knob, const Offset(-120, 0)); // left
    expect(v, lessThan(0.3));
    await t.drag(knob, const Offset(100, 0)); // right
    expect(v, greaterThan(0.6));
    await t.tap(knob);
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(knob);
    await t.pumpAndSettle();
    expect(v, 0.5);
  });

  test('the knob curve: exact normal speed at the top, fine near it, the ends are the ends', () {
    expect(sendFromKnob(0.5), 0.5);
    expect(sendFromKnob(0.51), 0.5); // the dead zone
    expect(sendFromKnob(1), 1);
    expect(sendFromKnob(0), 0);
    expect(sendFromKnob(0.625) - 0.5, lessThan(0.05)); // a quarter up: ~7 % of the speed's way
    for (final s in [-32768, -9000, -1, 0, 1, 500, 16384, 32767]) {
      final back = ((sendFromKnob(knobFromLive(s)) * 65535).round() - 32768);
      expect((back - s).abs(), lessThanOrEqualTo(2), reason: 'live $s');
    }
  });

  group('the mouse wheel', () {
    late FakeLink link;
    late BoxClient client;

    Future<void> start(WidgetTester t, {bool locked = false, int? master, Size size = const Size(1200, 1600)}) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      link = FakeLink();
      client = BoxClient(opener: (_) async => link, clientName: 'test');
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await client.connect('box');
      link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']});
      link.box({'t': 'snapshot', 'rev': 1, 'state': {'playbacks': {'1': {'label': 'A'}}, 'live': {'locked': locked, 'master': ?master}}});
      await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: client)));
      link.live(1, 32768, 0); // fader half way, knob at normal speed
      await t.pump();
      await t.pump();
    }

    Future<void> stop(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      client.dispose();
      await t.pump(const Duration(seconds: 2));
      debugDefaultTargetPlatformOverride = null;
    }

    Future<void> wheel(WidgetTester t, Finder on, Offset delta, {PointerDeviceKind kind = PointerDeviceKind.mouse}) =>
        t.sendEventToBinding(PointerScrollEvent(position: t.getCenter(on), scrollDelta: delta, kind: kind));

    FaderStrip strip(WidgetTester t) => t.widget<FaderStrip>(find.byType(FaderStrip).first);
    final fader = find.byType(PlaybackFader).first, knob = find.byType(RotaryKnob).first;
    const up = Offset(0, -100), down = Offset(0, 100);

    testWidgets('on a fader: 5 % a click, sent as a drag is, the row stays', (t) async {
      await start(t);
      await wheel(t, fader, up);
      await wheel(t, fader, up); // before the next frame: both count
      await t.pump(const Duration(milliseconds: 50));
      expect(strip(t).faderValue, closeTo(0.6, 1e-3));
      expect(strip(t).knobValue, 0.5);
      final sent = link.sent.whereType<List<int>>().last;
      expect(sent.sublist(0, 6), [1, 1, 0, 1, 0, 0]); // playback 1's fader
      await wheel(t, fader, down);
      await t.pump();
      expect(strip(t).faderValue, closeTo(0.55, 1e-3));
      for (var i = 0; i < 25; i++) {
        await wheel(t, fader, down);
        await t.pump();
      }
      expect(strip(t).faderValue, 0); // and not past the end
      expect(activeRow(t), 0);
      await stop(t);
    });

    testWidgets('on a knob: it turns, and stops at normal speed on its way past', (t) async {
      await start(t);
      await wheel(t, knob, up);
      await t.pump(const Duration(milliseconds: 50));
      expect(strip(t).knobValue, closeTo(0.55, 1e-6));
      expect(strip(t).faderValue, closeTo(0.5, 1e-3));
      expect(link.sent.whereType<List<int>>().last.sublist(0, 6), [1, 1, 0, 1, 0, 1]); // playback 1's knob
      strip(t).onKnobChanged(0.52);
      await t.pump();
      await wheel(t, knob, down);
      await t.pump();
      expect(strip(t).knobValue, 0.5);
      await wheel(t, knob, down);
      await t.pump();
      expect(strip(t).knobValue, closeTo(0.45, 1e-6));
      expect(activeRow(t), 0);
      await stop(t);
    });

    testWidgets('Shift: 1 % a click, also when it comes sideways', (t) async {
      await start(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await wheel(t, fader, up);
      await t.pump();
      expect(strip(t).faderValue, closeTo(0.51, 1e-3));
      await wheel(t, fader, const Offset(-100, 0));
      await t.pump();
      expect(strip(t).faderValue, closeTo(0.52, 1e-3));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await stop(t);
    });

    testWidgets('a scaled screen makes the same step; a touchpad goes smoothly', (t) async {
      await start(t);
      t.view.physicalSize = const Size(1800, 2400);
      t.view.devicePixelRatio = 1.5;
      await t.pump();
      await wheel(t, fader, const Offset(0, -100 / 1.5));
      await t.pump();
      expect(strip(t).faderValue, closeTo(0.55, 1e-3));
      await wheel(t, fader, const Offset(0, -4 / 1.5), kind: PointerDeviceKind.trackpad);
      await t.pump();
      expect(strip(t).faderValue, closeTo(0.552, 1e-3));
      await stop(t);
    });

    testWidgets('a two-finger slide in the Windows app moves the fader and knob, not the row', (t) async {
      await start(t);
      for (final on in [fader, knob]) {
        final g = await t.createGesture(kind: PointerDeviceKind.trackpad);
        await g.panZoomStart(t.getCenter(on));
        for (var i = 1; i <= 6; i++) {
          await g.panZoomUpdate(t.getCenter(on), pan: Offset(0, -10.0 * i));
          await t.pump();
        }
        await g.panZoomEnd();
      }
      expect(strip(t).faderValue, greaterThan(0.52));
      expect(strip(t).knobValue, greaterThan(0.6));
      expect(activeRow(t), 0);
      await stop(t);
    });

    testWidgets('locked: nothing moves', (t) async {
      await start(t, locked: true);
      link.sent.clear();
      await wheel(t, fader, down);
      await wheel(t, knob, down);
      await t.pump(const Duration(milliseconds: 50));
      expect(strip(t).faderValue, closeTo(0.5, 1e-3));
      expect(strip(t).knobValue, 0.5);
      expect(link.sent.whereType<List<int>>(), isEmpty);
      await stop(t);
    });

    final icon = find.byType(MasterIcon);
    List<int> masters() => [
          for (final s in link.sent)
            if (s is String && (jsonDecode(s) as Map)['t'] == 'master') (jsonDecode(s) as Map)['v'] as int
        ];

    testWidgets('on the master: the steps of a fader, sent to the box, then the box\'s again', (t) async {
      await start(t, master: 65535);
      expect(find.descendant(of: icon, matching: find.text('100')), findsOneWidget);
      expect(t.getTopLeft(icon).dx, greaterThan(t.getTopRight(find.text('BLACKOUT')).dx)); // right of it
      await wheel(t, icon, up); // full already
      await wheel(t, icon, down);
      await wheel(t, icon, down);
      await t.pump(const Duration(milliseconds: 50));
      expect(find.descendant(of: icon, matching: find.text('90')), findsOneWidget);
      expect(masters(), [closeTo(0.9 * 65535, 1)]); // one message for both
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await wheel(t, icon, down);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump(const Duration(milliseconds: 50));
      expect(find.descendant(of: icon, matching: find.text('89')), findsOneWidget);
      expect(strip(t).faderValue, closeTo(0.5, 1e-3)); // no fader moves
      expect(activeRow(t), 0);
      link.box({'t': 'changed', 'rev': 2, 'path': 'live', 'v': {'master': 13107}}); // another app
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(find.descendant(of: icon, matching: find.text('20')), findsOneWidget);
      await stop(t);
    });

    testWidgets('the master by finger: drag down and up, a double tap is 100', (t) async {
      await start(t, master: 65535);
      final g = await t.startGesture(t.getCenter(icon));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(0, 10));
        await t.pump(const Duration(milliseconds: 50));
      }
      final low = masters().last / 65535;
      expect(low, inInclusiveRange(0.4, 0.55));
      expect(find.descendant(of: icon, matching: find.text('${(low * 100).round()}')), findsOneWidget);
      await g.moveBy(const Offset(0, 300));
      await t.pump(const Duration(milliseconds: 50));
      expect(masters().last, 0);
      await g.moveBy(const Offset(0, -30));
      await t.pump(const Duration(milliseconds: 50));
      expect(masters().last / 65535, closeTo(0.2, 0.01));
      await g.up();
      await t.tap(icon);
      await t.pump(const Duration(milliseconds: 400));
      expect(masters().last / 65535, closeTo(0.2, 0.01)); // one tap does nothing
      await t.tap(icon);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(icon);
      await t.pump(const Duration(milliseconds: 50));
      expect(masters().last, 65535);
      expect(activeRow(t), 0);
      await stop(t);
    });

    testWidgets('a box from before the master: no icon', (t) async {
      await start(t);
      expect(icon, findsNothing);
      expect(find.text('BLACKOUT'), findsOneWidget);
      await stop(t);
    });

    testWidgets('END USER: the master works, as BLACKOUT', (t) async {
      await start(t, master: 65535);
      endUserMode.value = true;
      addTearDown(() => endUserMode.value = false);
      await t.pump();
      await wheel(t, icon, down);
      await t.pump(const Duration(milliseconds: 50));
      expect(masters(), hasLength(1));
      await stop(t);
    });

    for (final width in [320.0, 360.0]) {
      testWidgets('the strip fits a phone of $width, with ten pages too', (t) async {
        await start(t, master: 32768, size: Size(width, 740));
        expect(t.takeException(), isNull);
        for (var i = 0; i < 9; i++) {
          await t.tap(find.widgetWithText(AppButton, '+'));
          await t.pump();
        }
        expect(pageButtons(t), hasLength(11));
        expect(t.takeException(), isNull);
        expect(t.getRect(icon).right, lessThanOrEqualTo(width));
        expect(t.getSize(icon).width, 44); // not shrunk
        await stop(t);
      });
    }

    testWidgets('over the tiles it still moves the row, not a fader', (t) async {
      await start(t);
      await wheel(t, find.byType(PlaybackTile).first, down);
      await t.pump();
      expect(activeRow(t), 1);
      await wheel(t, find.byType(PlaybackTile).first, up);
      await t.pump();
      expect(activeRow(t), 0);
      expect(strip(t).faderValue, closeTo(0.5, 1e-3));
      await stop(t);
    });

    testWidgets('a page that scrolls stays put over a fader, also at its end; with the wheel off it scrolls', (t) async {
      final page = ScrollController();
      addTearDown(page.dispose);
      var v = 0.95;
      Widget build(bool on) => MaterialApp(
          home: ListView(controller: page, children: [
            StatefulBuilder(
                builder: (_, set) => WheelValue(
                    value: v,
                    onChanged: on ? (x) => set(() => v = x) : null,
                    child: SizedBox(height: 200, child: PlaybackFader(value: v, onChanged: (_) {})))),
            const SizedBox(height: 3000, child: Text('below', textDirection: TextDirection.ltr)),
          ]));
      await t.pumpWidget(build(true));
      page.jumpTo(50);
      await t.pump();
      for (var i = 0; i < 3; i++) {
        await wheel(t, find.byType(PlaybackFader), up);
        await t.pump();
      }
      expect((v, page.offset), (1.0, 50.0));
      await t.sendEventToBinding(const PointerScrollEvent(position: Offset(400, 500), scrollDelta: Offset(0, 40)));
      await t.pump();
      expect((v, page.offset), (1.0, 90.0));
      await t.pumpWidget(build(false));
      await wheel(t, find.byType(PlaybackFader), up);
      await t.pump();
      expect(v, 1.0);
      expect(page.offset, 0);
    });
  });

  testWidgets('a fader or knob shows this app\'s move, then follows the box again', (t) async {
    final link = FakeLink();
    final client = BoxClient(opener: (_) async => link, clientName: 'test');
    t.view.physicalSize = const Size(1200, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await client.connect('box');
    link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']});
    link.box({'t': 'snapshot', 'rev': 1, 'state': {'playbacks': {'1': {'label': 'A'}}, 'live': {}}});
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: client)));
    FaderStrip strip() => t.widget<FaderStrip>(find.byType(FaderStrip).first);

    link.live(1, 40000, -16384); // another app: fader at 61 %, knob slower
    await t.pump();
    expect(strip().faderValue, closeTo(40000 / 65535, 1e-6));
    expect(strip().knobValue, closeTo(knobFromLive(-16384), 1e-6));

    strip().onFaderChanged(0.2); // this app moves them
    strip().onKnobChanged(0.9);
    await t.pump();
    link.live(1, 50000, 8000); // the other app too, meanwhile
    await t.pump(const Duration(milliseconds: 500));
    expect((strip().faderValue, strip().knobValue), (0.2, 0.9)); // still this app's

    await t.pump(const Duration(milliseconds: 1100)); // let go 1.6 s ago
    expect(strip().faderValue, closeTo(50000 / 65535, 1e-6)); // the box's again
    expect(strip().knobValue, closeTo(knobFromLive(8000), 1e-6));
    await t.pumpWidget(const SizedBox());
    client.dispose();
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a colour group: its colour on the tile, picked in PROPS', (t) async {
    final link = FakeLink();
    final client = BoxClient(opener: (_) async => link, clientName: 'test');
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await client.connect('box');
    link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']});
    link.box({
      't': 'snapshot',
      'rev': 1,
      'state': {
        'playbacks': {
          '1': {'label': 'A', 'group': 3, 'exclusive': true},
          '2': {'label': 'B', 'exclusive': true},
          '3': {'label': 'C'},
        },
        'live': {},
      }
    });
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: client)));
    await t.pump();
    int groupOf(int slot) =>
        t.widgetList<PlaybackTile>(find.byType(PlaybackTile)).firstWhere((w) => w.slot == slot).group;
    expect((groupOf(0), groupOf(1), groupOf(2)), (3, 0, 0));

    // PROPS of B: exclusive in its row shows as Row; the colour is sent on Ok
    await t.tap(find.text('PROPS'));
    await t.pump();
    await t.tap(find.text('B'));
    await t.pumpAndSettle();
    expect(find.text('Exclusive'), findsNothing);
    bool chosen(int n) =>
        ((t.widget<Container>(find.descendant(of: find.byKey(ValueKey('group$n')), matching: find.byType(Container))).decoration
                    as BoxDecoration)
                .border as Border)
            .top
            .width ==
        3;
    expect((chosen(-1), chosen(0), chosen(3)), (true, false, false));
    expect(find.text('Tap more'), findsNothing);
    await t.tap(find.byKey(const ValueKey('group3')));
    await t.pump();
    expect((chosen(-1), chosen(3)), (false, true));
    link.sent.clear();
    await t.tap(find.text('Tap more'));
    await t.pumpAndSettle();
    final set = [for (final m in link.sent) if (m is String) jsonDecode(m) as Map]
        .firstWhere((m) => m['t'] == 'set' && m['path'] == 'playbacks/2');
    expect(((set['v'] as Map)['group'], (set['v'] as Map)['exclusive']), (3, true));

    // TAP MORE: a tap gives a tile the colour, one that has it loses it, no GO; PROPS ends it
    List<Map> tapped() => [for (final m in link.sent) if (m is String) jsonDecode(m) as Map];
    link.sent.clear();
    await t.tap(find.text('A')); // has group 3
    await t.tap(find.text('C'));
    await t.tapAt(t.getCenter(find.byType(PlaybackTile).at(20))); // empty: nothing
    await t.pump();
    expect([for (final m in tapped()) if (m['t'] == 'set') (m['path'], m['v']['group'], m['v']['exclusive'])],
        [('playbacks/1', 0, false), ('playbacks/3', 3, true)]);
    expect(tapped().where((m) => m['t'] == 'pb'), isEmpty);
    await t.tap(find.text('PROPS'));
    await t.pump();
    link.sent.clear();
    await t.tap(find.text('C'));
    await t.pump();
    expect(tapped().where((m) => m['t'] == 'pb').length, 1); // a GO again
    await t.pumpWidget(const SizedBox());
    client.dispose();
    await t.pump(const Duration(seconds: 6)); // the answers the box never gave
  });

  testWidgets('Go mode Flash / Solo: on for as long as the finger is down, 20 s too', (t) async {
    final link = FakeLink();
    final client = BoxClient(opener: (_) async => link, clientName: 'test');
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await client.connect('box');
    link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']});
    link.box({
      't': 'snapshot',
      'rev': 1,
      'state': {
        'playbacks': {
          '1': {'label': 'Strobe', 'go': 'flash'},
          '2': {'label': 'Solo', 'go': 'solo'},
          '3': {'label': 'Look', 'go': 'go'},
        },
        'live': {
          'playbacks': {
            '3': {'running': true}
          }
        },
      }
    });
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: client)));
    await t.pump();
    List<(Object?, Object?, Object?)> sent() => [
          for (final m in link.sent)
            if (m is String && jsonDecode(m)['t'] == 'pb') (jsonDecode(m)['pb'], jsonDecode(m)['do'], jsonDecode(m)['on'])
        ];
    Offset at(String l) => t.getCenter(find.text(l));
    for (final (pb, label) in [(1, 'Strobe'), (2, 'Solo')]) {
      link.sent.clear();
      final f = await t.startGesture(at(label));
      await t.pump(const Duration(milliseconds: 150));
      expect(sent(), [(pb, 'flash', true)]);
      for (var s = 0; s < 20; s++) {
        await f.moveBy(Offset(s.isEven ? 3 : -3, 4)); // 80 px in all: off the tile
        await t.pump(const Duration(seconds: 1));
      }
      expect(sent(), [(pb, 'flash', true)], reason: 'still held');
      await f.up();
      await t.pump();
      expect(sent(), [(pb, 'flash', true), (pb, 'flash', false)]);
    }

    // a short tap: on and off, no GO; two fingers: off with the last one
    link.sent.clear();
    await t.tap(find.text('Strobe'));
    await t.pump();
    expect(sent(), [(1, 'flash', true), (1, 'flash', false)]);
    link.sent.clear();
    final a = await t.startGesture(at('Strobe'), pointer: 21);
    final b = await t.startGesture(at('Strobe'), pointer: 22);
    await a.up();
    expect(sent(), [(1, 'flash', true)]);
    await b.up();
    expect(sent(), [(1, 'flash', true), (1, 'flash', false)]);

    // the other tiles: a long press still releases
    link.sent.clear();
    final g = await t.startGesture(at('Look'));
    await t.pump(const Duration(seconds: 1));
    await g.up();
    await t.pump();
    expect(sent(), [(3, 'release', null)]);
    unawaited(client.disconnect()); // its heartbeat
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 6)); // the answers the box never gave
  });

  testWidgets('full colour: the tile in its group colour, a white border when it is on', (t) async {
    Future<BoxDecoration> tile(PlaybackLook look, {int group = 2, bool full = true}) async {
      await t.pumpWidget(MaterialApp(
          home: SizedBox(
              width: 100,
              height: 80,
              child: PlaybackTile(slot: 0, label: 'A', cueCount: 1, look: look, level: 1, group: group, fullColour: full))));
      return t.widget<Container>(find.byType(Container).first).decoration as BoxDecoration;
    }

    Color fill(BoxDecoration d) => (d.gradient as LinearGradient).colors[1];
    Color edge(BoxDecoration d) => (d.border as Border).top.color;
    final off = await tile(PlaybackLook.released), on = await tile(PlaybackLook.holding);
    expect(edge(on), Colors.white);
    expect(edge(off), isNot(Colors.white));
    expect(fill(on).computeLuminance(), greaterThan(fill(off).computeLuminance()));
    // without a group: not red, which says released in the other look
    expect(fill(await tile(PlaybackLook.released, group: 0)), isNot(fill(await tile(PlaybackLook.released, group: 0, full: false))));
    // the stripe look keeps the state's colour and has no white border
    final a = await tile(PlaybackLook.holding, full: false), b = await tile(PlaybackLook.holding, group: 0, full: false);
    expect((fill(a), edge(a)), (fill(b), edge(b)));
  });

  test('group colours: ten, none for 0 or an unknown number', () {
    expect(playbackGroupColours.toSet().length, 10);
    expect((playbackGroupColour(0), playbackGroupColour(11)), (null, null));
    expect(playbackGroupColour(1), playbackGroupColours.first);
  });

  testWidgets('PROPS > On at start is sent; a playback that is only on while held has none', (t) async {
    final link = FakeLink();
    final client = BoxClient(opener: (_) async => link);
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await client.connect('box');
    link.box({'t': 'welcome', 'proto': 1, 'rev': 1, 'box': {'name': 'B'}, 'caps': ['dmx']});
    link.box({
      't': 'snapshot',
      'rev': 1,
      'state': {
        'playbacks': {
          '1': {'label': 'A'},
          '2': {'label': 'B', 'go': 'flash', 'start': true},
        },
        'live': {},
      }
    });
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: client)));
    await t.pump();
    Object? sent(String path) => [for (final m in link.sent) if (m is String) jsonDecode(m) as Map]
        .lastWhere((m) => m['t'] == 'set' && m['path'] == path)['v']['start'];
    Future<void> props(String label) async {
      await t.tap(find.text('PROPS'));
      await t.pump();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await props('A');
    await t.tap(find.byKey(const ValueKey('onAtStart')));
    await t.pump();
    await t.tap(find.text('Ok'));
    await t.pumpAndSettle();
    expect(sent('playbacks/1'), true);

    await props('B');
    expect(find.byKey(const ValueKey('onAtStart')), findsNothing);
    await t.tap(find.text('Ok'));
    await t.pumpAndSettle();
    expect(sent('playbacks/2'), false);
    await t.pump(const Duration(seconds: 6)); // the box never answers here
    await t.pumpWidget(const SizedBox());
    client.dispose();
  });
}
