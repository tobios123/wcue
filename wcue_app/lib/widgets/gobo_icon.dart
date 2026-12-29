// Small pictures of gobos, drawn here (no maker's artwork): a fixture type's
// gobo slot names one with `gobo` ("dled/swirl" in the library and in shows, or "wcue/swirl"; WCUE_PROTOCOL.md 4). A
// name not known here has no picture.

import 'dart:math';

import 'package:flutter/material.dart';

const kGoboIcons = {'texture', 'swirl', 'dots', 'mosaic', 'clusters', 'ovals', 'ring'};

class GoboIcon extends StatelessWidget {
  const GoboIcon(this.gobo, {super.key, this.size = 22});
  final String gobo;
  final double size;

  static bool known(Object? gobo) =>
      gobo is String && (gobo.startsWith('wcue/') || gobo.startsWith('dled/')) && kGoboIcons.contains(gobo.substring(5));

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _GoboPainter(gobo.substring(5)));
}

class _GoboPainter extends CustomPainter {
  const _GoboPainter(this.name);
  final String name;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    canvas.translate(r, r);
    canvas.scale(r); // -1 .. 1
    canvas.drawCircle(Offset.zero, 1, Paint()..color = Colors.black);
    final fill = Paint()..color = Colors.white;
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    Offset at(double angle, double d) => Offset(cos(angle) * d, sin(angle) * d);
    final rnd = Random(7); // the same picture every time
    switch (name) {
      case 'ring':
        line
          ..strokeWidth = 0.16
          ..strokeCap = StrokeCap.butt;
        for (var i = 0; i < 3; i++) {
          canvas.drawArc(Rect.fromCircle(center: Offset.zero, radius: 0.7), i * 2 * pi / 3, 2 * pi / 3 - 0.2, false, line);
        }
      case 'swirl':
        line.strokeWidth = 0.13;
        for (var i = 0; i < 8; i++) {
          final a = i * pi / 4;
          final c = at(a + 0.1, 0.6), e = at(a + 0.75, 0.8), s = at(a, 0.2);
          canvas.drawPath(Path()..moveTo(s.dx, s.dy)..quadraticBezierTo(c.dx, c.dy, e.dx, e.dy), line);
        }
      case 'ovals':
        for (var i = 0; i < 8; i++) {
          canvas.save();
          canvas.rotate(i * pi / 4);
          for (final (d, w) in const [(0.38, 0.18), (0.58, 0.28), (0.79, 0.38)]) {
            canvas.drawOval(Rect.fromCenter(center: Offset(d, 0), width: 0.13, height: w), fill);
          }
          canvas.restore();
        }
      case 'clusters':
        for (var i = 0; i < 3; i++) {
          final c = at(i * 2 * pi / 3 - pi / 2, 0.48);
          canvas.drawCircle(c, 0.07, fill);
          for (var k = 0; k < 6; k++) {
            canvas.drawCircle(c + at(k * pi / 3, 0.25), 0.07, fill);
          }
        }
      case 'dots':
        for (var i = 0; i < 34; i++) {
          canvas.drawCircle(at(i * 2.4, 0.82 * sqrt((i + 0.5) / 34)), 0.04 + rnd.nextDouble() * 0.07, fill);
        }
      case 'mosaic':
        for (var y = -3; y <= 3; y++) {
          for (var x = -3; x <= 3; x++) {
            final c = Offset(x * 0.24, y * 0.24);
            if (c.distance > 0.8 || rnd.nextDouble() < 0.25) continue;
            canvas.drawRect(
                Rect.fromCenter(center: c, width: rnd.nextBool() ? 0.24 : 0.16, height: rnd.nextBool() ? 0.24 : 0.16), fill);
          }
        }
      case 'texture':
        line.strokeWidth = 0.12;
        for (var i = 0; i < 6; i++) {
          final y = -0.6 + i * 0.24, w = sqrt(max(0.0, 0.64 - y * y));
          final path = Path()..moveTo(-w, y + 0.1);
          for (var k = 1; k <= 4; k++) {
            path.lineTo(-w + k * w / 2, y - 0.1 + rnd.nextDouble() * 0.2);
          }
          canvas.drawPath(path, line);
        }
    }
  }

  @override
  bool shouldRepaint(_GoboPainter old) => old.name != name;
}
