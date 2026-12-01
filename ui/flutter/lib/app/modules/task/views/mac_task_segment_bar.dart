import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../../../../api/model/task_stats.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../theme/apple_motion.dart';
import 'mac_transfer_wave.dart';

class MacTaskSegmentBar extends StatefulWidget {
  const MacTaskSegmentBar({
    super.key,
    required this.segmentMap,
    required this.fill,
    this.height = 4,
    this.animates = true,
  });

  final TaskSegmentMap segmentMap;
  final Color fill;
  final double height;

  /// True while this task is actively transferring data.
  final bool animates;

  @override
  State<MacTaskSegmentBar> createState() => _MacTaskSegmentBarState();
}

class _MacTaskSegmentBarState extends State<MacTaskSegmentBar>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _elapsed = ValueNotifier(Duration.zero);
  List<_Growth> _motions = const [];
  late final AppLifecycleListener _lifecycle;
  late bool _nativeReduced;
  late bool _windowVisible;
  bool _frameworkAllowsMotion = false;

  bool get _motionDisabled =>
      !widget.animates ||
      !_frameworkAllowsMotion ||
      _nativeReduced ||
      !_windowVisible;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _nativeReduced = MacAppearance.state.value.reduceMotion;
    _windowVisible = _isVisible(WidgetsBinding.instance.lifecycleState);
    _lifecycle = AppLifecycleListener(onStateChange: _visibilityChanged);
    MacAppearance.state.addListener(_appearanceChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _frameworkAllowsMotion =
        !AppleMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    _syncPlayback();
  }

  void _appearanceChanged() {
    final reduced = MacAppearance.state.value.reduceMotion;
    if (_nativeReduced == reduced) return;
    setState(() {
      _nativeReduced = reduced;
      _syncPlayback();
    });
  }

  bool _isVisible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  void _visibilityChanged(AppLifecycleState state) {
    final visible = _isVisible(state);
    if (_windowVisible == visible) return;
    setState(() {
      _windowVisible = visible;
      _syncPlayback();
    });
  }

  void _syncPlayback() {
    if (_motionDisabled ||
        !widget.segmentMap.segments.any((segment) => segment.downloaded > 0)) {
      _ticker.stop();
      _motions = const [];
    } else if (!_ticker.isActive) {
      _elapsed.value = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    _elapsed.value = elapsed;
    if (_motions.isNotEmpty &&
        _motions.every((motion) => motion.isFinished(elapsed))) {
      setState(() => _motions = const []);
    }
  }

  @override
  void didUpdateWidget(covariant MacTaskSegmentBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.segmentMap;
    final after = widget.segmentMap;
    if (_motionDisabled ||
        !oldWidget.animates ||
        before.length != after.length) {
      _motions = const [];
      _syncPlayback();
      return;
    }
    if (identical(before, after)) return;
    final previous = _downloaded(before);
    final target = _downloaded(after);
    final additions = _subtract(target, previous);
    if (additions.isEmpty && _subtract(previous, target).isEmpty) return;

    final running = _ticker.isActive;
    final now = running ? _elapsed.value : Duration.zero;
    final ongoing = running ? _motions : const <_Growth>[];
    final visible = _subtract(previous, _unshown(ongoing, now));
    final byEnd = {for (final motion in ongoing) motion.end: motion};
    final nextMotions = <_Growth>[];
    var addition = 0;
    for (final span in _subtract(target, visible)) {
      final same = byEnd[span.end];
      if (same != null && same.front(now) == span.start) {
        nextMotions.add(same);
        continue;
      }
      while (addition < additions.length &&
          additions[addition].end <= span.start) {
        addition++;
      }
      if (addition < additions.length && additions[addition].start < span.end) {
        nextMotions.add(_Growth(span.start, span.end, now));
      }
    }
    _motions = nextMotions;
    _syncPlayback();
  }

  @override
  void dispose() {
    MacAppearance.state.removeListener(_appearanceChanged);
    _lifecycle.dispose();
    _ticker.dispose();
    _elapsed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: widget.height,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _SegmentPainter(
              segmentMap: widget.segmentMap,
              track: MacColors.of(context).hairline,
              fill: widget.fill,
              motions: _motions,
              elapsed: _elapsed,
              waves: _ticker.isActive,
            ),
          ),
        ),
      );
}

typedef _Span = ({num start, num end});

List<_Span> _downloaded(TaskSegmentMap map) {
  final spans = <_Span>[];
  for (final segment in map.segments) {
    if (segment.downloaded == 0) continue;
    final end = segment.start + segment.downloaded;
    if (spans.isNotEmpty && spans.last.end == segment.start) {
      spans.last = (start: spans.last.start, end: end);
    } else {
      spans.add((start: segment.start, end: end));
    }
  }
  return spans;
}

/// Removes sorted, disjoint intervals while preserving their exact coordinates.
List<_Span> _subtract(List<_Span> source, List<_Span> removed) {
  if (removed.isEmpty) return source;
  final remaining = <_Span>[];
  var i = 0;
  for (final span in source) {
    var start = span.start;
    while (i < removed.length && removed[i].end <= start) {
      i++;
    }
    while (i < removed.length && removed[i].start < span.end) {
      final gap = removed[i];
      if (start < gap.start) remaining.add((start: start, end: gap.start));
      start = math.max(start, gap.end);
      if (start >= span.end) break;
      i++;
    }
    if (start < span.end) remaining.add((start: start, end: span.end));
  }
  return remaining;
}

List<_Span> _unshown(List<_Growth> motions, Duration now) => [
      for (final motion in motions)
        if (motion.front(now) case final front when front < motion.end)
          (start: front, end: motion.end),
    ];

class _Growth {
  const _Growth(this.start, this.end, this.began);

  final num start;
  final num end;
  final Duration began;

  num front(Duration now) {
    final fraction = ((now - began).inMicroseconds /
            macTransferGrowthDuration.inMicroseconds)
        .clamp(0.0, 1.0);
    if (fraction == 0) return start;
    if (fraction == 1) return end;
    return lerpDouble(start, end, macTransferGrowthCurve.transform(fraction))!;
  }

  bool isFinished(Duration now) => now - began >= macTransferGrowthDuration;
}

class _SegmentPainter extends CustomPainter {
  _SegmentPainter({
    required this.segmentMap,
    required this.track,
    required this.fill,
    required this.motions,
    required this.elapsed,
    required this.waves,
  })  : downloaded = _downloaded(segmentMap),
        assigned = [
          for (final segment in segmentMap.segments)
            if (segment.start + segment.downloaded < segment.end)
              (start: segment.start + segment.downloaded, end: segment.end),
        ],
        super(repaint: waves ? elapsed : null);

  final TaskSegmentMap segmentMap;
  final Color track;
  final Color fill;
  final List<_Span> downloaded;
  final List<_Span> assigned;
  final List<_Growth> motions;
  final ValueNotifier<Duration> elapsed;
  final bool waves;
  Size? _steadySize;
  Path? _steadyFill;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final trackShape = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    canvas.drawRRect(trackShape, Paint()..color = track);
    canvas.save();
    canvas.clipRRect(trackShape);

    final assignedPaint = Paint()..color = fill.withValues(alpha: fill.a * .16);
    double x(num offset) => offset / segmentMap.length * size.width;
    Rect rect(num start, num end) =>
        Rect.fromLTRB(x(start), 0, x(end), size.height);
    final now = elapsed.value;
    final hidden = _unshown(motions, now);
    for (final span in assigned) {
      canvas.drawRect(rect(span.start, span.end), assignedPaint);
    }
    for (final span in hidden) {
      canvas.drawRect(rect(span.start, span.end), assignedPaint);
    }
    final Path visible;
    if (hidden.isEmpty && _steadySize == size) {
      visible = _steadyFill!;
    } else {
      visible = Path();
      for (final span in _subtract(downloaded, hidden)) {
        visible.addRect(rect(span.start, span.end));
      }
      if (hidden.isEmpty) {
        _steadySize = size;
        _steadyFill = visible;
      }
    }
    canvas.drawPath(visible, Paint()..color = fill);
    if (waves) {
      final cycle = macTransferWaveCycle.inMicroseconds;
      final phase = (now.inMicroseconds % cycle) / cycle;
      canvas.clipPath(visible);
      paintMacTransferWave(canvas, Offset.zero & size, phase, fill: fill);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SegmentPainter oldDelegate) =>
      segmentMap != oldDelegate.segmentMap ||
      track != oldDelegate.track ||
      fill != oldDelegate.fill ||
      motions != oldDelegate.motions ||
      waves != oldDelegate.waves;
}
