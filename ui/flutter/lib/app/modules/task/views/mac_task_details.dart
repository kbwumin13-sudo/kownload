import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../../api/model/resource.dart';
import '../../../../api/model/task.dart';
import '../../../../api/model/task_stats.dart';
import '../../../../macos/mac_glass.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../util/util.dart';
import 'mac_task_progress.dart';
import 'mac_task_segment_bar.dart';

class MacTaskProgressSummary extends StatelessWidget {
  final MacTaskTransfer transfer;
  final List<int> history;

  const MacTaskProgressSummary(
      {super.key, required this.transfer, this.history = const []});

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    final segments =
        transfer.canShowSegments ? transfer.stats?.segmentMap : null;
    final protocol = switch (transfer.task.protocol) {
      Protocol.http => 'HTTP',
      Protocol.bt => 'BitTorrent',
      Protocol.ed2k => 'ED2K',
      Protocol.media => '媒体',
      Protocol.netdisk => '网盘',
      null => null,
    };
    final statusStyle = TextStyle(
      color: transfer.task.status == Status.error ? colors.danger : colors.text,
      fontWeight: FontWeight.w600,
      fontSize: 12,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final metadataStyle = TextStyle(color: colors.secondary, fontSize: 11);
    final status = transfer.statusLabel;
    final bt = transfer.stats?.bt;
    final torrentPieces = transfer.task.protocol == Protocol.bt;
    final done = transfer.task.status == Status.done &&
        transfer.task.handoff?.blocked != true &&
        (transfer.completion?.isConfirmedDoneFor(transfer.task.status) ?? true);
    final verified = torrentPieces &&
            transfer.canShowSegments &&
            (bt?.totalPieces ?? 0) > 0 &&
            bt?.verifiedPieces != null
        ? (bt!.verifiedPieces! / bt.totalPieces!).clamp(0.0, 1.0)
        : null;
    final ratio = done
        ? 1.0
        : segments != null
            ? segments.segments.fold<int>(0, (sum, s) => sum + s.downloaded) /
                segments.length
            : verified ?? transfer.fraction;
    final percent = ratio == null
        ? null
        : segments == null && !done && verified == null
            ? transfer.percent
            : '${(ratio * 100).floor()}%';
    final map = segments ??
        (ratio == null ? null : projectedProgress(ratio, bt: torrentPieces));
    final secondary = _protocolDetails();
    final metrics = [
      ('已下载 / 总大小', transfer.sizeReadout),
      ('实时速度', transfer.speed),
      ('预计剩余', transfer.remainingTime),
      ('已用时间', transfer.elapsedTime),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final label in [
                if (protocol != null) protocol,
                status,
                if (torrentPieces && segments == null && map != null && !done)
                  '比例估算',
                ...secondary
              ])
                Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(label,
                        maxLines: 1,
                        style: label == status ? statusStyle : metadataStyle)),
            ])),
        if (map != null) ...[
          const SizedBox(height: 7),
          Row(children: [
            Expanded(
                child: Semantics(
                    label: torrentPieces
                        ? (segments == null
                            ? 'BitTorrent 比例估算'
                            : 'BitTorrent 分片进度')
                        : '分段进度',
                    value: percent,
                    child: MacTaskSegmentBar(
                      key: const ValueKey('mac-task-position-progress'),
                      segmentMap: map,
                      fill: colors.accent,
                      status: transfer.task.status,
                      bt: torrentPieces,
                      estimated: segments == null,
                      animates: transfer.canAnimateSegments,
                    ))),
            if (percent != null) ...[
              const SizedBox(width: 10),
              Text(percent, style: statusStyle),
            ],
          ]),
        ],
        const SizedBox(height: 9),
        LayoutBuilder(builder: (context, constraints) {
          const columns = 4;
          const spacing = 14.0;
          final chart = history.length >= 2 && constraints.maxWidth >= 680;
          final columnWidth = math.max(
              0.0,
              (constraints.maxWidth -
                      spacing * (columns - 1) -
                      (chart ? 88 + spacing : 0)) /
                  columns);
          return Row(
            spacing: spacing,
            children: [
              for (final (label, value) in metrics)
                SizedBox(
                  width: columnWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: metadataStyle),
                      const SizedBox(height: 2),
                      Tooltip(
                        message: value ?? '',
                        child: Text(
                          value ?? '—',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: statusStyle.copyWith(
                              fontSize: 13,
                              color: value == null
                                  ? colors.secondary
                                  : colors.text),
                        ),
                      ),
                    ],
                  ),
                ),
              if (chart) _SpeedChart(history, transfer.canAnimateSegments),
            ],
          );
        }),
      ],
    );
  }

  List<String> _protocolDetails() {
    final stats = transfer.stats;
    if (stats == null) return const [];
    if (transfer.task.protocol == Protocol.ed2k && stats.ed2k != null) {
      final e = stats.ed2k!;
      return [
        '来源 ${e.totalPeers}',
        '连接 ${e.activePeers}',
        if (e.supplying != null) '供数 ${e.supplying}',
        if (e.queued != null && e.queued! > 0) '排队 ${e.queued}'
      ];
    }
    if (transfer.task.protocol == Protocol.bt) {
      final bt = stats.bt;
      if (bt == null) return const [];
      return [
        '已连 ${bt.activePeers} 个节点',
        if (bt.recentPeers case final n?) '近 15 秒供数 $n',
        if (bt.connectedSeeders case final seeders?) '做种 $seeders',
        if (bt.verifiedPieces != null && bt.totalPieces != null)
          '已校验 ${bt.verifiedPieces} / ${bt.totalPieces} 块',
      ];
    }
    if (transfer.task.protocol == Protocol.media) {
      final media = stats.media;
      return [
        if (media?.format case final format?) '格式 $format',
        if (media?.phase == 'merge') '正在合并轨道',
      ];
    }
    final streams = stats.runningStreams;
    final limit = stats.streamLimit;
    final segments = switch (stats.rangeState) {
      'declared' => '服务器声明支持分段',
      'probed' => '已探测确认支持分段',
      'resumed' => '续传分段已验证',
      'unsupported' => '服务器不支持分段',
      'probeFailed' => '分段探测失败',
      'notProbed' => '未探测服务器分段',
      _ => null,
    };
    final phase = stats.netdiskPhase ??
        (stats.phase == 'transferring' ? stats.protocol : stats.phaseLabel);
    return [
      if (streams != null)
        limit == null ? '连接 $streams' : '连接 $streams / $limit',
      if (segments != null) segments,
      if (phase != null && phase != transfer.statusLabel) phase,
    ];
  }
}

class MacTaskDetailsReveal extends StatelessWidget {
  final Widget? child;

  const MacTaskDetailsReveal({super.key, this.child});

  static Widget _transition(Widget child, Animation<double> animation) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final closing = animation.status == AnimationStatus.reverse;
        return IgnorePointer(
          ignoring: closing,
          child: ExcludeFocus(
            excluding: closing,
            child: ExcludeSemantics(excluding: closing, child: child),
          ),
        );
      },
      child: SizeTransition(
        sizeFactor: animation,
        axisAlignment: -1,
        child: FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: MacAppearance.state.value.reduceMotion
            ? Duration.zero
            : AppleMotion.duration(context, AppleMotion.fast,
                reducedDuration: Duration.zero),
        switchInCurve: AppleMotion.easeOut,
        switchOutCurve: AppleMotion.easeOut,
        transitionBuilder: _transition,
        child: child,
      );
}

class MacTaskDisclosureButton extends StatelessWidget {
  final String title;
  final bool expanded;
  final VoidCallback onPressed;

  const MacTaskDisclosureButton({
    super.key,
    required this.title,
    required this.expanded,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    return Semantics(
      expanded: expanded,
      child: ApplePressable(
        radius: 7,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedRotation(
              turns: expanded ? .25 : 0,
              duration: AppleMotion.duration(context, AppleMotion.fast,
                  reducedDuration: Duration.zero),
              curve: AppleMotion.easeOut,
              child: Icon(CupertinoIcons.chevron_right,
                  size: 10, color: expanded ? colors.accent : colors.secondary),
            ),
            const SizedBox(width: 5),
            Text(title,
                style: TextStyle(
                    color: expanded ? colors.accent : colors.secondary,
                    fontSize: 11.5)),
          ],
        ),
      ),
    );
  }
}

class MacTaskFiles extends StatelessWidget {
  final List<FileInfo> files;
  final List<int> selection;

  const MacTaskFiles({super.key, required this.files, required this.selection});

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    final included =
        selection.where((index) => index >= 0 && index < files.length).toSet();
    final allSelected = selection.isEmpty;
    final selectedCount = allSelected ? files.length : included.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('已选 $selectedCount / ${files.length}',
            style: TextStyle(color: colors.secondary, fontSize: 11)),
        _MacTaskDetailList(
          count: files.length,
          itemBuilder: (context, index) {
            final file = files[index];
            final selected = allSelected || included.contains(index);
            final name = Util.safePathJoin([file.path, file.name]);
            return Row(
              children: [
                MacFileIcon(name: file.name, size: 22),
                const SizedBox(width: 7),
                Expanded(
                  child: Tooltip(
                    message: name,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(color: colors.text, fontSize: 11.5)),
                        Text(Util.fmtByte(file.size),
                            style: TextStyle(
                                color: colors.secondary, fontSize: 10.5)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Semantics(
                  label: selected ? '已选择' : '未选择',
                  child: Icon(
                    selected
                        ? CupertinoIcons.check_mark_circled_solid
                        : CupertinoIcons.circle,
                    color: selected ? colors.accent : colors.secondary,
                    size: 13,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class MacTaskConnections extends StatelessWidget {
  final List<TaskConnectionStats> connections;

  const MacTaskConnections({super.key, required this.connections});

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('各连接已下载', style: TextStyle(color: colors.secondary, fontSize: 11)),
        _MacTaskDetailList(
          count: connections.length,
          itemBuilder: (context, index) {
            final connection = connections[index];
            final retryTimes = connection.retryTimes ?? 0;
            return Row(
              children: [
                Icon(
                  connection.failed
                      ? CupertinoIcons.exclamationmark_circle
                      : connection.completed
                          ? CupertinoIcons.check_mark_circled
                          : CupertinoIcons.circle,
                  size: 14,
                  color: connection.failed ? colors.danger : colors.secondary,
                  semanticLabel: connection.failed
                      ? '失败'
                      : connection.completed
                          ? '已完成'
                          : null,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text('连接 ${connection.index}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.text, fontSize: 11.5)),
                ),
                const SizedBox(width: 9),
                SizedBox(
                  width: 70,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(Util.fmtByte(connection.downloaded),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: colors.text,
                              fontSize: 11.5,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ])),
                      if (retryTimes > 0)
                        Text('重试 $retryTimes 次',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: colors.secondary, fontSize: 10.5)),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _MacTaskDetailList extends StatelessWidget {
  final int count;
  final IndexedWidgetBuilder itemBuilder;

  const _MacTaskDetailList({required this.count, required this.itemBuilder});

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 5),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.field,
        border: Border.all(color: colors.hairline, width: .5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: SizedBox(
        height: math.min(count, 5) * 40,
        child: ListView.builder(
          primary: false,
          itemExtent: 40,
          itemCount: count,
          itemBuilder: (context, index) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: index == 0
                ? null
                : BoxDecoration(
                    border: Border(
                        top: BorderSide(color: colors.hairline, width: .5))),
            child: itemBuilder(context, index),
          ),
        ),
      ),
    );
  }
}

class _SpeedChart extends StatefulWidget {
  final List<int> samples;
  final bool running;
  const _SpeedChart(this.samples, this.running);
  @override
  State<_SpeedChart> createState() => _SpeedChartState();
}

class _SpeedChartState extends State<_SpeedChart>
    with SingleTickerProviderStateMixin {
  late final pulse = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1700));
  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.running &&
        !AppleMotion.reduced(context) &&
        TickerMode.valuesOf(context).enabled) {
      if (!pulse.isAnimating) pulse.repeat();
    } else {
      pulse.stop();
    }
    final c = MacColors.of(context);
    return RepaintBoundary(
        child: CustomPaint(
            size: const Size(88, 26),
            painter: _SpeedPainter(
                widget.samples,
                widget.running ? c.accent : c.secondary,
                widget.running,
                pulse)));
  }
}

class _SpeedPainter extends CustomPainter {
  final List<int> samples;
  final Color color;
  final bool running;
  final Animation<double> pulse;
  _SpeedPainter(this.samples, this.color, this.running, this.pulse)
      : super(repaint: pulse);
  @override
  void paint(Canvas canvas, Size size) {
    final peak = math.max(1, samples.reduce(math.max)) * 1.18;
    final points = [
      for (int i = 0; i < samples.length; i++)
        Offset(2 + (size.width - 6) * i / (samples.length - 1),
            size.height - 4 - samples[i] / peak * (size.height - 8))
    ];
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      final a = points[i - 1], mid = (a + points[i]) * .5;
      line.quadraticBezierTo(a.dx, a.dy, mid.dx, mid.dy);
    }
    final last = points.last;
    line.lineTo(last.dx, last.dy);
    canvas.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color);
    line
      ..lineTo(last.dx, size.height)
      ..lineTo(2, size.height)
      ..close();
    canvas.drawPath(
        line,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: .24),
                color.withValues(alpha: 0)
              ]).createShader(Offset.zero & size));
    if (running) {
      canvas.drawCircle(
          last,
          4.6,
          Paint()
            ..color = color.withValues(
                alpha: .18 + .06 * math.sin(2 * math.pi * pulse.value)));
      canvas.drawCircle(last, 2.2, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_SpeedPainter old) =>
      old.samples != samples || old.color != color || old.running != running;
}
