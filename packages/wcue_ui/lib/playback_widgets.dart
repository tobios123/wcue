// playback_widgets.dart -- the PLAYBACK page's drawn parts, shared by WCUE LED
// Classic and WCUE LED (2.x): the playback tile and the fader strip (LED, speed
// knob, fader, FLASH). Moved unchanged from DLED Classic's PLAYBACK screen;
// they take plain values, so neither app's model is needed here.

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// --- one playback tile --------------------------------------------------------

// Tile colours = the playback's state, like the reference app:
//   red     released (no active cue)
//   green   a cue's delay / fade is running (LPU cue phase 2)
//   yellow  the cue holds (phase 3)
//   orange  fading out after RELEASE (phase 4; only after a release)
// Empty slots are slate blue. Flat, with darker edges: (normal, in the row
// the faders follow - darker and bluish).
const _tileRed = (Color(0xFF711217), Color(0xFF470C32));
const _tileGreen = (Color(0xFF09722B), Color(0xFF06483E));
const _tileYellow = (Color(0xFF95660A), Color(0xFF5D402A));
const _tileOrange = (Color(0xFFB9480C), Color(0xFF742D2B));
const _tileEmpty = (Color(0xFF1E2E3E), Color(0xFF15213A));

/// The colours of playback groups 1-10, dark enough for white text. Never the
/// red, green, yellow or orange of the states above.
const playbackGroupColours = [
  Color(0xFF1D4690), // blue
  Color(0xFF4E2A84), // purple
  Color(0xFF8A2460), // pink
  Color(0xFF0C6068), // teal
  Color(0xFF6B4630), // brown
  Color(0xFF2C7096), // sky
  Color(0xFF6A5AA0), // lavender
  Color(0xFF5C6122), // olive
  Color(0xFF9A5068), // rose
  Color(0xFF3F6B58), // sage
];

/// Group [n]'s colour; null for none (0, or a number this app does not know).
Color? playbackGroupColour(int n) => n >= 1 && n <= playbackGroupColours.length ? playbackGroupColours[n - 1] : null;

/// The same colour, light enough to stand out as a stripe on a tile.
Color playbackGroupStripe(Color c) {
  final h = HSLColor.fromColor(c);
  return h.withLightness(0.68).withSaturation(max(h.saturation, 0.6)).toColor();
}

const _tileNoGroup = Color(0xFF3E454F); // full colour: a playback without a group

/// The names on a tile, like the reference app: the playback's and the running
/// cue's when both fit in [width] x [height], else only the cue's. Without a
/// cue name (idle, or an unnamed cue) the playback's.
List<String> tileLines(String playback, String cue,
    {required double width, required double height, required double fontSize}) {
  if (cue.isEmpty) return [playback];
  double lines(String text) {
    final p = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: fontSize, height: 1.15)),
      textDirection: TextDirection.ltr,
      maxLines: 2,
    )..layout(maxWidth: width);
    final h = p.height;
    p.dispose();
    return h;
  }

  return lines(playback) + lines(cue) <= height ? [playback, cue] : [cue];
}

/// What a playback tile shows (its colour), like the reference app.
enum PlaybackLook { empty, released, fading, holding, releasing }

/// One playback tile of the PLAYBACK page. The app decides what to show;
/// the tile only draws it.
class PlaybackTile extends StatefulWidget {
  final int slot; // 0-based
  final String label; // the playback's name ('' = its number)
  final String cueLabel; // the running cue's name ('' = none)
  final int cueCount;
  final int cueNumber; // 1-based running cue
  final bool active; // playing or releasing
  final PlaybackLook look;
  final double level; // 0..1, as the fader shows it
  final double speed; // -1..1
  final bool activeRow; // in the row the 8 faders follow
  final bool swapFirst; // first playback chosen for SWAP
  final bool sound; // PROPS > SOUND listens: a small SOUND tag
  final int group; // 1-10: its colour group (0: none)
  final bool fullColour; // the whole tile in its group's colour, not a stripe
  final DateTime? levelChangedAt, speedChangedAt;
  const PlaybackTile({
    super.key,
    required this.slot,
    required this.label,
    this.cueLabel = '',
    required this.cueCount,
    this.cueNumber = 0,
    this.active = false,
    required this.look,
    required this.level,
    this.speed = 0,
    this.activeRow = false,
    this.swapFirst = false,
    this.sound = false,
    this.group = 0,
    this.fullColour = false,
    this.levelChangedAt,
    this.speedChangedAt,
  });

  @override
  State<PlaybackTile> createState() => _PlaybackTileState();
}

class _PlaybackTileState extends State<PlaybackTile> {
  // How long "Intensity xx %" / "Speed xx %" stays after a change.
  static const _show = Duration(milliseconds: 1500);
  Timer? _hide;

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  /// 'Intensity' / 'Speed' while it was changed less than [_show] ago.
  String? _changing() {
    final now = DateTime.now();
    final l = widget.levelChangedAt, s = widget.speedChangedAt;
    final latest = [l, s].whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    if (latest == null) return null;
    final left = _show - now.difference(latest);
    if (left <= Duration.zero) return null;
    _hide?.cancel();
    _hide = Timer(left, () {
      if (mounted) setState(() {});
    });
    return latest == s ? 'Speed' : 'Intensity';
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final hasContent = w.look != PlaybackLook.empty;
    final group = playbackGroupColour(w.group);
    final full = w.fullColour && hasContent;
    final on = hasContent && w.look != PlaybackLook.released;
    final base = switch (w.look) {
      PlaybackLook.empty => _tileEmpty,
      PlaybackLook.releasing => _tileOrange,
      PlaybackLook.fading => _tileGreen,
      PlaybackLook.holding => _tileYellow,
      PlaybackLook.released => _tileRed,
    };
    final Color fill;
    if (full) {
      // on: a little lighter, with a white border (below)
      final c = group ?? _tileNoGroup;
      final lit = on ? Color.lerp(c, Colors.white, 0.14)! : Color.lerp(c, Colors.black, 0.2)!;
      fill = w.activeRow ? Color.lerp(lit, Colors.black, 0.25)! : lit;
    } else {
      fill = w.activeRow ? base.$2 : base.$1;
    }
    // the stripe: its group, or with full colour the fade that runs
    final stripe = !hasContent
        ? null
        : !full
            ? (group == null ? null : playbackGroupStripe(group))
            : switch (w.look) {
                PlaybackLook.fading => const Color(0xFF2EE66B),
                PlaybackLook.releasing => const Color(0xFFFF8A2E),
                _ => null,
              };
    final edge = Color.lerp(fill, Colors.black, 0.35)!;
    final changing = _changing();
    // Text dimmer in the active row too, like the reference app.
    final textColour = Colors.white.withOpacity(hasContent ? (w.activeRow ? 0.72 : 1.0) : (w.activeRow ? 0.38 : 0.54));

    return Container(
      margin: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        // Flat, darkening over the last few pixels at the top and bottom.
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [edge, fill, fill, edge],
          stops: const [0.0, 0.1, 0.9, 1.0],
        ),
        border: w.swapFirst
            ? Border.all(color: const Color(0xFF4A8AEA), width: 2.5)
            : full && on
                ? Border.all(color: Colors.white, width: 2)
                : Border.all(color: edge),
        borderRadius: BorderRadius.circular(6),
      ),
      child: CustomPaint(
        painter: _TileLevelPainter(level: w.level, speed: w.speed, stripe: stripe),
        child: Padding(
          padding: EdgeInsets.fromLTRB(9, stripe != null ? 5 : 2, 9, 2),
          // Text sized from the tile width, so names fit narrow tiles too
          // instead of breaking inside words (full size from ~75 px).
          child: LayoutBuilder(builder: (context, box) {
            final f = (box.maxWidth / 75).clamp(0.7, 1.0);
            return changing != null
                // While the fader / knob moves: what changed, instead of the name.
                ? Center(
                    child: Text(
                      changing == 'Speed'
                          ? 'Speed\n${(w.speed * 100).round()}%'
                          : 'Intensity\n${(w.level * 100).round()}%',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: textColour, fontSize: 11 * f, height: 1.3),
                    ),
                  )
                // Pinned to the top and bottom instead of stacked: low tiles
                // (short windows) can never overflow, the lines just get closer.
                : Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 2,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final line in tileLines(
                              w.label.isNotEmpty ? w.label : '${w.slot + 1}',
                              w.cueLabel,
                              width: box.maxWidth,
                              // above the cue counter (about one line of 11 * f)
                              height: box.maxHeight - 2 - 14 * f,
                              fontSize: 12 * f,
                            ))
                              Text(
                                line,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: textColour, fontSize: 12 * f, height: 1.15),
                              ),
                          ],
                        ),
                      ),
                      if (w.sound)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 13 * f,
                          child: Text('SOUND',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: const Color(0xFF29B6F6), fontSize: 8 * f, height: 1)),
                        ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Text(
                          w.cueCount == 0
                              ? '- / -'
                              : w.active
                                  ? '${w.cueNumber} / ${w.cueCount}'
                                  : '- / ${w.cueCount}',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: textColour.withOpacity(0.85), fontSize: 11 * f),
                        ),
                      ),
                    ],
                  );
          }),
        ),
      ),
    );
  }
}

// The small ticks on a tile's edges, like the reference app: left = intensity
// (lit from the bottom up to the fader level), right = speed (lit up from
// the middle for faster, down for slower; nothing at normal speed).
class _TileLevelPainter extends CustomPainter {
  final double level; // 0..1
  final double speed; // -1..1
  final Color? stripe; // on top
  const _TileLevelPainter({required this.level, required this.speed, this.stripe});

  static const _ticks = 8;

  @override
  void paint(Canvas canvas, Size size) {
    if (stripe != null) {
      const r = Radius.circular(5);
      canvas.drawRRect(
          RRect.fromRectAndCorners(Rect.fromLTWH(0, 0, size.width, 5), topLeft: r, topRight: r), Paint()..color = stripe!);
    }
    final lit = Paint()
      ..color = Colors.white.withOpacity(0.75)
      ..strokeWidth = 1;
    final dim = Paint()
      ..color = Colors.white.withOpacity(0.15)
      ..strokeWidth = 1;
    final top = size.height * 0.18, bottom = size.height * 0.82;
    final step = (bottom - top) / (_ticks - 1);
    final on = (level * _ticks).round();
    for (var t = 0; t < _ticks; t++) {
      final y = bottom - t * step;
      canvas.drawLine(Offset(3, y), Offset(7, y), t < on ? lit : dim);
    }
    final half = _ticks ~/ 2;
    final n = (speed.abs() * half).round();
    final mid = (top + bottom) / 2;
    for (var t = 1; t <= n; t++) {
      final y = speed > 0 ? mid - t * step : mid + t * step;
      canvas.drawLine(Offset(size.width - 7, y), Offset(size.width - 3, y), lit);
    }
  }

  @override
  bool shouldRepaint(_TileLevelPainter old) => old.level != level || old.speed != speed || old.stripe != stripe;
}

// --- the fader strip ----------------------------------------------------------

class FaderStrip extends StatelessWidget {
  final bool wheel; // the mouse wheel moves the fader / knob under the mouse (not in Classic)
  final double faderValue;
  final double knobValue;
  final bool flashing;
  final bool isPlaying;
  final ValueChanged<double> onFaderChanged;
  final ValueChanged<double> onKnobChanged;
  final void Function(int pointerId) onFlashStart;
  final void Function(int pointerId) onFlashEnd;

  const FaderStrip({
    super.key,
    this.wheel = false,
    required this.faderValue,
    required this.knobValue,
    required this.flashing,
    required this.isPlaying,
    required this.onFaderChanged,
    required this.onKnobChanged,
    required this.onFlashStart,
    required this.onFlashEnd,
  });

  @override
  Widget build(BuildContext context) {
    final ledColor = flashing
        ? const Color(0xFF44FF44)
        : isPlaying
            ? const Color(0xFF4AA8FF)
            : const Color(0xFF1E3A55);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 1.5), // same as the tiles: columns line up
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF242424), Color(0xFF161616)],
        ),
        border: Border.all(color: const Color(0xFF2E2E2E)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final knob = (box.maxWidth * 0.62).clamp(26.0, 64.0);
        return Column(
          children: [
            SizedBox(height: box.maxHeight * 0.025),
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: ledColor,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: ledColor.withOpacity(0.8), blurRadius: flashing || isPlaying ? 8 : 2)],
              ),
            ),
            SizedBox(height: box.maxHeight * 0.015),
            WheelValue(
              value: knobValue,
              detent: 0.5, // normal speed
              onChanged: wheel ? onKnobChanged : null,
              child: RotaryKnob(value: knobValue, size: knob, onChanged: onKnobChanged),
            ),
            Expanded(
              child: WheelValue(
                value: faderValue,
                onChanged: wheel ? onFaderChanged : null,
                child: PlaybackFader(value: faderValue, onChanged: onFaderChanged),
              ),
            ),
            FlashButton(onFlashStart: onFlashStart, onFlashEnd: onFlashEnd),
          ],
        );
      }),
    );
  }
}

// ---------------------------------------------------------------------------
// The mouse wheel on a fader or knob: up is more, down is less, [notch] per
// click of the wheel and [fineNotch] with Shift. Not Ctrl: that zooms in a
// browser, and moves the faders' row with a touchpad.
// A touchpad in a browser comes as many small wheel moves: each counts for its
// size. In the Windows app it comes as a drag, which the fader and knob take.
// ---------------------------------------------------------------------------

class WheelValue extends StatefulWidget {
  static const notch = 0.05, fineNotch = 0.01;

  final double value; // 0..1
  final double? detent; // the wheel always stops here on its way past
  final ValueChanged<double>? onChanged; // null: the wheel does nothing here
  final Widget child;
  const WheelValue({super.key, required this.value, this.detent, required this.onChanged, required this.child});

  @override
  State<WheelValue> createState() => _WheelValueState();
}

class _WheelValueState extends State<WheelValue> {
  double? _pending; // moved to, but not built yet: more moves can come within one frame

  @override
  void didUpdateWidget(WheelValue old) {
    super.didUpdateWidget(old);
    _pending = null;
  }

  /// How many clicks of the wheel [e] is, up is positive.
  double _notches(PointerScrollEvent e) {
    // with Shift some systems turn the wheel sideways
    final d = e.scrollDelta.dy != 0 || !HardwareKeyboard.instance.isShiftPressed ? e.scrollDelta.dy : e.scrollDelta.dx;
    // a click is 100 screen pixels on Windows, however the screen is scaled
    final scaled = kIsWeb || defaultTargetPlatform == TargetPlatform.windows;
    final n = -d * (scaled ? MediaQuery.devicePixelRatioOf(context) : 1) / 100;
    // a mouse that scrolls a bit more or less per click still makes whole steps
    return e.kind == PointerDeviceKind.mouse && n.abs() >= 0.5 ? n.roundToDouble() : n;
  }

  void _scroll(PointerScrollEvent e) {
    final from = _pending ?? widget.value;
    final step = HardwareKeyboard.instance.isShiftPressed ? WheelValue.fineNotch : WheelValue.notch;
    var to = (from + _notches(e) * step).clamp(0.0, 1.0);
    final stop = widget.detent;
    if (stop != null && (from - stop).abs() > 1e-6 && (from < stop) != (to < stop)) to = stop;
    if (to == from) return;
    _pending = to;
    widget.onChanged?.call(to);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerSignal: widget.onChanged == null
            ? null
            : (e) {
                // the resolver: nothing around it scrolls too, also at the end of the way
                if (e is PointerScrollEvent) {
                  GestureBinding.instance.pointerSignalResolver.register(e, (e) => _scroll(e as PointerScrollEvent));
                }
              },
        child: widget.child,
      );
}

// ---------------------------------------------------------------------------
// Fader: a cap in a slot with a scale on both sides, drawn in code (any size).
// Dragging moves it relative to where it was grabbed, so it never jumps.
// ---------------------------------------------------------------------------

class PlaybackFader extends StatefulWidget {
  final double value; // 0..1
  final ValueChanged<double> onChanged;
  const PlaybackFader({super.key, required this.value, required this.onChanged});

  @override
  State<PlaybackFader> createState() => _FaderState();
}

class _FaderState extends State<PlaybackFader> {
  double _startValue = 0, _startY = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final travel = _FaderPainter.travel(box.biggest);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (d) {
            _startValue = widget.value;
            _startY = d.localPosition.dy;
          },
          onVerticalDragUpdate: (d) {
            if (travel <= 0) return;
            widget.onChanged((_startValue + (_startY - d.localPosition.dy) / travel).clamp(0.0, 1.0));
          },
          child: CustomPaint(size: box.biggest, painter: _FaderPainter(widget.value)),
        );
      });
}

class _FaderPainter extends CustomPainter {
  final double value;
  const _FaderPainter(this.value);

  static double capHeight(Size s) => (s.width * 0.30).clamp(14.0, 34.0);
  static double _margin(Size s) => capHeight(s) / 2 + s.height * 0.04;
  static double travel(Size s) => s.height - 2 * _margin(s);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final m = _margin(size), top = m, bottom = size.height - m;
    // scale: ticks on both sides, a longer one every fifth
    final tick = Paint()
      ..color = const Color(0xFF6A6A6A)
      ..strokeWidth = 1;
    final slotW = (size.width * 0.06).clamp(3.0, 6.0);
    final tickGap = slotW + size.width * 0.07;
    for (var i = 0; i <= 10; i++) {
      final y = bottom - (bottom - top) * i / 10;
      final len = size.width * (i % 5 == 0 ? 0.13 : 0.08);
      canvas.drawLine(Offset(cx - tickGap - len, y), Offset(cx - tickGap, y), tick);
      canvas.drawLine(Offset(cx + tickGap, y), Offset(cx + tickGap + len, y), tick);
    }
    // slot
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTRB(cx - slotW / 2, top - 4, cx + slotW / 2, bottom + 4), Radius.circular(slotW / 2)),
        Paint()..color = Colors.black);
    // cap
    final capW = (size.width * 0.56).clamp(22.0, 60.0);
    final capH = capHeight(size);
    final y = bottom - (bottom - top) * value.clamp(0.0, 1.0);
    final cap = Rect.fromCenter(center: Offset(cx, y), width: capW, height: capH);
    canvas.drawRRect(
        RRect.fromRectAndRadius(cap.shift(const Offset(0, 2)), const Radius.circular(3)),
        Paint()
          ..color = Colors.black54
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    canvas.drawRRect(
        RRect.fromRectAndRadius(cap, const Radius.circular(3)),
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF5A5A5A), Color(0xFF2A2A2A), Color(0xFF1A1A1A), Color(0xFF3A3A3A)],
            stops: [0.0, 0.45, 0.55, 1.0],
          ).createShader(cap));
    // grip lines and the light centre stripe
    final grip = Paint()
      ..color = Colors.black.withOpacity(0.5)
      ..strokeWidth = 1;
    for (final f in [0.22, 0.34, 0.66, 0.78]) {
      final gy = cap.top + cap.height * f;
      canvas.drawLine(Offset(cap.left + 3, gy), Offset(cap.right - 3, gy), grip);
    }
    canvas.drawLine(
        Offset(cap.left + 2, y),
        Offset(cap.right - 2, y),
        Paint()
          ..color = const Color(0xFFE8E8E8)
          ..strokeWidth = (capH * 0.08).clamp(1.5, 3.0));
  }

  @override
  bool shouldRepaint(_FaderPainter old) => old.value != value;
}

// ---------------------------------------------------------------------------
// Flash button: isolated StatefulWidget to hold pointer state independently
// of parent rebuilds. Tracks the down-pointer by ID; only that pointer can
// end the flash, preventing spurious releases on Windows mouse events.
// ---------------------------------------------------------------------------

class FlashButton extends StatefulWidget {
  final void Function(int pointerId) onFlashStart;
  final void Function(int pointerId) onFlashEnd;

  const FlashButton({
    super.key,
    required this.onFlashStart,
    required this.onFlashEnd,
  });

  @override
  State<FlashButton> createState() => _FlashButtonState();
}

class _FlashButtonState extends State<FlashButton> {
  int? _activePointer;

  @override
  Widget build(BuildContext context) {
    final down = _activePointer != null;
    return Listener(
      onPointerDown: (e) {
        if (_activePointer != null) return; // already pressed
        setState(() {
          _activePointer = e.pointer;
        });
        widget.onFlashStart(e.pointer);
      },
      onPointerUp: (e) {
        if (_activePointer != e.pointer) return;
        setState(() {
          _activePointer = null;
        });
        widget.onFlashEnd(e.pointer);
      },
      onPointerCancel: (e) {
        if (_activePointer != e.pointer) return;
        setState(() {
          _activePointer = null;
        });
        widget.onFlashEnd(e.pointer);
      },
      // Rounded and outlined, like the reference app.
      child: Container(
        height: 36,
        margin: const EdgeInsets.fromLTRB(6, 2, 6, 8),
        decoration: BoxDecoration(
          color: down ? const Color(0xFF3A3A3A) : const Color(0xFF1C1C1C),
          border: Border.all(color: down ? const Color(0xFFB0B0B0) : const Color(0xFF6A6A6A)),
          borderRadius: BorderRadius.circular(6),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('FLASH', style: TextStyle(color: down ? Colors.white : const Color(0xFFB4B4B4), fontSize: 13)),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Rotary knob (speed): a dark knob with a pointer, inside a ring of LED dots;
// the dot at the knob's position is lit (top = normal speed).
// ---------------------------------------------------------------------------

class RotaryKnob extends StatefulWidget {
  final double value; // 0..1, 0.5 = normal speed
  final double size;
  final ValueChanged<double> onChanged;
  const RotaryKnob({super.key, required this.value, required this.size, required this.onChanged});

  @override
  State<RotaryKnob> createState() => _RotaryKnobState();
}

class _RotaryKnobState extends State<RotaryKnob> {
  double _v = 0;

  /// Pixels of finger travel for the knob's whole way, end to end.
  static const travel = 150.0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // up or right turns it up, down or left turns it down; a double tap
      // is normal speed again (the top)
      onPanStart: (_) => _v = widget.value,
      onPanUpdate: (d) {
        _v = (_v + (d.delta.dx - d.delta.dy) / travel).clamp(0.0, 1.0);
        widget.onChanged(_v);
      },
      onDoubleTap: () => widget.onChanged(0.5),
      child: CustomPaint(size: Size.square(widget.size), painter: _KnobPainter(widget.value)),
    );
  }
}

class _KnobPainter extends CustomPainter {
  final double value;
  _KnobPainter(this.value);

  static const _dots = 21;
  static const _start = 2.356; // 135 degrees: the ring runs over 270 degrees
  static const _sweep = 4.712;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final ringR = size.width / 2 - 2;
    final knobR = ringR * 0.72;
    // LED ring
    final lit = (value * (_dots - 1)).round();
    final dotR = (size.width * 0.03).clamp(1.0, 2.2);
    for (var i = 0; i < _dots; i++) {
      final a = _start + _sweep * i / (_dots - 1);
      final p = center + Offset(cos(a), sin(a)) * ringR;
      final on = i == lit;
      if (on) {
        canvas.drawCircle(
            p,
            dotR * 2.2,
            Paint()
              ..color = const Color(0xAA4AA8FF)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
      }
      canvas.drawCircle(p, dotR, Paint()..color = on ? const Color(0xFF8FCBFF) : const Color(0xFF4A4A4A));
    }
    // knob
    canvas.drawCircle(
        center.translate(0, 2),
        knobR,
        Paint()
          ..color = Colors.black54
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    final rect = Rect.fromCircle(center: center, radius: knobR);
    canvas.drawCircle(
        center,
        knobR,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0xFF5A5A5A), Color(0xFF1A1A1A)],
            center: Alignment(-0.3, -0.3),
          ).createShader(rect));
    canvas.drawCircle(
        center,
        knobR,
        Paint()
          ..color = const Color(0xFF0A0A0A)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    // pointer
    final a = _start + _sweep * value;
    canvas.drawLine(
        center + Offset(cos(a), sin(a)) * knobR * 0.35,
        center + Offset(cos(a), sin(a)) * knobR * 0.85,
        Paint()
          ..color = const Color(0xFFDDDDDD)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_KnobPainter old) => old.value != value;
}
