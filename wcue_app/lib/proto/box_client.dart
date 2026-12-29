// box_client.dart -- the WCUE LED protocol from the app's side
// (WCUE_PROTOCOL.md): one WebSocket to the box, hello / welcome /
// snapshot, pushes applied to a local copy of the state (a gap in the
// revisions asks for a new snapshot), commands with replies, faders as
// binary frames (at most 50 / s), ping / pong, reconnect by itself.
//
// For Wi-Fi: a link that goes silent (the box pings every 5 s) counts as
// lost after [silence] and is opened again; back on the same box start
// (its epoch) the app asks to resume at its revision, and the box sends
// only the changes it missed instead of the whole show.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'box_state.dart';
import 'local_box.dart';

const int kProtoVersion = 1;

/// The connection under the client; a WebSocket, or a fake in the tests.
abstract class BoxLink {
  Stream<dynamic> get incoming;
  void send(Object data); // String (JSON) or Uint8List (binary frame)
  Future<void> close();
}

class WebSocketLink implements BoxLink {
  final WebSocketChannel _ch;
  WebSocketLink._(this._ch);

  static Future<BoxLink> open(Uri uri) async {
    final ch = WebSocketChannel.connect(uri);
    await ch.ready;
    return WebSocketLink._(ch);
  }

  @override
  Stream<dynamic> get incoming => _ch.stream;
  @override
  void send(Object data) => _ch.sink.add(data);
  @override
  Future<void> close() => _ch.sink.close();
}

typedef LinkOpener = Future<BoxLink> Function(Uri uri);

enum LinkState { idle, connecting, connected, lost }

/// One playback's fast state (binary frame 0x02).
class LiveLevel {
  final int pb, level, speed, cue, flags;
  const LiveLevel(this.pb, this.level, this.speed, this.cue, this.flags);
  bool get running => flags & 1 != 0;
  bool get flashing => flags & 2 != 0;
  bool get fading => flags & 4 != 0;
}

/// A reply the box sent for a command ({"t":"ok"} or {"t":"err",...}).
class BoxReply {
  final bool ok;
  final String code, field;
  const BoxReply.ok()
      : ok = true,
        code = '',
        field = '';
  const BoxReply.err(this.code, [this.field = '']) : ok = false;

  /// Nothing heard: the box may have done it all the same.
  bool get noAnswer => code == 'timeout' || code == 'lost';
}

/// The box's PIN for its HTTP writes; X-DLED-PIN is all that boxes of 2.1.6
/// and before know.
Map<String, String> pinHeaders(String? pin) => pin == null ? const {} : {'X-WCUE-PIN': pin, 'X-DLED-PIN': pin};

class BoxClient extends ChangeNotifier {
  /// [localOpener]: the built-in box (THIS DEVICE, local_box.dart); a fake in the tests.
  BoxClient(
      {LinkOpener? opener,
      Future<BoxLink> Function()? localOpener,
      Future<(int, String)> Function(String method, String path, String? body)? localApi,
      this._boxApi,
      this.clientName = 'WCUE LED app',
      this.appVersion = '2.0.0',
      this.silence = const Duration(seconds: 12)})
      : _opener = opener ?? WebSocketLink.open,
        _localOpener = localOpener ?? openLocalBox,
        _localApi = localApi ?? callLocalApi;

  final LinkOpener _opener;
  final Future<BoxLink> Function() _localOpener;
  final Future<(int, String)> Function(String method, String path, String? body) _localApi;
  final Future<(int, String)> Function(String method, String path, String? body)? _boxApi; // the tests' box
  final String clientName, appVersion;

  /// Nothing heard from the box this long: the link is lost (it pings every 5 s).
  final Duration silence;
  Timer? _watch;
  DateTime _heard = DateTime.now();
  int? _epoch; // the box start the state came from: a reconnect resumes into it

  final state = BoxState();
  Map<String, dynamic> box = {};
  List<String> caps = [];
  LinkState linkState = LinkState.idle;
  String host = '';

  /// The last error the box sent without a command waiting for it (shown
  /// where it belongs, never as a pop-up).
  BoxReply? lastError;

  /// Fast data from the box: playback levels, DMX of universe 1 when asked.
  final Map<int, LiveLevel> live = {};
  final Map<int, Uint8List> dmx = {};

  /// The mic's meters (0x05): volume, peak, beat, 16 bands (0-255).
  int volume = 0, peak = 0, beat = 0;
  int peakHz = 0;      // the main pitch (0x05, newer boxes)
  double agcGain = 1;  // the AGC's gain now

  /// A matrix's live view from its node (0x04): width, height, RGB bytes.
  final Map<int, (int, int, Uint8List)> views = {};
  List<int> bands = List.filled(16, 0);

  // R118: the PIN this client unlocked PATCH / OPTIONS with (sent again
  // after a reconnect)
  String? _pin;

  /// The PIN this client unlocked with: the HTTP uploads send it
  /// ([pinHeaders]), the box takes no show, backup or update without it.
  String? get pin => _pin;

  /// True when PATCH and OPTIONS may be used (no PIN on the box, or this
  /// client gave it).
  bool get unlocked => state.get('box/pinSet') != true || _pin != null;

  /// Tries a PIN; true when the box takes it.
  Future<bool> unlock(String pin) async {
    final r = await command({'t': 'pin', 'pin': pin});
    if (r.ok) {
      _pin = pin;
      notifyListeners();
    }
    return r.ok;
  }

  /// Forgets the PIN: PATCH and OPTIONS ask it again (END USER goes on).
  void lock() {
    _pin = null;
    notifyListeners();
  }

  // EDIT pages open on this client: the box shows the programmer while > 0
  int _editing = 0;
  Map<String, dynamic>? _sub2; // the last subscription, again after a reconnect

  /// EDIT (or one of its pages) opened / closed: the programmer shows on the
  /// output only while some client has EDIT open (as Classic).
  void editing(bool on) {
    final was = _editing > 0;
    _editing = (_editing + (on ? 1 : -1)).clamp(0, 99);
    if ((_editing > 0) != was) _sendJson({'t': 'edit', 'on': _editing > 0});
  }

  BoxLink? _link;
  StreamSubscription<dynamic>? _sub;
  int _nextId = 1;
  final Map<int, Completer<BoxReply>> _waiting = {};
  final Map<int, Completer<Map<String, dynamic>?>> _libWaiting = {};

  /// The box keeps a fixture library apart from the show (caps `lib`,
  /// WCUE_PROTOCOL.md 5): [lib] asks it.
  bool get hasLib => caps.contains('lib');

  /// How many universes have an XLR on the box, from universe 1 (caps
  /// `xlr:2`: 1 and 2; not told: 1).
  int get xlrs {
    for (final cap in caps) {
      if (cap.startsWith('xlr:')) return int.tryParse(cap.substring(4)) ?? 1;
    }
    return 1;
  }

  /// The box talks RDM on its DMX port(s) (caps `rdm`, WCUE_PROTOCOL.md 5):
  /// [rdmCommand] finds, identifies and sets the fixtures on the line.
  bool get hasRdm => caps.contains('rdm');

  /// The box's RDM list as it last told it ({"busy":..,"devices":[...]});
  /// null until asked (`get`) or told.
  Map<String, dynamic>? rdm;

  /// An RDM command: `get`, `find`, `identify` (uid, on), `set` (uid, addr,
  /// mode). The list itself arrives in [rdm].
  Future<BoxReply> rdmCommand(Map<String, dynamic> m) => command({'t': 'rdm', ...m});

  /// The box library's revision and the makers its last change touched
  /// (libChanged): BoxLibrary drops what it read of them.
  int libRev = 0;
  Set<String> libChangedMakers = {};
  bool _wanted = false; // reconnect when the link drops
  int _backoff = 1;
  Timer? _retry;
  // the link in use: each open counts up; a link of an older open (a box
  // left for another, a connect that answered too late) is closed and
  // nothing of it reaches the state
  int _gen = 0;
  bool _askedSnapshot = false; // a gap: the snapshot asked for, not here yet

  // faders: the newest value per (pb, kind), sent at most every 20 ms
  final Map<(int, int), int> _faders = {};
  Timer? _faderTimer;

  bool get connected => linkState == LinkState.connected;

  /// On the box built into the app (THIS DEVICE), not a WCUE LED Box.
  bool get isLocal => host == kThisDevice;

  /// The box's HTTP API (GET / PUT /api/show, /api/backup ...): the status
  /// and the body; the built-in box's goes through local_box.dart.
  Future<(int, String)> api(String method, String path, {String? body}) async {
    if (isLocal) return _localApi(method, path, body);
    if (_boxApi != null) return _boxApi(method, path, body);
    final uri = Uri.parse('http://$host$path');
    final headers = {if (body != null) 'Content-Type': 'application/json', ...pinHeaders(_pin)};
    final r = switch (method) {
      'PUT' => await http.put(uri, body: body, headers: headers),
      'POST' => await http.post(uri, body: body, headers: headers),
      _ => await http.get(uri, headers: headers),
    };
    return (r.statusCode, utf8.decode(r.bodyBytes, allowMalformed: true));
  }

  /// Connects to `ws://<host>/ws` and keeps the connection (reconnects with
  /// 1, 2, 4 ... 10 s waits) until [disconnect].
  Future<void> connect(String host) async {
    _retry?.cancel();
    _gen++;
    await _drop(LinkState.connecting); // the link to this or another box before
    if (host != this.host) _epoch = null; // another box: its whole state
    this.host = host;
    _wanted = true;
    _backoff = 1;
    await _open();
  }

  Future<void> disconnect() async {
    _wanted = false;
    _retry?.cancel();
    _gen++;
    await _drop(LinkState.idle);
  }

  Future<void> _open() async {
    final gen = ++_gen;
    linkState = LinkState.connecting;
    notifyListeners();
    final Future<BoxLink> opening = isLocal ? _localOpener() : _opener(Uri.parse('ws://$host/ws'));
    try {
      final link = await opening.timeout(const Duration(seconds: 5));
      if (gen != _gen) {
        // connect / disconnect meanwhile: this link is not wanted any more
        unawaited(link.close().catchError((_) {}));
        return;
      }
      _link = link;
      _askedSnapshot = false;
      _heard = DateTime.now();
      _sub = link.incoming.listen((m) {
        if (gen != _gen) return;
        _heard = DateTime.now();
        _onMessage(m);
      }, onDone: () => _lost(gen), onError: (_) => _lost(gen));
      // a silent link (Wi-Fi gone without a close): lost, opened again
      _watch?.cancel();
      _watch = Timer.periodic(const Duration(seconds: 2), (_) {
        if (gen == _gen && DateTime.now().difference(_heard) > silence) _lost(gen);
      });
      final now = DateTime.now();
      _sendJson({
        't': 'hello', 'app': 'WCUE LED', 'ver': appVersion, 'proto': kProtoVersion, 'client': clientName,
        // the box has no clock: the time of day (Scrolling Text #TIME, show file dates)
        'time': now.millisecondsSinceEpoch ~/ 1000, 'tz': now.timeZoneOffset.inMinutes,
        // back on the same box start: only what was missed
        if (_epoch != null && state.rev > 0) 'resume': {'epoch': _epoch, 'rev': state.rev},
      });
    } catch (_) {
      // too late: a link that opens after the 5 s is closed again
      unawaited(opening.then((l) => l.close()).catchError((_) {}));
      _lost(gen);
    }
  }

  // a link of open [gen] ended (an older one's end changes nothing)
  void _lost(int gen) {
    if (gen != _gen) return;
    _gen++;
    _drop(LinkState.lost);
    if (!_wanted) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _backoff), _open);
    _backoff = (_backoff * 2).clamp(1, 10);
  }

  Future<void> _drop(LinkState s) async {
    _watch?.cancel();
    _watch = null;
    await _sub?.cancel();
    _sub = null;
    final l = _link;
    _link = null;
    if (l != null) {
      try {
        await l.close();
      } catch (_) {}
    }
    for (final c in _waiting.values) {
      if (!c.isCompleted) c.complete(const BoxReply.err('lost'));
    }
    _waiting.clear();
    for (final c in _libWaiting.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _libWaiting.clear();
    linkState = s;
    notifyListeners();
  }

  // --- incoming ---------------------------------------------------------------

  void _onMessage(dynamic m) {
    if (m is String) {
      final msg = jsonDecode(m);
      if (msg is Map<String, dynamic>) _onJson(msg);
    } else if (m is List<int>) {
      _onBinary(m is Uint8List ? m : Uint8List.fromList(m));
    }
  }

  void _onJson(Map<String, dynamic> msg) {
    switch (msg['t']) {
      case 'welcome':
        box = (msg['box'] as Map?)?.cast<String, dynamic>() ?? {};
        caps = ((msg['caps'] as List?) ?? []).map((e) => '$e').toList();
        rdm = null; // this box's list comes when asked
        _epoch = (msg['epoch'] as num?)?.toInt(); // (no "resume": a snapshot follows)
        linkState = LinkState.connected;
        _backoff = 1;
        if (_editing > 0) _sendJson({'t': 'edit', 'on': true});
        if (_pin != null) _sendJson({'t': 'pin', 'pin': _pin});
        if (_sub2 != null) _sendJson(_sub2!);
        notifyListeners();
      case 'snapshot':
        _askedSnapshot = false;
        state.root = (msg['state'] as Map?)?.cast<String, dynamic>() ?? {};
        state.rev = (msg['rev'] as num?)?.toInt() ?? 0;
        notifyListeners();
      case 'changed':
        final rev = (msg['rev'] as num?)?.toInt() ?? 0;
        if (rev <= state.rev) return; // already in the snapshot
        if (rev != state.rev + 1) {
          // a push went missing: the whole state again (once, until it is here)
          if (!_askedSnapshot) _sendJson({'t': 'get', 'what': 'snapshot'});
          _askedSnapshot = true;
          return;
        }
        state.apply('${msg['path']}', msg['v']);
        state.rev = rev;
        notifyListeners();
      case 'ping':
        _sendJson({'t': 'pong'});
      case 'lib':
        final id = (msg['id'] as num?)?.toInt();
        final w = id == null ? null : _libWaiting.remove(id);
        if (w != null && !w.isCompleted) w.complete(msg);
      case 'rdm': // the list (a reply to any rdm command, or a change)
        if (msg['devices'] is List) {
          rdm = {'busy': msg['busy'] == true, 'devices': msg['devices']};
        }
        final rid = (msg['id'] as num?)?.toInt();
        final rw = rid == null ? null : _waiting.remove(rid);
        if (rw != null && !rw.isCompleted) rw.complete(const BoxReply.ok());
        notifyListeners();
      case 'libChanged':
        libRev = (msg['rev'] as num?)?.toInt() ?? libRev;
        libChangedMakers = {for (final m in (msg['makers'] as List?) ?? const []) '$m'};
        notifyListeners();
      case 'ok':
      case 'err':
        final lid = (msg['id'] as num?)?.toInt();
        final lw = msg['t'] == 'err' && lid != null ? _libWaiting.remove(lid) : null;
        if (lw != null) {
          if (!lw.isCompleted) lw.complete({'t': 'err', 'code': msg['code'] ?? ''});
          return;
        }
        final reply =
            msg['t'] == 'ok' ? const BoxReply.ok() : BoxReply.err('${msg['code'] ?? ''}', '${msg['field'] ?? ''}');
        final id = (msg['id'] as num?)?.toInt();
        final waiting = id == null ? null : _waiting.remove(id);
        if (waiting != null) {
          waiting.complete(reply);
        } else if (!reply.ok) {
          lastError = reply;
          notifyListeners();
        }
    }
  }

  void _onBinary(Uint8List d) {
    if (d.isEmpty) return;
    final b = ByteData.sublistView(d);
    switch (d[0]) {
      case 0x02: // live: rev u32, count u16, entries of 9 bytes
        if (d.length < 7) return;
        final n = b.getUint16(5, Endian.little);
        for (var i = 0; i < n && 7 + i * 9 + 9 <= d.length; i++) {
          final o = 7 + i * 9;
          final pb = b.getUint16(o, Endian.little);
          live[pb] = LiveLevel(pb, b.getUint16(o + 2, Endian.little), b.getInt16(o + 4, Endian.little),
              b.getUint16(o + 6, Endian.little), d[o + 8]);
        }
        notifyListeners();
      case 0x03: // DMX: universe u8 + 512
        if (d.length >= 514) {
          dmx[d[1]] = Uint8List.sublistView(d, 2, 514);
          notifyListeners();
        }
      case 0x04: // matrix view: matrix, width, height, RGB
        if (d.length >= 4 && d.length >= 4 + d[2] * d[3] * 3) {
          views[d[1]] = (d[2], d[3], Uint8List.sublistView(d, 4, 4 + d[2] * d[3] * 3));
          notifyListeners();
        }
      case 0x05: // audio: volume, peak, beat, 16 bands
        if (d.length >= 20) {
          volume = d[1];
          peak = d[2];
          beat = d[3];
          bands = d.sublist(4, 20);
          if (d.length >= 23) {
            peakHz = d[20] | d[21] << 8;
            agcGain = d[22] / 10;
          }
          notifyListeners();
        }
    }
  }

  // --- outgoing ---------------------------------------------------------------

  void _sendJson(Map<String, dynamic> m) => _link?.send(jsonEncode(m));

  /// Sends a command and waits for the box's ok / err: 5 s at most, a minute
  /// for a show file (the box writes a big one for seconds). The change
  /// itself arrives as a push and updates [state].
  Future<BoxReply> command(Map<String, dynamic> m) {
    if (_link == null) return Future.value(const BoxReply.err('lost'));
    final id = _nextId++;
    final c = Completer<BoxReply>();
    _waiting[id] = c;
    _sendJson({...m, 'id': id});
    return c.future.timeout(Duration(seconds: m['t'] == 'show' ? 60 : 5), onTimeout: () {
      _waiting.remove(id);
      return const BoxReply.err('timeout');
    });
  }

  /// A `lib` command (makers / models / get / add): the box's reply
  /// ({"t":"lib",...} or {"t":"err","code":...}); null when the box is gone
  /// or did not answer within [secs].
  Future<Map<String, dynamic>?> lib(Map<String, dynamic> m, {int secs = 10}) {
    if (_link == null) return Future.value(null);
    final id = _nextId++;
    final c = Completer<Map<String, dynamic>?>();
    _libWaiting[id] = c;
    _sendJson({'t': 'lib', ...m, 'id': id});
    return c.future.timeout(Duration(seconds: secs), onTimeout: () {
      _libWaiting.remove(id);
      return null;
    });
  }

  /// A command without waiting for its reply (GO, FLASH ...).
  void send(Map<String, dynamic> m) => _sendJson(m);

  Future<BoxReply> set(String path, Map<String, dynamic> v) => command({'t': 'set', 'path': path, 'v': v});
  Future<BoxReply> del(String path) => command({'t': 'del', 'path': path});

  /// Playback fader (kind 0) or speed knob (kind 1), 0..1. Coalesced.
  void fader(int pb, double value, {int kind = 0}) {
    _faders[(pb, kind)] = (value.clamp(0.0, 1.0) * 65535).round();
    _faderTimer ??= Timer(const Duration(milliseconds: 20), _flushFaders);
  }

  /// The master, 0..1: the level of all output. Coalesced.
  void master(double value) {
    _master = (value.clamp(0.0, 1.0) * 65535).round();
    _masterTimer ??= Timer(const Duration(milliseconds: 40), () {
      _masterTimer = null;
      _sendJson({'t': 'master', 'v': _master});
    });
  }

  int _master = 65535;
  Timer? _masterTimer;

  void _flushFaders() {
    _faderTimer = null;
    if (_faders.isEmpty || _link == null) return;
    final b = BytesBuilder();
    final head = ByteData(3)
      ..setUint8(0, 0x01)
      ..setUint16(1, _faders.length, Endian.little);
    b.add(head.buffer.asUint8List());
    _faders.forEach((k, v) {
      final e = ByteData(5)
        ..setUint16(0, k.$1, Endian.little)
        ..setUint8(2, k.$2)
        ..setUint16(3, v, Endian.little);
      b.add(e.buffer.asUint8List());
    });
    _faders.clear();
    _link?.send(b.toBytes());
  }

  /// Which fast data this client wants (WCUE_PROTOCOL.md 6).
  void subscribe({bool live = true, List<int> dmx = const [], String view = '', bool audio = false}) {
    _sub2 = {'t': 'sub', 'live': live, 'dmx': dmx, 'view': view, 'audio': audio};
    _sendJson(_sub2!);
  }

  @override
  void dispose() {
    _wanted = false;
    _retry?.cancel();
    _watch?.cancel();
    _faderTimer?.cancel();
    _masterTimer?.cancel();
    _sub?.cancel();
    _link?.close();
    super.dispose();
  }
}
