// EDIT (WCUE_UX_FLOW.md 2.5, mockup 4.1): Classic's page on the WCUE LED
// protocol. Cues of the playback on top (ADD / REMOVE), the fixtures in the
// middle with FIXTURES / GROUPS and the selection tools, the cue buttons on
// the right (RENAME, CONDITION, DELAY, FADE, LOAD, RECORD, CLEAR, CLEAR
// ALL), and at the bottom INTENSITY FX (Classic's dialog), quick colours and
// the faders of the selection, full width, with COLOUR >, POSITION > and
// BEAM > to their pages. The top bar only goes back (decided). While EDIT or
// one of its pages is open, the box shows the programmer (as Classic).

import 'dart:async';

import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/edit_controls.dart';
import 'package:wcue_ui/fixture_grid.dart';
import 'package:flutter/material.dart';

import '../gdtf/gdtf.dart';
import '../proto/box_client.dart';
import '../proto/show_view.dart';
import '../widgets/fx_panel.dart';
import 'beam_screen.dart';
import 'colour_screen.dart';
import 'positions_screen.dart';
import 'page_buttons.dart';

/// Programmer values, sent to the box at most every 40 ms (faders move fast).
class ProgSender {
  final BoxClient client;
  final Map<String, Map<String, int>> _pending = {};
  // what was set here lately: a fader shows it while it moves (the box's echo
  // comes later and would pull the fader back for a moment)
  final Map<String, (int, DateTime)> _recent = {};
  Timer? _t;
  ProgSender(this.client);

  /// The value set here for [slot] / [attr] in the last 0.6 s, else [fallback].
  int value(int slot, String attr, int fallback) {
    final r = _recent['$slot/$attr'];
    if (r == null || DateTime.now().difference(r.$2) > const Duration(milliseconds: 600)) return fallback;
    return r.$1;
  }

  void set(Iterable<int> slots, String attr, int value) {
    final now = DateTime.now();
    for (final s in slots) {
      (_pending['$s'] ??= {})[attr] = value.clamp(0, 65535);
      _recent['$s/$attr'] = (value.clamp(0, 65535), now);
    }
    _t ??= Timer(const Duration(milliseconds: 40), flush);
  }

  void flush() {
    _t = null;
    if (_pending.isEmpty) return;
    client.send({'t': 'prog', 'set': Map.of(_pending)});
    _pending.clear();
  }

  void dispose() {
    flush();
    _t?.cancel();
  }
}

/// A fader's colour by attribute.
Color attrColour(String a) => switch (a) {
      'ColorAdd_R' => const Color(0xFFE53935),
      'ColorAdd_G' => const Color(0xFF43A047),
      'ColorAdd_B' => const Color(0xFF1E88E5),
      'ColorAdd_W' || 'ColorAdd_CW' => const Color(0xFFEEEEEE),
      'ColorAdd_WW' => const Color(0xFFFFCC80),
      'ColorAdd_RY' => const Color(0xFFFFA000),
      'ColorAdd_GY' => const Color(0xFFC6FF00),
      'ColorAdd_UV' => const Color(0xFF7C4DFF),
      'ColorAdd_C' || 'ColorSub_C' => const Color(0xFF00BCD4),
      'ColorAdd_M' || 'ColorSub_M' => const Color(0xFFE91E63),
      'ColorAdd_Y' || 'ColorSub_Y' => const Color(0xFFFFEB3B),
      'Pan' || 'Tilt' => const Color(0xFF29B6F6),
      _ => const Color(0xFFBBBBBB),
    };

class EditScreen extends StatefulWidget {
  final BoxClient client;
  final int playback; // 1-based
  const EditScreen({super.key, required this.client, required this.playback});

  @override
  State<EditScreen> createState() => _EditScreenState();
}

class _EditScreenState extends State<EditScreen> {
  int _page = 0;
  bool _groups = false;
  bool _fine = false;  // the faders set the fine part (low byte) of the value
  int? _cue; // the selected cue number
  late final ProgSender _prog = ProgSender(widget.client);

  BoxClient get c => widget.client;
  int get pb => widget.playback;
  List<Map<String, dynamic>> get _cues =>
      [for (final q in c.state.list('playbacks/$pb/cues')) (q as Map).cast<String, dynamic>()];
  int? get _cueIndex {
    final i = _cues.indexWhere((q) => q['n'] == _cue);
    return i < 0 ? null : i + 1;
  }

  @override
  void initState() {
    super.initState();
    c.editing(true);
  }

  @override
  void dispose() {
    _prog.dispose();
    c.editing(false);
    super.dispose();
  }

  Future<void> _intensityFx() => showDialog<void>(
        context: context,
        builder: (ctx) => DialogPanel(
          title: 'INTENSITY FX',
          child: SizedBox(
            width: 620,
            height: 330,
            child: Column(children: [
              Expanded(
                child: ListenableBuilder(
                  listenable: c,
                  builder: (context, _) => FxPanel(
                    client: c,
                    kind: 'intensity',
                    title: 'INTENSITY FX',
                    fxs: kIntensityFxDefs,
                    enabled: c.state.selection.isNotEmpty,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // the FX runs as it is set: Ok just closes the window
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                DialogButton('Ok', onTap: () => Navigator.of(ctx).pop()),
              ]),
            ]),
          ),
        ),
      );

  // --- selection ---------------------------------------------------------------

  void _select(List<int> fixtures, {List<int> groups = const []}) =>
      c.send({'t': 'sel', 'fixtures': fixtures, 'groups': groups});

  void _toggle(int tile) {
    final s = _page * 64 + tile + 1;
    final cur = c.state.selection;
    _select(cur.contains(s) ? (cur..remove(s)) : (cur..add(s)));
  }

  void _setTile(int tile, bool on) {
    final s = _page * 64 + tile + 1;
    final cur = c.state.selection;
    if (on && !cur.contains(s)) _select(cur..add(s));
    if (!on && cur.contains(s)) _select(cur..remove(s));
  }

  void _toggleGroup(int tile) {
    final g = _page * 64 + tile + 1;
    final cur = [for (final v in c.state.list('programmer/selection/groups')) (v as num).toInt()];
    final next = cur.contains(g) ? (cur..remove(g)) : (cur..add(g));
    c.send({'t': 'sel', 'fixtures': <int>[], 'groups': next});
  }

  // --- cue buttons ---------------------------------------------------------------

  Future<void> _cueText(String title, String field, String initial, {String clearTo = ''}) async {
    final i = _cueIndex;
    if (i == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => NameDialog(
        title: title,
        initial: initial,
        clearTo: clearTo,
        onOk: (v) {
          if (field == 'label') {
            c.set('playbacks/$pb/cues/$i', {'label': v});
          } else {
            final secs = double.tryParse(v.replaceAll('s', '').replaceAll(',', '.').trim());
            if (secs != null && secs >= 0) c.set('playbacks/$pb/cues/$i', {field: (secs * 1000).round()});
          }
        },
      ),
    );
  }

  Future<void> _times(String title, String field) async {
    final i = _cueIndex;
    if (i == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _TimesDialog(
        title: title,
        cue: _cues[i - 1],
        field: field,
        onOk: (v) => c.set('playbacks/$pb/cues/$i', v),
      ),
    );
  }

  Future<void> _condition() async {
    final i = _cueIndex;
    if (i == null) return;
    const opts = ['halt', 'follow', 'wait'];
    final cur = opts.indexOf('${_cues[i - 1]['cond'] ?? 'halt'}');
    await showDialog<void>(
      context: context,
      builder: (ctx) => DialogPanel(
        title: 'CONDITION',
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DialogSegments(
              options: const ['Halt', 'Follow', 'Wait'],
              selected: cur < 0 ? 0 : cur,
              segmentWidth: 86,
              onChanged: (n) async {
                c.set('playbacks/$pb/cues/$i', {'cond': opts[n]});
                Navigator.of(ctx).pop();
                if (opts[n] == 'wait') await _cueText('WAIT (after the fade, then the next cue)', 'wait', _secs(_cues[i - 1]['wait']), clearTo: '0s');
              }),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Halt: stay. Follow: the next cue when the fade is done. Wait: then a WAIT time more.',
                style: TextStyle(color: Color(0x80FFFFFF), fontSize: 11)),
          ),
        ]),
      ),
    );
  }

  String _secs(dynamic ms) {
    final v = ((ms as num?) ?? 0) / 1000;
    return v == v.roundToDouble() ? '${v.round()}s' : '${v}s';
  }

  // --- build ------------------------------------------------------------------

  static const double _cuesHeight = 150; // the cue list's strip
  static const double _oneColumn = 380; // what the eight cue buttons need in one column
  static const double _lowMiddle = 190; // fixtures and cue buttons on a low screen

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final cues = _cues;
          final sel = c.state.selection;
          final hasCue = _cueIndex != null;
          final label = '${c.state.get('playbacks/$pb/label') ?? ''}';
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: LayoutBuilder(builder: (context, screen) {
              // a low screen: the faders give up height first (300 down to 200),
              // so the fixtures and the cue buttons keep [_lowMiddle]
              final rest = screen.maxHeight - AppTopBar.height - _cuesHeight;
              final bottom = (rest - _lowMiddle).clamp(200.0, 300.0);
              final middle = rest - bottom;
              return Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [],
                  right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
                ),
                SizedBox(
                  height: _cuesHeight,
                  child: Row(children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('CUES - $pb${label.isNotEmpty ? ' $label' : ''}', style: appHeader),
                          const SizedBox(height: 4),
                          Expanded(
                            child: AppPanel(
                              padding: const EdgeInsets.all(2),
                              child: ListView(scrollDirection: Axis.horizontal, children: [
                                for (final q in cues) _cueTile(q, q['n'] == _cue),
                              ]),
                            ),
                          ),
                        ]),
                      ),
                    ),
                    SizedBox(
                      width: 98,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 28),
                        child: AppButtonGroup(axis: Axis.vertical, children: [
                          AppButton('ADD', width: 88, height: 40, onTap: () {
                            final next = cues.isEmpty ? 1 : ((cues.last['n'] as num?)?.toInt() ?? cues.length) + 1;
                            c.send({'t': 'cue', 'pb': pb, 'do': 'add', 'cue': next});  // empty: RECORD fills it
                            setState(() => _cue = next);
                          }),
                          AppButton('REMOVE',
                              width: 88,
                              height: 40,
                              onTap: hasCue ? () => c.send({'t': 'cue', 'pb': pb, 'do': 'delete', 'cue': _cue}) : null),
                        ]),
                      ),
                    ),
                  ]),
                ),
                Expanded(
                  child: Row(children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(6, 4, 0, 2),
                        child: Column(children: [
                          SizedBox(height: 36, child: _fixtureBar()),
                          Expanded(
                            child: AppPanel(
                              padding: const EdgeInsets.all(4),
                              child: _groups ? _groupGrid() : _fixtureGrid(sel),
                            ),
                          ),
                        ]),
                      ),
                    ),
                    _cueButtons(cues, hasCue, twoColumns: middle < _oneColumn),
                  ]),
                ),
                _bottom(sel, bottom),
              ]);
              }),
            ),
          );
        },
      );

  /// RENAME ... FADE and LOAD ... CLEAR ALL: one column, or two side by side
  /// on a low screen, where the lower four would end up behind the faders.
  Widget _cueButtons(List<Map<String, dynamic>> cues, bool hasCue, {required bool twoColumns}) {
    return LayoutBuilder(builder: (context, box) {
      final w = twoColumns ? 80.0 : 88.0;
      final h = twoColumns ? ((box.maxHeight - 46 - 7) / 4).clamp(20.0, 40.0) : 40.0;
      final edit = AppButtonGroup(axis: Axis.vertical, children: [
        AppButton('RENAME',
            width: w,
            height: h,
            onTap: hasCue ? () => _cueText('RENAME CUE', 'label', '${_cues[_cueIndex! - 1]['label'] ?? ''}') : null),
        AppButton('CONDITION', width: w, height: h, onTap: hasCue ? _condition : null),
        AppButton('DELAY', width: w, height: h, onTap: hasCue ? () => _times('ENTER DELAY', 'delay') : null),
        AppButton('FADE', width: w, height: h, onTap: hasCue ? () => _times('ENTER FADE', 'fade') : null),
      ]);
      final record = AppButtonGroup(axis: Axis.vertical, children: [
        AppButton('LOAD',
            width: w,
            height: h,
            onTap: hasCue ? () => c.send({'t': 'cue', 'pb': pb, 'do': 'load', 'cue': _cue}) : null),
        AppButton('RECORD', width: w, height: h, onTap: () {
          final n = _cue ?? (cues.isEmpty ? 1 : ((cues.last['n'] as num?)?.toInt() ?? 0) + 1);
          c.send({'t': 'cue', 'pb': pb, 'do': 'record', 'cue': n});
          setState(() => _cue = n);
        }),
        AppButton('CLEAR', width: w, height: h, onTap: () => c.send({'t': 'prog', 'do': 'clear'})),
        AppButton('CLEAR ALL', width: w, height: h, onTap: () => c.send({'t': 'prog', 'do': 'clear_all'})),
      ]);
      return SizedBox(
        width: twoColumns ? 178 : 98,
        child: Padding(
          padding: const EdgeInsets.only(top: 40, bottom: 6),
          child: twoColumns
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [edit, record])
              : Column(children: [edit, const Spacer(), record]),
        ),
      );
    });
  }

  /// A cue holds data: values, FX, a palette, colours or an effect (Classic: a red border).
  static bool _cueHasData(Map<String, dynamic> q) =>
      ((q['values'] as Map?)?.values.any((v) => v is Map && v.isNotEmpty) ?? false) ||
      ((q['fx'] as List?)?.isNotEmpty ?? false) ||
      q['palette'] != null ||
      q['effect'] != null ||
      ((q['colours'] as Map?)?.isNotEmpty ?? false);

  // As Classic: name (or number), delay, condition, fade; red border when it holds data
  /// Whether the programmer (what RECORD stores, or what LOAD brought back) uses
  /// [part]: red outline on its button, as Classic.
  bool _uses(String part) {
    if (currentFx(c, part).isNotEmpty) return true;
    final p = c.state.obj('programmer');
    if (part == 'colour' && (p['palette'] != null || p['effect'] != null)) return true;
    for (final v in c.state.obj('programmer/values').values) {
      if (v is! Map) continue;
      for (final a in v.keys.map((k) => '$k')) {
        // 0 holds nothing (as Classic / the LPU: an imported cue keeps every channel at 0)
        // and pan / tilt at the centre is where a head rests anyway (the LPU's idle)
        final n = ((v[a] as num?) ?? 0).toInt();
        if (a == 'Pan' || a == 'Tilt' ? (n == 32767 || n == 32768) : n == 0) continue;
        final isColour = a.startsWith('ColorAdd') || a.startsWith('ColorSub') || a == 'Color1';
        final isPos = a == 'Pan' || a == 'Tilt' || a.startsWith('PositionM');
        final isBeam = !isColour && !isPos && a != 'Dimmer';
        if ((part == 'colour' && isColour) || (part == 'position' && isPos) || (part == 'beam' && isBeam)) return true;
      }
    }
    return false;
  }

  Widget _cueTile(Map<String, dynamic> q, bool selected) => GestureDetector(
        onTap: () => setState(() => _cue = (q['n'] as num?)?.toInt()),
        child: Container(
          width: 96,
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF34404E) : const Color(0xFF1B232D),
            border: Border.all(
                color: _cueHasData(q) ? const Color(0xFFE02828) : (selected ? Colors.white70 : const Color(0xFF5A5E66)),
                width: selected || _cueHasData(q) ? 2 : 1),
            borderRadius: BorderRadius.circular(9),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
          child: Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            for (final line in [
              '${q['label'] ?? ''}'.isEmpty ? '${q['n']}' : '${q['label']}',
              _secs(q['delay']),
              switch ('${q['cond'] ?? 'halt'}') { 'follow' => 'Follow', 'wait' => 'Wait ${_secs(q['wait'])}', _ => 'Halt' },
              _secs(q['fade']),
            ])
              Text(line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: selected ? Colors.white : AppColors.text, fontSize: 12)),
          ]),
        ),
      );

  Widget _fixtureBar() => Row(children: [
        AppButtonGroup(children: [
          AppButton('FIXTURES', width: 84, height: 30, lit: !_groups, onTap: () => setState(() => _groups = false)),
          AppButton('GROUPS', width: 74, height: 30, lit: _groups, onTap: () => setState(() => _groups = true)),
        ]),
        const SizedBox(width: 4),
        PageButtons(
            pages: shownPages('fixtures', c.state.fixturePages, _page),
            page: _page,
            onPage: (p) => setState(() => _page = p),
            plus: false,
            width: 30,
            height: 30),
        const Spacer(),
        AppButtonGroup(children: [
          for (final (l, d) in const [('ALL', 'all'), ('ODD', 'odd'), ('EVEN', 'even'), ('INV', 'invert'), ('‹', 'prev'), ('›', 'next')])
            AppButton(l, width: l.length == 1 ? 30 : 48, height: 30, onTap: () => c.send({'t': 'sel', 'do': d})),
        ]),
      ]);

  Widget _fixtureGrid(List<int> sel) {
    final cueFixtures = {for (final v in (_loadedCue['fixtures'] as List?) ?? const []) (v as num).toInt()};
    return FixtureGrid(
      fixtures: c.state.fixturesOnPage(_page),
      selected: {for (final s in sel) if ((s - 1) ~/ 64 == _page) (s - 1) % 64},
      recorded: {for (final s in cueFixtures) if ((s - 1) ~/ 64 == _page) (s - 1) % 64},
      square: false,
      titleSize: 11,
      onToggle: _toggle,
      onSet: _setTile,
    );
  }

  /// The cue LOAD (or RECORD) brought into the programmer, on this playback ({} = none):
  /// its fixtures and groups are outlined red, as Classic.
  Map<String, dynamic> get _loadedCue {
    final l = c.state.obj('programmer/loaded');
    if ((l['pb'] as num?)?.toInt() != pb) return const {};
    for (final q in _cues) {
      if (q['n'] == l['cue']) return q;
    }
    return const {};
  }

  Widget _groupGrid() {
    final groups = <GridFixture>[];
    c.state.obj('groups').forEach((k, v) {
      final n = int.tryParse(k);
      if (n == null || (n - 1) ~/ 64 != _page || v is! Map) return;
      groups.add(_GroupTile((n - 1) % 64, '${v['name'] ?? ''}', ((v['fixtures'] as List?) ?? const []).length));
    });
    final sel = {
      for (final v in c.state.list('programmer/selection/groups'))
        if (((v as num).toInt() - 1) ~/ 64 == _page) (v.toInt() - 1) % 64
    };
    final loadedGroups = {
      for (final v in (_loadedCue['groups'] as List?) ?? const [])
        if (((v as num).toInt() - 1) ~/ 64 == _page) (v.toInt() - 1) % 64
    };
    return FixtureGrid(
      fixtures: groups,
      selected: sel,
      recorded: loadedGroups,
      square: false,
      titleSize: 11,
      onToggle: _toggleGroup,
      onSet: (t, on) {
        if (sel.contains(t) != on) _toggleGroup(t);
      },
    );
  }

  Widget _bottom(List<int> sel, double height) {
    final attrs = c.state.attrsOf(sel);
    // the faders show the first selected fixture that has values set (a LOADed cue's
    // blue may sit on the second), else the first selected one
    final first = sel.map((s) => c.state.obj('programmer/values/$s')).where((v) => v.isNotEmpty).firstOrNull ??
        (sel.isEmpty ? null : c.state.obj('programmer/values/${sel.first}'));
    const quick = [
      Color(0xFFFF0000), Color(0xFFFF8000), Color(0xFFFFFF00), Color(0xFF00FF00), Color(0xFF00FFFF),
      Color(0xFF0000FF), Color(0xFF8000FF), Color(0xFFFF00FF), Color(0xFFFFFFFF), Color(0xFFFFD8A0),
    ];
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
      child: AppPanel(
        padding: const EdgeInsets.all(6),
        child: Column(children: [
          Row(children: [
            AppButtonGroup(children: [
              AppButton('⌂', width: 40, height: 32, onTap: () => c.send({'t': 'prog', 'do': 'home'})),
              AppButton('Fine', width: 56, height: 32, lit: _fine, onTap: () => setState(() => _fine = !_fine)),
              AppButton('INTENSITY FX',
                  width: 110,
                  height: 32,
                  outline: currentFx(c, 'intensity').isNotEmpty ? const Color(0xFFE02828) : null,
                  onTap: sel.isEmpty ? null : _intensityFx),
            ]),
            const Spacer(),
            AppButtonGroup(children: [
              AppButton('COLOUR ›',
                  width: 92,
                  height: 32,
                  outline: _uses('colour') ? const Color(0xFFE02828) : null,
                  onTap: sel.isEmpty ? null : () => _open(ColourScreen(client: c))),
              AppButton('POSITION ›',
                  width: 100,
                  height: 32,
                  outline: _uses('position') ? const Color(0xFFE02828) : null,
                  onTap: () => _open(PositionsScreen(client: c, prog: _prog))),
              AppButton('BEAM ›',
                  width: 80,
                  height: 32,
                  outline: _uses('beam') ? const Color(0xFFE02828) : null,
                  onTap: () => _open(BeamScreen(client: c, prog: _prog))),
            ]),
          ]),
          const SizedBox(height: 6),
          SizedBox(
            height: 26,
            child: Row(children: [
              for (final q in quick)
                Expanded(
                  child: GestureDetector(
                    onTap: sel.isEmpty
                        ? null
                        : () => c.send({
                              't': 'colour',
                              'rgb': [(q.r * 65535).round(), (q.g * 65535).round(), (q.b * 65535).round()],
                            }),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                          color: q,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: const Color(0xFF5A5E66))),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: attrs.isEmpty
                ? Center(
                    child: Text(sel.isEmpty ? 'Select fixtures' : 'No faders: the selected fixtures have no patched mode',
                        style: const TextStyle(color: AppColors.header, fontSize: 12)))
                : Row(children: [
                    for (final a in attrs)
                      Expanded(
                        child: LedFader(
                          label: attrLabel(a),
                          value: _fine
                              ? (((first?[a] as num?) ?? 0).toInt() & 255).toDouble()
                              : (((first?[a] as num?) ?? 0) / 257).toDouble(),
                          colour: attrColour(a),
                          onChanged: (v) => _prog.set(
                              sel,
                              a,
                              _fine
                                  ? (((first?[a] as num?) ?? 0).toInt() & 0xFF00) | v.round().clamp(0, 255)
                                  : (v * 257).round()),
                        ),
                      ),
                  ]),
          ),
        ]),
      ),
    );
  }

  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
}

/// A group on the shared grid: its name, and how many fixtures it holds.
class _GroupTile implements GridFixture {
  @override
  final int slot;
  @override
  final String label;
  final int count;
  _GroupTile(this.slot, this.label, this.count);
  @override
  bool get isPatched => true;
  @override
  String get manufacturer => '$count fixture${count == 1 ? '' : 's'}';
  @override
  String get model => '';
  @override
  String get mode => '';
  @override
  int get address => 0;
  @override
  bool get invertPan => false;
  @override
  bool get invertTilt => false;
  @override
  bool get swapPanTilt => false;
  @override
  bool get virtualDimmer => false;
}

/// FADE / DELAY of a cue: the cue's time, and optionally its own time per
/// attribute group (R14: colour slower than intensity ...). Empty = the
/// cue's time.
class _TimesDialog extends StatefulWidget {
  final String title;
  final Map<String, dynamic> cue;
  final String field; // 'fade' or 'delay'
  final void Function(Map<String, dynamic> changes) onOk;
  const _TimesDialog({required this.title, required this.cue, required this.field, required this.onOk});

  @override
  State<_TimesDialog> createState() => _TimesDialogState();
}

class _TimesDialogState extends State<_TimesDialog> {
  static const groups = [('intensity', 'Intensity'), ('colour', 'Colour'), ('position', 'Position'), ('beam', 'Beam')];
  late final Map<String, dynamic> _old = ((widget.cue['${widget.field}s'] as Map?) ?? const {}).cast<String, dynamic>();
  late final _all = TextEditingController(text: _s(widget.cue[widget.field]));
  late final Map<String, TextEditingController> _g = {
    for (final (k, _) in groups) k: TextEditingController(text: _old[k] == null ? '' : _s(_old[k])),
  };

  static String _s(dynamic ms) {
    final v = ((ms as num?) ?? 0) / 1000;
    return v == v.roundToDouble() ? '${v.round()}' : '$v';
  }

  static int? _ms(String t) {
    final v = double.tryParse(t.replaceAll('s', '').replaceAll(',', '.').trim());
    return v == null || v < 0 ? null : (v * 1000).round();
  }

  @override
  Widget build(BuildContext context) => DialogPanel(
        title: widget.title,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          dialogRow('Cue (s)', DialogField(controller: _all, width: 90, keyboard: TextInputType.number, autofocus: true)),
          const SizedBox(height: 10),
          const Text('Per group (empty: the cue\u2019s time)', style: dialogText),
          const SizedBox(height: 6),
          for (final (k, l) in groups)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: dialogRow(l, DialogField(controller: _g[k]!, width: 90, keyboard: TextInputType.number)),
            ),
          const SizedBox(height: 6),
          Row(mainAxisSize: MainAxisSize.min, children: [
            DialogButton('Ok', onTap: () {
              Navigator.pop(context);
              final groupsOut = <String, dynamic>{
                for (final (k, _) in groups)
                  k: ?_ms(_g[k]!.text),
              };
              widget.onOk({
                widget.field: _ms(_all.text) ?? 0,
                '${widget.field}s': groupsOut.isEmpty ? null : groupsOut,
              });
            }),
            const SizedBox(width: 8),
            DialogButton('Cancel', onTap: () => Navigator.pop(context)),
          ]),
        ]),
      );
}
