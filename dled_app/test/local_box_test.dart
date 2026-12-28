// The box built into the app (local_box.dart) through the real library:
// DLED_LOCAL_LIB names the dled_local.dll / .so just built (native/), else
// the test is skipped.
//
//   $env:DLED_LOCAL_LIB = "build\windows\x64\runner\Release\dled_local.dll"; flutter test test/local_box_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:dled_app/proto/box_client.dart';
import 'package:dled_app/proto/local_box.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final lib = Platform.environment['DLED_LOCAL_LIB'];
  final skip = lib == null || !File(lib).existsSync() ? 'DLED_LOCAL_LIB: no library' : null;

  test('THIS DEVICE: a show made, saved, kept after a restart', () async {
    final dir = Directory.systemTemp.createTempSync('dled_local');
    BoxClient client() => BoxClient(localOpener: () => openLocalBox(folder: dir.path));
    var c = client();
    await c.connect(kThisDevice);
    await until(() => c.connected && c.state.rev > 0);
    expect(c.isLocal, isTrue);
    expect(c.box['name'], 'This device');
    expect(c.hasLib, isFalse); // PERSONALITY: the app's library

    expect((await c.command({'t': 'show', 'do': 'new', 'name': 'Club'})).ok, isTrue);
    expect((await c.set('playbacks/1', {'name': 'INTRO'})).ok, isTrue);
    await until(() => c.state.get('playbacks/1/name') == 'INTRO');
    expect(c.state.get('show/name'), 'Club');
    expect((await c.command({'t': 'show', 'do': 'save_as', 'name': 'Club'})).ok, isTrue);
    await until(() => (c.state.list('box/shows')).contains('Club'));
    expect(File('${dir.path}/shows/Club.json').existsSync(), isTrue);

    final (code, body) = await c.api('GET', '/api/show');
    expect(code, 200);
    expect((jsonDecode(body) as Map)['playbacks']['1']['name'], 'INTRO');

    // the app closed and started again: the same show
    await c.disconnect();
    c.dispose();
    c = client();
    await c.connect(kThisDevice);
    await until(() => c.connected && c.state.get('playbacks/1/name') != null);
    expect(c.state.get('playbacks/1/name'), 'INTRO');
    expect(c.state.get('show/name'), 'Club');

    // IMPORT: a whole show
    final (put, _) = await c.api('PUT', '/api/show', body: jsonEncode({'name': 'Other', 'playbacks': {'2': {'name': 'B'}}}));
    expect(put, 200);
    await until(() => c.state.get('playbacks/2/name') == 'B');
    expect(c.state.get('show/name'), 'Other');
    await c.disconnect();
    c.dispose();
    dir.deleteSync(recursive: true);
  }, skip: skip);
}
