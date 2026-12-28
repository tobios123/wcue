import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_release.dart';
import 'app_update.dart';

/// The version of this app's release; "": not a release's build.
const appVersion = String.fromEnvironment('WCUE_VERSION');
const _url = String.fromEnvironment('WCUE_RELEASES',
    defaultValue: 'https://github.com/tobios123/wcue/releases/latest/download/');
// the public half of the key that signs the releases: the box's
// (firmware/dled_box/platformio.ini, DLED_RELEASE_KEY)
const _key = String.fromEnvironment('WCUE_RELEASE_KEY',
    defaultValue: 'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE2M5b702A0oKW+mi9r54dq0qIgEBS7dVUfcXVGYi1w/16vVFQeZ8w+66yLqirYxtgp+fd0MugItEu5nEMIx0nsA==');
const _pref = 'dled.appUpdate';

AppUpdater? _it;

Future<void> startAppUpdate() async {
  if (!Platform.isWindows || appVersion.isEmpty) return;
  final u = _it = AppUpdater(
    folder: Directory('${File(Platform.resolvedExecutable).parent.path}\\update'),
    version: appVersion,
    url: _url,
    key: _key,
  );
  var on = true;
  try {
    on = (await SharedPreferences.getInstance()).getBool(_pref) ?? true;
  } catch (_) {}
  appUpdate.value = AppUpdateState(on, '');
  // the first screen is there: this version works, no way back needed
  await Future<void>.delayed(const Duration(seconds: 3));
  await u.proved();
  if (appUpdate.value!.on) await _run(u);
}

Future<void> setAppUpdate(bool on) async {
  final u = _it;
  if (u == null) return;
  appUpdate.value = AppUpdateState(on, '');
  try {
    await (await SharedPreferences.getInstance()).setBool(_pref, on);
  } catch (_) {}
  if (on) {
    await _run(u);
  } else {
    await u.drop();
  }
}

Future<void> _run(AppUpdater u) => u.run((state, version) {
      final now = appUpdate.value;
      if (now != null && now.on) appUpdate.value = AppUpdateState(true, state, version);
    }, () => appUpdate.value?.on ?? false);

/// The work itself, on a folder of its own (the tests give theirs).
class AppUpdater {
  final Directory folder; // <the app>\update
  final String version, url, key;
  AppUpdater({required this.folder, required this.version, required this.url, required this.key});

  bool _busy = false;

  File _f(String n) => File('${folder.path}${Platform.pathSeparator}$n');
  Directory _d(String n) => Directory('${folder.path}${Platform.pathSeparator}$n');

  /// This version reached its first screen (app_swap.cpp counts the starts
  /// that didn't, in "trying"); the version before can go.
  Future<void> proved() async {
    try {
      if (await _f('trying').exists()) await _f('trying').delete();
      for (final n in ['old', 'bad']) {
        if (await _d(n).exists()) await _d(n).delete(recursive: true);
      }
    } catch (e) {
      debugPrint('app update: $e'); // the old one's files still in use: the next start
    }
  }

  /// Forgets an update that waits for the next start.
  Future<void> drop() async {
    if (_busy) return;
    try {
      if (await _f('ready').exists()) await _f('ready').delete();
      if (await _d('new').exists()) await _d('new').delete(recursive: true);
    } catch (_) {}
  }

  Future<String> _text(String n) async {
    try {
      return (await _f(n).readAsString()).trim();
    } catch (_) {
      return '';
    }
  }

  /// Looks for a newer release and makes it ready for the next start.
  /// [wanted] is asked again before it is: false forgets it.
  Future<void> run(void Function(String state, String version) say, bool Function() wanted) async {
    if (_busy) return;
    _busy = true;
    var v = '';
    final part = _f('download.part');
    try {
      say('checking', '');
      final r = readAppRelease(await _get('$kAppProduct.release', kMaxAppRelease), key);
      v = r.version;
      if (!newerVersion(v, version)) return say('current', v);
      if (await _text('refused') == v) return say('refused', v);
      if (await _text('ready') == v) return say('ready', v);
      try {
        await folder.create(recursive: true);
        await part.writeAsBytes(const []);
      } on FileSystemException {
        return say('folder', v);
      }
      say('loading', v);
      if (await _f('ready').exists()) await _f('ready').delete(); // an older one that waited
      if (await _d('new').exists()) await _d('new').delete(recursive: true);
      await _getFile(r, part);
      final from = part.path, to = _d('new').path;
      await Isolate.run(() => unpackApp(from, to));
      if (!wanted()) {
        await _d('new').delete(recursive: true);
        return;
      }
      // last: with it, app_swap.cpp takes the folder "new"
      await _f('ready.part').writeAsString(v, flush: true);
      await _f('ready.part').rename(_f('ready').path);
      say('ready', v);
    } catch (e) {
      debugPrint('app update: $e');
      say('error', v);
    } finally {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      _busy = false;
    }
  }

  Future<T> _open<T>(String name, Future<T> Function(HttpClientResponse) use) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final q = await c.getUrl(Uri.parse('$url$name'));
      final a = await q.close().timeout(const Duration(seconds: 30));
      if (a.statusCode != 200) throw HttpException('${a.statusCode} $name');
      return await use(a);
    } finally {
      c.close(force: true);
    }
  }

  Future<Uint8List> _get(String name, int max) => _open(name, (a) async {
        final b = BytesBuilder(copy: false);
        await for (final d in a.timeout(const Duration(seconds: 30))) {
          b.add(d);
          if (b.length > max) throw const FormatException('size');
        }
        return b.takeBytes();
      });

  Future<void> _getFile(AppRelease r, File to) => _open(r.file, (a) async {
        final out = await to.open(mode: FileMode.write);
        var n = 0;
        late Digest got;
        final hash = sha256.startChunkedConversion(ChunkedDigest((d) => got = d));
        try {
          await for (final d in a.timeout(const Duration(seconds: 60))) {
            n += d.length;
            if (n > r.size) throw const FormatException('size');
            hash.add(d);
            await out.writeFrom(d);
          }
          await out.flush();
        } finally {
          await out.close();
        }
        hash.close();
        if (n != r.size || '$got' != r.sha256) throw const FormatException('not the file that was signed');
      });
}

class ChunkedDigest implements Sink<Digest> {
  final void Function(Digest) _done;
  ChunkedDigest(this._done);
  @override
  void add(Digest d) => _done(d);
  @override
  void close() {}
}

/// Unpacks a release's zip (one folder, "WCUE LED", with the app) into [to].
void unpackApp(String zip, String to) {
  final z = ZipDecoder().decodeBytes(File(zip).readAsBytesSync(), verify: true);
  for (final f in z.files) {
    if (!f.isFile) continue;
    final p = f.name.replaceAll('\\', '/').split('/');
    if (p.length < 2 || p.any((s) => s.isEmpty || s == '.' || s == '..' || s.contains(':'))) {
      throw FormatException('zip: ${f.name}');
    }
    File([to, ...p.skip(1)].join(Platform.pathSeparator))
      ..createSync(recursive: true)
      ..writeAsBytesSync(f.content as List<int>, flush: true);
  }
  if (!File([to, 'dled_app.exe'].join(Platform.pathSeparator)).existsSync()) throw const FormatException('zip: no app');
}
