// OPTIONS (WCUE_UX_FLOW.md 2.7): tabs in the top bar.
//  - SHOW FILES: the shows kept on the box (NEW, OPEN, SAVE, SAVE AS,
//    RENAME, REMOVE) and EXPORT / IMPORT of the show as a JSON file. On
//    THIS DEVICE (the box built into the app): the shows kept in the app.
//    SYNCED SHOWS: the ones published on GitHub, by place (synced_shows.dart).
//  - CONNECTION (Windows / Android): THIS DEVICE or a WCUE LED Box on the
//    network (box_session.dart): the boxes found, an address, DISCONNECT.
//  - BOX & NODES: the box (name, IP, firmware, RESTART, IDENTIFY), the
//    random palette's timer, and the WCUE LED Nodes the box has found.
//  - DMX OUTPUTS: per universe XLR, Art-Net and sACN, with the DMX monitor.
//  - AUDIO: the mic settings (WLED's AudioReactive) and the live meters.
//  - INTERFACE: how the app looks, kept on this device (button_look.dart,
//    end_user_mode.dart); the Windows app: its own updates (app_update.dart).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/option_widgets.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'package:wcue_core/show_file.dart';

import '../import/classic_show.dart';
import '../proto/app_update.dart';
import '../proto/box_client.dart';
import '../proto/box_picker.dart';
import '../proto/box_session.dart';
import '../proto/button_look.dart';
import '../proto/discovery.dart';
import '../proto/end_user_mode.dart';
import '../proto/local_box.dart';
import '../proto/synced_shows.dart';
import 'patch_screen.dart';

class OptionsScreen extends StatefulWidget {
  final BoxClient client;
  /// [tab]: the tab to open on ('conn': CONNECTION, from the top bar's dot).
  final String tab;
  const OptionsScreen({super.key, required this.client, this.tab = 'shows'});

  @override
  State<OptionsScreen> createState() => _OptionsScreenState();
}

class _OptionsScreenState extends State<OptionsScreen> {
  late String _tab = widget.tab;
  String? _show; // the chosen show file
  List<SyncedPlace>? _synced; // SYNCED SHOWS; null: not read (no internet)
  SyncedShow? _syncedShow; // the chosen one of them
  String _working = ''; // a show file being opened or saved: "saving Friday"; no other one meanwhile
  int _univ = 1; // DMX OUTPUTS: the chosen universe (settings, channel view)
  String? _node; // BOX & NODES: the chosen node
  String _note = '';
  String _progress = ''; // firmware / web app upload
  bool _busy = false;
  Map? _update; // BOX & NODES: the box's /api/status "update"; null: it has no updates by itself
  // CONNECTION: the boxes found, the row chosen, looking now
  final List<FoundBox> _found = [];
  String? _conn;
  bool _looking = false, _canPick = false;

  BoxClient get c => widget.client;
  BoxSession? get _session => BoxSession.instance;

  @override
  void initState() {
    super.initState();
    _subscribe();
    _session?.addListener(_onSession);
    canPickBox().then((v) {
      if (mounted && v) setState(() => _canPick = true);
    });
    if (_tab == 'conn') _find(ask: false);
    if (_tab == 'box') _loadUpdate();
    if (_tab == 'shows') _loadSynced();
  }

  // the dot here: to CONNECTION (BOX & NODES on the web app)
  void _toConnection() {
    final id = _session != null && localBoxAvailable ? 'conn' : 'box';
    if (_tab == id) return;
    setState(() => _tab = id);
    _subscribe();
    if (id == 'conn' && _found.isEmpty && !_looking) _find(ask: false);
    if (id == 'box') _loadUpdate();
  }

  Future<void> _loadUpdate() async {
    Map? u;
    try {
      if (!c.isLocal) {
        final (code, body) = await c.api('GET', '/api/status');
        if (code == 200) u = (jsonDecode(body) as Map)['update'] as Map?;
      }
    } catch (_) {} // an older box, or none: no setting
    if (mounted) setState(() => _update = u?['channel'] == null ? null : u);
  }

  Future<void> _setUpdates(String channel) async {
    var note = '';
    try {
      final (code, _) = await c.api('POST', '/api/update?channel=$channel');
      if (code != 200) note = 'automatic updates: not set ($code)';
    } catch (e) {
      note = 'automatic updates: not set';
    }
    if (mounted) setState(() => _note = note);
    await _loadUpdate();
  }

  static String _updateNote(Map u) => switch ((u['channel'], u['state'])) {
        ('off', _) => 'new versions only come by hand',
        ('test', _) => 'this box takes test releases',
        (_, 'loading') => 'installing ${u['version'] ?? 'a new version'}: the lights may stop for a few minutes',
        (_, 'ready') => '${u['version'] ?? 'a new version'} is in, the box restarts',
        (_, 'web app') => 'installing the web app of ${u['version'] ?? 'the new version'}',
        (_, 'refused') => '${u['version'] ?? 'the new version'} did not work on this box, it stays on this one',
        (_, 'failed') => 'could not get a new version, the box looks again when it starts',
        (_, 'current') => 'up to date',
        _ => 'the box looks for a new version each time it starts',
      };

  void _onSession() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _session?.removeListener(_onSession);
    c.subscribe(); // back to the playback levels only
    super.dispose();
  }

  void _subscribe() => c.subscribe(dmx: _tab == 'outputs' ? [_univ] : const [], audio: _tab == 'audio');

  Future<void> _do(Future<BoxReply> f) async {
    final r = await f;
    if (mounted) setState(() => _note = r.ok ? '' : '${r.code}${r.field.isNotEmpty ? ': ${r.field}' : ''}');
  }

  // a show file command: a big show takes the box seconds, so LOADED NOW says
  // what it is doing and the buttons wait
  Future<void> _file(String doing, Map<String, dynamic> m) => _work(doing, () async {
        final r = await c.command({'t': 'show', ...m});
        return r.ok
            ? ''
            : r.noAnswer
                ? 'The box did not answer: look at the list and LOADED NOW before trying again.'
                : '${r.code}${r.field.isNotEmpty ? ': ${r.field}' : ''}';
      });

  Future<void> _work(String doing, Future<String> Function() f) async {
    if (_working.isNotEmpty) return;
    setState(() {
      _working = doing;
      _note = '';
    });
    var note = 'that did not work';
    try {
      note = await f();
    } finally {
      if (mounted) {
        setState(() {
          _working = '';
          _note = note;
        });
      }
    }
  }

  Future<void> _setPin() async {
    final n = await _ask('BOX PIN (EMPTY: NONE)', '');
    if (n == null) return;
    if (n.length > 12) {
      if (mounted) setState(() => _note = 'at most 12 characters');
      return;
    }
    await _do(c.command({'t': 'box', 'do': 'pin', 'pin': n}));
    if (n.isNotEmpty) await c.unlock(n);
  }

  static String _date(Object? epoch) {
    if (epoch is! num || epoch <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(epoch.toInt() * 1000);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  static String _kb(Object? bytes) =>
      bytes is num && bytes > 0 ? (bytes < 1024 ? '${bytes.toInt()} B' : '${(bytes / 1024).toStringAsFixed(1)} kB') : '';

  Future<String?> _ask(String title, String initial) async {
    String? out;
    await showDialog<void>(
        context: context, builder: (_) => NameDialog(title: title, initial: initial, onOk: (v) => out = v));
    return out;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          AppButton tab(String l, String id, [double w = 110]) => AppButton(l, width: w, lit: _tab == id, onTap: () {
                setState(() => _tab = id);
                _subscribe();
                if (id == 'conn' && _found.isEmpty && !_looking) _find(ask: false);
                if (id == 'box') _loadUpdate();
                if (id == 'shows') _loadSynced();
              });
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  onDot: _toConnection,
                  left: [
                    // as on every page: PATCH / OPTIONS top left; OPTIONS again: back to PLAYBACK
                    AppButton('PATCH',
                        onTap: () => Navigator.of(context)
                            .pushReplacement(MaterialPageRoute(builder: (_) => PatchScreen(client: c)))),
                    AppButton('OPTIONS', lit: true, onTap: () => Navigator.of(context).pop()),
                  ],
                  right: [AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop())],
                ),
                // the sections, one row below
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AppButtonGroup(children: [
                      tab('SHOW FILES', 'shows'),
                      if (_session != null && localBoxAvailable) tab('CONNECTION', 'conn', 120),
                      tab(c.isLocal ? 'THIS DEVICE' : 'BOX & NODES', 'box'),
                      tab('DMX OUTPUTS', 'outputs'),
                      tab('AUDIO', 'audio', 80),
                      tab('INTERFACE', 'ui'),
                    ]),
                  ),
                ),
                if (_note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 8, 4),
                    child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(_note, style: const TextStyle(color: Color(0xFFFF5050), fontSize: 12))),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: switch (_tab) {
                      'box' => _box(),
                      'conn' => _connection(),
                      'outputs' => _outputs(),
                      'audio' => _audio(),
                      'ui' => _interface(),
                      _ => _shows(),
                    },
                  ),
                ),
              ]),
            ),
          );
        },
      );

  // --- SHOW FILES ---------------------------------------------------------------------

  Future<void> _loadSynced() async {
    final l = await SyncedShows.instance.list();
    if (mounted && l != null) setState(() => _synced = l);
  }

  Future<void> _openSynced(SyncedShow s) => _work(
      'opening ${s.name}',
      () => SyncedShows.instance.open(c, s, step: () {
            if (mounted) setState(() => _working = 'saving ${s.name}');
          }));

  // a place's name above its shows; [group]: an event or a room in it
  Widget _placeRow(String name, {bool group = false}) => Container(
        height: group ? 30 : 32,
        padding: EdgeInsets.only(left: group ? 26 : 10, right: 10),
        color: group ? const Color(0xFF1B2634) : const Color(0xFF223044),
        alignment: Alignment.centerLeft,
        child: Text(name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppColors.text, fontSize: group ? 13 : 14, fontWeight: FontWeight.bold)),
      );

  Widget _shows() {
    final shows = [for (final s in c.state.list('box/shows')) '$s'];
    final cur = '${c.state.get('show/name') ?? 'Untitled'}';
    final dirty = c.state.get('show/dirty') == true;
    final has = _show != null && shows.contains(_show);
    final synced = _syncedShow;
    final free = _working.isEmpty;
    final fixtures = c.state.obj('fixtures');
    final screens = fixtures.values.where((f) => f is Map && f['matrix'] != null).length;
    final cues = c.state.obj('playbacks').values.fold<int>(0, (n, p) => n + ((p is Map ? p['cues'] as List? : null)?.length ?? 0));
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: _showLists(shows, cur)),
          optHead('LOADED NOW', top: 8),
          AppPanel(
            padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '$cur${dirty ? ' (changed)' : ''} - ${fixtures.length - screens} fixtures, $screens screens, '
                  '${c.state.obj('playbacks').length} playbacks, $cues cues',
                  style: const TextStyle(color: AppColors.text, fontSize: 13)),
              const SizedBox(height: 6),
              if (!free)
                Text('$_working ...',
                    style: const TextStyle(color: AppColors.text, fontSize: 13, fontWeight: FontWeight.bold))
              else
                optNote(c.isLocal
                  ? 'THIS DEVICE: the app saves by itself 2 s after a change; SAVE AS makes a copy. '
                      'CONNECTION takes it to a box.'
                  : 'The box saves by itself 2 s after a change; SAVE AS makes a copy.'),
            ]),
          ),
          if (!c.isLocal)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text('WCUE LED box firmware ${c.state.get('box/fw') ?? ''}',
                  style: const TextStyle(color: Color(0xFF8A8A8A), fontSize: 14)),
            ),
        ]),
      ),
      const SizedBox(width: 8),
      FunctionColumn(
        hint: 'IMPORT takes a WCUE LED file or a Classic / LPU .show. BACKUP: ${c.isLocal ? 'this device' : 'the box'} with every show.',
        groups: [
          [
            fnButton('NEW', !free ? null : () async {
              final n = await _ask('NEW SHOW', 'Untitled');
              if (n != null) _file('making $n', {'do': 'new', 'name': n});
            }),
            fnButton(
                'OPEN',
                !free
                    ? null
                    : synced != null
                        ? () => _openSynced(synced)
                        : has
                            ? () => _file('opening $_show', {'do': 'open', 'name': _show})
                            : null),
            fnButton('SAVE', free ? () => _file('saving $cur', {'do': 'save'}) : null),
            fnButton('SAVE AS', !free ? null : () async {
              final n = await _ask('SAVE SHOW AS', cur);
              if (n != null) _file('saving $n', {'do': 'save_as', 'name': n});
            }),
            fnButton(
                'RENAME',
                has && free
                    ? () async {
                        final n = await _ask('RENAME SHOW', _show!);
                        if (n != null) _file('renaming $_show', {'do': 'rename', 'name': _show, 'to': n});
                      }
                    : null),
            fnButton('REMOVE', has && free ? () => _file('removing $_show', {'do': 'remove', 'name': _show}) : null),
          ],
          [fnButton('EXPORT', _export), fnButton('IMPORT', _import)],
          [fnButton('BACKUP', _backup), fnButton('RESTORE', _restore)],
        ],
      ),
    ]);
  }

  // two lists, both in sight; on a low screen (a phone) one under the other
  Widget _showLists(List<String> shows, String cur) {
    final synced = _synced ?? const <SyncedPlace>[];
    final here = c.isLocal ? 'this device' : 'the box';
    Widget box(bool scroll) => OptList(
          scroll: scroll,
          empty: optNote('No shows saved on $here yet: SAVE AS keeps the current one.'),
          rows: shows.isEmpty
              ? const []
              : [
                  const OptRow([OptCell('NAME', 4), OptCell('SAVED', 3), OptCell('SIZE', 2)], header: true),
                  for (final s in shows)
                    OptRow(
                      [
                        OptCell('$s${s == cur ? '   (open)' : ''}', 4),
                        OptCell(_date(c.state.get('box/showDates/$s')), 3),
                        OptCell(_kb(c.state.get('box/showSizes/$s')), 2),
                      ],
                      selected: _show == s,
                      onTap: () => setState(() {
                        _show = s;
                        _syncedShow = null;
                      }),
                      onDoubleTap: () => _file('opening $s', {'do': 'open', 'name': s}),
                    ),
                ],
        );
    Widget net(bool scroll) => OptList(
          scroll: scroll,
          empty: optNote('Shows from the internet are listed here when there is a connection.'),
          rows: [
            for (final p in synced) ...[
              _placeRow(p.name),
              for (final MapEntry(key: group, value: list) in p.groups.entries) ...[
                if (group.isNotEmpty) _placeRow(group, group: true),
                for (final s in list)
                  OptRow(
                    [
                      OptCell(s.name, 4),
                      OptCell(_date(s.date), 3),
                      OptCell(shows.contains(s.name) ? 'on $here' : _kb(s.size), 2),
                    ],
                    leading: SizedBox(width: group.isEmpty ? 6 : 22),
                    selected: _syncedShow?.file == s.file,
                    onTap: () => setState(() {
                      _syncedShow = s;
                      _show = null;
                    }),
                    onDoubleTap: () {
                      setState(() {
                        _syncedShow = s;
                        _show = null;
                      });
                      _openSynced(s);
                    },
                  ),
              ],
            ],
          ],
        );
    final boxHead = optHead('SHOW FILES ON ${here.toUpperCase()}');
    final netHead = optHead('SYNCED SHOWS (INTERNET)', top: 8);
    return LayoutBuilder(builder: (context, size) {
      if (size.maxHeight < 330) {
        return ListView(padding: EdgeInsets.zero, children: [boxHead, box(false), netHead, net(false)]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        boxHead,
        Expanded(child: box(true)),
        netHead,
        if (synced.isEmpty) net(false) else Expanded(child: net(true)),
      ]);
    });
  }

  Uri _api(String p) => Uri.parse('http://${c.host}$p');
  // R118: the box's PIN with every upload (the box refuses them without it)
  Map<String, String> get _pinHeader => pinHeaders(c.pin);

  Future<void> _export() async {
    try {
      final (code, body) = await c.api('GET', '/api/show');
      if (code != 200) throw Exception('$code');
      final name = '${c.state.get('show/name') ?? 'show'}';
      await FilePicker.platform.saveFile(fileName: '$name.wcue.json', bytes: Uint8List.fromList(utf8.encode(body)));
      setState(() => _note = '');
    } catch (e) {
      setState(() => _note = 'export: $e');
    }
  }

  Future<void> _import() async {
    final f = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json', 'show'], withData: true);
    final bytes = f?.files.single.bytes;
    if (bytes == null) return;
    final file = f!.files.single.name;
    try {
      var body = '';
      var notes = <String>[];
      if (file.toLowerCase().endsWith('.show')) {
        // DLED Classic / LPU: converted here, with the box's library (R33, R34c)
        final name = file.substring(0, file.length - 5);
        final r = convertClassicShow(parseShow(utf8.decode(bytes, allowMalformed: true)),
            name: name.length > 32 ? name.substring(0, 32) : name, library: c.state.obj('library'));
        body = jsonEncode(r.show);
        notes = r.notes;
      } else {
        body = utf8.decode(bytes);
        jsonDecode(body); // a JSON file at all
      }
      final (code, _) = await c.api('PUT', '/api/show', body: body);
      setState(() => _note = code == 200
          ? (notes.isEmpty ? '' : 'imported $file: ${notes.join('; ')}')
          : 'import: the box said $code');
    } catch (e) {
      setState(() => _note = 'import: not a WCUE LED show (.json) or a Classic show (.show)');
    }
  }

  // --- CONNECTION ----------------------------------------------------------------------

  // the boxes on the network (UDP and mDNS, 3 s); [ask]: may ask for the
  // local network permission (Android), else only looks when allowed
  Future<void> _find({bool ask = true}) async {
    if (!canDiscover || _looking) return;
    if (!await localNetworkAllowed(ask: ask) || !mounted) return;
    setState(() {
      _looking = true;
      _found.clear();
    });
    await for (final b in discoverBoxes()) {
      if (mounted && b.role == 'box' && !_found.any((f) => f.address == b.address)) setState(() => _found.add(b));
    }
    if (mounted) setState(() => _looking = false);
  }

  Future<void> _pick() async {
    final b = await pickBox();
    if (b == null || !mounted) return;
    setState(() => _conn = b.address);
    _session?.useBox(b.address);
  }

  Future<void> _address() async {
    final n = await _ask('BOX ADDRESS (wcue.local or 192.168.1.40)', c.isLocal ? (_session?.lastHost ?? '') : c.host);
    if (n == null || n.trim().isEmpty) return;
    await localNetworkAllowed();
    setState(() => _conn = n.trim());
    _session?.useBox(n.trim());
  }

  static const _notInUse = Color(0xFF5A5E66); // a grey dot: there, not in use

  Widget _connection() {
    final ses = _session!;
    final here = c.isLocal ? kThisDevice : c.host;
    // the rows: THIS DEVICE, the boxes found, the box used last / now when not found
    final boxes = <(String, String, String)>[ // address, name, what
      for (final b in _found) (b.address, b.name, 'found  ${b.fw}'),
    ];
    void add(String host, String name, String what) {
      if (host.isNotEmpty && host != kThisDevice && !boxes.any((b) => b.$1 == host)) boxes.add((host, name, what));
    }

    if (!c.isLocal) add(c.host, '${c.box['name'] ?? c.host}', 'in use');
    add(ses.lastHost, ses.lastName.isEmpty ? ses.lastHost : ses.lastName, 'used last');
    final chosen = _conn ?? here;
    String state(String host) {
      if (host != here) return '';
      return switch (c.linkState) {
        LinkState.connected => 'IN USE',
        LinkState.connecting => 'CONNECTING',
        LinkState.lost => 'NO ANSWER',
        LinkState.idle => '',
      };
    }

    final asking = ses.asking;
    final askName = asking == null ? '' : boxes.where((b) => b.$1 == asking).map((b) => b.$2).firstOrNull ?? asking;
    final text = asking != null
        ? 'The show on this device ("${c.state.get('show/name') ?? 'Untitled'}") is not the one on $askName. '
            'KEEP BOX SHOW works on the box\'s show (this device keeps its own). SEND MY SHOW keeps the box\'s show as a '
            'show file on the box, then puts this device\'s show on it.'
        : ses.status.isNotEmpty
            ? ses.status
            : c.isLocal
                ? 'THIS DEVICE: shows are made and kept in the app, without a box (no light output). '
                    'Choose a box and CONNECT to work on it; DISCONNECT comes back here.'
                : c.linkState == LinkState.lost
                    ? 'No answer from ${c.host}: trying again. DISCONNECT goes back to THIS DEVICE.'
                    : 'On ${c.box['name'] ?? c.host}: everything in the app works on the box\'s show. '
                        'DISCONNECT goes back to THIS DEVICE (its own show).';
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          optHead(_looking ? 'WORK ON (looking for boxes ...)' : 'WORK ON'),
          Expanded(
            child: OptList(scroll: true, rows: [
              const OptRow([OptCell('NAME', 4), OptCell('ADDRESS', 3), OptCell('', 2), OptCell('', 2)],
                  header: true, leading: SizedBox(width: 9)),
              OptRow(
                [
                  const OptCell('THIS DEVICE', 4),
                  const OptCell('in the app, no box', 3),
                  const OptCell('no light output', 2),
                  OptCell(state(kThisDevice), 2),
                ],
                leading: optDot(c.isLocal ? optDotOn : _notInUse),
                selected: chosen == kThisDevice,
                onTap: () => setState(() => _conn = kThisDevice),
                onDoubleTap: () => ses.useDevice(),
              ),
              for (final b in boxes)
                OptRow(
                  [OptCell(b.$2, 4), OptCell(b.$1, 3), OptCell(b.$3, 2), OptCell(state(b.$1), 2)],
                  leading: optDot(b.$1 == here && c.connected
                      ? optDotOn
                      : b.$1 == here
                          ? optDotWarn
                          : _notInUse),
                  selected: chosen == b.$1,
                  onTap: () => setState(() => _conn = b.$1),
                  onDoubleTap: () => ses.useBox(b.$1),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          AppPanel(
            padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(text,
                  style: TextStyle(
                      color: asking != null || ses.status.isNotEmpty ? const Color(0xFFFFD740) : AppColors.header,
                      fontSize: 12)),
              if (asking != null) ...[
                const SizedBox(height: 8),
                AppButtonGroup(children: [
                  AppButton('KEEP BOX SHOW', width: 140, onTap: () => ses.useBox(asking, send: false)),
                  AppButton('SEND MY SHOW', width: 140, onTap: () => ses.useBox(asking, send: true)),
                  AppButton('CANCEL', width: 100, onTap: ses.cancelAsk),
                ]),
              ],
            ]),
          ),
        ]),
      ),
      const SizedBox(width: 8),
      FunctionColumn(
        hint: 'Double tap a row: the same as CONNECT',
        groups: [
          [
            fnButton(
                'CONNECT',
                chosen == here && c.linkState != LinkState.lost
                    ? null
                    : () => chosen == kThisDevice ? ses.useDevice() : ses.useBox(chosen)),
            fnButton('ADDRESS', _address),
            if (canDiscover) fnButton('FIND', _looking ? null : _find),
            if (_canPick) fnButton('PICK', _pick),
          ],
          [fnButton('DISCONNECT', c.isLocal ? null : ses.useDevice)],
        ],
      ),
    ]);
  }

  // --- BOX & NODES ----------------------------------------------------------------------

  Widget _box() {
    final b = c.state.obj('box');
    final nodes = c.state.obj('nodes');
    final node = _node != null && nodes.containsKey(_node) ? (nodes[_node] as Map?) ?? const {} : null;
    final nodeOnline = node?['online'] == true;
    String nodeName(String id) => '${c.state.get('box/nodeNames/$id') ?? id}';
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        // a low screen (a phone on its side) scrolls it
        child: LayoutBuilder(
          builder: (_, box) => SingleChildScrollView(
            child: SizedBox(
              height: box.maxHeight < 400 ? 400 : box.maxHeight,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          optHead(c.isLocal ? 'THIS DEVICE (THE BOX BUILT INTO THE APP)' : 'THIS BOX'),
          OptList(rows: [
            OptRow(
              [
                OptCell('${b['name'] ?? c.box['name'] ?? 'WCUE LED Box'}', 4),
                OptCell(c.isLocal
                    ? 'in the app, no light output'
                    : '${c.host} (${b['dhcp'] == false ? 'static ${b['ip'] ?? ''}' : 'DHCP'})', 3),
                OptCell('${b['fw'] ?? ''}', 2),
              ],
              selected: true,
              leading: Container(
                width: 34,
                height: 18,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: const LinearGradient(
                      begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF29B6F6), Color(0xFF0D5C82)]),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          optNote(c.isLocal
              ? 'random palette: a new one every ${b['randomSecs'] ?? 5} s'
              : '${b['board'] ?? ''}   MAC ${b['mac'] ?? ''}   PIN ${c.state.get('box/pinSet') == true ? 'set' : 'none'}   '
                  'random palette: a new one every ${b['randomSecs'] ?? 5} s'),
          if (_update case final u? when !c.isLocal) ...[
            const SizedBox(height: 6),
            optSettings([
              optSetting('Automatic updates', [
                OptSegments(
                  options: const [('off', 'OFF'), ('stable', 'FULL RELEASES')],
                  current: '${u['channel']}',
                  onPick: _setUpdates,
                ),
                optNote(_updateNote(u)),
              ]),
            ]),
          ],
          optHead('NODES', top: 10),
          Expanded(
            child: OptList(
              scroll: true,
              empty: optNote(c.isLocal
                  ? 'WCUE LED nodes connect to a WCUE LED Box: on THIS DEVICE a matrix is set up with its node "not yet connected".'
                  : 'No WCUE LED nodes connected. NEW NODE: the installer puts the node firmware on an ESP32 over USB '
                      'and sets its Wi-Fi. A node without Wi-Fi opens its own network "WCUE-Node-..." (an older one: "DLED-Node-...") to set it.'),
              rows: nodes.isEmpty
                  ? const []
                  : [
                      const OptRow([
                        OptCell('NAME', 4),
                        OptCell('IP', 3),
                        OptCell('LINK', 2),
                        OptCell('FPS', 2),
                        OptCell('MATRIX', 3),
                        OptCell('FW', 2),
                      ], header: true, leading: SizedBox(width: 9)),
                      for (final e in nodes.entries)
                        Builder(builder: (_) {
                          final n = (e.value as Map?) ?? const {};
                          final online = n['online'] == true;
                          final used = [
                            for (final m in c.state.obj('matrices').values)
                              if (m is Map && m['node'] == e.key) '${m['name'] ?? 'matrix'}'
                          ];
                          return OptRow(
                            [
                              OptCell(nodeName(e.key), 4),
                              OptCell('${n['ip'] ?? '-'}', 3),
                              OptCell('${n['link'] ?? '-'}', 2),
                              OptCell(online ? '${n['fps'] ?? '-'}' : '-', 2),
                              OptCell(used.isEmpty ? 'not used' : used.join(', '), 3),
                              OptCell('${n['fw'] ?? '-'}', 2),
                            ],
                            leading: optDot(online ? (used.isEmpty ? optDotWarn : optDotOn) : optDotOff),
                            selected: _node == e.key,
                            onTap: () => setState(() => _node = e.key),
                          );
                        }),
                    ],
            ),
          ),
          const SizedBox(height: 6),
          AppPanel(
            padding: const EdgeInsets.all(10),
            child: Text(
                _progress.isNotEmpty
                    ? _progress
                    : node != null && !nodeOnline
                        ? '${nodeName(_node!)} is offline: it keeps playing its last look on its own clock and picks up again when it is back. The dot by the logo is orange while a node is offline.'
                        : 'IP settings take effect after a RESTART. UPDATE: a firmware.bin. WEB APP: the zip that tools/build_www.py makes.',
                style: TextStyle(color: _progress.isNotEmpty ? const Color(0xFFFFD740) : AppColors.header, fontSize: 12)),
          ),
        ]),
            ),
          ),
        ),
      ),
      const SizedBox(width: 8),
      FunctionColumn(
        hint: 'IDENTIFY blinks the box or flashes the node\'s pixels',
        gaps: const [24],
        groups: [
          [
            fnButton('DEVICE\nNAME', () async {
              final n = await _ask('BOX NAME', '${b['name'] ?? ''}');
              if (n != null) _do(c.set('box', {'name': n}));
            }),
            if (!c.isLocal)
            fnButton(
                'IP\nADDRESS',
                () => showDialog<void>(
                      context: context,
                      builder: (_) => DialogIpDialog(
                        dhcp: b['dhcp'] != false,
                        ip: '${b['ip'] ?? ''}',
                        mask: '${b['mask'] ?? '255.255.255.0'}',
                        onOk: (dhcp, ip, mask) => _do(c.set('box', {'dhcp': dhcp, 'ip': ip, 'mask': mask})),
                      ),
                    )),
            fnButton('PALETTE\nTIMER', () async {
              final n = await _ask('RANDOM PALETTE: SECONDS (1-255)', '${b['randomSecs'] ?? 5}');
              final v = int.tryParse(n ?? '');
              if (v != null) _do(c.set('box', {'randomSecs': v.clamp(1, 255)}));
            }),
            if (!c.isLocal) ...[
              fnButton('IDENTIFY', () => _do(c.command({'t': 'box', 'do': 'identify'}))),
              fnButton('RESTART', () => _do(c.command({'t': 'box', 'do': 'restart'}))),
              fnButton('UPDATE', _busy ? null : _updateFirmware),
              fnButton('WEB APP', _busy ? null : _updateWeb),
            ],
          ],
          // the chosen node
          if (!c.isLocal) [
            fnButton('IDENTIFY', nodeOnline ? () => c.send({'t': 'box', 'do': 'identify', 'node': _node}) : null),
            fnButton(
                'RENAME',
                node == null
                    ? null
                    : () async {
                        final id = _node!;
                        final v = await _ask('NODE NAME', nodeName(id));
                        if (v == null) return;
                        final names = Map<String, dynamic>.of(c.state.obj('box/nodeNames'));
                        v.trim().isEmpty || v.trim() == id ? names.remove(id) : names[id] = v.trim();
                        _do(c.set('box', {'nodeNames': names}));
                      }),
            fnButton('UPDATE',
                node == null || _busy || '${node['ip'] ?? ''}'.isEmpty ? null : () => _updateNode(_node!, '${node['ip']}')),
            fnButton('FORGET',
                node == null || nodeOnline ? null : () => _do(c.command({'t': 'box', 'do': 'forget', 'node': _node}))),
            // the web installer (firmware/wcue_node/flasher, on GitHub Pages)
            fnButton('NEW\nNODE', () => launchUrl(Uri.parse(kNodeInstallerUrl), mode: LaunchMode.externalApplication)),
          ],
        ],
      ),
    ]);
  }

  /// NEW NODE: the node installer (Chrome / Edge on a computer: Web Serial).
  static const kNodeInstallerUrl = 'https://tobios123.github.io/dled/node/';

  /// UPDATE: a firmware.bin to the box (POST /update); it restarts.
  Future<void> _updateFirmware() async {
    final f = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['bin'], withData: true);
    final bytes = f?.files.single.bytes;
    if (bytes == null) return;
    setState(() {
      _busy = true;
      _progress = 'sending ${f!.files.single.name} (${bytes.length ~/ 1024} kB) ...';
    });
    try {
      final req = http.MultipartRequest('POST', _api('/update'))
        ..headers.addAll(_pinHeader)
        ..files.add(http.MultipartFile.fromBytes('firmware', bytes, filename: f!.files.single.name));
      final r = await req.send();
      _progress = r.statusCode == 200 ? 'firmware sent: the box restarts and the app reconnects' : 'update failed (${r.statusCode})';
    } catch (e) {
      _progress = 'update failed: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// A node's firmware: straight to the node (`http://<node>/update`).
  Future<void> _updateNode(String id, String ip) async {
    final f = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['bin'], withData: true);
    final bytes = f?.files.single.bytes;
    if (bytes == null) return;
    setState(() {
      _busy = true;
      _progress = 'sending ${f!.files.single.name} to $id ...';
    });
    try {
      final req = http.MultipartRequest('POST', Uri.parse('http://$ip/update'))
        ..files.add(http.MultipartFile.fromBytes('fw', bytes, filename: f!.files.single.name));
      final r = await req.send();
      _progress = r.statusCode == 200 ? '$id updated: it restarts and comes back' : '$id: update failed (${r.statusCode})';
    } catch (e) {
      _progress = '$id: update failed: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// WEB APP: the app's web build (wcue_web.zip from tools/build_www.py),
  /// file by file into the box's /www.
  Future<void> _updateWeb() async {
    final f = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['zip'], withData: true);
    final bytes = f?.files.single.bytes;
    if (bytes == null) return;
    setState(() => _busy = true);
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      final files = [for (final e in zip.files) if (e.isFile) e];
      if (!files.any((e) => e.name == 'index.html')) throw const FormatException('no index.html: not a web app zip');
      await http.post(_api('/api/www?clear=1'), headers: _pinHeader);
      var n = 0;
      for (final e in files) {
        if (mounted) setState(() => _progress = 'web app: ${++n} / ${files.length}  ${e.name}');
        final r = await http.post(_api('/api/www?path=${Uri.encodeQueryComponent('/${e.name}')}'),
            body: e.content as List<int>, headers: _pinHeader);
        if (r.statusCode != 200) throw Exception('${e.name}: the box said ${r.statusCode} (full?)');
      }
      _progress = 'web app on the box: ${files.length} files. Reload the page.';
    } catch (e) {
      _progress = 'web app: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  // --- DMX OUTPUTS -------------------------------------------------------------------------

  Widget _outputs() {
    final dmx = c.dmx[_univ];
    final u = _univ;
    final o = c.state.obj('outputs/$u');
    bool on(String k, bool def) => (o[k] ?? def) == true;
    final socket = u <= c.xlrs; // the box has an XLR for it
    final xlr = socket && on('xlr', true), art = on('artnet', u == 1), sacn = on('sacn', false);
    final artU = ((o['artnetUniverse'] as num?) ?? u - 1).toInt();
    final sacnU = ((o['sacnUniverse'] as num?) ?? u).toInt();
    final ip = o['artnetIp'] is String ? '${o['artnetIp']}' : '';
    void put(Map<String, dynamic> v) => _do(c.set('outputs/$u', v));
    const onOff = [('on', 'ON'), ('off', 'OFF')];
    return ListView(children: [
      optHead('UNIVERSES'),
      OptList(rows: [
        const OptRow([
          OptCell('UNIV.', 2),
          OptCell('XLR', 2),
          OptCell('ART-NET', 2),
          OptCell('sACN', 2),
          OptCell('PATCHED', 4),
          OptCell('USED', 2),
        ], header: true),
        for (var k = 1; k <= 4; k++)
          Builder(builder: (_) {
            final x = c.state.obj('outputs/$k');
            String yes(String key, bool def, [String? extra]) =>
                (x[key] ?? def) == true ? (extra == null ? 'ON' : 'ON $extra') : 'OFF';
            final (names, used) = _patchedOn(k);
            return OptRow(
              [
                OptCell('$k', 2),
                OptCell(k <= c.xlrs ? yes('xlr', true) : '-', 2),
                OptCell(yes('artnet', k == 1, '${(x['artnetUniverse'] as num?) ?? k - 1}'), 2),
                OptCell(yes('sacn', false, '${(x['sacnUniverse'] as num?) ?? k}'), 2),
                OptCell(names, 4),
                OptCell('$used / 512', 2),
              ],
              selected: _univ == k,
              onTap: () {
                setState(() => _univ = k);
                _subscribe();
              },
            );
          }),
      ]),
      optHead('UNIVERSE $u', top: 10),
      optSettings([
        optSetting('XLR out', [
          OptSegments(options: onOff, current: xlr ? 'on' : 'off', onPick: socket ? (v) => put({'xlr': v == 'on'}) : null),
          optNote(!socket
              ? 'the box has ${c.xlrs > 1 ? 'XLRs for universes 1 and 2' : 'one XLR: universe 1'} only'
              : c.xlrs > 1
                  ? 'the box\'s XLR $u'
                  : 'the box\'s DMX socket'),
        ]),
        optSetting('Art-Net', [
          OptSegments(options: onOff, current: art ? 'on' : 'off', onPick: (v) => put({'artnet': v == 'on'})),
          optNote('Universe'),
          OptValue('$artU', width: 80, onTap: () async {
            final v = int.tryParse(await _ask('ART-NET UNIVERSE (0-32767)', '$artU') ?? '');
            if (v != null) put({'artnetUniverse': v.clamp(0, 32767)});
          }),
          OptSegments(
            options: const [('b', 'BROADCAST'), ('u', 'UNICAST')],
            current: ip.isEmpty ? 'b' : 'u',
            onPick: art
                ? (v) async {
                    if (v == 'b') return put({'artnetIp': ''});
                    final a = await _ask('ART-NET TO (IP ADDRESS)', ip);
                    if (a != null) put({'artnetIp': a.trim()});
                  }
                : null,
          ),
          if (ip.isNotEmpty) optNote('to $ip'),
        ]),
        optSetting('sACN', [
          OptSegments(options: onOff, current: sacn ? 'on' : 'off', onPick: (v) => put({'sacn': v == 'on'})),
          optNote('Universe'),
          OptValue('$sacnU', width: 80, onTap: () async {
            final v = int.tryParse(await _ask('sACN UNIVERSE (1-63999)', '$sacnU') ?? '');
            if (v != null) put({'sacnUniverse': v.clamp(1, 63999)});
          }),
        ]),
        optSetting('Frame rate', [
          OptSegments(
            options: const [('30', '30'), ('40', '40'), ('44', '44')],
            current: '${(c.state.get('box/fps') as num?) ?? 40}',
            onPick: (v) => _do(c.set('box', {'fps': int.parse(v)})),
          ),
          optNote('frames / s, for all outputs and the fixtures'),
        ]),
      ]),
      optHead('DMX INPUT', top: 10),
      _inputPanel(),
      optHead('CHANNEL VIEW - UNIVERSE $u', top: 10),
      SizedBox(
        height: 300,
        child: AppPanel(
          padding: const EdgeInsets.all(4),
          child: LayoutBuilder(builder: (context, box) {
            const cols = 32;
            final cw = box.maxWidth / cols, rh = box.maxHeight / 16;
            return CustomPaint(size: Size.infinite, painter: _DmxPainter(dmx, cw, rh));
          }),
        ),
      ),
    ]);
  }

  /// The fixtures patched on universe [u] (their names) and the channels they take.
  (String, int) _patchedOn(int u) {
    final names = <String>[];
    var used = 0;
    for (final f in c.state.obj('fixtures').values) {
      if (f is! Map || f['matrix'] != null || ((f['univ'] as num?) ?? 1).toInt() != u) continue;
      names.add('${f['label'] ?? f['type'] ?? ''}');
      final modes = (c.state.obj('library/${f['type']}')['modes'] as List?) ?? const [];
      final m = modes.whereType<Map>().firstWhere((m) => m['name'] == f['mode'], orElse: () => const {});
      used += ((m['channels'] as num?) ?? 0).toInt();
    }
    return (names.length > 4 ? '${names.take(4).join(', ')} +${names.length - 4}' : names.join(', '), used);
  }

  // --- DMX INPUT (R114) ---------------------------------------------------------------

  Widget _inputPanel() {
    final input = c.state.obj('input');
    final source = '${input['source'] ?? 'off'}';
    final map = [for (final m in (input['map'] as List?) ?? const []) (m as Map).cast<String, dynamic>()];
    void setMap(List<Map<String, dynamic>> m) => _do(c.set('input', {'map': m}));
    const actions = ['fader', 'speed', 'go', 'back', 'flash', 'release', 'blackout'];
    return optSettings([
      optSetting('Source', [
        OptSegments(
          options: const [('off', 'OFF'), ('artnet', 'ART-NET'), ('sacn', 'sACN')],
          current: source,
          onPick: (v) => _do(c.set('input', {'source': v})),
        ),
        optNote('Universe'),
        OptValue('${input['universe'] ?? (source == 'sacn' ? 1 : 0)}', width: 80, onTap: () async {
          final v = int.tryParse(await _ask('INPUT UNIVERSE', '${input['universe'] ?? 0}') ?? '');
          if (v != null) _do(c.set('input', {'universe': v.clamp(0, 32767)}));
        }),
      ]),
      for (var i = 0; i < map.length; i++)
        optSetting('Channel', [
          OptValue('${map[i]['ch']}', width: 64, onTap: () async {
            final v = int.tryParse(await _ask('CHANNEL (1-512)', '${map[i]['ch']}') ?? '');
            if (v != null) setMap([...map]..[i] = {...map[i], 'ch': v.clamp(1, 512)});
          }),
          OptSegments(
            minWidth: 48,
            options: [for (final a in actions) (a, a.toUpperCase())],
            current: '${map[i]['do']}',
            onPick: (v) => setMap([...map]..[i] = {...map[i], 'do': v}),
          ),
          if (map[i]['do'] != 'blackout') ...[
            optNote('PB'),
            OptValue('${map[i]['pb'] ?? 1}', width: 56, onTap: () async {
              final v = int.tryParse(await _ask('PLAYBACK', '${map[i]['pb'] ?? 1}') ?? '');
              if (v != null) setMap([...map]..[i] = {...map[i], 'pb': v.clamp(1, 9999)});
            }),
          ],
          AppButton('X', width: 40, height: 36, onTap: () => setMap([...map]..removeAt(i))),
        ]),
      optSetting('', [
        AppButton('ADD CHANNEL', width: 120, height: 36,
            onTap: () => setMap([...map, {'ch': (map.length + 1), 'do': 'fader', 'pb': 1}])),
        optNote('a desk or a PC drives playbacks: a fader, a speed knob, or a button (above half = pressed)'),
      ]),
    ]);
  }

  // --- BACKUP / RESTORE (R119) ---------------------------------------------------------

  Future<void> _backup() async {
    try {
      final (code, body) = await c.api('GET', '/api/backup');
      if (code != 200) throw Exception('$code');
      await FilePicker.platform.saveFile(fileName: 'wcue_backup.json', bytes: Uint8List.fromList(utf8.encode(body)));
      setState(() => _note = '');
    } catch (e) {
      setState(() => _note = 'backup: $e');
    }
  }

  Future<void> _restore() async {
    final f = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
    final bytes = f?.files.single.bytes;
    if (bytes == null) return;
    try {
      final (code, _) = await c.api('PUT', '/api/backup', body: utf8.decode(bytes));
      setState(() => _note = code == 200 ? '' : 'restore: not a WCUE LED backup ($code)');
    } catch (e) {
      setState(() => _note = 'restore: $e');
    }
  }

  // --- AUDIO ----------------------------------------------------------------------------

  Widget _audio() {
    final a = c.state.obj('audio');
    String v(String k, Object def) => '${a[k] ?? def}';
    Widget value(String label, String key, int def, int max, {String unit = '', double width = 80}) =>
        OptValue('${a[key] ?? def}$unit', width: width, onTap: () async {
          final n = int.tryParse(await _ask(label.toUpperCase(), '${a[key] ?? def}') ?? '');
          if (n != null) _do(c.set('audio', {key: n.clamp(0, max)}));
        });
    final nodes = c.state.obj('nodes').values.where((n) => n is Map && n['online'] == true).length;
    final sent = a['toNodes'] == false || a['source'] == 'off' ? 'not sent to the nodes' : 'sent to $nodes node${nodes == 1 ? '' : 's'}, ~2 kB/s';
    return ListView(children: [
      optHead('LIVE'),
      AppPanel(
        padding: const EdgeInsets.all(12),
        child: SizedBox(
          height: 206,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // the level, as one tall bar
            SizedBox(
              width: 60,
              child: Column(children: [
                Expanded(
                  child: Container(
                    width: 22,
                    decoration: BoxDecoration(color: const Color(0xFF0A0A0A), borderRadius: BorderRadius.circular(4)),
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      heightFactor: (c.volume / 255).clamp(0.0, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          gradient: const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0xFFFFA726), Color(0xFF43A047)],
                              stops: [0, 0.4]),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                const Text('LEVEL', style: TextStyle(color: AppColors.header, fontSize: 10)),
              ]),
            ),
            const SizedBox(width: 12),
            // the 16 bands
            Expanded(
              child: Column(children: [
                Expanded(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    for (var i = 0; i < 16; i++)
                      Expanded(
                        child: FractionallySizedBox(
                          heightFactor: (c.bands[i] / 255).clamp(0.01, 1.0),
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1.5),
                            decoration: const BoxDecoration(
                              borderRadius: BorderRadius.vertical(top: Radius.circular(2)),
                              gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Color(0xFF29B6F6), Color(0xFF0D5C82)]),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(height: 6),
                const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('43 Hz', style: TextStyle(color: AppColors.header, fontSize: 10)),
                  Text('1 kHz', style: TextStyle(color: AppColors.header, fontSize: 10)),
                  Text('9 kHz', style: TextStyle(color: AppColors.header, fontSize: 10)),
                ]),
              ]),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 140,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                        color: c.beat > 0 ? optDotOn : const Color(0xFF1E3A1E), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  const Text('BEAT', style: TextStyle(color: AppColors.text, fontSize: 13)),
                ]),
                const SizedBox(height: 10),
                Text('Peak ${c.peakHz} Hz', style: const TextStyle(color: AppColors.text, fontSize: 13)),
                const SizedBox(height: 10),
                Text('Gain x ${c.agcGain.toStringAsFixed(1)}${a['agc'] == 'off' ? '' : ' (AGC)'}',
                    style: const TextStyle(color: AppColors.text, fontSize: 13)),
                const SizedBox(height: 10),
                optNote(sent[0].toUpperCase() + sent.substring(1)),
              ]),
            ),
          ]),
        ),
      ),
      optHead('INPUT AND PROCESSING (as WLED AudioReactive)', top: 6),
      optSettings([
        optSetting('Source', [
          OptSegments(
            options: const [('mic', 'MIC'), ('line', 'LINE-IN'), ('off', 'OFF')],
            // LINE-IN: not on the box yet (a 3.5 mm jack on its own I2S ADC, later)
            disabled: const {'line'},
            current: v('source', 'mic'),
            onPick: (x) => _do(c.set('audio', {'source': x})),
          ),
        ]),
        optSetting('Squelch', [value('Squelch', 'squelch', 10, 255), optNote('Gain'), value('Gain', 'gain', 40, 255)]),
        optSetting('AGC', [
          OptSegments(
            options: const [('off', 'OFF'), ('normal', 'NORMAL'), ('vivid', 'VIVID'), ('lazy', 'LAZY')],
            current: v('agc', 'normal'),
            onPick: (x) => _do(c.set('audio', {'agc': x})),
          ),
        ]),
        optSetting('Scaling', [
          OptSegments(
            options: const [('none', 'NONE'), ('log', 'LOG'), ('linear', 'LINEAR'), ('sqrt', 'SQUARE ROOT')],
            current: v('scale', 'sqrt'),
            onPick: (x) => _do(c.set('audio', {'scale': x})),
          ),
        ]),
        optSetting('Limiter', [
          optCheck(a['limiter'] != false, (x) => _do(c.set('audio', {'limiter': x}))),
          optNote('Rise'),
          value('Rise', 'rise', 80, 2000, unit: ' ms', width: 96),
          optNote('Fall'),
          value('Fall', 'fall', 1400, 5000, unit: ' ms', width: 96),
        ]),
        optSetting('To nodes', [
          optCheck(a['toNodes'] != false, (x) => _do(c.set('audio', {'toNodes': x}))),
          optNote('every screen reacts to this mic'),
        ]),
      ]),
      const SizedBox(height: 6),
      optNote('The mic is on the WCUE LED Box (I2S). The PC box simulates 120 BPM with --sim-audio 1.'),
    ]);
  }

  // --- INTERFACE ------------------------------------------------------------------------

  Widget _interface() => ListView(children: [
        optHead('INTERFACE ON THIS DEVICE'),
        optSettings([
          optSetting('Button colour', [
            ValueListenableBuilder(
              valueListenable: fullColourTiles,
              builder: (_, full, _) => OptSegments(
                options: const [('stripe', 'STRIPE'), ('full', 'FULL COLOUR')],
                current: full ? 'full' : 'stripe',
                onPick: (v) => setButtonLook(v == 'full'),
              ),
            ),
            optNote('how PLAYBACK shows the colour of a group'),
          ]),
          optSetting('Mode', [
            // here it is always DEVELOPER: END USER has no OPTIONS
            OptSegments(
              options: const [('dev', 'DEVELOPER'), ('user', 'END USER')],
              current: 'dev',
              onPick: (v) {
                if (v != 'user') return;
                endUserMode.value = true;
                c.lock();
                Navigator.of(context).popUntil((r) => r.isFirst);
              },
            ),
            optNote(c.state.get('box/pinSet') == true
                ? 'END USER: PLAYBACK with only the buttons to play. Hold OPTIONS there, then the PIN, to come back.'
                : 'END USER: PLAYBACK with only the buttons to play. Hold OPTIONS there to come back; no PIN is set, so anyone can.'),
          ]),
          optSetting('Start in', [
            ValueListenableBuilder(
              valueListenable: startInEndUser,
              builder: (_, user, _) => OptSegments(
                options: const [('dev', 'DEVELOPER'), ('user', 'END USER')],
                current: user ? 'user' : 'dev',
                onPick: (v) => setStartInEndUser(v == 'user'),
              ),
            ),
            optNote('the mode on this device each time the app is opened, whatever it was left in'),
          ]),
          if (!c.isLocal) // the box's, not this device's; here because END USER needs it
            optSetting('PIN', [
              AppButton(c.state.get('box/pinSet') == true ? 'CHANGE PIN' : 'SET PIN', width: 110, height: 40, onTap: _setPin),
              optNote(c.state.get('box/pinSet') == true
                  ? 'one PIN for the box: every device asks it for PATCH, OPTIONS and to leave END USER; leave it empty for none'
                  : 'no PIN; one PIN counts for the box, on every device: for PATCH, OPTIONS and to leave END USER'),
            ]),
          ValueListenableBuilder(
            valueListenable: appUpdate,
            builder: (_, u, _) => u == null
                ? const SizedBox.shrink()
                : optSetting('App updates', [
                    OptSegments(
                      options: const [('off', 'OFF'), ('stable', 'FULL RELEASES')],
                      current: u.on ? 'stable' : 'off',
                      onPick: (v) => setAppUpdate(v == 'stable'),
                    ),
                    if (u.button case final b?) AppButton(b, width: 170, height: 40, onTap: tapAppUpdate),
                    optNote(appUpdateNote(u, appVersion)),
                  ]),
          ),
        ]),
      ]);
}

/// What OPTIONS > INTERFACE says next to App updates.
String appUpdateNote(AppUpdateState u, String version) =>
    'this app is $version${switch (u.on ? u.state : 'off') {
      'off' => '; new versions only come by hand',
      'checking' => '; looking for a new one',
      'loading' => '; getting ${u.version}',
      'ready' => '; ${u.version} starts the next time you open the app',
      'current' => ', the newest',
      'refused' => '; ${u.version} did not start here and is left out',
      'folder' => '; ${u.version} is out, but the app can\'t write in its own folder',
      'new' => '; ${u.version} is out',
      'install' => '; ${u.version} is here, Android asks before it installs',
      'broken' => '; ${u.version} is out, but the download failed',
      'denied' => '; Android did not install ${u.version}',
      'error' => '; no new one found: no internet, or the download failed',
      _ => '',
    }}';

class _DmxPainter extends CustomPainter {
  final Uint8List? dmx;
  final double cw, rh;
  _DmxPainter(this.dmx, this.cw, this.rh);

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 512; i++) {
      final x = (i % 32) * cw, y = (i ~/ 32) * rh;
      final v = dmx == null ? 0 : dmx![i];
      final r = Rect.fromLTWH(x + 1, y + 1, cw - 2, rh - 2);
      canvas.drawRect(r, Paint()..color = const Color(0xFF1B232D));
      if (v > 0) {
        canvas.drawRect(Rect.fromLTWH(x + 1, y + 1 + (rh - 2) * (1 - v / 255), cw - 2, (rh - 2) * v / 255),
            Paint()..color = const Color(0xFF1E88E5));
      }
      if (cw > 18) {
        final tp = TextPainter(
            text: TextSpan(
                text: v > 0 ? '$v' : '${i + 1}',
                style: TextStyle(color: v > 0 ? Colors.white : const Color(0x40FFFFFF), fontSize: 8)),
            textDirection: TextDirection.ltr)
          ..layout();
        tp.paint(canvas, Offset(x + (cw - tp.width) / 2, y + (rh - tp.height) / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_DmxPainter old) => true;
}
