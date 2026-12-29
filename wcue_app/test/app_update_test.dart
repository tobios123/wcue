// The Windows app's own updates: only a signed, newer, complete full release
// is unpacked and made ready for the next start.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:wcue_app/proto/app_release.dart';
import 'package:wcue_app/proto/app_update.dart';
import 'package:wcue_app/proto/app_update_io.dart';
import 'package:wcue_app/proto/box_client.dart';
import 'package:wcue_app/proto/end_user_mode.dart';
import 'package:wcue_app/screens/options_screen.dart';
import 'package:wcue_app/screens/playback_screen.dart';
import 'package:wcue_ui/wcue_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

final _curve = ECCurve_secp256r1();

(ECPrivateKey, String) newKey(int seed) {
  final r = Random(seed);
  final d = BigInt.parse([for (var i = 0; i < 60; i++) r.nextInt(16).toRadixString(16)].join(), radix: 16);
  final q = (_curve.G * d)!.getEncoded(false);
  // SubjectPublicKeyInfo of a P-256 key: this head, then the point
  final head = base64.decode('MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE');
  return (ECPrivateKey(d, _curve), base64.encode([...head.sublist(0, 26), ...q]));
}

Uint8List sign(ECPrivateKey key, Object manifest) {
  final m = utf8.encode(jsonEncode(manifest));
  final s = (ECDSASigner(null, HMac(SHA256Digest(), 64))..init(true, PrivateKeyParameter<ECPrivateKey>(key)))
      .generateSignature(Uint8List.fromList(sha256.convert(m).bytes)) as ECSignature;
  final der = ASN1Sequence(elements: [ASN1Integer(s.r), ASN1Integer(s.s)])..encode();
  return Uint8List.fromList([...ascii.encode(base64.encode(der.encodedBytes!)), 10, ...m]);
}

Uint8List zipOf(Map<String, String> files) {
  final a = Archive();
  files.forEach((n, t) => a.addFile(ArchiveFile(n, t.length, utf8.encode(t))));
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

void main() {
  final (key, pub) = newKey(1);
  final (other, _) = newKey(2);
  final app = zipOf({'WCUE LED/wcue_led.exe': 'new', 'WCUE LED/data/a.txt': 'a'});
  Map<String, Object> manifest({String version = '2.1.4', String product = kAppProduct, String channel = 'stable', Uint8List? zip}) => {
        'product': product,
        'channel': channel,
        'version': version,
        'zip': {'file': 'x.zip', 'size': (zip ?? app).length, 'sha256': '${sha256.convert(zip ?? app)}'},
      };

  test('a release is read only when its signature, product and channel are right', () {
    expect(readAppRelease(sign(key, manifest()), pub).version, '2.1.4');
    final changed = sign(key, manifest());
    changed[changed.length - 5] ^= 1;
    for (final bad in [
      changed,
      sign(other, manifest()),
      sign(key, manifest(product: 'wcue-box')),
      sign(key, manifest(channel: 'test')),
      sign(key, manifest(version: '../1')),
      Uint8List.fromList(utf8.encode('\n{}')),
      Uint8List(0),
    ]) {
      expect(() => readAppRelease(bad, pub), throwsFormatException);
    }
  });

  test('newer', () {
    expect(newerVersion('2.1.4', '2.1.3'), isTrue);
    expect(newerVersion('2.2.0', '2.1.13'), isTrue);
    expect(newerVersion('2.1.4', '2.1.4-test.9'), isTrue);
    for (final (a, b) in [('2.1.3', '2.1.3'), ('2.1.3', '2.1.4'), ('2.1.3', '2.1.4-test.9'), ('x', '2.1.3'), ('2.1.4', '')]) {
      expect(newerVersion(a, b), isFalse, reason: '$a $b');
    }
  });

  group('AppUpdater', () {
    late HttpServer srv;
    late Directory dir;
    late Uint8List release, zip;
    var zips = 0;
    var cut = false;

    setUp(() async {
      HttpOverrides.global = null; // real sockets: flutter_test's client answers 400 to all
      dir = await Directory.systemTemp.createTemp('appupd');
      release = sign(key, manifest());
      zip = app;
      zips = 0;
      cut = false;
      srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((q) async {
        if (q.uri.path.endsWith('.release')) {
          q.response.add(release);
        } else {
          zips++;
          q.response.add(cut ? zip.sublist(0, zip.length ~/ 2) : zip);
        }
        await q.response.close();
      });
    });
    tearDown(() async {
      await srv.close(force: true);
      await dir.delete(recursive: true);
    });

    AppUpdater make([String version = '2.1.3']) =>
        AppUpdater(folder: Directory('${dir.path}/update'), version: version, url: 'http://127.0.0.1:${srv.port}/', key: pub);
    Future<List<String>> run(AppUpdater u, {bool wanted = true}) async {
      final said = <String>[];
      await u.run((s, v) => said.add('$s $v'.trim()), () => wanted);
      return said;
    }

    File f(String n) => File('${dir.path}/update/$n');

    test('a newer release is unpacked and ready; it is fetched once', () async {
      expect(await run(make()), ['checking', 'loading 2.1.4', 'ready 2.1.4']);
      expect(f('new/wcue_led.exe').readAsStringSync(), 'new');
      expect(f('new/data/a.txt').readAsStringSync(), 'a');
      expect(f('ready').readAsStringSync(), '2.1.4');
      expect(f('download.part').existsSync(), isFalse);
      expect(await run(make()), ['checking', 'ready 2.1.4']);
      expect(zips, 1);
      await make().drop();
      expect(f('ready').existsSync() || f('new/wcue_led.exe').existsSync(), isFalse);
    });

    test('nothing for the same version or one that was refused', () async {
      expect(await run(make('2.1.4')), ['checking', 'current 2.1.4']);
      f('refused')
        ..createSync(recursive: true)
        ..writeAsStringSync('2.1.4');
      expect(await run(make()), ['checking', 'refused 2.1.4']);
      expect(zips, 0);
    });

    test('a cut-off, changed or wrong download is never ready', () async {
      Future<void> bad({bool signed = true}) async {
        final before = zips;
        expect(await run(make()), signed ? ['checking', 'loading 2.1.4', 'error 2.1.4'] : ['checking', 'error']);
        expect(zips - before, signed ? 1 : 0);
        expect(f('ready').existsSync(), isFalse);
        expect(f('download.part').existsSync(), isFalse);
      }

      cut = true;
      await bad();
      cut = false;
      zip = Uint8List.fromList(app)..[40] ^= 1;
      await bad();
      zip = app;
      release = sign(other, manifest());
      await bad(signed: false);
      for (final z in [
        zipOf({'WCUE LED/../../x.exe': 'x', 'WCUE LED/wcue_led.exe': 'x'}),
        zipOf({'WCUE LED/readme.txt': 'x'}),
      ]) {
        zip = z;
        release = sign(key, manifest(zip: z));
        await bad();
      }
    });

    test('turned off meanwhile: not ready', () async {
      expect(await run(make(), wanted: false), ['checking', 'loading 2.1.4']);
      expect(f('ready').existsSync() || f('new/wcue_led.exe').existsSync(), isFalse);
    });

    test('a version that proved itself drops the way back', () async {
      f('trying').createSync(recursive: true);
      f('old/wcue_led.exe').createSync(recursive: true);
      final left = File('${f('trying').parent.parent.path}/dled_local.dll')..createSync();
      await make().proved();
      expect(f('trying').existsSync() || f('old/wcue_led.exe').existsSync() || left.existsSync(), isFalse);
    });
  });

  group('AndroidUpdater', () {
    late HttpServer srv;
    late Directory dir;
    late Uint8List apk, release;
    var apks = 0;
    var answer = '';
    final installed = <String>[], said = <String>[];
    Map<String, Object> of(String v, {String product = kAndroidProduct}) => {
          'product': product,
          'channel': 'stable',
          'version': v,
          'apk': {'file': 'x.apk', 'size': 3000, 'sha256': '${sha256.convert(List.filled(3000, 7))}'},
        };

    setUp(() async {
      HttpOverrides.global = null;
      dir = await Directory.systemTemp.createTemp('apkupd');
      apk = Uint8List.fromList(List.filled(3000, 7));
      release = sign(key, of('2.1.7'));
      apks = 0;
      answer = '';
      installed.clear();
      srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((q) async {
        final rel = q.uri.path == '/wcue-android.release';
        if (!rel) apks++;
        q.response.add(rel ? release : apk);
        await q.response.close();
      });
    });
    tearDown(() async {
      await srv.close(force: true);
      await dir.delete(recursive: true);
    });

    void say(String s, String v, [int p = 0]) {
      if (s != 'loading' || p == 0) said.add('$s $v'.trim());
    }

    AndroidUpdater make([String version = '2.1.6']) {
      said.clear();
      return AndroidUpdater(
          folder: Directory('${dir.path}/update'),
          version: version,
          url: 'http://127.0.0.1:${srv.port}/',
          key: pub,
          install: (p) async {
            installed.add(p);
            return answer;
          });
    }

    test('says there is one, gets it only when asked, once, and hands it on', () async {
      final u = make();
      expect(await u.fetch(say), isFalse); // not looked yet
      await u.look(say);
      expect(said, ['checking', 'new 2.1.7']);
      expect(apks, 0);
      expect(await u.fetch(say), isTrue);
      expect(said.sublist(2), ['loading 2.1.7', 'install 2.1.7']);
      await u.open(say); // the user said no: still there
      expect(said.last, 'install 2.1.7');
      expect(File(installed.single).readAsBytesSync(), apk);
      answer = 'signatures do not match';
      await u.open(say);
      expect(said.last, 'denied 2.1.7');
      final again = make(); // the next start
      await again.look(say);
      expect(said, ['checking', 'install 2.1.7']);
      expect(await again.fetch(say), isTrue);
      expect(apks, 1);
      await make('2.1.7').look(say); // installed: the file goes
      expect(said, ['checking', 'current 2.1.7']);
      expect(Directory('${dir.path}/update').listSync(), isEmpty);
    });

    test('a changed, cut-off or unsigned one is never handed on', () async {
      for (final bad in [Uint8List.fromList([...apk]..[9] = 1), apk.sublist(0, 99), Uint8List(4000)]) {
        final u = make();
        apk = bad;
        await u.look(say);
        expect(await u.fetch(say), isFalse);
        expect(said.last, 'broken 2.1.7');
        expect(Directory('${dir.path}/update').listSync(), isEmpty);
        apk = Uint8List.fromList(List.filled(3000, 7));
      }
      for (final r in [sign(other, of('2.1.7')), sign(key, of('2.1.7', product: kAppProduct))]) {
        release = r;
        final u = make();
        await u.look(say);
        expect(said, ['checking', 'error']);
        expect(await u.fetch(say), isFalse);
      }
      expect(installed, isEmpty);
    });
  });

  testWidgets('PLAYBACK: a new version in the logo place, no button moves; END USER: not', (t) async {
    t.view.physicalSize = const Size(768, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(() {
      appUpdate.value = null;
      endUserMode.value = false;
    });
    await t.pumpWidget(MaterialApp(home: PlaybackScreen(client: BoxClient())));
    final edit = t.getRect(find.text('EDIT')), patch = t.getRect(find.text('PATCH'));
    for (final (state, text) in [
      ('new', 'NEW VERSION 2.1.7'),
      ('loading', 'GETTING 2.1.7  40%'),
      ('install', 'INSTALL 2.1.7'),
      ('denied', 'NOT INSTALLED, TRY AGAIN'),
    ]) {
      appUpdate.value = AppUpdateState(true, state, '2.1.7', 40);
      await t.pump();
      expect(find.text(text), findsOneWidget);
      expect(t.getRect(find.text('EDIT')), edit);
      expect(t.getRect(find.text('PATCH')), patch);
      expect(t.takeException(), isNull);
    }
    for (final s in ['checking', 'current', 'error', 'ready']) {
      appUpdate.value = AppUpdateState(true, s, '2.1.7');
      await t.pump();
      expect(find.byType(WcueLogo), findsOneWidget);
    }
    appUpdate.value = const AppUpdateState(true, 'new', '2.1.7');
    endUserMode.value = true;
    await t.pump();
    expect(find.text('NEW VERSION 2.1.7'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('OPTIONS > INTERFACE shows it only in an app that updates itself', (t) async {
    t.view.physicalSize = const Size(740, 360);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(() => appUpdate.value = null);
    await t.pumpWidget(MaterialApp(home: OptionsScreen(client: BoxClient(), tab: 'ui')));
    await t.pump();
    expect(find.text('App updates'), findsNothing);
    appUpdate.value = const AppUpdateState(true, 'ready', '2.1.4');
    await t.pump();
    expect(find.text('App updates'), findsOneWidget);
    expect(find.textContaining('2.1.4 starts the next time'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
