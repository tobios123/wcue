// PATCH (WCUE_UX_FLOW.md 2.2, mockup 2.1): Classic's page on the WCUE LED
// protocol. The shared fixture grid with pages of 64, PERSONALITY (the GDTF
// library on the box, IMPORT GDTF), RENAME, ADDRESS (universe + address),
// CLEAR, the fixture flags and COLOUR MIX (white / amber from colour, R42,
// R43). Addresses that clash show red (live/clashes); PLAYBACK / EDIT are
// locked meanwhile, as Classic. LAYOUT, MATRIX and GROUPS open their pages.

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/fixture_grid.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../gdtf/gdtf.dart';
import '../proto/box_library.dart';
import '../proto/box_client.dart';
import '../proto/show_view.dart';
import 'groups_screen.dart';
import 'layout_screen.dart';
import 'matrix_screen.dart';
import 'options_screen.dart';
import 'page_buttons.dart';
import 'rdm_screen.dart';

class PatchScreen extends StatefulWidget {
  final BoxClient client;
  const PatchScreen({super.key, required this.client});

  @override
  State<PatchScreen> createState() => _PatchScreenState();
}

class _PatchScreenState extends State<PatchScreen> {
  int _page = 0;
  final Set<int> _sel = {}; // grid tiles 0-63 on this page
  String _note = ''; // the last problem, shown in the header (no pop-ups)

  BoxClient get c => widget.client;
  List<int> get _slots => (_sel.toList()..sort()).map((i) => _page * 64 + i + 1).toList();

  Future<void> _do(Future<BoxReply> f) async {
    final r = await f;
    if (!r.ok && mounted) setState(() => _note = r.field.isNotEmpty ? '${r.code}: ${r.field}' : r.code);
  }

  void _flag(String key) {
    final fs = [for (final s in _slots) c.state.fixture(s)].whereType<BoxFixture>().toList();
    if (fs.isEmpty) return;
    final on = !fs.every((f) => f.raw[key] == true);
    for (final f in fs) {
      _do(c.set('fixtures/${f.boxSlot}', {key: on}));
    }
  }

  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  void _calibrate() {
    final first = [for (final s in _slots) c.state.fixture(s)].whereType<BoxFixture>().where((f) => f.isPatched).firstOrNull;
    if (first == null) return;
    final emitters = first.attrs.where((a) => a.startsWith('ColorAdd')).toSet().toList();
    if (emitters.isEmpty) {
      setState(() => _note = 'no colour emitters to calibrate');
      return;
    }
    showDialog<void>(
      context: context,
      builder: (_) => _CalibrateDialog(
        emitters: emitters,
        current: ((first.raw['cal'] as Map?) ?? const {}).cast<String, dynamic>(),
        onOk: (cal) {
          for (final s in _slots) {
            if (c.state.fixture(s)?.type['model'] == first.type['model']) {
              _do(c.set('fixtures/$s', {'cal': cal.isEmpty ? null : cal}));
            }
          }
        },
      ),
    );
  }

  void _colourMix() {
    final first = c.state.fixture(_slots.first);
    var white = '${first?.raw['whiteMode'] ?? 'accurate'}';
    var amber = first?.raw['amberMix'] != false;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => DialogPanel(
          title: 'COLOUR MIX',
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            dialogRow(
                'White',
                DialogSegments(
                  options: const ['Accurate', 'Brighter', 'Off'],
                  selected: ['accurate', 'brighter', 'none'].indexOf(white).clamp(0, 2),
                  segmentWidth: 96,
                  onChanged: (i) => setD(() => white = ['accurate', 'brighter', 'none'][i]),
                )),
            const SizedBox(height: 10),
            dialogRow('Amber', DialogCheckbox(value: amber, onChanged: (v) => setD(() => amber = v))),
            const SizedBox(height: 6),
            const Text(
                'White from the common part of the colour (accurate takes it out of R G B);\namber from its orange part. UV only ever from UV.',
                style: TextStyle(color: Color(0x99FFFFFF), fontSize: 11)),
            const SizedBox(height: 12),
            Row(mainAxisSize: MainAxisSize.min, children: [
              DialogButton('Ok', onTap: () {
                Navigator.pop(ctx);
                for (final s in _slots) {
                  if (c.state.fixture(s)?.isPatched == true) _do(c.set('fixtures/$s', {'whiteMode': white, 'amberMix': amber}));
                }
              }),
              const SizedBox(width: 8),
              DialogButton('Cancel', onTap: () => Navigator.pop(ctx)),
            ]),
          ]),
        ),
      ),
    );
  }

  void _clear() {
    for (final s in _slots) {
      if (c.state.get('fixtures/$s') != null) _do(c.del('fixtures/$s'));
    }
  }

  void _rename() {
    final first = c.state.fixture(_slots.first);
    showDialog<void>(
      context: context,
      builder: (_) => NameDialog(
        title: 'RENAME FIXTURE',
        initial: first?.label ?? '',
        onOk: (name) {
          for (final s in _slots) {
            _do(c.set('fixtures/$s', {'label': name}));
          }
        },
      ),
    );
  }

  void _address() {
    final first = c.state.fixture(_slots.first);
    showDialog<void>(
      context: context,
      builder: (_) => _AddressDialog(
        universe: first?.universe ?? 1,
        address: first?.address ?? 1,
        onOk: (univ, addr) {
          // consecutive: each next fixture starts after the one before
          var a = addr;
          for (final s in _slots) {
            final f = c.state.fixture(s);
            _do(c.set('fixtures/$s', {'univ': univ, 'addr': a}));
            a += f?.channels ?? 1;
          }
        },
      ),
    );
  }

  void _personality() {
    showDialog<void>(
      context: context,
      builder: (_) => LibraryDialog(
        client: c,
        onOk: (maker, typeId, mode, channels) {
          var from = 1;
          final slots = _slots.toSet();
          for (final s in _slots) {
            final old = c.state.fixture(s);
            final univ = old?.universe ?? 1;
            final addr = c.state.freeAddress(univ, channels, from: from, ignore: slots);
            _do(c.set('fixtures/$s', {'type': typeId, 'mode': mode, 'univ': univ, 'addr': addr}));
            from = addr + channels;
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final has = _sel.isNotEmpty;
          final clashes = {
            for (final s in c.state.clashes)
              if ((s - 1) ~/ 64 == _page) (s - 1) % 64
          };
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: [
                    // PATCH again: back to PLAYBACK (a toggle, as Classic)
                    AppButton('PATCH', lit: true, onTap: () => Navigator.of(context).pop()),
                    AppButton('OPTIONS',
                        onTap: () => Navigator.of(context)
                            .pushReplacement(MaterialPageRoute(builder: (_) => OptionsScreen(client: c)))),
                  ],
                  right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(
                    height: 36,
                    child: Row(children: [
                      const Padding(padding: EdgeInsets.only(left: 4, right: 8), child: Text('FIXTURES', style: appHeader)),
                      if (_note.isNotEmpty)
                        Text(_note, style: const TextStyle(color: Color(0xFFFF5050), fontSize: 12)),
                      const Spacer(),
                      const Text('PAGE', style: TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
                      const SizedBox(width: 6),
                      PageButtons(
                          pages: shownPages('fixtures', c.state.fixturePages, _page), page: _page, onPage: _setPage, height: 28),
                      TextButton(
                        onPressed: has ? () => setState(_sel.clear) : null,
                        child: Text('DESELECT ALL',
                            style: TextStyle(color: has ? const Color(0x61FFFFFF) : Colors.transparent, fontSize: 10)),
                      ),
                    ]),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: FixtureGrid(
                      fixtures: c.state.fixturesOnPage(_page),
                      selected: _sel,
                      colliding: clashes,
                      addressText: (f) => (f as BoxFixture).patchText,
                      onToggle: (i) => setState(() => _sel.contains(i) ? _sel.remove(i) : _sel.add(i)),
                      onSet: (i, on) => setState(() => on ? _sel.add(i) : _sel.remove(i)),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _panel(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      AppButtonGroup(axis: Axis.vertical, children: [
                        AppButton('PERSONALITY', width: 104, height: 40, onTap: has ? _personality : null),
                        AppButton('RENAME', width: 104, height: 40, onTap: has ? _rename : null),
                        AppButton('ADDRESS', width: 104, height: 40, onTap: has ? _address : null),
                      ]),
                      const SizedBox(width: 10),
                      AppButtonGroup(axis: Axis.vertical, children: [
                        AppButton('CLEAR', width: 104, height: 40, onTap: has ? _clear : null),
                        // the fixtures on the DMX line that answer RDM (a box with the rdm cap)
                        if (c.hasRdm) AppButton('RDM', width: 104, height: 40, onTap: () => _open(RdmScreen(client: c))),
                      ]),
                      const SizedBox(width: 10),
                      AppButtonGroup(axis: Axis.vertical, children: [
                        AppButton('LAYOUT', width: 104, height: 40, onTap: () => _open(LayoutScreen(client: c))),
                        AppButton('MATRIX', width: 104, height: 40, onTap: () => _open(MatrixScreen(client: c))),
                        AppButton('GROUPS', width: 104, height: 40, onTap: () => _open(GroupsScreen(client: c, initial: _slots))),
                      ]),
                    ])),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _panel(Center(
                        child: Wrap(spacing: 1, runSpacing: 1, children: [
                          for (final (label, key) in const [
                            ('INVERT\nPAN', 'invPan'),
                            ('INVERT\nTILT', 'invTilt'),
                            ('SWAP\nPAN/TILT', 'swapPT'),
                            ('VIRTUAL\nDIMMER', 'virtDim'),
                          ])
                            AppButton(label,
                                width: 104,
                                height: 40,
                                lit: has && _slots.every((s) => c.state.fixture(s)?.raw[key] == true),
                                onTap: has ? () => _flag(key) : null),
                          AppButton('COLOUR\nMIX', width: 104, height: 40, onTap: has ? _colourMix : null),
                          AppButton('CALIBRATE', width: 104, height: 40, onTap: has ? _calibrate : null),
                        ]),
                      )),
                    ),
                  ]),
                ),
              ]),
            ),
          );
        },
      );

  void _setPage(int p) => setState(() {
        _page = p;
        _sel.clear();
      });

  static Widget _panel(Widget child) => Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xFF2C2C2F),
          border: Border.all(color: const Color(0xFF232325)),
          borderRadius: BorderRadius.circular(4),
        ),
        child: child,
      );
}

// --- SET START ADDRESS: universe + address --------------------------------------

class _AddressDialog extends StatefulWidget {
  final int universe, address;
  final void Function(int universe, int address) onOk;
  const _AddressDialog({required this.universe, required this.address, required this.onOk});

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  late int _univ = widget.universe.clamp(1, 4);
  late final _addr = TextEditingController(text: '${widget.address}');

  @override
  void dispose() {
    _addr.dispose();
    super.dispose();
  }

  int? get _value {
    final v = int.tryParse(_addr.text.trim());
    return v != null && v >= 1 && v <= 512 ? v : null;
  }

  @override
  Widget build(BuildContext context) => DialogPanel(
        title: 'SET START ADDRESS',
        child: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Universe', style: dialogText),
            const SizedBox(height: 6),
            DialogSegments(
                options: const ['1', '2', '3', '4'],
                selected: _univ - 1,
                segmentWidth: 70,
                onChanged: (i) => setState(() => _univ = i + 1)),
            const SizedBox(height: 14),
            const Text('Address (1-512)', style: dialogText),
            const SizedBox(height: 6),
            DialogField(
                controller: _addr, width: 140, autofocus: true, keyboard: TextInputType.number, onSubmitted: (_) => _ok()),
            const SizedBox(height: 18),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              DialogButton('Ok', onTap: _value == null ? null : _ok),
              const SizedBox(width: 8),
              DialogButton('Cancel', onTap: () => Navigator.of(context).pop()),
            ]),
          ]),
        ),
      );

  void _ok() {
    final v = _value;
    if (v == null) return;
    Navigator.of(context).pop();
    widget.onOk(_univ, v);
  }
}

// --- PERSONALITY LIBRARY: maker / model / mode from the box, IMPORT GDTF -------

class LibraryDialog extends StatefulWidget {
  final BoxClient client;
  final void Function(String maker, String typeId, String mode, int channels) onOk;

  /// Where it opens (PATCH > RDM: the maker and model the fixture tells).
  final String? maker, type;
  const LibraryDialog({super.key, required this.client, required this.onOk, this.maker, this.type});

  @override
  State<LibraryDialog> createState() => _LibraryDialogState();
}

class _LibraryDialogState extends State<LibraryDialog> {
  late String? _maker = widget.maker, _type = widget.maker == null ? null : widget.type;
  String? _mode;
  String _status = '';
  String? _removing; // REMOVE tapped once: what the second tap removes
  final _makers = ScrollController();  // A-Z jumps in it
  // the box's library (on its flash) and the show's types together
  late final BoxLibrary _lib = BoxLibrary(widget.client)..loadMakers();

  @override
  void initState() {
    super.initState();
    final maker = _maker, type = _type;
    if (maker != null) _lib.loadModels(maker);
    if (maker != null && type != null) _lib.loadType(maker, type);
  }

  @override
  void dispose() {
    _makers.dispose();
    _lib.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    final picked = await FilePicker.platform
        .pickFiles(allowMultiple: true, withData: true, type: FileType.custom, allowedExtensions: ['gdtf', 'zip']);
    if (picked == null) return;
    var ok = 0, bad = 0;
    // .gdtf files, or a zip of them (a .gdtf is a zip itself: one with a description.xml)
    final files = <List<int>>[];
    for (final f in picked.files) {
      final bytes = f.bytes;
      if (bytes == null) continue;
      if ((f.extension ?? '').toLowerCase() == 'zip') {
        try {
          for (final e in ZipDecoder().decodeBytes(bytes)) {
            if (e.isFile && e.name.toLowerCase().endsWith('.gdtf')) files.add(e.content as List<int>);
          }
        } catch (_) {
          bad++;
        }
      } else {
        files.add(bytes);
      }
    }
    for (final bytes in files) {
      try {
        final t = readGdtf(Uint8List.fromList(bytes));
        // a type removed before comes back: a version past its removal
        final json = _lib.app.revive(t.id, t.toJson());
        final r = await widget.client.set('library/${t.id}', json);
        r.ok ? ok++ : bad++;
        if (r.ok) await _lib.addToBox(t.id, json);  // and the app's own library
      } on FormatException {
        bad++;
      }
    }
    if (mounted) setState(() => _status = '$ok imported${bad > 0 ? ', $bad not readable' : ''}');
  }

  /// REMOVE: the chosen model, or the chosen maker's every model, from the
  /// app's library and the box's (a removal, so no app brings it back).
  /// The first tap says what goes, the second removes it.
  Future<void> _remove(String name) async {
    final maker = _maker!, type = _type;
    final what = '$maker|${type ?? ''}';
    if (_removing != what) {
      return setState(() {
        _removing = what;
        _status = 'REMOVE again: $name leaves the library of every app and box';
      });
    }
    setState(() {
      _removing = null;
      _status = 'Removing $name...';
    });
    final err = await _lib.remove(maker, type);
    if (!mounted) return;
    setState(() {
      _status = err.isEmpty ? '$name removed' : 'Not removed: $err';
      if (err.isEmpty) {
        _type = _mode = null;
        if (type == null) _maker = null;
      }
    });
  }

  /// The chosen mode: its shared channels, its cells and the emitters it mixes.
  Widget _modeInfo(Map mode) {
    final attrs = [for (final a in (mode['attrs'] as List?) ?? const []) '$a'];
    final cells = ((mode['cells'] as num?) ?? 1).toInt();
    final perCell = cells > 1 ? attrs.length ~/ cells : attrs.length;
    bool has(String a) => attrs.any((x) => x == a || x.startsWith('${a}_'));
    const em = [('R', 'ColorAdd_R', Color(0xFFE53935)), ('G', 'ColorAdd_G', Color(0xFF43A047)), ('B', 'ColorAdd_B', Color(0xFF1E88E5)),
      ('W', 'ColorAdd_W', Color(0xFFEEEEEE)), ('A', 'ColorAdd_RY', Color(0xFFFFB300)), ('UV', 'ColorAdd_UV', Color(0xFF8E24AA))];
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(border: Border.all(color: const Color(0xFF505050)), borderRadius: BorderRadius.circular(6)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('MODE ${mode['name'] ?? ''}: ${mode['channels'] ?? attrs.length} channels',
            style: dialogText.copyWith(color: const Color(0xFF29B6F6), fontSize: 12)),
        const SizedBox(height: 4),
        Text(cells > 1 ? '$cells cells x $perCell channels${attrs.length > cells * perCell ? ' + ${attrs.length - cells * perCell} shared' : ''}' : attrs.join(', '),
            maxLines: 2, overflow: TextOverflow.ellipsis, style: dialogText.copyWith(fontSize: 12)),
        const SizedBox(height: 6),
        Row(children: [
          Text('Emitters  ', style: dialogText.copyWith(fontSize: 12)),
          for (final (l, a, col) in em)
            Container(
              width: 30,
              height: 20,
              margin: const EdgeInsets.only(right: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: has(a) ? col : const Color(0xFF3A3A3A), borderRadius: BorderRadius.circular(4)),
              child: Text(l, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: has(a) ? Colors.black : const Color(0xFF666666))),
            ),
          if (has('Color1')) Text(' + colour wheel', style: dialogText.copyWith(fontSize: 12)),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([widget.client, _lib]),
        builder: (context, _) {
          final makers = _lib.makers();
          final models = _maker == null ? const <LibModel>[] : _lib.models(_maker!);
          final names = {for (final m in models) m.id: m.model};
          final types = [for (final m in models) m.id];
          final modes = _type == null
              ? const <Map>[]
              : [for (final m in (_lib.type(_type!)?['modes'] as List?) ?? const []) m as Map];
          Widget column(String head, List<String> items, String? sel, ValueChanged<String> pick,
                  [String Function(String)? text, ScrollController? scroll]) =>
              Expanded(
                child: Column(children: [
                  SizedBox(height: 30, child: Center(child: Text(head, style: dialogText))),
                  Expanded(
                    child: ListView(controller: scroll, children: [
                      for (final it in items)
                        InkWell(
                          onTap: () => pick(it),
                          child: Container(
                            height: 44,
                            color: it == sel ? const Color(0xFF8A8A8A) : null,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            alignment: Alignment.centerLeft,
                            decoration: null,
                            child: Text(text?.call(it) ?? it, overflow: TextOverflow.ellipsis, style: dialogText),
                          ),
                        ),
                    ]),
                  ),
                ]),
              );
          return DialogPanel(
            title: 'PERSONALITY LIBRARY',
            child: SizedBox(
              width: 600,
              height: (MediaQuery.of(context).size.height - 160).clamp(300.0, 700.0),
              child: Column(children: [
                Expanded(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // A-Z: jumps to the first manufacturer with that letter
                    SizedBox(
                      width: 30,
                      child: Column(children: [
                        const SizedBox(height: 30),
                        for (final l in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split(''))
                          Expanded(
                            child: InkWell(
                              onTap: () {
                                final i = makers.indexWhere((m) => m.toUpperCase().startsWith(l));
                                if (i >= 0 && _makers.hasClients) {
                                  _makers.jumpTo((i * 44.0).clamp(0, _makers.position.maxScrollExtent));
                                }
                              },
                              child: Center(
                                  child: Text(l,
                                      style: dialogText.copyWith(
                                          fontSize: 11,
                                          color: makers.any((m) => m.toUpperCase().startsWith(l))
                                              ? const Color(0xFFB4B4B4)
                                              : const Color(0xFF555555)))),
                            ),
                          ),
                      ]),
                    ),
                    column('Manufacturer', makers, _maker, (m) {
                      setState(() {
                        _maker = m;
                        _type = _mode = null;
                        _removing = null;
                      });
                      _lib.loadModels(m);
                    }, null, _makers),
                    column('Model', types, _type, (t) {
                      setState(() {
                        _type = t;
                        _mode = null;
                        _removing = null;
                      });
                      _lib.loadType(_maker!, t);
                    }, (t) => names[t] ?? t),
                    column('Mode', [for (final m in modes) '${m['name']}'], _mode, (m) => setState(() => _mode = m),
                        (n) {
                      final ch = modes.firstWhere((m) => m['name'] == n)['channels'];
                      return n.contains('$ch') ? n : '$n ($ch ch)';
                    }),
                  ]),
                ),
                if (_mode != null) _modeInfo(modes.firstWhere((m) => m['name'] == _mode, orElse: () => const {})),
                if (makers.isEmpty && !_lib.loading)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('The library is empty: IMPORT GDTF adds fixture files (.gdtf).', style: dialogText),
                  ),
                const SizedBox(height: 10),
                Row(children: [
                  DialogButton('IMPORT GDTF', width: 140, onTap: _import),
                  const SizedBox(width: 8),
                  DialogButton('REMOVE',
                      width: 100,
                      onTap: _maker == null ? null : () => _remove(_type == null ? 'every ${_maker!} model' : names[_type] ?? _type!)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(
                          _status.isNotEmpty
                              ? _status
                              : _lib.error.isNotEmpty
                                  ? _lib.error
                                  : _lib.loading
                                      ? 'Reading the library...'
                                      : '',
                          style: dialogText.copyWith(fontSize: 12))),
                  DialogButton('Ok',
                      onTap: _mode == null
                          ? null
                          : () async {
                              final m = modes.firstWhere((m) => m['name'] == _mode);
                              final maker = _maker!, type = _type!, mode = _mode!;
                              // a type from the box's library goes into the show first
                              final err = await _lib.intoShow(maker, type);
                              if (!context.mounted) return;
                              if (err.isNotEmpty) return setState(() => _status = 'Not patched: $err');
                              Navigator.of(context).pop();
                              widget.onOk(maker, type, mode, (m['channels'] as num?)?.toInt() ?? 1);
                            }),
                  const SizedBox(width: 8),
                  DialogButton('Cancel', onTap: () => Navigator.of(context).pop()),
                ]),
              ]),
            ),
          );
        },
      );
}

/// CALIBRATE (R46): each emitter's strength in % for the selected
/// fixtures, so different fixtures match.
class _CalibrateDialog extends StatefulWidget {
  final List<String> emitters;
  final Map<String, dynamic> current;
  final void Function(Map<String, dynamic> cal) onOk;
  const _CalibrateDialog({required this.emitters, required this.current, required this.onOk});

  @override
  State<_CalibrateDialog> createState() => _CalibrateDialogState();
}

class _CalibrateDialogState extends State<_CalibrateDialog> {
  late final Map<String, double> _v = {
    for (final e in widget.emitters) e: ((widget.current[e] as num?) ?? 100).toDouble(),
  };

  @override
  Widget build(BuildContext context) => DialogPanel(
        title: 'CALIBRATE',
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Emitter strength in %, so this fixture matches the others', style: dialogText),
          const SizedBox(height: 8),
          SizedBox(
            height: 170,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final e in widget.emitters)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: SizedBox(
                    width: 64,
                    child: WindowFader(
                      label: attrLabel(e),
                      value: _v[e]!,
                      max: 100,
                      onChanged: (x) => setState(() => _v[e] = x),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 10),
          Row(mainAxisSize: MainAxisSize.min, children: [
            DialogButton('Ok', onTap: () {
              Navigator.pop(context);
              widget.onOk({for (final e in widget.emitters) if (_v[e]! < 100) e: _v[e]!.round()});
            }),
            const SizedBox(width: 8),
            DialogButton('Reset', onTap: () => setState(() => _v.updateAll((_, _) => 100))),
            const SizedBox(width: 8),
            DialogButton('Cancel', onTap: () => Navigator.pop(context)),
          ]),
        ]),
      );
}
