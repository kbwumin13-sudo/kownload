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

  const MacTaskProgressSummary({super.key, required this.transfer});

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
    final percent = transfer.percent;
    final torrentPieces =
        transfer.task.protocol == Protocol.bt && segments != null;
    final bt = transfer.stats?.bt;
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
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 9,
          runSpacing: 3,
          children: [
            TweenAnimationBuilder<double>(
              key: ValueKey(status),
              tween: Tween(begin: .62, end: 1),
              duration: AppleMotion.duration(context, AppleMotion.fast,
                  reducedDuration: Duration.zero),
              curve: AppleMotion.easeOut,
              builder: (context, opacity, child) =>
                  Opacity(opacity: opacity, child: child),
              child: Text(status, style: statusStyle),
            ),
            if (protocol != null) Text(protocol, style: metadataStyle),
          ],
        ),
        if (segments != null || percent != null) ...[
          const SizedBox(height: 7),
          Row(
            children: [
              Expanded(
                child: segments == null
                    ? MacTaskProgressBar(transfer: transfer, height: 9)
                    : Semantics(
                        label: torrentPieces ? 'BitTorrent 分片进度' : '分段进度',
                        value: torrentPieces
                            ? bt?.verifiedPieces != null &&
                                    bt?.totalPieces != null
                                ? '${bt!.verifiedPieces} / ${bt.totalPieces} 块'
                                : null
                            : percent,
                        child: MacTaskSegmentBar(
                          key: const ValueKey('mac-task-position-progress'),
                          segmentMap: segments,
                          fill: colors.accent,
                          height: 9,
                          animates: transfer.canAnimateSegments,
                        ),
                      ),
              ),
              if (percent != null) ...[
                const SizedBox(width: 10),
                ExcludeSemantics(
                  excluding: !torrentPieces,
                  child: Text(percent,
                      style: statusStyle, semanticsLabel: '下载任务 $percent'),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 9),
        LayoutBuilder(builder: (context, constraints) {
          final columns = constraints.maxWidth >= 570 ? 4 : 2;
          const spacing = 14.0;
          final columnWidth =
              (constraints.maxWidth - spacing * (columns - 1)) / columns;
          return Wrap(
            spacing: spacing,
            runSpacing: 7,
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
            ],
          );
        }),
        if (secondary.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 3,
            children: [
              for (final text in secondary)
                Text(text,
                    style: metadataStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
            ],
          ),
        ],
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
