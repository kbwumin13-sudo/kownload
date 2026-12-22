import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as path;

import '../../../../api/model/task.dart';
import '../../../../api/model/task_stats.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_glass.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../util/util.dart';
import 'http_completion_status.dart';
import 'mac_transfer_wave.dart';

class MacTaskTransfer {
  final Task task;
  final HttpCompletionView? completion;
  final TaskStats? stats;

  const MacTaskTransfer(this.task, {this.completion, this.stats});

  bool get _blocked => task.handoff?.blocked == true;
  bool get _done => task.status == Status.done;
  bool get canShowSegments =>
      !_blocked &&
      !_done &&
      _hasTorrentMetadata &&
      (task.status == Status.running ||
          task.status == Status.pause ||
          task.status == Status.error ||
          _downloaded > 0);
  bool get canAnimateSegments => _showsPace;
  MediaTaskStats? get _media => stats?.media;
  int get _downloaded => math.max(
      0,
      math.max(
          task.progress.downloaded, _estimated ? _media?.downloaded ?? 0 : 0));
  int get _total =>
      math.max(task.meta.res?.size ?? 0, _estimated ? _media?.total ?? 0 : 0);
  bool get _estimated => task.protocol == Protocol.media && !_done;
  bool get _chinese => Get.locale?.languageCode == 'zh';
  bool get _merging =>
      task.protocol == Protocol.media &&
      (task.progress.mediaPhase == 'merge' || _media?.phase == 'merge');
  bool get _hasTorrentMetadata =>
      task.protocol != Protocol.bt ||
      (stats?.bt?.metadataReady ?? task.meta.res != null);
  bool get _waitingForTorrent =>
      task.status == Status.running && !_hasTorrentMetadata;

  String get statusLabel {
    if (_blocked) return task.handoff!.label;
    if (task.diskImageStatusKey case final key?) return key.tr;
    if (completion case final verified?) return verified.labelFor(task.status);
    if (_chinese &&
        task.status == Status.running &&
        task.protocol == Protocol.ed2k &&
        task.progress.speed == 0) {
      if (stats?.ed2k?.activityLabel case final label?) return label;
    }
    return switch (task.status) {
      Status.done => 'downloaded'.tr,
      Status.pause => 'pause'.tr,
      Status.error => 'error'.tr,
      Status.running when _merging => _chinese ? '合并中' : 'Merging',
      Status.running when _waitingForTorrent =>
        _chinese ? '正在获取种子信息' : 'Fetching torrent info',
      Status.running
          when _chinese &&
              task.protocol == Protocol.bt &&
              stats?.bt?.activityLabel != null =>
        stats!.bt!.activityLabel!,
      Status.running when stats?.coolingDown == true =>
        stats?.phaseLabel ?? 'downloading'.tr,
      Status.running => 'downloading'.tr,
      Status.wait => _chinese ? '等待中' : 'Waiting',
      Status.ready => _chinese ? '准备中' : 'Ready',
    };
  }

  bool get _showsPace =>
      task.status == Status.running &&
      !_blocked &&
      !_waitingForTorrent &&
      !_merging &&
      stats?.coolingDown != true &&
      (stats?.bt?.activePeers != 0 ||
          (stats?.bt?.lastPayloadSeconds ?? 15) < 15) &&
      !const {'resolving', 'waiting', 'connecting'}.contains(stats?.phase) &&
      task.diskImageStatusKey == null &&
      (completion == null ||
          const {HttpCompletionPhase.unknown, HttpCompletionPhase.prepared}
              .contains(completion!.phase));

  double? get fraction => _blocked ||
          _done ||
          _waitingForTorrent ||
          _total <= 0 ||
          (task.status != Status.running && _downloaded == 0)
      ? null
      : (_downloaded / _total).clamp(0.0, 1.0).toDouble();

  String? get percent {
    final value = fraction;
    if (value == null) return null;
    return '${_estimated ? '≈' : ''}${(value * 100).floor()}%';
  }

  String? get bytes {
    if (_blocked || _waitingForTorrent) return null;
    if (_done) {
      if (task.meta.res == null && _downloaded == 0) return null;
      return Util.fmtByte(_total > 0 ? _total : _downloaded);
    }
    if (_total > 0) {
      return '${Util.fmtByte(_downloaded)} / ${_estimated ? '≈' : ''}${Util.fmtByte(_total)}';
    }
    if (_downloaded > 0) {
      final value = Util.fmtByte(_downloaded);
      return _chinese ? '已下载 $value' : '$value downloaded';
    }
    return null;
  }

  String? get speed => _showsPace && task.progress.speed > 0
      ? '${Util.fmtByte(task.progress.speed)}/s'
      : null;

  String? get sizeReadout {
    if (_blocked || _waitingForTorrent) return null;
    if (_total <= 0 && _downloaded == 0) return null;
    final total =
        _total > 0 ? '${_estimated ? '≈' : ''}${Util.fmtByte(_total)}' : '—';
    return '${Util.fmtByte(_downloaded)} / $total';
  }

  String? get remainingTime {
    if (!_showsPace || task.progress.speed <= 0 || _total <= _downloaded) {
      return null;
    }
    final seconds = (_total - _downloaded - 1) ~/ task.progress.speed + 1;
    if (seconds > 86400) return _chinese ? '超过 1 天' : 'Over 1 day';
    return _clockText(Duration(seconds: seconds));
  }

  String? get remaining {
    final duration = remainingTime;
    if (duration == null) return null;
    return '${_chinese ? '剩余 ' : 'Left '}$duration';
  }

  String? get elapsedTime {
    final used = task.progress.used;
    if (used < 0 || (used == 0 && task.status != Status.running)) return null;
    // The core publishes the accumulated timer from time.Now().UnixNano().
    return _clockText(Duration(seconds: used ~/ 1000000000));
  }

  String _clockText(Duration time) {
    String two(int v) => v.toString().padLeft(2, '0');
    final minutes = two(time.inMinutes.remainder(60));
    final tail = '$minutes:${two(time.inSeconds.remainder(60))}';
    return time.inHours > 0 ? '${two(time.inHours)}:$tail' : tail;
  }
}

class MacTaskProgressBar extends StatefulWidget {
  final MacTaskTransfer transfer;
  final double height;

  const MacTaskProgressBar(
      {super.key, required this.transfer, this.height = 4});

  @override
  State<MacTaskProgressBar> createState() => _MacTaskProgressBarState();
}

class _MacTaskProgressBarState extends State<MacTaskProgressBar>
    with TickerProviderStateMixin {
  late final AnimationController _growth;
  late final AnimationController _wave;
  late final Listenable _repaint;
  late double _from;
  late double _target;
  bool _motionAllowed = false;

  bool get _canAdvance => _motionAllowed && widget.transfer._showsPace;
  bool get _canWave => _canAdvance && _target > 0 && _target < 1;

  @override
  void initState() {
    super.initState();
    _growth = AnimationController(
        vsync: this, duration: macTransferGrowthDuration, value: 1);
    _wave = AnimationController(vsync: this, duration: macTransferWaveCycle);
    _repaint = Listenable.merge([_growth, _wave]);
    _from = _target = widget.transfer.fraction ?? 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant MacTaskProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  void _syncMotion() {
    _motionAllowed = TickerMode.valuesOf(context).enabled &&
        !AppleMotion.reduced(context) &&
        !MacAppearance.state.value.reduceMotion;
    final next = widget.transfer.fraction ?? 0;
    if (!_canAdvance || next < _target) {
      _from = _target = next;
      _growth.value = 1;
    } else if (next > _target) {
      _from = _from +
          (_target - _from) * macTransferGrowthCurve.transform(_growth.value);
      _target = next;
      _growth.forward(from: 0);
    }
    if (_canWave) {
      if (!_wave.isAnimating) _wave.repeat();
    } else if (_wave.isAnimating) {
      _wave.stop();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    _growth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final transfer = widget.transfer;
    final value = transfer.fraction;
    if (value == null) return const SizedBox.shrink();
    final colors = MacColors.of(context);
    final fill = switch (transfer.task.status) {
      Status.running => colors.accent,
      Status.error => colors.danger,
      _ => colors.secondary.withValues(alpha: .58),
    };
    return Semantics(
      label: transfer._chinese ? '已下载进度' : 'Download progress',
      value: transfer.percent,
      child: RepaintBoundary(
        child: SizedBox(
          width: double.infinity,
          height: widget.height,
          child: CustomPaint(
            painter: _MacTaskProgressPainter(
              from: _from,
              target: _target,
              fill: fill,
              track: colors.hairline,
              growth: _growth,
              wave: _canWave ? _wave : null,
              repaint: _repaint,
            ),
          ),
        ),
      ),
    );
  }
}

class _MacTaskProgressPainter extends CustomPainter {
  final double from;
  final double target;
  final Color fill;
  final Color track;
  final Animation<double> growth;
  final Animation<double>? wave;

  _MacTaskProgressPainter({
    required this.from,
    required this.target,
    required this.fill,
    required this.track,
    required this.growth,
    required this.wave,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final trackShape = RRect.fromRectAndRadius(Offset.zero & size, radius);
    canvas.drawRRect(trackShape, Paint()..color = track);
    final fraction =
        from + (target - from) * macTransferGrowthCurve.transform(growth.value);
    if (fraction <= 0) return;
    final fillRect = Rect.fromLTWH(0, 0, size.width * fraction, size.height);
    final fillShape = RRect.fromRectAndRadius(fillRect, radius);
    canvas.drawRRect(fillShape, Paint()..color = fill);
    if (wave case final moving?) {
      canvas.save();
      canvas.clipRRect(fillShape);
      paintMacTransferWave(canvas, fillRect, moving.value, fill: fill);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_MacTaskProgressPainter oldDelegate) =>
      from != oldDelegate.from ||
      target != oldDelegate.target ||
      fill != oldDelegate.fill ||
      track != oldDelegate.track ||
      growth != oldDelegate.growth ||
      wave != oldDelegate.wave;
}

class MacTaskTransferReadout extends StatelessWidget {
  final MacTaskTransfer transfer;
  final TextStyle style;

  const MacTaskTransferReadout({
    super.key,
    required this.transfer,
    required this.style,
  });

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 10,
        runSpacing: 3,
        children: [
          for (final text in [
            transfer.bytes,
            transfer.speed,
            transfer.remaining
          ])
            if (text != null)
              Text(text,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ],
      );
}

class MacTaskFileIcon extends StatelessWidget {
  final Task task;
  final double size;
  final Color? fallbackColor;

  const MacTaskFileIcon({
    super.key,
    required this.task,
    required this.size,
    this.fallbackColor,
  });

  @override
  Widget build(BuildContext context) {
    final resource = task.meta.res;
    final color = fallbackColor ?? MacColors.of(context).secondary;
    final isFolder = resource?.name.isNotEmpty ?? false;
    final name = path.extension(task.name).isEmpty &&
            !isFolder &&
            resource?.files.length == 1
        ? resource!.files.first.name
        : task.name;
    final Widget? fallback = switch (task.protocol) {
      Protocol.bt when resource == null => MacSymbol('link',
          fallback: CupertinoIcons.link, size: size * .68, color: color),
      Protocol.media when path.extension(name).isEmpty => MacSymbol(
          'play.rectangle',
          fallback: CupertinoIcons.film,
          size: size * .68,
          color: color),
      _ => null,
    };
    return ExcludeSemantics(
      child: fallback == null
          ? MacFileIcon(
              name: name,
              isFolder: isFolder,
              size: size,
              fallbackColor: fallbackColor,
            )
          : SizedBox.square(dimension: size, child: Center(child: fallback)),
    );
  }
}
