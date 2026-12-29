// SYNCED SHOWS (OPTIONS > SHOW FILES): the list from GitHub, by place; OPEN
// replaces the box's show and never writes over a show file; no internet
// shows no error and changes nothing.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/synced_shows.dart';
import 'package:wcue_app/screens/options_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'options_interface_test.dart' show settle;
import 'playback_screen_test.dart' show FakeLink;

class _Link extends FakeLink {
  void Function(Object)? onSend;
  @override
  void send(Object data) {
    super.send(data);
    onSend?.call(data);
  }
}

final _show = utf8.encode(jsonEncode({'name': 'Friday', 'fixtures': {}, 'playbacks': {}}));

String _index({String? sha}) => jsonEncode({
  'v': 1,
  'places': [
    {
      'name': 'Bar',
      'shows': [
        {'name': 'Thursday', 'file': 'Bar/Thursday-1.json', 'size': 10, 'date': 100, 'sha256': 'x'},
        {
          'name': 'Friday',
          'file': 'Bar/Friday-1.json',
          'size': 10,
          'date': 200,
          'sha256': sha ?? '${sha256.convert(_show)}',
        },
        {'name': '../bad', 'file': 'Bar/a.json', 'sha256': 'x'},
        {'name': 'Out', 'file': '../a.json', 'sha256': 'x'},
      ],
    },
    {'name': 'Empty', 'shows': []},
    {
      'name': 'Club',
      'shows': [
        {'name': 'Loose', 'file': 'Club/Loose-1.json', 'date': 1, 'sha256': 'x'},
        {'name': 'Xmas 1', 'group': 'Xmas', 'file': 'Club/Xmas/Xmas 1-1.json', 'date': 5, 'sha256': 'x'},
        {'name': 'Hall 1', 'group': 'Hall', 'file': 'Club/Hall/Hall 1-1.json', 'date': 9, 'sha256': 'x'},
        {'name': 'Deep', 'group': 'a', 'file': 'Club/a/b/Deep-1.json', 'date': 9, 'sha256': 'x'},
      ],
    },
  ],
});

SyncedShows _net(String index) => SyncedShows(
  client: () => MockClient(
    (r) async => r.url.path.endsWith('index.json')
        ? http.Response(index, 200)
        : r.url.path.endsWith('/Bar/Friday-1.json')
        ? http.Response.bytes(_show, 200)
        : http.Response('', 404),
  ),
);

void main() {
  // a box with these show files; what it got, in order; [errors]: do -> code
  Future<(BoxClient, List<String>)> box(
    List<String> files, {
    Map<String, String> errors = const {},
    int put = 200,
    String fw = '2.1.6',
    Duration slow = Duration.zero,
  }) async {
    final got = <String>[];
    final link = _Link();
    final c = BoxClient(
      opener: (_) async => link,
      boxApi: (m, p, b) async {
        got.add('$m $p ${(jsonDecode(b ?? '{}') as Map)['name']}');
        return (put, '{}');
      },
    );
    await c.connect('box');
    link.box({
      't': 'welcome',
      'box': {'name': 'B'},
      'caps': [],
    });
    link.box({
      't': 'snapshot',
      'rev': 1,
      'state': {
        'box': {'shows': files, 'fw': fw},
        'show': {'name': 'Now', 'dirty': false},
      },
    });
    await Future<void>.delayed(Duration.zero);
    link.onSend = (s) {
      if (s is! String) return;
      final m = jsonDecode(s) as Map;
      if (m['t'] != 'show') return;
      got.add('${m['do']} ${m['name']}${m['free'] == true ? ' free' : ''}');
      final e = errors[m['do']];
      void answer() => link.box({'t': e == null ? 'ok' : 'err', 'id': m['id'], 'code': ?e});
      slow == Duration.zero ? answer() : Timer(slow, answer);
    };
    return (c, got);
  }

  final friday = readSyncedList(_index()).first.shows.first;

  test('the list: newest first, without bad entries and empty places', () {
    final l = readSyncedList(_index());
    expect(l.map((p) => p.name), ['Bar', 'Club']);
    expect(l.last.groups.keys, ['', 'Hall', 'Xmas']);
    expect(l.last.shows.length, 3);
    expect(l.first.shows.map((s) => s.name), ['Friday', 'Thursday']);
    expect(readSyncedList('{"v":2,"places":[]}'), isEmpty);
  });

  test('free names', () {
    expect(freeShowName('A', {}), 'A');
    expect(freeShowName('A', {'A'}), 'A (2)');
    expect(freeShowName('A', {'A', 'A (2)'}), 'A (3)');
    expect(freeShowName('x' * 32, {'x' * 32}).length, 32);
  });

  test('OPEN replaces the current show and saves it under a free name', () async {
    for (final files in [
      ['Now'],
      ['Now', 'Friday'],
    ]) {
      final (c, got) = await box(files);
      expect(await _net(_index()).open(c, friday), '');
      expect(got, ['PUT /api/show Friday', 'save_as Friday free']); // the box picks "(2)", no copy of Now
    }
  });

  test('a box that does not know free: no show file is written over', () async {
    for (final fw in ['2.1.4', '2.0.0-dev', '']) {
      final (c, got) = await box(['Now', 'Friday'], fw: fw);
      expect(await _net(_index()).open(c, friday), '');
      expect(got, ['PUT /api/show Friday (2)', 'save_as Friday (2) free']);
    }
  });

  test('nothing changes when it can not be read or fetched', () async {
    final (c, got) = await box(['Now']);
    expect(
      await _net(_index()).open(c, readSyncedList(_index(sha: 'y')).first.shows.first),
      contains('Nothing has changed'),
    );
    final off = SyncedShows(client: () => MockClient((_) async => throw http.ClientException('no route')));
    expect(await off.open(c, friday), contains('needs internet'));
    expect(await off.list(), isNull);
    expect(got, isEmpty);
  });

  test('loaded but not saved: says so', () async {
    var (c, _) = await box(['Now'], errors: {'save_as': 'full'});
    expect(await _net(_index()).open(c, friday), contains('could not be saved'));
    (c, _) = await box(['Now'], errors: {'save_as': 'lost'});
    expect(await _net(_index()).open(c, friday), contains('is loaded. The box did not answer'));
  });

  // the S3 took more than 5 s to write 115 kB (2026-12-28): that is
  // no error, the page says what goes on and nothing else starts meanwhile
  testWidgets('a slow box: saving is shown, no error', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SyncedShows.instance = _net(_index());
    final (c, got) = (await t.runAsync(() => box(['Now'], slow: const Duration(seconds: 20))))!;
    addTearDown(c.disconnect);
    await t.pumpWidget(MaterialApp(home: OptionsScreen(client: c)));
    await settle(t);
    await t.tap(find.text('Friday'));
    await t.pump(const Duration(milliseconds: 400));
    for (final (press, says) in [('OPEN', 'saving Friday ...'), ('SAVE', 'saving Now ...')]) {
      got.clear();
      await t.tap(find.text(press));
      await settle(t);
      expect(find.text(says), findsOneWidget);
      final sent = got.length;
      await t.tap(find.text('SAVE'), warnIfMissed: false); // waits its turn
      await t.pump(const Duration(seconds: 10)); // twice the old limit
      expect(find.text(says), findsOneWidget);
      expect(got.length, sent);
      await t.pump(const Duration(seconds: 11));
      await settle(t);
      expect(find.textContaining(' ...'), findsNothing);
      expect(find.textContaining('did not answer'), findsNothing);
      expect(find.textContaining('timeout'), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
  });

  for (final size in const [Size(1280, 800), Size(740, 360)]) {
    testWidgets('SHOW FILES shows both lists at $size', (t) async {
      SharedPreferences.setMockInitialValues({});
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SyncedShows.instance = _net(_index());
      final (c, got) = (await t.runAsync(() => box(['Now'])))!;
      await t.pumpWidget(MaterialApp(home: OptionsScreen(client: c)));
      await settle(t);
      if (size.height < 400) await t.drag(find.text('SHOW FILES ON THE BOX'), const Offset(0, -200));
      await settle(t);
      expect(find.text('Bar'), findsOneWidget);
      await t.ensureVisible(find.text('Friday'));
      await settle(t);
      await t.tap(find.text('Friday'));
      await t.pump(const Duration(milliseconds: 400));
      await t.ensureVisible(find.text('OPEN'));
      await t.tap(find.text('OPEN'));
      await settle(t);
      expect(got, contains('PUT /api/show Friday'));
      await t.scrollUntilVisible(
        find.text('Xmas'),
        60,
        scrollable: find.byType(Scrollable).at(size.height < 400 ? 0 : 1),
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('no internet: a grey line, no error', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SyncedShows.instance = SyncedShows(client: () => MockClient((_) async => throw http.ClientException('no route')));
    final (c, _) = (await t.runAsync(() => box(['Now'])))!;
    await t.pumpWidget(MaterialApp(home: OptionsScreen(client: c)));
    await settle(t);
    expect(find.textContaining('when there is a connection'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
