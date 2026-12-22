import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/animation.dart' show Cubic;
import '../../../../api/model/task.dart';

const macTransferWaveCycle = Duration(microseconds: 1785714);
const macTransferGrowthDuration = Duration(milliseconds: 820);
const macTransferGrowthCurve = Cubic(.25, .20, .62, 1);

Paint opticalFill(Rect rect, Status status, bool dark) {
  final colors = switch (status) {
    Status.running => dark
        ? const [Color(0xff0878f5), Color(0xff1890ff), Color(0xff40baff)]
        : const [Color(0xff006be6), Color(0xff0a84ff), Color(0xff28a8fa)],
    Status.done => dark
        ? const [Color(0xff19a870), Color(0xff36d896)]
        : const [Color(0xff13805a), Color(0xff22b57d)],
    Status.error => const [Color(0xffd92d20), Color(0xffff5a52)],
    _ => dark
        ? const [Color(0x3dffffff), Color(0x52ffffff)]
        : const [Color(0x3d0f172a), Color(0x4d0f172a)],
  };
  return Paint()
    ..shader = Gradient.linear(rect.topLeft, rect.topRight, colors,
        colors.length == 3 ? const [0, .55, 1] : null);
}

/// Clip at the received byte boundary before painting the moving light.
void paintOpticalSweep(Canvas canvas, Rect track, double phase,
    {double intensity = 1, bool completed = false}) {
  final cycle = math.max(240.0, track.width * .72);
  final width = completed ? 180.0 : 110.0;
  final dx = math.tan(35 * math.pi / 180);
  final axis = Offset(width, width * dx) / (1 + dx * dx);
  final origin = completed
      ? phase * (track.width + width) - width
      : phase % 1 * cycle - width;
  for (double x = origin; x < track.right; x += cycle) {
    final start = Offset(x, 0);
    canvas.drawRect(
        Rect.fromLTWH(x - 20, 0, width + 40, track.height),
        Paint()
          ..shader = Gradient.linear(start, start + axis, [
            const Color(0x00ffffff),
            const Color(0xffc3eeff).withValues(alpha: .18 * intensity),
            const Color(0xfff6ffff)
                .withValues(alpha: (completed ? .58 : .30) * intensity),
            const Color(0x00ffffff),
          ], const [
            0,
            .45,
            .54,
            1
          ]));
    if (completed) break;
  }
}

void paintFrontier(Canvas canvas, Rect rect, double strength) {
  final width = math.min(20.0, rect.width);
  if (width <= 0) return;
  final tip = Rect.fromLTWH(rect.right - width, 0, width, rect.height);
  canvas.drawRect(
      tip,
      Paint()
        ..shader = Gradient.linear(tip.topLeft, tip.topRight, [
          const Color(0x009be2ff),
          const Color(0xffb9eeff).withValues(alpha: .36 * strength),
          const Color(0xffffffff).withValues(alpha: .84 * strength)
        ], [
          0,
          math.max(.01, 1 - 2.5 / width),
          1
        ]));
}
