// fixture_grid.dart -- the 64-slot fixture grid of PATCH and EDIT (one look,
// one behaviour, like the reference app).
//
// Tap toggles a slot. Dragging selects a rectangle from the slot where the
// drag started to the slot under the pointer (1 -> 11 selects 1 2 3 and
// 9 10 11); starting on a selected slot deselects the rectangle instead.
// Slots that leave the rectangle while dragging go back to how they were.
// Every slot can be selected, patched or not (the reference app allows that too).

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';

/// What a tile of the fixture grid shows. DLED Classic's FixturePatch and
/// WCUE LED's own fixture type both implement it, so the grid knows neither app.
abstract interface class GridFixture {
  /// 0-based slot on the grid.
  int get slot;
  bool get isPatched;
  String get label;
  String get manufacturer;
  String get model;
  String get mode;
  int get address;
  bool get invertPan;
  bool get invertTilt;
  bool get swapPanTilt;
  bool get virtualDimmer;
}

class FixtureGrid extends StatefulWidget {
  final List<GridFixture> fixtures;
  final Set<int> selected;
  final ValueChanged<int> onToggle;
  final void Function(int slot, bool on) onSet;

  /// EDIT ([recorded] given, like the reference app): a selected slot gets a bold
  /// border, one in [recorded] (the loaded cue's fixtures) a thin one. The
  /// border is red for a recorded patched fixture, white otherwise: just
  /// selected, or an empty slot (never red). PATCH: selected = white.
  final Set<int>? recorded;

  /// Size of the number / name at the top of a tile.
  final double titleSize;

  /// Square tiles that scroll (PATCH), or 8 x 8 filling the space (EDIT). On
  /// a small screen EDIT's tiles stop shrinking where the name just fits, and
  /// the grid scrolls, with a scroll bar beside it.
  final bool square;

  /// Slots whose DMX channels overlap another fixture's: the address shows
  /// in red. The app decides (each app has its own patch rules).
  final Set<int> colliding;

  /// A small dot in a tile's corner, per slot (PATCH > RDM: how the RDM
  /// fixture linked to it stands).
  final Map<int, Color> marks;

  /// What the bottom right of a patched tile shows instead of the plain
  /// address (WCUE LED: universe and address; Classic has one universe).
  final String Function(GridFixture)? addressText;
  const FixtureGrid({
    super.key,
    required this.fixtures,
    required this.selected,
    required this.onToggle,
    required this.onSet,
    this.recorded,
    this.titleSize = 14,
    this.square = true,
    this.colliding = const {},
    this.marks = const {},
    this.addressText,
  });

  @override
  State<FixtureGrid> createState() => _FixtureGridState();
}

class _FixtureGridState extends State<FixtureGrid> {
  static const _cols = 8, _rows = 8, _gap = 4.0;
  static const _barW = 14.0; // the scroll bar's strip
  static const _borders = 7.0; // a selected tile's bold border, top + bottom
  final GlobalKey _gridKey = GlobalKey();
  final GlobalKey _viewKey = GlobalKey();
  final ScrollController _scroll = ScrollController();
  int? _anchor;
  bool _dragDeselect = false;
  Set<int> _before = {};
  Set<int> _rect = {};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int? _slotAt(Offset global, double cellW, double cellH) {
    // a drag that leaves a scrolling EDIT grid stays on the rows in view
    final view = _viewKey.currentContext?.findRenderObject() as RenderBox?;
    if (view != null) {
      final p = view.globalToLocal(global);
      global = view.localToGlobal(Offset(p.dx, p.dy.clamp(0.0, math.max(0.0, view.size.height - 1))));
    }
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    final local = box.globalToLocal(global); // follows scrolling too
    final col = (local.dx / (cellW + _gap)).floor().clamp(0, _cols - 1);
    final row = (local.dy / (cellH + _gap)).floor().clamp(0, _rows - 1);
    return row * _cols + col;
  }

  void _dragTo(int slot) {
    final a = _anchor;
    if (a == null) return;
    final r0 = (a ~/ _cols) < (slot ~/ _cols) ? a ~/ _cols : slot ~/ _cols;
    final r1 = (a ~/ _cols) > (slot ~/ _cols) ? a ~/ _cols : slot ~/ _cols;
    final c0 = (a % _cols) < (slot % _cols) ? a % _cols : slot % _cols;
    final c1 = (a % _cols) > (slot % _cols) ? a % _cols : slot % _cols;
    final rect = {
      for (var r = r0; r <= r1; r++)
        for (var c = c0; c <= c1; c++) r * _cols + c,
    };
    for (final s in _rect.difference(rect)) {
      widget.onSet(s, _before.contains(s));
    }
    for (final s in rect) {
      widget.onSet(s, !_dragDeselect);
    }
    _rect = rect;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        // EDIT: the lowest tile that still shows its whole name (1 px above and below)
        final nameH = (MediaQuery.textScalerOf(context).scale(widget.titleSize) * 1.15).ceilToDouble();
        final minH = nameH + 2 + _borders;
        final fillH = (constraints.maxHeight - (_rows - 1) * _gap) / _rows;
        final scrolls = !widget.square && fillH < minH;
        final cellW = (constraints.maxWidth - (scrolls ? _barW : 0) - (_cols - 1) * _gap) / _cols;
        final cellH = widget.square ? cellW : math.max(fillH, minH);
        final padV = ((cellH - _borders - nameH) / 2).clamp(1.0, 3.0);
        final bySlot = {for (final f in widget.fixtures) f.slot: f};
        final clash = widget.colliding;
        final grid = Wrap(
          key: _gridKey,
          spacing: _gap,
          runSpacing: _gap,
          children: List.generate(_cols * _rows, (i) {
            final sel = widget.selected.contains(i);
            final rec = widget.recorded?.contains(i) ?? false;
            final red = rec && (bySlot[i]?.isPatched ?? false);
            final edit = widget.recorded != null;
            return GestureDetector(
              onTap: () => widget.onToggle(i),
              onPanStart: (_) {
                _anchor = i;
                _before = {...widget.selected};
                _dragDeselect = widget.selected.contains(i);
                _rect = {};
                _dragTo(i);
              },
              onPanUpdate: (d) {
                final slot = _slotAt(d.globalPosition, cellW, cellH);
                if (slot != null) _dragTo(slot);
              },
              onPanEnd: (_) {
                _anchor = null;
                _rect = {};
              },
              child: Container(
                width: cellW,
                height: cellH,
                decoration: BoxDecoration(
                  color: sel ? const Color(0xFF243040) : AppColors.panel,
                  // Like the reference app: a thick border when selected, a light
                  // grey outline otherwise.
                  border: Border.all(
                      color: red
                          ? const Color(0xFFE02828)
                          : sel || rec
                              ? Colors.white
                              : const Color(0xFF5A5E66),
                      width: sel
                          ? (edit ? 3.5 : 2.5)
                          : rec
                              ? 1.5
                              : 1),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Stack(children: [
                  Positioned.fill(
                    child: _FixtureTileContent(
                        slot: i,
                        fixture: bySlot[i],
                        selected: sel,
                        flags: widget.square,
                        titleSize: widget.titleSize,
                        padV: padV,
                        addressText: widget.addressText,
                        collides: clash.contains(i)),
                  ),
                  if (widget.marks[i] != null)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(color: widget.marks[i], shape: BoxShape.circle)),
                    ),
                ]),
              ),
            );
          }),
        );
        if (widget.square) return SingleChildScrollView(child: grid);
        if (!scrolls) return grid;
        return Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          trackVisibility: true,
          interactive: true,
          thickness: _barW - 4,
          child: ScrollConfiguration(
            // only the bar above, not the platform's own as well
            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: SingleChildScrollView(
              key: _viewKey,
              controller: _scroll,
              padding: const EdgeInsets.only(right: _barW),
              child: grid,
            ),
          ),
        );
      });
}

// One cell of the 64-slot patch grid, laid out like the reference app:
//   name (or slot number when unnamed), centred
//   manufacturer / model / mode
//   flags (P invert pan, T invert tilt, S swap, D virtual dimmer, '-' off) ... address
class _FixtureTileContent extends StatelessWidget {
  final int slot;
  final GridFixture? fixture;
  final bool selected;

  /// The bottom row (flags, address): PATCH only; the real EDIT tile has none.
  final bool flags;
  final double titleSize;

  /// Space above the name and below the last line (less on a low EDIT tile).
  final double padV;

  /// Its DMX channels overlap another fixture's: the address in red, bold.
  final bool collides;
  final String Function(GridFixture)? addressText;
  const _FixtureTileContent(
      {required this.slot,
      required this.fixture,
      required this.selected,
      this.flags = true,
      this.titleSize = 14,
      this.padV = 3,
      this.collides = false,
      this.addressText});

  Widget _address(String s, Widget Function(String, {Color? color}) line, Color main) => collides
      ? Text(s,
          style: const TextStyle(color: Color(0xFFFF2020), fontSize: 13, fontWeight: FontWeight.bold, height: 1.1))
      : line(s, color: main);

  @override
  Widget build(BuildContext context) {
    final f = fixture;
    // Like the reference app the name *is* the number until a name is set.
    final title = f != null && f.label.isNotEmpty ? f.label : '${slot + 1}';
    final main = selected ? Colors.white : Colors.white70;
    final dim = selected ? Colors.white70 : Colors.white54;
    // Long text shrinks down to [minSize] (like the reference app), then gets "...".
    Widget line(String s,
            {double size = 11, double minSize = 7.5, Color? color, TextAlign align = TextAlign.left}) =>
        _FitText(s, size: size, minSize: minSize, align: align, color: color ?? dim);
    final flags = f == null
        ? '----'
        : '${f.invertPan ? 'P' : '-'}${f.invertTilt ? 'T' : '-'}'
            '${f.swapPanTilt ? 'S' : '-'}${f.virtualDimmer ? 'D' : '-'}';
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 5, vertical: padV),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          line(title, size: titleSize, minSize: 8, color: main, align: TextAlign.center),
          Expanded(
            child: f == null
                ? const SizedBox()
                : _TileInfo(lines: [
                    (f.manufacturer, 2),
                    (f.model, 3),
                    if (f.mode.isNotEmpty) (f.mode, 1),
                  ], color: dim),
          ),
          if (this.flags)
            Row(children: [
              Expanded(child: line(flags, color: main)),
              if (f != null && addressText == null) _address('${f.address}', line, main),
              // longer: it shrinks on a small tile rather than run out of it
              if (f != null && addressText != null)
                Flexible(
                  flex: 3,
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: _address(addressText!(f), line, main)),
                ),
            ]),
        ],
      ),
    );
  }
}

// The middle of a patch tile: manufacturer / model / mode, each allowed a few
// lines. Uses the largest font size (11 down to 7) at which everything fits
// the space between the title and the bottom row; only if even the smallest
// size does not fit, lines end in "...".
class _TileInfo extends StatelessWidget {
  final List<(String, int)> lines; // text, max lines
  final Color color;
  const _TileInfo({required this.lines, required this.color});

  static const double _max = 11, _min = 7;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        if (c.maxHeight < _min * 1.1) return const SizedBox(); // not even one line
        final base = DefaultTextStyle.of(context).style; // the app font (measured like drawn)
        final scaler = MediaQuery.textScalerOf(context);
        TextStyle style(double s) => base.merge(TextStyle(color: color, fontSize: s, height: 1.1));
        bool fits(double s) {
          var h = 0.0;
          for (final (text, maxLines) in lines) {
            final tp = TextPainter(
                text: TextSpan(text: text, style: style(s)),
                maxLines: maxLines,
                textDirection: TextDirection.ltr,
                textScaler: scaler)
              ..layout(maxWidth: c.maxWidth);
            if (tp.didExceedMaxLines) return false;
            h += tp.height;
          }
          return h <= c.maxHeight;
        }

        var s = _max;
        while (s > _min && !fits(s)) {
          s -= 0.5;
        }
        // Cut off at the bottom when even the smallest size is too big (no
        // overflow warning: the lines may be taller than the space).
        return ClipRect(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (text, maxLines) in lines)
                  Text(text, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style(s)),
              ],
            ),
          ),
        );
      });
}

// One line of text that takes the largest font size between [minSize] and
// [size] at which it still fits the width. If it does not fit even at
// [minSize], the middle is replaced by "..." like the reference app
// ("Compact Par 18 Tri" -> "Compact...18 Tri").
class _FitText extends StatelessWidget {
  final String text;
  final double size, minSize;
  final TextAlign align;
  final Color color;
  const _FitText(this.text,
      {required this.size, required this.minSize, required this.align, required this.color});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        // Measure with the app font (DefaultTextStyle), exactly as it is drawn.
        final base = DefaultTextStyle.of(context).style;
        TextStyle style(double s) => base.merge(TextStyle(color: color, fontSize: s, height: 1.15));
        final scaler = MediaQuery.textScalerOf(context);
        double width(String t, double s) => (TextPainter(
                text: TextSpan(text: t, style: style(s)),
                maxLines: 1,
                textDirection: TextDirection.ltr,
                textScaler: scaler)
              ..layout())
            .width;
        var s = size;
        while (s > minSize && width(text, s) > c.maxWidth) {
          s -= 0.5;
        }
        if (s < minSize) s = minSize;
        var shown = text;
        if (width(text, s) > c.maxWidth) {
          // Keep as many characters as fit, split over the start and the end.
          for (var keep = text.length - 1; keep >= 2; keep--) {
            final head = (keep + 1) ~/ 2;
            final t = '${text.substring(0, head)}...${text.substring(text.length - (keep - head))}';
            if (width(t, s) <= c.maxWidth) {
              shown = t;
              break;
            }
          }
        }
        return Text(shown,
            maxLines: 1,
            overflow: TextOverflow.clip,
            softWrap: false,
            textAlign: align,
            style: style(s));
      });
}

