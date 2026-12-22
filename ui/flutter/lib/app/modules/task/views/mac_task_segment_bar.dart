import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../../../../api/model/task_stats.dart';
import '../../../../api/model/task.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../theme/apple_motion.dart';
import 'mac_transfer_wave.dart';

class MacTaskSegmentBar extends StatefulWidget {
  const MacTaskSegmentBar({
    super.key,
    required this.segmentMap,
    required this.fill,
    this.height = 10,
    this.status,
    this.bt = false,
    this.estimated = false,
    this.inflight = const <int>{},
    this.animates = true,
  });

  final TaskSegmentMap segmentMap;
  final Color fill;
  final double height;
  final Status? status;
  final bool bt, estimated;
  // Only populate with explicitly reported active slot indices.
  final Set<int> inflight;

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
  double? _hover;
  final _tooltip = GlobalKey<TooltipState>();
  Duration? _coast, _completion;
  bool get _canMove =>
      _frameworkAllowsMotion && !_nativeReduced && _windowVisible;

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
    if (!_canMove) {
      _coast = _completion = null;
    }
    if (_canMove && (_coast != null || _completion != null)) {
      _motions = const [];
      if (!_ticker.isActive) {
        _elapsed.value = Duration.zero;
        _ticker.start();
      }
      return;
    }
    if (_motionDisabled ||
        (widget.inflight.isEmpty &&
            !widget.segmentMap.segments
                .any((segment) => segment.downloaded > 0))) {
      _ticker.stop();
      _motions = const [];
    } else if (!_ticker.isActive) {
      _elapsed.value = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    _elapsed.value = elapsed;
    if ((_coast != null &&
            elapsed - _coast! >= const Duration(milliseconds: 1110)) ||
        (_completion != null &&
            elapsed - _completion! >= const Duration(milliseconds: 1140))) {
      setState(() {
        _coast = _completion = null;
        _syncPlayback();
      });
    }
    if (_motions.isNotEmpty &&
        _motions.every((motion) => motion.isFinished(elapsed))) {
      setState(() => _motions = const []);
    }
  }

  @override
  void didUpdateWidget(covariant MacTaskSegmentBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status != widget.status) {
      _coast = _ticker.isActive &&
              widget.status == Status.pause &&
              oldWidget.animates
          ? _elapsed.value
          : null;
      _completion = widget.status == Status.done
          ? (_ticker.isActive ? _elapsed.value : Duration.zero)
          : null;
    }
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
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    final map = widget.segmentMap;
    final offset = ((_hover ?? -1) * map.length).floor();
    final index =
        map.segments.indexWhere((s) => s.start <= offset && offset < s.end);
    final segment = index == -1 ? null : map.segments[index];
    final message = widget.estimated && !widget.bt
        ? "下载进度 · ${(map.segments.first.downloaded / map.length * 100).toStringAsFixed(2)}%"
        : widget.estimated
            ? '按实际进度估算 · 非分片位置'
            : widget.bt
                ? '分片 ${offset + 1} / ${map.length} · ${segment != null && offset < segment.start + segment.downloaded ? "已校验" : "未确认"}'
                : segment == null
                    ? '暂无该位置的分段数据'
                    : '分段 ${index + 1} · ${segment.start}–${segment.end - 1} B · 已下载 ${segment.downloaded} B';
    return LayoutBuilder(
        builder: (context, constraints) => MouseRegion(
            onEnter: (event) {
              setState(() => _hover =
                  (event.localPosition.dx / constraints.maxWidth)
                      .clamp(0.0, .999999999));
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _hover != null) {
                  _tooltip.currentState?.ensureTooltipVisible();
                }
              });
            },
            onHover: (event) => setState(() => _hover =
                (event.localPosition.dx / constraints.maxWidth)
                    .clamp(0.0, .999999999)),
            onExit: (_) => setState(() => _hover = null),
            child: Tooltip(
                key: _tooltip,
                message: _hover == null ? '' : message,
                preferBelow: false,
                waitDuration: Duration.zero,
                child: SizedBox(
                    width: double.infinity,
                    height: widget.height,
                    child: RepaintBoundary(
                        child: CustomPaint(
                            painter: _SegmentPainter(
                      segmentMap: map,
                      track: colors.hairline,
                      fill: widget.fill,
                      motions: _motions,
                      elapsed: _elapsed,
                      waves: _ticker.isActive,
                      dark: colors.dark,
                      status: widget.status,
                      coast: _coast,
                      completion: _completion,
                      hover: _hover,
                      bt: widget.bt,
                      inflight: widget.inflight,
                    )))))));
  }
}

/// Integrate exact verified coverage across 64 equal-width bins. Fractional
/// boundary pieces contribute only their overlap, never a whole extra slot.
List<double> btSlotCoverage(TaskSegmentMap map) =>
    _coverage(_downloaded(map), map.length);
List<double> _coverage(List<_Span> spans, int length) {
  final bins = List<double>.filled(64, 0);
  for (final span in spans) {
    final a = span.start * 64 / length, b = span.end * 64 / length;
    for (int i = a.floor(); i < b && i < 64; i++) {
      bins[i] += math.min(b, i + 1.0) - math.max(a, i.toDouble());
    }
  }
  return bins;
}

/// No positional map: show a deterministic proportional projection. Do not
/// attribute in-flight or verified status to any particular piece.
TaskSegmentMap projectedProgress(double ratio, {required bool bt}) {
  // Inverse of the reference ordering (rank * 23 + 7) % 64.
  int rank(int index) => (index * 39 + 47) % 64;
  const unit = 1000000;
  final count = bt ? 64 : 1;
  final amount = (ratio.clamp(0, 1) * count * unit).round();
  return TaskSegmentMap.fromJson({
    'length': count * unit,
    'segments': [
      for (int i = 0; i < count; i++)
        {
          'start': i * unit,
          'end': (i + 1) * unit,
          'downloaded': (amount - (bt ? rank(i) : 0) * unit).clamp(0, unit)
        }
    ]
  })!;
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
  _SegmentPainter(
      {required this.segmentMap,
      required this.track,
      required this.fill,
      required this.motions,
      required this.elapsed,
      required this.waves,
      required this.dark,
      required this.status,
      required this.coast,
      required this.completion,
      required this.hover,
      required this.bt,
      required this.inflight})
      : downloaded = _downloaded(segmentMap),
        super(repaint: waves ? elapsed : null);
  final TaskSegmentMap segmentMap;
  final Color track, fill;
  final List<_Span> downloaded;
  final List<_Growth> motions;
  final ValueNotifier<Duration> elapsed;
  final bool waves, dark, bt;
  final Status? status;
  final Duration? coast, completion;
  final double? hover;
  final Set<int> inflight;
  late final _settledBins = _coverage(downloaded, segmentMap.length);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final shape =
        RRect.fromRectAndRadius(bounds, Radius.circular(size.height / 2));
    canvas.drawRRect(
        shape,
        Paint()
          ..shader = LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: dark
                      ? const [Color(0x3d000000), Color(0x0fffffff)]
                      : const [Color(0x160f172a), Color(0x0e0f172a)])
              .createShader(bounds));
    canvas.save();
    canvas.clipRRect(shape);
    final now = elapsed.value;
    final seconds = now.inMicroseconds / 1e6;
    final age = coast == null ? 0.0 : (now - coast!).inMicroseconds / 1e6;
    final velocity = waves ? math.exp(-5 * age) : 0.0;
    final phase = (seconds - age + (1 - velocity) / 5) * .56;
    final hidden = _unshown(motions, now);
    final visible = _subtract(downloaded, hidden);
    final length = segmentMap.length;
    double x(num n) => n / length * size.width;
    final brush = status == null
        ? (Paint()..color = fill)
        : opticalFill(bounds, status!, dark);
    final focus = hover == null ? null : hover! * length;
    final multi = segmentMap.segments.length > 1;
    final hovered = focus == null
        ? null
        : segmentMap.segments
            .where((s) => s.start <= focus && focus < s.end)
            .firstOrNull;
    final pieces = <_Span>[];
    if (bt) {
      final bins = hidden.isEmpty ? _settledBins : _coverage(visible, length);
      final step = length / 64;
      for (int i = 0; i < 64; i++) {
        if (bins[i] > 0) {
          final start = step * i, end = (i + bins[i]) * step;
          if (pieces.isNotEmpty && (pieces.last.end - start).abs() < 1e-8) {
            pieces.last = (start: pieces.last.start, end: end);
          } else {
            pieces.add((start: start, end: end));
          }
        } else if (inflight.contains(i) && status == Status.running) {
          final alpha =
              waves ? .39 + .09 * math.sin(seconds / .36 + i * 1.3) : .4;
          canvas.drawRRect(
              RRect.fromRectAndRadius(
                  Rect.fromLTWH(x(i * step), 0, size.width / 64, size.height),
                  const Radius.circular(2.6)),
              Paint()..color = fill.withValues(alpha: alpha));
        }
      }
    } else {
      for (final seg in segmentMap.segments) {
        final end = seg.start + seg.downloaded;
        if (status == null && end < seg.end) {
          canvas.drawRect(Rect.fromLTRB(x(end), 0, x(seg.end), size.height),
              Paint()..color = fill.withValues(alpha: .16));
        }
        if (end > seg.start) {
          pieces.addAll(_subtract([(start: seg.start, end: end)], hidden));
        }
      }
      if (status == null) {
        for (final h in hidden) {
          canvas.drawRect(Rect.fromLTRB(x(h.start), 0, x(h.end), size.height),
              Paint()..color = fill.withValues(alpha: .16));
        }
      }
    }
    for (final span in pieces) {
      final left = x(span.start), right = x(span.end);
      final gap = status != null && (multi || bt)
          ? math.min(.75, (right - left) * .12)
          : 0.0;
      final rect = Rect.fromLTRB(left + (left > 0 ? gap : 0), 0,
          right - (right < size.width ? gap : 0), size.height);
      if (rect.isEmpty) continue;
      final radius = status == null
          ? 0.0
          : multi || bt
              ? math.min(2.6, rect.width / 2)
              : size.height / 2;
      final dim = multi &&
          hovered != null &&
          (span.end <= hovered.start || span.start >= hovered.end);
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
      if (dim) canvas.saveLayer(rect, Paint()..color = const Color(0x7affffff));
      canvas.drawRect(rect, brush);
      if (velocity > .004 && completion == null) {
        paintOpticalSweep(canvas, bounds, phase, intensity: velocity);
        if (!bt && right < size.width) {
          paintFrontier(
              canvas, rect, status == null ? velocity * .45 : velocity);
        }
        for (final m in motions) {
          final t = (now - m.began).inMicroseconds / 550000;
          if (t >= 1 || m.end <= span.start || m.start >= span.end) continue;
          final pulse = Rect.fromLTRB(x(m.start), 0, x(m.end), size.height);
          canvas.drawRect(
              pulse,
              Paint()
                ..shader = LinearGradient(colors: [
                  const Color(0x00b4ecff),
                  Colors.white.withValues(alpha: .32 * (1 - t) * (1 - t))
                ]).createShader(pulse));
        }
      }
      if (dim) canvas.restore();
      canvas.restore();
    }
    if (completion != null) {
      paintOpticalSweep(
          canvas, bounds, (now - completion!).inMicroseconds / 1e6 * 1.1,
          completed: true);
    }
    if (hover != null) {
      canvas.drawRect(
          Rect.fromLTWH(hover! * size.width - .5, 0, 1, size.height),
          Paint()
            ..color = dark ? const Color(0xb8ffffff) : const Color(0x5c0f172a));
    }
    canvas.restore();
    canvas.drawRRect(
        shape.deflate(.25),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .5
          ..color = track);
  }

  @override
  bool shouldRepaint(covariant _SegmentPainter old) =>
      segmentMap != old.segmentMap ||
      status != old.status ||
      dark != old.dark ||
      hover != old.hover ||
      coast != old.coast ||
      completion != old.completion ||
      waves != old.waves ||
      fill != old.fill ||
      track != old.track ||
      bt != old.bt ||
      motions != old.motions ||
      inflight != old.inflight;
}
