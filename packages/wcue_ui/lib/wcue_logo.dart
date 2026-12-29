// WCUE LED's logo: a solid "D" with a white dot (a lamp) in a hole in its
// middle, then "LED" in round letters cut into 8 lying lines. All drawn, no
// font. The light page draws the same logo as an SVG
// (light/src/index.html, #dlogo) and tool/make_light_icons.py draws the D
// for the app icons.
//
// The 2.x app's logo is WCUE LED: two light beams, blue and amber, that cross
// and are the W, then CUE and a small LED ([_WcuePainter]).
// wcue_app/tool/make_icons.py draws the W for its app icons.
//
// Units: the logo is 16 high and [_width] wide. The D fills 0..14.5; the
// letters start at 16.5 (L at 0, E at 13, D at 26 from there), drawn as lines
// 2 x [_h] thick with round ends, then clipped to the 8 stripes.

import 'package:flutter/material.dart';

/// WCUE LED's colour.
const wcueCyan = Color(0xFF29B6F6);

const double _width = 16.5 + 38.6;

/// True: the logo reads WCUE LED (the 2.x app sets it at its start); false:
/// WCUE LED (Classic).
bool logoWcue = false;

class WcueLogo extends StatelessWidget {
  /// [fontSize]: the size of the text the logo stands in for; the logo is
  /// as high as its capitals.
  const WcueLogo({super.key, this.fontSize = 20});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    if (logoWcue) {
      // higher than the capitals: its LED is small
      final h = fontSize * 1.1;
      return Semantics(
        label: 'WCUE LED',
        excludeSemantics: true,
        child: CustomPaint(size: Size(h * _wcueW / _wcueH, h), painter: const _WcuePainter()),
      );
    }
    final h = fontSize * 0.75;
    return Semantics(
      label: 'WCUE LED',
      excludeSemantics: true,
      child: CustomPaint(size: Size(h * _width / 16, h), painter: const _LogoPainter()),
    );
  }
}

const double _h = 1.43; // half the letters' line width
const double _r = 3.5; // corner radius of L and E
const double _rr = 2.5; // corner radius of the D's left side
const double _bigR = 6.57; // the D's round side
const int _rows = 8;
const double _rowH = 1.25;

Path _letters() {
  const cx = 12.6 - _h - _bigR;
  // L
  final p = Path()
    ..moveTo(_h, _h)
    ..lineTo(_h, 16 - _h - _r)
    ..arcToPoint(const Offset(_h + _r, 16 - _h), radius: const Radius.circular(_r), clockwise: false)
    ..lineTo(9.6, 16 - _h);
  // E
  const e = 13.0;
  p
    ..moveTo(e + 9.6, _h)
    ..lineTo(e + _h + _r, _h)
    ..arcToPoint(const Offset(e + _h, _h + _r), radius: const Radius.circular(_r), clockwise: false)
    ..lineTo(e + _h, 16 - _h - _r)
    ..arcToPoint(const Offset(e + _h + _r, 16 - _h), radius: const Radius.circular(_r), clockwise: false)
    ..lineTo(e + 9.6, 16 - _h)
    ..moveTo(e + _h, 8)
    ..lineTo(e + 8.6, 8);
  // D
  const d = 26.0;
  p
    ..moveTo(d + _h + _rr, _h)
    ..lineTo(d + cx, _h)
    ..arcToPoint(const Offset(d + cx, 16 - _h), radius: const Radius.circular(_bigR))
    ..lineTo(d + _h + _rr, 16 - _h)
    ..arcToPoint(const Offset(d + _h, 16 - _h - _rr), radius: const Radius.circular(_rr))
    ..lineTo(d + _h, _h + _rr)
    ..arcToPoint(const Offset(d + _h + _rr, _h), radius: const Radius.circular(_rr))
    ..close();
  return p;
}

Paint _line(double width) => Paint()
  ..color = wcueCyan
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

/// LED, cut into the stripes, from x = 0.
void _led(Canvas canvas) {
  final stripes = Path();
  const step = (16 - _rowH) / (_rows - 1);
  for (var i = 0; i < _rows; i++) {
    stripes.addRect(Rect.fromLTWH(-0.5, i * step, 40, _rowH));
  }
  canvas.clipPath(stripes);
  canvas.drawPath(_letters(), _line(2 * _h));
}

// WCUE LED, in the units of its drawing: x 0.97..391.81, y 9.76..90.03.
const double _wcueX = 0.97, _wcueY = 9.76, _wcueW = 390.84, _wcueH = 80.27;
const _amber = Color(0xFFFFB020);
const _cueShape =
    'M140.99 90.03Q130.66 90.03 123.28 86.43Q115.9 82.82 111.19 76.95Q106.48 71.08 104.24 64.22'
    'Q102 57.37 102 50.94V48.65Q102 41.54 104.29 34.63Q106.58 27.72 111.33 22.1'
    'Q116.08 16.48 123.34 13.12Q130.6 9.76 140.44 9.76Q150.8 9.76 158.67 13.57'
    'Q166.55 17.39 171.28 24.25Q176.02 31.1 176.88 40.21H159.75Q159 35.63 156.37 32.39'
    'Q153.74 29.15 149.67 27.42Q145.6 25.69 140.44 25.69Q135.39 25.69 131.42 27.45'
    'Q127.45 29.2 124.77 32.41Q122.09 35.61 120.69 40.03Q119.28 44.46 119.28 49.9'
    'Q119.28 55.26 120.69 59.68Q122.09 64.11 124.88 67.36Q127.66 70.61 131.7 72.36'
    'Q135.73 74.1 140.99 74.1Q148.9 74.1 154.35 70.22Q159.81 66.35 160.95 59.58H178.08'
    'Q177.12 67.93 172.47 74.86Q167.82 81.78 159.87 85.9Q151.92 90.03 140.99 90.03ZM222.28 90.03'
    'Q211.51 90.03 204.09 85.98Q196.67 81.94 192.81 74.54Q188.94 67.15 188.94 57.11V12H206.02V57.73'
    'Q206.02 62.68 207.92 66.38Q209.82 70.09 213.43 72.1Q217.05 74.1 222.28 74.1'
    'Q227.52 74.1 231.12 72.11Q234.72 70.12 236.59 66.45Q238.45 62.78 238.45 57.73V12H255.52V57.11'
    'Q255.52 67.15 251.71 74.54Q247.89 81.94 240.49 85.98Q233.08 90.03 222.28 90.03ZM272.19 88V12'
    'H288.79V88ZM286.71 88V73.84H319.98V88ZM286.71 56.45V42.3H317.53V56.45ZM286.71 26.16V12H319.25'
    'V26.16Z';
const _ledShape =
    'M335.98 32V12H340.47V32ZM339.92 32V28.07H348.29V32ZM354.26 32V12H358.63V32ZM358.08 32V28.27'
    'H366.84V32ZM358.08 23.7V19.97H366.19V23.7ZM358.08 15.73V12H366.65V15.73ZM377.48 32.11V27.92'
    'H381.19Q382.61 27.92 383.74 27.49Q384.86 27.07 385.64 26.28Q386.43 25.5 386.85 24.4'
    'Q387.26 23.3 387.26 21.95Q387.26 20.54 386.85 19.45Q386.43 18.35 385.64 17.59'
    'Q384.86 16.83 383.74 16.43Q382.61 16.04 381.19 16.04H377.48V11.85H380.96'
    'Q383.67 11.85 385.7 12.63Q387.74 13.42 389.1 14.79Q390.45 16.16 391.13 17.93'
    'Q391.81 19.7 391.81 21.65V22.25Q391.81 24.07 391.13 25.83Q390.45 27.6 389.1 29.01'
    'Q387.74 30.42 385.7 31.27Q383.67 32.11 380.96 32.11ZM373.54 32.11V11.85H378.03V32.11Z';

/// A path from SVG path data with only M, L, H, V, Q and Z, all absolute.
Path _svgPath(String d) {
  final p = Path();
  var x = 0.0, y = 0.0;
  for (final m in RegExp('([MLHVQZ])([^A-Z]*)').allMatches(d)) {
    final n = [for (final v in RegExp(r'-?[\d.]+').allMatches(m[2]!)) double.parse(v[0]!)];
    switch (m[1]) {
      case 'M':
        p.moveTo(x = n[0], y = n[1]);
      case 'L':
        p.lineTo(x = n[0], y = n[1]);
      case 'H':
        p.lineTo(x = n[0], y);
      case 'V':
        p.lineTo(x, y = n[0]);
      case 'Q':
        p.quadraticBezierTo(n[0], n[1], x = n[2], y = n[3]);
      case 'Z':
        p.close();
    }
  }
  return p;
}

final _beamLeft = _svgPath('M22 90L1 12H64L38 90Z'),
    _beamRight = _svgPath('M62 90L36 12H99L78 90Z'),
    _beamCross = _svgPath('M36 12H64L50 54Z'),
    _cue = _svgPath(_cueShape),
    _small = _svgPath(_ledShape);

/// Two crossing light beams as the W, CUE in white, LED small in blue.
class _WcuePainter extends CustomPainter {
  const _WcuePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final blue = Paint()..color = wcueCyan, white = Paint()..color = Colors.white;
    canvas.save();
    canvas.scale(size.height / _wcueH);
    canvas.translate(-_wcueX, -_wcueY);
    canvas.drawPath(_cue, white);
    canvas.drawPath(_small, blue);
    canvas.translate(0, 12 * 0.03); // the W 3 % smaller, from its top
    canvas.scale(0.97);
    canvas.drawPath(_beamLeft, blue);
    canvas.drawPath(_beamRight, Paint()..color = _amber);
    canvas.drawPath(_beamCross, white);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WcuePainter oldDelegate) => false;
}

class _LogoPainter extends CustomPainter {
  const _LogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.height / 16);
    final cyan = Paint()..color = wcueCyan;

    // the D: straight left side, half circle to the right, a hole with the dot
    const c = Offset(6.5, 8);
    final mark = Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(0, 0)
      ..lineTo(6.5, 0)
      ..arcToPoint(const Offset(6.5, 16), radius: const Radius.circular(8))
      ..lineTo(0, 16)
      ..close()
      ..addOval(Rect.fromCircle(center: c, radius: 2.6));
    canvas.drawPath(mark, cyan);
    canvas.drawCircle(c, 1.7, Paint()..color = Colors.white);

    canvas.translate(16.5, 0);
    _led(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter oldDelegate) => false;
}
