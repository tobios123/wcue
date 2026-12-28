// SYNCED SHOWS (OPTIONS > SHOW FILES): the list from GitHub, by place; OPEN
// keeps the box's show first and never writes over a show file; no internet
// shows no error and changes nothing.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/synced_shows.dart';
import 'package:dled_app/screens/options_screen.dart';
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
        'box': {'shows': files},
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
      link.box({'t': e == null ? 'ok' : 'err', 'id': m['id'], 'code': ?e});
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
    expect(freeShowName('A', {'A', 'A kept'}, ' kept'), 'A kept (2)');
    expect(freeShowName('x' * 32, {'x' * 32}).length, 32);
  });

  test('OPEN keeps the current show, loads, saves under a free name', () async {
    var (c, got) = await box(['Now']);
    expect(await _net(_index()).open(c, friday), '');
    expect(got, ['keep null', 'PUT /api/show Friday', 'save_as Friday free']);
    (c, got) = await box(['Now', 'Friday']);
    expect(await _net(_index()).open(c, friday), '');
    expect(got, ['keep null', 'PUT /api/show Friday', 'save_as Friday free']); // the box picks "(2)"
  });

  test('a box from before keep: a copy every time', () async {
    final (c, got) = await box(['Now', 'Friday'], errors: {'keep': 'value'});
    expect(await _net(_index()).open(c, friday), '');
    expect(got, ['keep null', 'save_as Now kept', 'PUT /api/show Friday (2)', 'save_as Friday (2) free']);
  });

  test('nothing changes when it can not be kept, read or fetched', () async {
    var (c, got) = await box(['Now'], errors: {'keep': 'full'});
    expect(await _net(_index()).open(c, friday), contains('Nothing has changed'));
    expect(got, ['keep null']);
    (c, got) = await box(['Now']);
    expect(
      await _net(_index()).open(c, readSyncedList(_index(sha: 'y')).first.shows.first),
      contains('Nothing has changed'),
    );
    final off = SyncedShows(client: () => MockClient((_) async => throw http.ClientException('no route')));
    expect(await off.open(c, friday), contains('needs internet'));
    expect(await off.list(), isNull);
    expect(got, isEmpty);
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
