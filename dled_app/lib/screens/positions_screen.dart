// POSITIONS (DLED2_UX_FLOW.md 2.5, mockup 4.3): the stored positions as
// Classic (STORE, RENAME, SWAP, DELETE; recall WITH FIXTURES / VALUE / BY ORDER), the
// XY pad and pan / tilt faders for the selection with CENTRE / FLIP / SPREAD,
// and the position FX (4.13).

import 'dart:math' as math;

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/dialogs.dart';
import 'package:dled_ui/edit_controls.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';
import '../proto/show_view.dart';
import '../widgets/fx_panel.dart';
import 'edit_screen.dart';

class PositionsScreen extends StatefulWidget {
  final BoxClient client;
  final ProgSender prog;
  const PositionsScreen({super.key, required this.client, required this.prog});

  @override
  State<PositionsScreen> createState() => _PositionsScreenState();
}

class _PositionsScreenState extends State<PositionsScreen> {
  String? _mode; // armed: 'store' | 'rename' | 'swap' | 'delete'
  int? _swapFrom;
  // recall: WITH FIXTURES (the stored heads, their own aims) / VALUE (one aim to the
  // selection) / BY ORDER (the stored aims to the selection, in order)
  String _recall = 'fixtures';
  bool _fine = false;

  BoxClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    c.editing(true);
  }

  @override
  void dispose() {
    c.editing(false);
    super.dispose();
  }

  /// Pan / tilt of the selection: centre, mirror, or fanned out around the
  /// first one.
  void _aim(String what) {
    final sel = c.state.selection;
    for (var i = 0; i < sel.length; i++) {
      final v = c.state.obj('programmer/values/${sel[i]}');
      final pan = (v['Pan'] as num?)?.toInt() ?? 32768;
      switch (what) {
        case 'centre':
          widget.prog.set([sel[i]], 'Pan', 32768);
          widget.prog.set([sel[i]], 'Tilt', 32768);
        case 'flip':
          widget.prog.set([sel[i]], 'Pan', 65535 - pan);
        case 'spread':
          if (sel.length > 1) widget.prog.set([sel[i]], 'Pan', (pan + (i / (sel.length - 1) - 0.5) * 16384).round());
      }
    }
  }

  void _tap(int n) {
    final has = c.state.get('positions/$n') != null;
    switch (_mode) {
      case 'swap':
        if (_swapFrom == null) {
          if (has) setState(() => _swapFrom = n);
          return;
        }
        if (_swapFrom != n) c.send({'t': 'pos', 'do': 'swap', 'n': _swapFrom, 'with': n});
        _swapFrom = null;
      case 'store':
        c.send({'t': 'pos', 'do': 'store', 'n': n});
      case 'delete':
        if (has) c.send({'t': 'pos', 'do': 'delete', 'n': n});
      case 'rename':
        if (has) {
          showDialog<void>(
            context: context,
            builder: (_) => NameDialog(
              title: 'RENAME POSITION',
              initial: '${c.state.get('positions/$n/name') ?? ''}',
              onOk: (v) => c.set('positions/$n', {'name': v}),
            ),
          );
        }
      default:
        if (has) c.send({'t': 'pos', 'do': 'recall', 'n': n, 'mode': _recall});
    }
    setState(() => _mode = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final sel = c.state.selection;
      final first = sel.isEmpty ? null : c.state.obj('programmer/values/${sel.first}');
      // what was set here lately first (the box's echo can be a moment behind)
      int raw(String a) =>
          sel.isEmpty ? 32768 : widget.prog.value(sel.first, a, ((first?[a] as num?) ?? 32768).toInt());
      final pan = raw('Pan') / 257;
      final tilt = raw('Tilt') / 257;
      AppButton arm(String label, String m) => AppButton(label,
          lit: _mode == m,
          onTap: () => setState(() {
                _mode = _mode == m ? null : m;
                _swapFrom = null;
              }));
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Column(
            children: [
              AppTopBar(
                connected: c.connected,
                left: const [],
                right: [
                  arm('STORE', 'store'),
                  arm('RENAME', 'rename'),
                  arm('SWAP', 'swap'),
                  arm('DELETE', 'delete'),
                  AppButton(
                    switch (_recall) { 'value' => 'VALUE', 'order' => 'BY ORDER', _ => 'WITH FIXTURES' },
                    width: 120,
                    onTap: () => setState(() => _recall = switch (_recall) { 'fixtures' => 'value', 'value' => 'order', _ => 'fixtures' }),
                  ),
                  AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop()),
                ],
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 8, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('STORED POSITIONS', style: appHeader),
                ),
              ),
              SizedBox(
                height: 180,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Column(
                    children: [
                      for (var r = 0; r < 3; r++)
                        Expanded(
                          child: Row(children: [for (var k = 0; k < 8; k++) Expanded(child: _posTile(r * 8 + k + 1))]),
                        ),
                    ],
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 8, 8, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('AIM', style: appHeader),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      // the pad square, at most 60 % of the width: the faders keep their room
                      final side = box.maxHeight < box.maxWidth * 0.6 ? box.maxHeight : box.maxWidth * 0.6;
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: side,
                            height: side,
                            child: PositionPad(
                              pan: pan,
                              tilt: tilt,
                              fine: _fine,
                              fxPath: positionFxPath(currentFx(c, 'position')),
                              onChanged: sel.isEmpty
                                  ? null
                                  : (p, t) {
                                      widget.prog.set(sel, 'Pan', (p * 257).round());
                                      widget.prog.set(sel, 'Tilt', (t * 257).round());
                                    },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: AppPanel(
                              padding: const EdgeInsets.all(6),
                              child: Column(
                                children: [
                                  AppButtonGroup(
                                    children: [
                                      AppButton(
                                        'Fine',
                                        width: 60,
                                        lit: _fine,
                                        height: 30,
                                        onTap: () => setState(() => _fine = !_fine),
                                      ),
                                      for (final (l, w) in const [('CENTRE', 'centre'), ('FLIP', 'flip'), ('SPREAD', 'spread')])
                                        AppButton(l, width: 70, height: 30, onTap: sel.isEmpty ? null : () => _aim(w)),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Expanded(
                                    child: Row(
                                      children: [
                                        for (final a in const ['Pan', 'Tilt'])
                                          Expanded(
                                            child: LedFader(
                                              label: a,
                                              value: a == 'Pan' ? pan : tilt,
                                              colour: attrColour(a),
                                              onChanged: sel.isEmpty
                                                  ? null
                                                  // the coarse byte; the fine byte stays where it is
                                                  : (v) => widget.prog.set(sel, a, (v.round().clamp(0, 255) << 8) | (raw(a) & 0xFF)),
                                            ),
                                          ),
                                        // the low byte: the fixture's fine channel
                                        for (final a in const ['Pan', 'Tilt'])
                                          Expanded(
                                            child: LedFader(
                                              label: '$a fine',
                                              value: (raw(a) & 255).toDouble(),
                                              colour: attrColour(a),
                                              onChanged: sel.isEmpty
                                                  ? null
                                                  : (v) => widget.prog.set(
                                                      sel, a, (raw(a) & 0xFF00) | v.round().clamp(0, 255)),
                                            ),
                                          ),
                                        // the fixture's own pan / tilt speed, where its mode has one
                                        for (final a in c.state.attrsOf(sel).where((a) => a == 'PositionMSpeed' || a == 'PositionMTime').take(1))
                                          Expanded(
                                            child: LedFader(
                                              label: a == 'PositionMTime' ? 'Time' : 'Speed',
                                              value: (((first?[a] as num?) ?? 0) / 257).toDouble(),
                                              colour: const Color(0xFFB0BEC5),
                                              onChanged: (v) => widget.prog.set(sel, a, (v * 257).round()),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),

                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              SizedBox(
                height: 230,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: FxPanel(
                    client: c,
                    kind: 'position',
                    title: 'POSITION FX',
                    fxs: kPositionFxDefs,
                    enabled: sel.isNotEmpty,
                    options: (cur, update) => Wrap(spacing: 12, runSpacing: 4, children: [
                      fxOption('Direction', const [('cw', 'CW'), ('ccw', 'CCW')], '${cur['dir'] ?? 'cw'}',
                          (v) => update({'dir': v})),
                      fxOption('Steps', const [('hard', 'HARD'), ('smooth', 'SMOOTH')],
                          cur['smooth'] == true ? 'smooth' : 'hard', (v) => update({'smooth': v == 'smooth'})),
                    ]),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _posTile(int n) {
    final p = c.state.obj('positions/$n');
    final stored = p.isNotEmpty;
    final count = {...((p['pan'] as Map?) ?? const {}).keys, ...((p['tilt'] as Map?) ?? const {}).keys}.length;
    return GestureDetector(
      onTap: () => _tap(n),
      child: Container(
        foregroundDecoration: _swapFrom == n
            ? BoxDecoration(border: Border.all(color: Colors.white, width: 2), borderRadius: BorderRadius.circular(6))
            : null,
        margin: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: stored
                ? const [Color(0xFF133357), Color(0xFF1D4F86), Color(0xFF1D4F86), Color(0xFF133357)]
                : const [Color(0xFF141E28), Color(0xFF1E2E3E), Color(0xFF1E2E3E), Color(0xFF141E28)],
            stops: const [0, 0.1, 0.9, 1],
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '$n${stored && '${p['name'] ?? ''}'.isNotEmpty ? ' ${p['name']}' : ''}',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: stored ? Colors.white : Colors.white54, fontSize: 12),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                stored ? '$count fixture${count == 1 ? '' : 's'}' : '',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The position FX's figure for the pad (as the box's positionFx, fx.cpp):
/// one cycle, as pan / tilt deltas in pad units (-0.5..0.5 at full size).
List<Offset> positionFxPath(Map<String, dynamic> f) {
  final fx = '${f['fx'] ?? ''}';
  if (fx.isEmpty) return const [];
  final size = ((f['size'] as num?) ?? 49152) / 65535 * 0.5;
  final w = ((f['width'] as num?) ?? 65535) / 65535, h = ((f['height'] as num?) ?? 65535) / 65535;
  final ccw = f['dir'] == 'ccw';
  final pts = <Offset>[];
  for (var k = 0; k <= 96; k++) {
    final c = k / 96, s = c * 2 * math.pi;
    double dx = 0, dy = 0;
    switch (fx) {
      case 'circle':
        dx = math.sin(s);
        dy = math.cos(s);
      case 'eight':
        dx = math.sin(s);
        dy = math.sin(2 * s);
      case 'eightv':
        dx = math.sin(2 * s);
        dy = math.sin(s);
      case 'pan':
        dx = math.sin(s);
      case 'tilt':
        dy = math.sin(s);
      case 'square' || 'diamond':
        const sq = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0), (-1.0, -1.0)];
        const di = [(0.0, -1.0), (1.0, 0.0), (0.0, 1.0), (-1.0, 0.0), (0.0, -1.0)];
        final p = (c * 4).clamp(0.0, 3.999), side = p.floor(), t = p - side;
        final q = fx == 'square' ? sq : di;
        dx = q[side].$1 + (q[side + 1].$1 - q[side].$1) * t;
        dy = q[side].$2 + (q[side + 1].$2 - q[side].$2) * t;
      case 'cross':
        final p = c * 2;
        if (p < 1) {
          dx = math.sin(p * 2 * math.pi);
        } else {
          dy = math.sin((p - 1) * 2 * math.pi);
        }
      case 'zigzag':
        dx = math.sin(s);
        final z = (c * 4) % 1;
        dy = 4 * (z - 0.5).abs() - 1;
      case 'lift':
        dy = 1 - 2 * c;
      case 'ballyhoo':
        dx = math.sin(s) * math.cos(s * 0.5);
        dy = math.sin(s * 1.5);
      case 'steps2' || 'steps3' || 'steps4':
        final n = int.parse(fx.substring(5));
        final a = (c * n).floor() / n * 2 * math.pi;
        dx = math.sin(a);
        dy = math.cos(a);
      default:
        return const [];  // random, burst: no fixed figure
    }
    pts.add(Offset((ccw ? -dx : dx) * size * w, dy * size * h));
  }
  return pts;
}
