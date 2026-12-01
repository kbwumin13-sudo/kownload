import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/animation.dart' show Cubic;

const macTransferWaveCycle = Duration(milliseconds: 1150);
const macTransferGrowthDuration = Duration(milliseconds: 820);
const macTransferGrowthCurve = Cubic(.25, .20, .62, 1);
const _wavelength = 48.0;

/// Draws one translating crest inside [fillRect]. The caller clips the rounded
/// outer track. Assignments and bytes beyond the reported fill stay untouched.
void paintMacTransferWave(
  Canvas canvas,
  Rect fillRect,
  double phase, {
  required Color fill,
  bool reducedMotion = false,
}) {
  if (reducedMotion || fillRect.height <= 0 || fillRect.width < 1) return;
  const tau = 2 * math.pi;
  double y(double x) =>
      fillRect.top +
      fillRect.height * (.49 + .20 * math.sin(tau * (x / _wavelength - phase)));

  final crest = Path()..moveTo(fillRect.left, y(fillRect.left));
  for (var x = fillRect.left + 4; x < fillRect.right; x += 4) {
    crest.lineTo(x, y(x));
  }
  crest.lineTo(fillRect.right, y(fillRect.right));
  final water = Path.from(crest)
    ..lineTo(fillRect.right, fillRect.bottom)
    ..lineTo(fillRect.left, fillRect.bottom)
    ..close();

  const white = Color(0xffffffff);
  final clear = white.withValues(alpha: 0);
  final bandOrigin = _wavelength * phase;
  canvas.save();
  canvas.clipRect(fillRect);
  canvas.drawRect(
    fillRect,
    Paint()
      ..shader = Gradient.linear(
        Offset(bandOrigin, fillRect.top),
        Offset(bandOrigin + _wavelength, fillRect.top),
        [clear, white.withValues(alpha: fill.a * .22), clear],
        const [0, .60, 1],
        TileMode.repeated,
      ),
  );
  canvas.drawPath(
      water, Paint()..color = white.withValues(alpha: fill.a * .09));
  canvas.drawPath(
    crest,
    Paint()
      ..color = white.withValues(alpha: fill.a * .28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0,
  );
  canvas.restore();
}
