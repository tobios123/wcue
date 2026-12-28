// LAYOUT (DLED2_UX_FLOW.md 2.4, R50-R57, from PATCH): where the fixtures
// and matrices are. A grid canvas with the placed ones; the NOT PLACED strip
// at the side. Drag a fixture onto the grid (or move a placed one); a single
// head is one square, a bar a line of its cells (ROTATE turns it), a screen
// a block of w x h cells (SCREEN 1:n: n x n pixels a cell; R110: a 2D effect
// over screens and fixtures together is drawn over this layout). AUTO places
// the selected ones in a row, a block or a circle. layout/<slot> keeps x, y,
// rot, flip (and w, h for a screen); 3D was dropped (R56).

import 'dart:math' as math;

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';
import '../proto/show_view.dart';

class LayoutScreen extends StatefulWidget {
  final BoxClient client;
  const LayoutScreen({super.key, required this.client});

  @override
  State<LayoutScreen> createState() => _LayoutScreenState();
}

class _LayoutScreenState extends State<LayoutScreen> {
  final Set<int> _sel = {};
  double _cell = 18;
  final _canvas = GlobalKey();

  BoxClient get c => widget.client;

  List<BoxFixture> get _all {
    final out = <BoxFixture>[];
    for (var p = 0; p < c.state.fixturePages; p++) {
      out.addAll(c.state.fixturesOnPage(p).where((f) => f.isPatched));
    }
    out.sort((a, b) => a.boxSlot.compareTo(b.boxSlot));
    return out;
  }

  /// The fixture's size on the grid before rotation: (w, h) in cells.
  (int, int) _size(BoxFixture f) {
    if (f.matrix != null) {
      // R110: a screen covers w x h layout cells (default 4 pixels a cell, as
      // the box); effects across screens and fixtures are drawn over these
      final p = _pos(f.boxSlot);
      final (pw, ph) = _pixels(f);
      return (((p['w'] as num?) ?? math.max(1, pw ~/ 4)).toInt().clamp(1, 256),
          ((p['h'] as num?) ?? math.max(1, ph ~/ 4)).toInt().clamp(1, 256));
    }
    final cells = ((f.modeInfo['cells'] as num?) ?? 1).toInt();
    return (cells.clamp(1, 64), 1);
  }

  Map<String, dynamic> _pos(int slot) => c.state.obj('layout/$slot');

  /// A screen's size in pixels (the matrix, or its segment).
  (int, int) _pixels(BoxFixture f) {
    final m = c.state.obj('matrices/${f.matrix}');
    final pan = (m['panels'] as Map?) ?? const {};
    var w = ((pan['w'] as num?) ?? 16).toInt() * ((pan['cols'] as num?) ?? 1).toInt();
    var h = ((pan['h'] as num?) ?? 16).toInt() * ((pan['rows'] as num?) ?? 1).toInt();
    final seg = c.state.obj('fixtures/${f.boxSlot}')['seg'];
    final segs = (m['segments'] as List?) ?? const [];
    if (seg is num && seg > 0 && seg <= segs.length && segs[seg.toInt() - 1] is Map) {
      final s = segs[seg.toInt() - 1] as Map;
      w = ((s['x1'] as num?) ?? w).toInt() - ((s['x0'] as num?) ?? 0).toInt();
      h = ((s['y1'] as num?) ?? h).toInt() - ((s['y0'] as num?) ?? 0).toInt();
    }
    return (math.max(1, w), math.max(1, h));
  }

  void _place(int slot, int x, int y) => c.set('layout/$slot', {'x': x.clamp(0, 999), 'y': y.clamp(0, 999), 'rot': _pos(slot)['rot'] ?? 0});

  void _auto(String how) {
    final list = _all.where((f) => _sel.contains(f.boxSlot)).toList();
    if (list.isEmpty) return;
    final p0 = _pos(list.first.boxSlot);
    final x0 = ((p0['x'] as num?) ?? 2).toInt(), y0 = ((p0['y'] as num?) ?? 2).toInt();
    final n = list.length;
    for (var i = 0; i < n; i++) {
      final (w, _) = _size(list[i]);
      int x, y;
      switch (how) {
        case 'row':
          x = x0 + i * (w + 1);
          y = y0;
        case 'block':
          final cols = math.sqrt(n).ceil();
          x = x0 + (i % cols) * (w + 1);
          y = y0 + (i ~/ cols) * 2;
        default: // circle
          final r = math.max(3, n);
          x = (x0 + r + r * math.cos(i / n * 2 * math.pi)).round();
          y = (y0 + r + r * math.sin(i / n * 2 * math.pi)).round();
      }
      _place(list[i].boxSlot, x, y);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final all = _all;
          final placed = [for (final f in all) if (c.state.get('layout/${f.boxSlot}') != null) f];
          final unplaced = [for (final f in all) if (c.state.get('layout/${f.boxSlot}') == null) f];
          final selPlaced = placed.any((f) => _sel.contains(f.boxSlot));
          var cw = 48, ch = 32;
          for (final f in placed) {
            final p = _pos(f.boxSlot);
            final (w, h) = _size(f);
            final rot = ((p['rot'] as num?) ?? 0).toInt() % 180 == 90;
            cw = math.max(cw, ((p['x'] as num?) ?? 0).toInt() + (rot ? h : w) + 4);
            ch = math.max(ch, ((p['y'] as num?) ?? 0).toInt() + (rot ? w : h) + 4);
          }
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [],
                  right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    const Text('LAYOUT', style: appHeader),
                    AppButtonGroup(children: [
                      AppButton('ROTATE', width: 72, height: 30, onTap: selPlaced ? () => _each(placed, (p) => {'rot': ((((p['rot'] as num?) ?? 0).toInt()) + 90) % 360}) : null),
                      AppButton('FLIP', width: 56, height: 30, onTap: selPlaced ? () => _each(placed, (p) => {'flip': p['flip'] != true}) : null),
                      AppButton('REMOVE', width: 76, height: 30, onTap: selPlaced ? () => _remove(placed) : null),
                    ]),
                    AppButtonGroup(children: [
                      for (final (l, h) in const [('AUTO ROW', 'row'), ('AUTO BLOCK', 'block'), ('AUTO CIRCLE', 'circle')])
                        AppButton(l, width: 98, height: 30, onTap: _sel.isEmpty ? null : () => _auto(h)),
                    ]),
                    if (placed.any((f) => f.matrix != null && _sel.contains(f.boxSlot)))
                      AppButtonGroup(children: [
                        for (final n in const [1, 2, 4, 8])
                          AppButton('SCREEN 1:$n', width: 92, height: 30, onTap: () {
                            for (final f in placed.where((f) => f.matrix != null && _sel.contains(f.boxSlot))) {
                              final (pw, ph) = _pixels(f);
                              c.set('layout/${f.boxSlot}', {'w': math.max(1, pw ~/ n), 'h': math.max(1, ph ~/ n)});
                            }
                          }),
                      ]),
                    AppButtonGroup(children: [
                      AppButton('ZOOM -', width: 70, height: 30, onTap: () => setState(() => _cell = math.max(6, _cell - 4))),
                      AppButton('ZOOM +', width: 70, height: 30, onTap: () => setState(() => _cell = math.min(48, _cell + 4))),
                    ]),
                    TextButton(
                      onPressed: _sel.isEmpty ? null : () => setState(_sel.clear),
                      child: Text('DESELECT ALL',
                          style: TextStyle(color: _sel.isEmpty ? Colors.transparent : const Color(0x61FFFFFF), fontSize: 10)),
                    ),
                  ]),
                ),
                // SELECTED: what is selected and where it is on the grid
                if (selPlaced)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 8, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(_selectedInfo(placed.where((f) => _sel.contains(f.boxSlot)).toList()),
                          style: const TextStyle(color: AppColors.text, fontSize: 12)),
                    ),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      SizedBox(
                        width: 130,
                        child: AppPanel(
                          padding: const EdgeInsets.all(4),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            const Text('NOT PLACED', style: TextStyle(color: AppColors.header, fontSize: 12)),
                            const SizedBox(height: 4),
                            Expanded(
                              child: unplaced.isEmpty
                                  ? const Center(
                                      child: Text('all placed', style: TextStyle(color: Color(0x61FFFFFF), fontSize: 11)))
                                  : ListView(children: [
                                      for (final f in unplaced)
                                        Draggable<int>(
                                          data: f.boxSlot,
                                          feedback: _chip(f, true, 110),
                                          child: GestureDetector(
                                            onTap: () => setState(() => _sel.contains(f.boxSlot) ? _sel.remove(f.boxSlot) : _sel.add(f.boxSlot)),
                                            child: _chip(f, _sel.contains(f.boxSlot), null),
                                          ),
                                        ),
                                    ]),
                            ),
                          ]),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: AppPanel(
                          padding: EdgeInsets.zero,
                          child: SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DragTarget<int>(
                                onAcceptWithDetails: (d) {
                                  final box = _canvas.currentContext?.findRenderObject() as RenderBox?;
                                  if (box == null) return;
                                  final p = box.globalToLocal(d.offset);
                                  _place(d.data, (p.dx / _cell).round(), (p.dy / _cell).round());
                                },
                                builder: (context, _, _) => SizedBox(
                                  key: _canvas,
                                  width: cw * _cell,
                                  height: ch * _cell,
                                  child: Stack(children: [
                                    Positioned.fill(child: CustomPaint(painter: _GridPainter(_cell))),
                                    for (final f in placed) _placedTile(f),
                                  ]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ]),
                  ),
                ),
              ]),
            ),
          );
        },
      );

  /// SELECTED: the names, cells and the x / y range they cover.
  String _selectedInfo(List<BoxFixture> sel) {
    var x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1, cells = 0;
    for (final f in sel) {
      final p = _pos(f.boxSlot);
      final (w, h) = _size(f);
      final rot = ((p['rot'] as num?) ?? 0).toInt() % 180 == 90;
      final x = ((p['x'] as num?) ?? 0).toInt(), y = ((p['y'] as num?) ?? 0).toInt();
      final pw = rot ? h : w, ph = rot ? w : h;
      x0 = math.min(x0, x);
      y0 = math.min(y0, y);
      x1 = math.max(x1, x + pw - 1);
      y1 = math.max(y1, y + ph - 1);
      cells += f.matrix != null ? 0 : pw * ph;
    }
    final names = sel.map((f) => f.label.isEmpty ? '${f.boxSlot}' : f.label).take(4).join(', ');
    final more = sel.length > 4 ? ' +${sel.length - 4}' : '';
    return 'SELECTED: $names$more  ·  ${cells > 0 ? '$cells cells  ·  ' : ''}x $x0..$x1, y $y0..$y1';
  }

  void _each(List<BoxFixture> placed, Map<String, dynamic> Function(Map<String, dynamic>) change) {
    for (final f in placed) {
      if (_sel.contains(f.boxSlot)) c.set('layout/${f.boxSlot}', change(_pos(f.boxSlot)));
    }
  }

  void _remove(List<BoxFixture> placed) {
    for (final f in placed) {
      if (_sel.contains(f.boxSlot)) c.del('layout/${f.boxSlot}');
    }
  }

  Widget _chip(BoxFixture f, bool lit, double? width) => Material(
        color: Colors.transparent,
        child: Container(
          width: width,
          height: 30,
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: const Color(0xFF1B232D),
            border: Border.all(color: lit ? Colors.white : const Color(0xFF5A5E66), width: lit ? 2 : 1),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text('${f.boxSlot} ${f.label.isNotEmpty ? f.label : f.model}',
              overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.text, fontSize: 11)),
        ),
      );

  Widget _placedTile(BoxFixture f) {
    final p = _pos(f.boxSlot);
    final (w, h) = _size(f);
    final rot = ((p['rot'] as num?) ?? 0).toInt() % 180 == 90;
    final pw = (rot ? h : w) * _cell, ph = (rot ? w : h) * _cell;
    final lit = _sel.contains(f.boxSlot);
    final tile = Container(
      width: pw,
      height: ph,
      decoration: BoxDecoration(
        color: f.matrix != null ? const Color(0xFF2E2440) : const Color(0xFF1D4F86),
        border: Border.all(color: lit ? Colors.white : const Color(0xFF8AB4F8), width: lit ? 2 : 1),
        borderRadius: BorderRadius.circular(3),
      ),
      alignment: Alignment.center,
      child: _cell >= 14
          ? Text('${f.boxSlot}',
              overflow: TextOverflow.clip,
              style: TextStyle(color: Colors.white, fontSize: math.min(11, _cell * 0.6)))
          : null,
    );
    return Positioned(
      left: ((p['x'] as num?) ?? 0) * _cell,
      top: ((p['y'] as num?) ?? 0) * _cell,
      child: Draggable<int>(
        data: f.boxSlot,
        feedback: Opacity(opacity: 0.7, child: tile),
        childWhenDragging: const SizedBox.shrink(),
        child: GestureDetector(
          onTap: () => setState(() => lit ? _sel.remove(f.boxSlot) : _sel.add(f.boxSlot)),
          child: Tooltip(message: '${f.boxSlot} ${f.label} ${f.model}', child: tile),
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  final double cell;
  _GridPainter(this.cell);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xFF243040)
      ..strokeWidth = 1;
    for (double x = 0; x <= size.width; x += cell) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
    for (double y = 0; y <= size.height; y += cell) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.cell != cell;
}
