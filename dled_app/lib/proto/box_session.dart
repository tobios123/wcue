// box_session.dart -- which box the app works on (DLED2_UX_FLOW.md 2.1):
// THIS DEVICE (the box built into the app, local_box.dart) or a DLED Box on
// the network. Windows and Android start on THIS DEVICE, so a show is made
// without a box, and look for the box they used last: when it answers and
// nothing needs asking, they go to it. OPTIONS > BOX & NODES picks another.
//
// Going from THIS DEVICE to a box whose show this device's differs from
// asks first (in OPTIONS, no pop-up): KEEP BOX SHOW, or SEND MY SHOW (the
// box's show is saved as a show file on the box first, then this device's
// show replaces it). What was the same after that is remembered (a digest
// of this device's show), so the same show is not asked about again.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'box_client.dart';
import 'local_box.dart';
import 'lib_sums.dart';

class BoxSession extends ChangeNotifier {
  BoxSession(this.client, {this.persist = true, Future<bool> Function(String host)? probe})
    : _probe = probe ?? _wsProbe {
    client.addListener(_onClient);
  }

  /// The app's one session (main.dart); OPTIONS > BOX & NODES uses it.
  static BoxSession? instance;

  final BoxClient client;
  final bool persist;
  final Future<bool> Function(String host) _probe;

  static const _lastKey = 'dled.box.last', _lastNameKey = 'dled.box.lastName', _syncedKey = 'dled.device.synced';

  /// The box used last ('' = none) and its name.
  String lastHost = '', lastName = '';

  /// A box this device's show would replace: OPTIONS asks KEEP BOX SHOW /
  /// SEND MY SHOW (null: nothing to ask).
  String? asking;

  /// What the last step did or why it did not ('' = nothing to say).
  String status = '';

  String _synced = ''; // the digest of this device's show when it was last the same as a box's
  String? _pending; // this device's show, on its way to [asking] or the box after SEND
  bool _wasConnected = false;

  Future<void> _load() async {
    if (!persist) return;
    try {
      final p = await SharedPreferences.getInstance();
      lastHost = p.getString(_lastKey) ?? '';
      lastName = p.getString(_lastNameKey) ?? '';
      _synced = p.getString(_syncedKey) ?? '';
    } catch (_) {}
  }

  Future<void> _save() async {
    if (!persist) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_lastKey, lastHost);
      await p.setString(_lastNameKey, lastName);
      await p.setString(_syncedKey, _synced);
    } catch (_) {}
  }

  /// At the start: THIS DEVICE at once ([box]: that box instead, e.g. the
  /// Windows app's --box), then the box used last when it answers.
  Future<void> start({String? box}) async {
    await _load();
    if (box != null) {
      await client.connect(box);
      return;
    }
    await client.connect(kThisDevice);
    if (lastHost.isEmpty) return;
    if (!await _probe(lastHost)) return;
    // only when nothing needs asking: else it waits in OPTIONS until chosen
    if (client.isLocal && !await _needsAsking()) await _go(lastHost);
  }

  /// To THIS DEVICE.
  Future<void> useDevice() async {
    asking = null;
    _pending = null;
    status = '';
    if (!client.isLocal) await client.connect(kThisDevice);
    notifyListeners();
  }

  /// To the box at [host]. From THIS DEVICE with a show the box may lack,
  /// [send] says what happens to it: null asks first ([asking]).
  Future<void> useBox(String host, {bool? send}) async {
    host = host.trim();
    if (host.isEmpty || host == kThisDevice) return useDevice();
    status = '';
    if (client.isLocal && client.connected) {
      if (send == null && await _needsAsking()) {
        asking = host;
        notifyListeners();
        return;
      }
      if (send == true) _pending ??= await _deviceShow();
      if (send == false) {
        final s = _pending ?? await _deviceShow();
        if (s != null) _synced = _digest(s);
        _pending = null;
        unawaited(_save());
      }
    }
    if (send != true) _pending = null;
    asking = null;
    await _go(host);
  }

  /// No box after all: stays on THIS DEVICE.
  void cancelAsk() {
    asking = null;
    _pending = null;
    notifyListeners();
  }

  Future<void> _go(String host) async {
    notifyListeners();
    await client.connect(host);
  }

  // the box answered: remember it; SEND MY SHOW goes now
  void _onClient() {
    final now = client.connected && !client.isLocal && client.box.isNotEmpty;
    if (now && !_wasConnected) {
      lastHost = client.host;
      lastName = '${client.box['name'] ?? ''}';
      unawaited(_save());
      final s = _pending;
      _pending = null;
      if (s != null) unawaited(_send(s));
    }
    _wasConnected = now;
  }

  Future<void> _send(String show) async {
    // the box's own show first into a show file on the box, so nothing is lost
    var r = await client.command({'t': 'show', 'do': 'save'});
    if (!r.ok) r = await client.command({'t': 'show', 'do': 'save_as', 'name': 'Box show'});
    if (!r.ok) {
      status = 'SEND MY SHOW: the box could not keep its own show (${r.code}); nothing sent';
      notifyListeners();
      return;
    }
    final (code, _) = await client.api('PUT', '/api/show', body: show);
    if (code == 200) {
      _synced = _digest(show);
      status = '';
      unawaited(_save());
    } else {
      status = code == 403
          ? 'SEND MY SHOW: the box has a PIN; unlock it, then use IMPORT'
          : 'SEND MY SHOW: the box said $code';
    }
    notifyListeners();
  }

  // THIS DEVICE's show: worth asking about when it has something in it and
  // is not the one that was the same as a box's last time
  Future<bool> _needsAsking() async {
    final s = await _deviceShow();
    if (s == null || _empty(s)) return false;
    _pending = s;
    return _digest(s) != _synced;
  }

  Future<String?> _deviceShow() async {
    if (!client.isLocal) return null;
    final (code, body) = await client.api('GET', '/api/show');
    return code == 200 ? body : null;
  }

  static bool _empty(String show) {
    try {
      final m = jsonDecode(show) as Map;
      bool none(Object? v) => v == null || (v is Map && v.isEmpty) || (v is List && v.isEmpty);
      return none(m['fixtures']) && none(m['playbacks']) && none(m['matrices']);
    } catch (_) {
      return true;
    }
  }

  // the show without what changes on its own (SAVE clears dirty)
  static String _digest(String show) {
    try {
      final m = Map<String, dynamic>.of(jsonDecode(show) as Map<String, dynamic>)..remove('dirty');
      return libHash(m);
    } catch (_) {
      return '';
    }
  }

  static Future<bool> _wsProbe(String host) async {
    try {
      final l = await WebSocketLink.open(Uri.parse('ws://$host/ws')).timeout(const Duration(seconds: 3));
      await l.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    client.removeListener(_onClient);
    super.dispose();
  }
}
