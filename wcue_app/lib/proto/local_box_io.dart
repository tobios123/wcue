// local_box_io.dart -- Windows / Android: the built-in box through dart:ffi
// (local_box.dart). Its files (the current show, the show files, the box
// settings) are in the app's own storage, folder "device".

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

import 'box_client.dart';

typedef _OpenC = Int32 Function(Pointer<Utf8>);
typedef _OpenD = int Function(Pointer<Utf8>);
typedef _VoidC = Void Function();
typedef _VoidD = void Function();
typedef _TextC = Void Function(Pointer<Utf8>, Int32);
typedef _TextD = void Function(Pointer<Utf8>, int);
typedef _BinC = Void Function(Pointer<Uint8>, Int32);
typedef _BinD = void Function(Pointer<Uint8>, int);
typedef _NextC = Int32 Function(Pointer<Int32>, Pointer<Pointer<Uint8>>);
typedef _NextD = int Function(Pointer<Int32>, Pointer<Pointer<Uint8>>);
typedef _ApiC = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int32,
  Pointer<Pointer<Utf8>>,
  Pointer<Int32>,
);
typedef _ApiD = int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Pointer<Utf8>>, Pointer<Int32>);

class _Lib {
  _Lib(DynamicLibrary l)
    : open = l.lookupFunction<_OpenC, _OpenD>('wcue_local_open'),
      close = l.lookupFunction<_VoidC, _VoidD>('wcue_local_close'),
      text = l.lookupFunction<_TextC, _TextD>('wcue_local_text'),
      binary = l.lookupFunction<_BinC, _BinD>('wcue_local_binary'),
      tick = l.lookupFunction<_VoidC, _VoidD>('wcue_local_tick'),
      next = l.lookupFunction<_NextC, _NextD>('wcue_local_next'),
      api = l.lookupFunction<_ApiC, _ApiD>('wcue_local_api');

  final _OpenD open;
  final _VoidD close, tick;
  final _TextD text;
  final _BinD binary;
  final _NextD next;
  final _ApiD api;

  static _Lib? _it;
  static bool _tried = false;
  static _Lib? get it {
    if (_tried) return _it;
    _tried = true;
    try {
      final path = Platform.environment['WCUE_LOCAL_LIB']; // the tests: the library just built
      if (path != null) _it = _Lib(DynamicLibrary.open(path));
      if (_it == null && Platform.isWindows) _it = _Lib(DynamicLibrary.open('wcue_local.dll'));
      if (_it == null && Platform.isAndroid) _it = _Lib(DynamicLibrary.open('libwcue_local.so'));
    } catch (_) {}
    return _it;
  }
}

bool get localBoxAvailable => _Lib.it != null;

_LocalLink? _open; // one built-in box, one link to it

/// [folder]: where its files go (the tests); else the app's storage, "device".
Future<BoxLink> openLocalBox({String? folder}) async {
  final lib = _Lib.it;
  if (lib == null) throw UnsupportedError('no built-in box on this platform');
  await _open?.close();
  final dir = Directory(folder ?? '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}device');
  await dir.create(recursive: true);
  final p = dir.path.toNativeUtf8();
  try {
    if (lib.open(p) != 0) throw StateError('the built-in box did not start');
  } finally {
    malloc.free(p);
  }
  return _open = _LocalLink(lib);
}

/// The built-in box's HTTP API (GET / PUT /api/show, /api/backup): status, body.
Future<(int, String)> callLocalApi(String method, String path, [String? body]) async {
  final lib = _Lib.it;
  if (lib == null || _open == null) return (503, '');
  final m = method.toNativeUtf8(), p = path.toNativeUtf8();
  final b = body == null ? nullptr : body.toNativeUtf8();
  final n = body == null ? 0 : utf8.encode(body).length;
  final out = malloc<Pointer<Utf8>>(), len = malloc<Int32>();
  try {
    final code = lib.api(m, p, b.cast(), n, out, len);
    final reply = len.value > 0 ? utf8.decode(out.value.cast<Uint8>().asTypedList(len.value)) : '';
    return (code, reply);
  } finally {
    malloc
      ..free(m)
      ..free(p)
      ..free(out)
      ..free(len);
    if (b != nullptr) malloc.free(b);
  }
}

class _LocalLink implements BoxLink {
  _LocalLink(this._lib) {
    _timer = Timer.periodic(const Duration(milliseconds: 15), (_) => _run());
  }

  final _Lib _lib;
  final _in = StreamController<dynamic>();
  Timer? _timer;
  final _kind = malloc<Int32>();
  final _data = malloc<Pointer<Uint8>>();

  // the box's work, then what it sent
  void _run() {
    if (_timer == null) return;
    _lib.tick();
    _drain();
  }

  void _drain() {
    for (;;) {
      final n = _lib.next(_kind, _data);
      if (n < 0) return;
      switch (_kind.value) {
        case 1:
          _in.add(utf8.decode(_data.value.asTypedList(n)));
        case 2:
          _in.add(Uint8List.fromList(_data.value.asTypedList(n)));
        case 8:
          close();
          return;
      }
    }
  }

  @override
  Stream<dynamic> get incoming => _in.stream;

  @override
  void send(Object data) {
    if (_timer == null) return;
    if (data is String) {
      final p = data.toNativeUtf8();
      _lib.text(p, utf8.encode(data).length);
      malloc.free(p);
    } else if (data is List<int>) {
      final p = malloc<Uint8>(data.length);
      p.asTypedList(data.length).setAll(0, data);
      _lib.binary(p, data.length);
      malloc.free(p);
    }
    _drain(); // the reply at once (a command's ok / changed)
  }

  @override
  Future<void> close() async {
    if (_timer == null) return;
    _timer!.cancel();
    _timer = null;
    _lib.close(); // saves the show
    if (identical(_open, this)) _open = null;
    malloc
      ..free(_kind)
      ..free(_data);
    await _in.close();
  }
}
