// PATCH > RDM (DLED2_PROTOCOL.md 5, "RDM on the DMX port"): the fixtures on
// the box's DMX lines (DMX 1's XLR, and DMX 2's on a box with two) that answer RDM, beside the patch grid.
// Tap a fixture (it flashes), then the tile where it hangs: the box gives it
// that tile's address and the mode with the tile's channel count, and the
// tile keeps the fixture (fixtures/<slot> rdm = its uid). WALK: the next
// unlinked fixture of the same model flashes after each tile. APPLY PATCH
// sends every linked fixture that differs its tile's address and mode.
// ADDRESS / MODE by hand for the chosen one. No pop-ups: problems show in
// the note line.

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/dialogs.dart';
import 'package:dled_ui/fixture_grid.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';
import '../proto/show_view.dart';
import 'page_buttons.dart';

/// One fixture on the line, as the box tells it.
class RdmDevice {
  final Map<String, dynamic> raw;
  RdmDevice(this.raw);
  String get uid => '${raw['uid'] ?? ''}';
  /// The universe whose XLR it hangs on (a box with one XLR doesn't say).
  int get univ => (raw['univ'] as num?)?.toInt() ?? 1;
  String get maker => '${raw['maker'] ?? ''}';
  String get model => '${raw['model'] ?? ''}';
  String get label => '${raw['label'] ?? ''}';
  int get addr => (raw['addr'] as num?)?.toInt() ?? 0;
  int get mode => (raw['mode'] as num?)?.toInt() ?? 0;
  int get footprint => (raw['footprint'] as num?)?.toInt() ?? 0;
  bool get identify => raw['identify'] == true;
  bool get missing => raw['missing'] == true;
  String get err => '${raw['err'] ?? ''}';
  List<(int, String)> get modes => [
        for (final m in (raw['modes'] as List?) ?? const [])
          if (m is Map) ((m['footprint'] as num?)?.toInt() ?? 0, '${m['name'] ?? ''}')
      ];
  String get title => [maker, model].where((s) => s.isNotEmpty).join(' ');
  String get kind => '$maker\t$model'; // fixtures of the same model
  String get modeName {
    final ms = modes;
    final n = mode >= 1 && mode <= ms.length ? ms[mode - 1].$2 : '';
    return n.isNotEmpty ? n : '$footprint ch';
  }

  /// The mode (1-based) with [channels] channels, if it has one.
  int? modeWith(int channels) {
    final ms = modes;
    for (var i = 0; i < ms.length; i++) {
      if (ms[i].$1 == channels) return i + 1;
    }
    return null;
  }

  /// Its settings were asked for ({"do":"read"}); [params] what came so far.
  bool get read => raw['params'] is List;
  List<RdmParam> get params => [
        for (final p in (raw['params'] as List?) ?? const [])
          if (p is Map) RdmParam(p.cast<String, dynamic>())
      ];
  RdmParam? param(String name) => params.where((p) => p.name == name).firstOrNull;

  /// Its DMX channels overlap [a]..[a + n - 1].
  bool overlaps(int a, int n) => addr > 0 && footprint > 0 && addr <= a + n - 1 && a <= addr + footprint - 1;
}

/// One setting of a fixture, as the box tells it (DLED2_PROTOCOL.md 5).
class RdmParam {
  final Map<String, dynamic> raw;
  RdmParam(this.raw);
  int get pid => (raw['pid'] as num?)?.toInt() ?? 0;
  String get name => '${raw['name'] ?? ''}';
  String get kind => '${raw['kind'] ?? 'number'}'; // bool, choice, number, text
  bool get canSet => raw['set'] == true;
  int get value => (raw['value'] as num?)?.toInt() ?? 0;
  String get text => '${raw['value'] ?? ''}';
  int get first => (raw['first'] as num?)?.toInt() ?? 0;
  List<String> get options => [for (final o in (raw['options'] as List?) ?? const []) '$o'];
  int get min => (raw['min'] as num?)?.toInt() ?? 0;
  int get max => (raw['max'] as num?)?.toInt() ?? 0;
  String get unit => '${raw['unit'] ?? ''}';

  /// What it shows when it can't be set (or in a summary).
  String get shown {
    final u = unit.isEmpty ? '' : ' $unit';
    return switch (kind) {
      'text' => text,
      'bool' => value != 0 ? 'On' : 'Off',
      'choice' => value - first >= 0 && value - first < options.length ? options[value - first] : '$value',
      _ => '$value$u',
    };
  }
}

// how a fixture stands to the patch
const _green = Color(0xFF6FD46F), _amber = Color(0xFFE7B94A), _red = Color(0xFFFF5050), _grey = Color(0x80FFFFFF);

class RdmScreen extends StatefulWidget {
  final BoxClient client;
  const RdmScreen({super.key, required this.client});

  @override
  State<RdmScreen> createState() => _RdmScreenState();
}

class _RdmScreenState extends State<RdmScreen> {
  BoxClient get c => widget.client;
  String? _sel; // the chosen fixture's uid
  int _page = 0;
  bool _walk = true;
  final _addr = TextEditingController();
  int? _mode; // by hand: the mode to set (null: keep)
  String _note = '';
  bool _noteOk = false; // the note is news, not a problem
  bool _settings = false; // the right side: the chosen fixture's settings, not the patch grid
  final Set<String> _asked = {}; // fixtures whose settings were read on this visit
  final Map<int, TextEditingController> _fields = {}; // a number / text setting being typed, by pid

  @override
  void initState() {
    super.initState();
    c.rdmCommand({'do': 'get'}).then((r) {
      if (!mounted) return;
      if (!r.ok) return _fail(_problem(r.code));
      if (_devices.isEmpty && c.rdm?['busy'] != true) _do({'do': 'find'}); // first time here: look
    });
    _addr.addListener(() => setState(() {})); // SET sends what is typed now
  }

  @override
  void dispose() {
    for (final d in _devices) {
      if (d.identify) c.rdmCommand({'do': 'identify', 'uid': d.uid, 'on': false});
    }
    _addr.dispose();
    for (final f in _fields.values) {
      f.dispose();
    }
    super.dispose();
  }

  List<RdmDevice> get _devices => [
        for (final d in (c.rdm?['devices'] as List?) ?? const [])
          if (d is Map) RdmDevice(d.cast<String, dynamic>())
      ];
  bool get _busy => c.rdm?['busy'] == true;
  RdmDevice? _find(String? uid) {
    for (final d in _devices) {
      if (d.uid == uid) return d;
    }
    return null;
  }

  /// The patched fixtures (all universes), by box slot.
  Map<int, BoxFixture> get _patch {
    final out = <int, BoxFixture>{};
    c.state.obj('fixtures').forEach((k, v) {
      final f = c.state.fixture(int.tryParse(k) ?? 0);
      if (f != null && f.isPatched) out[f.boxSlot] = f;
    });
    return out;
  }

  /// uid -> the slot that keeps it.
  Map<String, int> _links(Map<int, BoxFixture> patch) => {
        for (final f in patch.values)
          if ('${f.raw['rdm'] ?? ''}'.isNotEmpty) '${f.raw['rdm']}': f.boxSlot
      };

  String _problem(String code) => switch (code) {
        'pin' => 'Unlock with the PIN first (OPTIONS).',
        'missing' => 'That fixture is not on the list any more: FIND again.',
        'busy' => 'This box has no RDM.',
        'timeout' || 'lost' => 'The box did not answer.',
        _ => 'The box said no ($code).',
      };

  /// A problem in the note line (red).
  void _fail(String note) => setState(() {
        _note = note;
        _noteOk = false;
      });

  Future<bool> _do(Map<String, dynamic> m) async {
    final r = await c.rdmCommand(m);
    if (mounted) {
      setState(() {
        _note = r.ok ? '' : _problem(r.code);
        _noteOk = false;
      });
    }
    return r.ok;
  }

  void _choose(RdmDevice? d) {
    setState(() {
      if (_sel != d?.uid) {  // another fixture: its own fields
        for (final f in _fields.values) {
          f.dispose();
        }
        _fields.clear();
      }
      _sel = d?.uid;
      _addr.text = d != null && d.addr > 0 ? '${d.addr}' : '';
      _mode = d != null && d.mode > 0 ? d.mode : null;
    });
    if (d != null && !d.identify && !d.missing) _do({'do': 'identify', 'uid': d.uid, 'on': true});
    if (_settings) _readOnce(d);
  }

  /// Its settings, once a visit (READ AGAIN asks again).
  void _readOnce(RdmDevice? d) {
    if (d == null || d.missing || _asked.contains(d.uid)) return;
    _asked.add(d.uid);
    _do({'do': 'read', 'uid': d.uid});
  }

  void _setParam(RdmDevice d, RdmParam p, Object value) =>
      _do({'do': 'param', 'uid': d.uid, 'pid': p.pid, 'value': value});

  /// What [d] needs to be [f]'s (its address and the mode with its channel
  /// count): the set command's fields, or why it can't.
  (Map<String, dynamic>?, String) _setFor(RdmDevice d, BoxFixture f) {
    if (f.matrix != null) return (null, 'Tile ${f.boxSlot} is a matrix tile.');
    if (f.universe > c.xlrs) {
      return (null, 'Tile ${f.boxSlot} is on DMX ${f.universe}: RDM reaches DMX ${c.xlrs > 1 ? '1 and 2' : '1'} only.');
    }
    if (f.universe != d.univ) {
      return (null, 'Tile ${f.boxSlot} is on DMX ${f.universe}, this fixture hangs on DMX ${d.univ}.');
    }
    final m = d.footprint == f.channels ? null : d.modeWith(f.channels);
    if (d.footprint != f.channels && m == null) {
      return (null, '${d.model.isNotEmpty ? d.model : d.uid} has no mode with ${f.channels} ch (tile ${f.boxSlot}).');
    }
    return ({'do': 'set', 'uid': d.uid, 'addr': f.address, 'mode': ?m}, '');
  }

  /// A tile tapped: the chosen fixture becomes that tile's.
  Future<void> _assign(int slot) async {
    final d = _find(_sel);
    if (d == null) return _fail('Tap a fixture in the list first, then its tile.');
    final f = _patch[slot];
    if (f == null) return _fail('Tile $slot is empty: patch it in PATCH first.');
    final (set, why) = _setFor(d, f);
    if (set == null) return _fail(why);
    final links = _links(_patch);
    // the tile keeps this fixture (and no other tile does)
    final old = links[d.uid];
    if (old != null && old != slot) c.set('fixtures/$old', {'rdm': ''});
    final r = await c.set('fixtures/$slot', {'rdm': d.uid});
    if (!mounted) return;
    if (!r.ok) return _fail(_problem(r.code));
    if (d.addr != f.address || set.containsKey('mode')) {
      if (!await _do(set)) return;
    }
    if (!mounted || !_walk) return;
    // WALK: the next fixture of this model without a tile
    final linked = {...links.keys, d.uid};
    final next = _devices.where((x) => x.kind == d.kind && !x.missing && !linked.contains(x.uid)).firstOrNull;
    if (next == null) {
      await _do({'do': 'identify', 'uid': d.uid, 'on': false}); // (its reply clears the note: first)
      if (!mounted) return;
      setState(() {
        _sel = null;
        _note = 'Every ${d.model.isNotEmpty ? d.model : 'fixture of that model'} has a tile.';
        _noteOk = true;
      });
    } else {
      _choose(next);
    }
  }

  /// APPLY PATCH: every linked fixture that differs gets its tile's address and mode.
  Future<void> _apply() async {
    final patch = _patch;
    var sent = 0;
    final problems = <String>[];
    for (final d in _devices) {
      final slot = _links(patch)[d.uid];
      final f = slot == null ? null : patch[slot];
      if (f == null || d.missing) continue;
      final (set, why) = _setFor(d, f);
      if (set == null) {
        problems.add(why);
      } else if (d.addr != f.address || set.containsKey('mode')) {
        if (await c.rdmCommand(set).then((r) => r.ok)) sent++;
      }
    }
    if (mounted) {
      setState(() {
        _note = problems.isNotEmpty
            ? problems.first
            : sent == 0
                ? 'Every linked fixture already has its tile\'s address and mode.'
                : 'Sent to $sent fixture${sent == 1 ? '' : 's'}.';
        _noteOk = problems.isEmpty;
      });
    }
  }

  /// How [d] stands to the patch: the text and its colour.
  (String, Color) _state(RdmDevice d, Map<int, BoxFixture> patch, Map<String, int> links, List<RdmDevice> all) {
    final slot = links[d.uid];
    final f = slot == null ? null : patch[slot];
    if (d.missing) return (slot != null ? '$slot: missing' : 'missing', _red);
    if (d.err.isNotEmpty) return (d.err, _red);
    if (f != null) {
      if (f.universe != d.univ) return ('$slot: on DMX ${f.universe}', _amber);
      if (d.addr != f.address) return ('$slot: PATCH ${f.address}', _amber);
      if (d.footprint != f.channels) return ('$slot: PATCH ${f.channels} ch', _amber);
      return ('$slot ✓', _green);
    }
    // not linked: does it overlap the patch or another fixture on the line?
    for (final p in patch.values) {
      if (p.universe == d.univ && p.matrix == null && d.overlaps(p.address, p.channels)) {
        return ('overlaps ${p.boxSlot}', _amber);
      }
    }
    for (final o in all) {
      if (o.uid != d.uid && o.univ == d.univ && !o.missing && d.overlaps(o.addr, o.footprint)) return ('overlaps another', _amber);
    }
    return (d.uid == _sel ? 'tap its tile' : 'no tile', _grey);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final devices = _devices;
          final chosen = _find(_sel);
          final patch = _patch;
          final links = _links(patch);
          final missing = devices.where((d) => d.missing).length;
          final byUid = {for (final d in devices) d.uid: d};
          final marks = <int, Color>{};
          for (final MapEntry(key: uid, value: slot) in links.entries) {
            if ((slot - 1) ~/ 64 != _page) continue;
            final d = byUid[uid];
            marks[(slot - 1) % 64] = d == null || d.missing ? _red : _state(d, patch, links, devices).$2;
          }
          final two = c.xlrs > 1; // two DMX lines: each fixture says its own
          final counts = [
            for (var u = 1; u <= c.xlrs; u++) '${devices.where((d) => d.univ == u && !d.missing).length} on DMX $u'
          ].join(', ');
          final status = _busy
              ? 'Searching the DMX line${two ? 's' : ''} ...'
              : devices.isEmpty
                  ? 'No RDM fixtures found on DMX 1${two ? ' or 2' : ''}. RDM needs fixtures that support it, RDM-capable splitters, '
                      'and the box\'s DMX receive wire.'
                  : '$counts${missing > 0 ? ', $missing missing' : ''}';
          final list = ListView(children: [
            for (final d in devices)
              _Row(
                  d: d,
                  univ: two,
                  chosen: d.uid == _sel,
                  state: _state(d, patch, links, devices),
                  onTap: () => _choose(d)),
          ]);
          final grid = Column(children: [
            Row(children: [
              AppButtonGroup(children: [
                AppButton('PATCH GRID', width: 96, height: 26, lit: !_settings, onTap: () => setState(() => _settings = false)),
                AppButton('SETTINGS', width: 84, height: 26, lit: _settings, onTap: () {
                  setState(() => _settings = true);
                  _readOnce(chosen);
                }),
              ]),
              const Spacer(),
              if (_settings && chosen != null && !chosen.missing)
                AppButton('READ AGAIN', width: 96, height: 26, onTap: () => _do({'do': 'read', 'uid': chosen.uid})),
              if (!_settings) ...[
              const Text('PAGE', style: TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
              const SizedBox(width: 6),
              PageButtons(
                  pages: shownPages('fixtures', c.state.fixturePages, _page),
                  page: _page,
                  onPage: (p) => setState(() => _page = p),
                  plus: false,
                  width: 30,
                  height: 26),
              ],
            ]),
            const SizedBox(height: 4),
            Expanded(
              child: _settings ? _settingsView(chosen) : FixtureGrid(
                fixtures: c.state.fixturesOnPage(_page),
                selected: const {},
                onToggle: (i) => _assign(_page * 64 + i + 1),
                onSet: (_, _) {},
                titleSize: 11,
                marks: marks,
                addressText: (f) => (f as BoxFixture).patchText,
              ),
            ),
          ]);
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [],
                  right: [AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop())],
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    const Text('RDM', style: appHeader),
                    Text(status, style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 12)),
                    AppButtonGroup(children: [
                      AppButton('FIND', width: 64, height: 30, onTap: _busy ? null : () => _do({'do': 'find'})),
                      AppButton('FORGET MISSING',
                          width: 124, height: 30, onTap: missing == 0 ? null : () => _do({'do': 'forget'})),
                      AppButton('APPLY PATCH', width: 104, height: 30, onTap: links.isEmpty ? null : _apply),
                    ]),
                    AppButtonGroup(children: [
                      AppButton('WALK', width: 64, height: 30, lit: _walk, onTap: () => setState(() => _walk = !_walk)),
                      AppButton('IDENTIFY',
                          width: 84,
                          height: 30,
                          lit: chosen?.identify == true,
                          onTap: chosen == null || chosen.missing
                              ? null
                              : () => _do({'do': 'identify', 'uid': chosen.uid, 'on': !chosen.identify})),
                    ]),
                  ]),
                ),
                if (_note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                    child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(_note, style: TextStyle(color: _noteOk ? _green : _red, fontSize: 12))),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: LayoutBuilder(
                      builder: (context, box) => box.maxWidth < 760
                          // a phone: the list above the grid
                          ? Column(children: [
                              const _Head(),
                              Expanded(flex: 2, child: list),
                              const SizedBox(height: 6),
                              Expanded(flex: 3, child: grid),
                            ])
                          : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Expanded(flex: 5, child: Column(children: [const _Head(), Expanded(child: list)])),
                              const SizedBox(width: 10),
                              Expanded(flex: 6, child: grid),
                            ]),
                    ),
                  ),
                ),
                if (chosen != null) _panel(chosen, links, patch),
              ]),
            ),
          );
        },
      );

  /// SETTINGS: what the chosen fixture tells it has; the ones it can set
  /// as switches, choices, numbers and texts, the others shown (grey).
  Widget _settingsView(RdmDevice? d) {
    Widget say(String t) => Padding(
        padding: const EdgeInsets.all(12), child: Text(t, style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 12)));
    if (d == null) return say('Tap a fixture in the list to see its settings.');
    if (d.missing) return say('It did not answer the last FIND: no settings to read.');
    final ps = d.params;
    if (!d.read || (ps.isEmpty && _busy)) return say('Reading its settings ...');
    final sw = d.param('Software'), hours = d.param('Device hours');
    final head = [
      if (sw != null && sw.text.isNotEmpty) 'software ${sw.text}',
      if (hours != null) '${hours.value} device hours',
    ].join(' · ');
    final settable = [for (final p in ps) if (p.canSet) p];
    final shown = [for (final p in ps) if (!p.canSet && p.pid != sw?.pid && p.pid != hours?.pid) p]; // (those two: above)
    final modes = d.modes;
    return Container(
      decoration: BoxDecoration(color: const Color(0xFF1A1C20), borderRadius: BorderRadius.circular(6)),
      child: ListView(padding: const EdgeInsets.all(10), children: [
        Text.rich(TextSpan(children: [
          TextSpan(
              text: '${d.title}${d.label.isNotEmpty ? ' - ${d.label}' : ''}',
              style: const TextStyle(color: Color(0xFF8FCBFF), fontSize: 13)),
          if (head.isNotEmpty) TextSpan(text: '  $head', style: _dim),
        ])),
        const SizedBox(height: 8),
        if (modes.length > 1)
          _setting('Mode', _choices([for (final m in modes) m.$2.isNotEmpty ? m.$2 : '${m.$1} ch'], d.mode - 1,
              (i) => _do({'do': 'set', 'uid': d.uid, 'mode': i + 1}))),
        for (final p in settable) _setting(p.name, _control(d, p)),
        if (ps.isEmpty) say('It tells of no settings beyond its address and mode.'),
        for (final p in shown) _setting(p.name, Text(p.shown, style: _dim), dim: true),
      ]),
    );
  }

  Widget _setting(String name, Widget control, {bool dim = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          SizedBox(width: 140, child: Text(name, style: dim ? _dim : _cell, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          Expanded(child: Align(alignment: Alignment.centerLeft, child: control)),
        ]),
      );

  /// Up to 4 choices as buttons, more as a list.
  Widget _choices(List<String> names, int at, ValueChanged<int> on) => names.length <= 4
      ? Wrap(children: [
          AppButtonGroup(children: [
            for (var i = 0; i < names.length; i++)
              AppButton(names[i],
                  width: (names[i].length * 7.0 + 20).clamp(56.0, 150.0), height: 28, lit: i == at, onTap: () => on(i)),
          ]),
        ])
      : DropdownButton<int>(
          value: at >= 0 && at < names.length ? at : null,
          dropdownColor: const Color(0xFF2C2C2C),
          style: const TextStyle(color: AppColors.text, fontSize: 13),
          underline: const SizedBox(),
          items: [for (var i = 0; i < names.length; i++) DropdownMenuItem(value: i, child: Text(names[i]))],
          onChanged: (i) => i == null ? null : on(i),
        );

  Widget _control(RdmDevice d, RdmParam p) {
    switch (p.kind) {
      case 'bool':
        return _choices(const ['OFF', 'ON'], p.value != 0 ? 1 : 0, (i) => _setParam(d, p, i));
      case 'choice':
        return _choices(p.options, p.value - p.first, (i) => _setParam(d, p, i + p.first));
    }
    // a number or a text: typed, then SET
    final f = _fields.putIfAbsent(p.pid, () {
      final t = TextEditingController(text: p.kind == 'text' ? p.text : '${p.value}');
      t.addListener(() => setState(() {}));
      return t;
    });
    final typed = f.text.trim();
    final n = int.tryParse(typed);
    final ok = p.kind == 'text' ? typed.length <= 32 : n != null && n >= p.min && n <= p.max;
    return Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      DialogField(
          controller: f, width: p.kind == 'text' ? 180 : 90, keyboard: p.kind == 'text' ? null : TextInputType.number),
      if (p.kind != 'text') Text('${p.min}-${p.max}${p.unit.isNotEmpty ? ' ${p.unit}' : ''}', style: _dim),
      AppButton('SET', width: 56, height: 28, onTap: ok ? () => _setParam(d, p, p.kind == 'text' ? typed : n!) : null),
    ]);
  }

  Widget _panel(RdmDevice d, Map<String, int> links, Map<int, BoxFixture> patch) {
    final addr = int.tryParse(_addr.text.trim());
    final addrOk = addr != null && addr >= 1 && addr <= 512;
    final modes = d.modes;
    final slot = links[d.uid];
    final hint = d.missing
        ? 'missing: it did not answer the last FIND'
        : slot != null
            ? 'tile $slot "${patch[slot]?.label ?? ''}" - tap another tile to move it'
            : 'tap its tile in the grid';
    return Container(
      width: double.infinity,
      color: const Color(0xFF1C1C1E),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('${d.title}${d.label.isNotEmpty ? ' - ${d.label}' : ''}${d.identify ? ' (flashing)' : ''}',
            style: const TextStyle(color: Color(0xFF8FCBFF), fontSize: 13)),
        Text(hint, style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 12)),
        const SizedBox(width: 12),
        const Text('ADDRESS', style: TextStyle(color: AppColors.text, fontSize: 12)),
        DialogField(controller: _addr, width: 80, keyboard: TextInputType.number),
        if (modes.isNotEmpty) ...[
          const Text('MODE', style: TextStyle(color: AppColors.text, fontSize: 12)),
          DropdownButton<int>(
            value: _mode != null && _mode! >= 1 && _mode! <= modes.length ? _mode : null,
            dropdownColor: const Color(0xFF2C2C2C),
            style: const TextStyle(color: AppColors.text, fontSize: 13),
            underline: const SizedBox(),
            items: [
              for (var i = 0; i < modes.length; i++)
                DropdownMenuItem(value: i + 1, child: Text(modes[i].$2.isNotEmpty ? modes[i].$2 : '${modes[i].$1} ch')),
            ],
            onChanged: (v) => setState(() => _mode = v),
          ),
        ],
        AppButton('SET',
            width: 64,
            height: 30,
            onTap: !addrOk || d.missing
                ? null
                : () => _do({'do': 'set', 'uid': d.uid, 'addr': addr, 'mode': ?(_mode != d.mode ? _mode : null)})),
      ]),
    );
  }
}

const _cell = TextStyle(color: AppColors.text, fontSize: 12);
const _dim = TextStyle(color: Color(0x80FFFFFF), fontSize: 11);

class _Head extends StatelessWidget {
  const _Head();
  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.fromLTRB(4, 0, 4, 4),
        child: Row(children: [
          SizedBox(width: 22),
          Expanded(child: Text('FIXTURE', style: _dim)),
          SizedBox(width: 60, child: Text('ADDRESS', style: _dim)),
          SizedBox(width: 110, child: Text('TILE', style: _dim)),
        ]),
      );
}

class _Row extends StatelessWidget {
  final RdmDevice d;
  final bool univ; // the address with its universe (2-17)
  final bool chosen;
  final (String, Color) state;
  final VoidCallback onTap;
  const _Row({required this.d, required this.univ, required this.chosen, required this.state, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = d.missing ? _dim : _cell;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        decoration: BoxDecoration(
            color: chosen ? const Color(0xFF262A31) : null,
            border: const Border(bottom: BorderSide(color: Color(0xFF2A2A2C)))),
        child: Row(children: [
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.only(right: 12),
            decoration: BoxDecoration(
                color: d.identify ? const Color(0xFFFFD24A) : const Color(0xFF555555), shape: BoxShape.circle),
          ),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(d.title.isNotEmpty ? d.title : d.uid, style: text, overflow: TextOverflow.ellipsis),
            Text('${d.modeName}${d.label.isNotEmpty ? ' - ${d.label}' : ''}', style: _dim, overflow: TextOverflow.ellipsis),
          ])),
          SizedBox(width: 60, child: Text(d.addr > 0 ? '${univ ? '${d.univ}-' : ''}${d.addr}' : '-', style: text)),
          SizedBox(width: 110, child: Text(state.$1, style: TextStyle(color: state.$2, fontSize: 12))),
        ]),
      ),
    );
  }
}
