// The speed knob's curve, as Classic's (dled_flutter/lib/core/knob.dart):
// very fine around normal speed, coarse towards the ends, and a small dead
// zone at the top that is exactly normal speed. No Flutter here.
//
// knob = where the knob stands, -1 (left end) .. 0 (top) .. +1 (right end);
// speed = what the box gets as the knob (k in show_engine.cpp speedFactor /
// cueFactor), -1 .. +1. speed = (e^(a x) - 1) / (e^a - 1) for x = 0..1 of the
// travel outside the dead zone, mirrored: knob 25 % -> ~7 %, 50 % -> ~21 %.

import 'dart:math' as math;

/// Steepness: higher = finer around normal speed.
const double knobCurve = 2.5;

/// Knob positions this close to the top are exactly normal speed.
const double knobDeadZone = 0.03;

/// The speed for knob position [knob] (-1..1).
double speedFromKnob(double knob) {
  final k = knob.clamp(-1.0, 1.0), a = k.abs();
  if (a <= knobDeadZone) return 0;
  final x = (a - knobDeadZone) / (1 - knobDeadZone);
  final s = (math.exp(knobCurve * x) - 1) / (math.exp(knobCurve) - 1);
  return k < 0 ? -s : s;
}

/// Where the knob stands for [speed] (-1..1): the inverse of [speedFromKnob].
double knobFromSpeed(double speed) {
  final s = speed.clamp(-1.0, 1.0), a = s.abs();
  if (a == 0) return 0;
  final x = math.log(1 + a * (math.exp(knobCurve) - 1)) / knobCurve;
  final k = knobDeadZone + (1 - knobDeadZone) * x;
  return s < 0 ? -k : k;
}

/// The knob widget's 0..1 (0.5 = top) for the box's live speed (-32768..32767,
/// the knob's value - 32768).
double knobFromLive(int speed) => (knobFromSpeed(speed / 32768) + 1) / 2;

/// The value to send for the knob widget's [pos] (0..1): 0..1, 0.5 = normal.
double sendFromKnob(double pos) => (speedFromKnob(pos * 2 - 1) + 1) / 2;
