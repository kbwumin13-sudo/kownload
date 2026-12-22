import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/meta.dart';
import 'package:gopeed/api/model/options.dart';
import 'package:gopeed/api/model/request.dart';
import 'package:gopeed/api/model/resource.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/api/model/task_stats.dart';
import 'package:gopeed/app/modules/task/views/http_completion_status.dart';
import 'package:gopeed/app/modules/task/views/mac_task_details.dart';
import 'package:gopeed/app/modules/task/views/mac_task_progress.dart';
import 'package:gopeed/app/modules/task/views/mac_task_segment_bar.dart';
import 'package:gopeed/theme/apple_motion.dart';
import 'package:gopeed/app/modules/task/views/task_view.dart';

Task _task(Protocol protocol, {int? size}) => Task(
      id: 'task',
      name: 'file',
      meta: Meta(req: Request(url: 'https://example.invalid'), opts: Options())
        ..res = size == null ? null : Resource(files: [], size: size),
      status: Status.running,
      uploading: false,
      progress: Progress(
        used: 0,
        speed: 1024,
        downloaded: 1024,
        uploadSpeed: 0,
        uploaded: 0,
      ),
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    )..protocol = protocol;

void main() {
  test('drive result uses the member directory and the final output name', () {
    final task = _task(Protocol.netdisk, size: 100)..name = 'renamed.pdf';
    task.meta.opts.path = '/tmp/downloads';
    for (final folder in ['课程/讲义', '课程/习题', '../escape', '/external']) {
      task.meta.res!.files = [FileInfo(name: 'file.pdf', path: folder)];
      expect(task.explorerUrl,
          folder.startsWith('课程') ? '/tmp/downloads/$folder/renamed.pdf' : '');
    }
  });

  test('unknown totals do not yield a percent or remaining time', () {
    final view = MacTaskTransfer(_task(Protocol.http, size: 0));
    expect(view.percent, isNull);
    expect(view.remaining, isNull);
    expect(view.bytes, contains('1.00 KiB'));
    expect(view.speed, '1.00 KiB/s');
  });

  test('magnet wait, media merge and HTTP verification suppress stale pace',
      () {
    final magnet = MacTaskTransfer(_task(Protocol.bt));
    final pending = MacTaskTransfer(
      _task(Protocol.bt, size: 4096),
      stats: const TaskStats(
        bt: BtTaskStats(metadataReady: false, totalPeers: 2, activePeers: 0),
      ),
    );
    final media = MacTaskTransfer(
      _task(Protocol.media, size: 4096),
      stats: const TaskStats(
        media: MediaTaskStats(phase: 'merge', downloaded: 2048, total: 8192),
      ),
    );
    final verifying = MacTaskTransfer(
      _task(Protocol.http, size: 4096),
      completion: const HttpCompletionView(HttpCompletionPhase.verifying),
    );
    for (final view in [magnet, pending, media, verifying]) {
      expect(view.speed, isNull);
      expect(view.remaining, isNull);
    }
    expect(magnet.percent, isNull);
    expect(pending.percent, isNull);
    expect(media.percent, '≈25%');
    expect(media.bytes, '2.00 KiB / ≈8.00 KiB');
    expect(verifying.statusLabel, '正在校验 SHA-256');
  });

  testWidgets('connection detail labels report bytes without a relative bar',
      (tester) async {
    TaskConnectionStats connection(int slot, int bytes) => TaskConnectionStats(
          index: slot,
          downloaded: bytes,
          completed: slot == 1,
          failed: false,
        );
    Future<void> show(List<TaskConnectionStats> connections) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(body: MacTaskConnections(connections: connections)),
        ));
    await show([connection(1, 1024), connection(2, 4096)]);
    expect(find.text('各连接已下载'), findsOneWidget);
    expect(find.text('1.00 KiB'), findsOneWidget);
    expect(find.text('4.00 KiB'), findsOneWidget);
    expect(find.byType(AppleSmoothProgress), findsNothing);
    expect(find.byType(MacTaskProgressBar), findsNothing);
  });

  testWidgets('verified offsets render while the task total is unavailable',
      (tester) async {
    final transfer = MacTaskTransfer(
      _task(Protocol.http),
      stats: TaskStats.fromJson({
        'segmentMap': {
          'length': 4096,
          'segments': [
            {'start': 0, 'end': 2048, 'downloaded': 512},
            {'start': 2048, 'end': 4096, 'downloaded': 512},
          ],
        },
      }),
    );
    expect(transfer.percent, isNull);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MacTaskProgressSummary(transfer: transfer)),
    ));
    expect(find.byKey(const ValueKey('mac-task-position-progress')),
        findsOneWidget);
    expect(find.byType(MacTaskProgressBar), findsNothing);
  });

  testWidgets('the four summary metrics keep raw duration units and labels',
      (tester) async {
    final task = _task(Protocol.http, size: 4096);
    task.progress.used = 3723500000000;
    final transfer = MacTaskTransfer(
      task,
      stats: const TaskStats(
        phase: 'transferring',
        rangeState: 'declared',
        activeStreams: 1,
        configuredStreams: 4,
      ),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MacTaskProgressSummary(transfer: transfer)),
    ));
    for (final text in [
      '已下载 / 总大小',
      '1.00 KiB / 4.00 KiB',
      '实时速度',
      '1.00 KiB/s',
      '预计剩余',
      '00:03',
      '已用时间',
      '01:02:03',
      '25%',
      '连接 1 / 4',
      '服务器声明支持分段',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets(
      'BT prefers actual positions and identifies a proportional fallback',
      (tester) async {
    final task = _task(Protocol.bt, size: 4096);
    final map = TaskSegmentMap.fromJson({
      'length': 8,
      'segments': [
        {'start': 2, 'end': 4, 'downloaded': 2},
        {'start': 6, 'end': 8, 'downloaded': 2},
      ],
    });
    Future<void> show({required bool metadata, TaskSegmentMap? segments}) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: MacTaskProgressSummary(
            transfer: MacTaskTransfer(task,
                stats: TaskStats(
                  bt: BtTaskStats(
                      metadataReady: metadata,
                      totalPeers: 3,
                      activePeers: 2,
                      connectedSeeders: 1,
                      totalPieces: 8,
                      verifiedPieces: 4),
                  segmentMap: segments,
                )),
          )),
        ));
    await show(metadata: true, segments: map);
    expect(find.byType(MacTaskSegmentBar), findsOneWidget);
    expect(find.byType(MacTaskProgressBar), findsNothing);
    expect(find.text('已连 2 个节点'), findsOneWidget);
    expect(find.text('做种 1'), findsOneWidget);
    expect(find.text('已校验 4 / 8 块'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(
        tester
            .widget<MacTaskSegmentBar>(find.byType(MacTaskSegmentBar))
            .estimated,
        isFalse);
    await show(metadata: true);
    final projected =
        tester.widget<MacTaskSegmentBar>(find.byType(MacTaskSegmentBar));
    expect(projected.estimated, isTrue);
    expect(projected.height, 10);
    expect(btSlotCoverage(projected.segmentMap).reduce((a, b) => a + b), 32);
    expect(projected.inflight, isEmpty);
    await show(metadata: false, segments: map);
    expect(find.byType(MacTaskSegmentBar), findsNothing);
    expect(find.byType(MacTaskProgressBar), findsNothing);
  });

  testWidgets(
      'ordinary optical sweep stays within actual fill and stops for inactive stages',
      (tester) async {
    final task = _task(Protocol.http, size: 4096);
    const barKey = ValueKey('test-transfer-bar');
    Future<void> show(
            {bool reduced = false, bool visible = true, TaskStats? stats}) =>
        tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: child!,
          ),
          home: Center(
            child: TickerMode(
              enabled: visible,
              child: SizedBox(
                width: 100,
                child: MacTaskProgressBar(
                    key: barKey,
                    transfer: MacTaskTransfer(task, stats: stats),
                    height: 9),
              ),
            ),
          ),
        ));
    final finder = find.byKey(barKey);
    final track =
        find.descendant(of: finder, matching: find.byType(CustomPaint));
    List<Invocation> paint() {
      final widget = tester.widget<CustomPaint>(track);
      final canvas = TestRecordingCanvas();
      widget.painter!.paint(canvas, const Size(100, 9));
      return canvas.invocations.map((entry) => entry.invocation).toList();
    }

    double endpoint(Iterable<Invocation> calls) => (calls
            .lastWhere((call) => call.memberName == #drawRRect)
            .positionalArguments
            .first as RRect)
        .right;
    double? sheen(Iterable<Invocation> calls) {
      expect(calls.where((call) => call.memberName == #drawPath), isEmpty);
      final bands = calls.where((call) => call.memberName == #drawRect);
      if (bands.isEmpty) return null;
      return (bands.first.positionalArguments.first as Rect).left;
    }

    String? percent() => tester
        .widget<Semantics>(
          find.descendant(of: finder, matching: find.byType(Semantics)).first,
        )
        .properties
        .value;

    await show();
    final before = paint();
    final firstBand = sheen(before);
    expect(firstBand, isNotNull);
    expect(endpoint(before), 25);
    expect(percent(), '25%');
    await tester.pump(const Duration(milliseconds: 270));
    final shifted = paint();
    expect(sheen(shifted), isNot(firstBand));
    expect(endpoint(shifted), 25);
    expect(percent(), '25%');

    task.progress.speed = 0;
    await show();
    expect(sheen(paint()), isNotNull);

    task.progress.downloaded = 2048;
    await show();
    expect(percent(), '50%');
    expect(endpoint(paint()), closeTo(25, .01));
    await tester.pump(const Duration(milliseconds: 350));
    expect(endpoint(paint()), inExclusiveRange(25, 50));
    await tester.pump(const Duration(milliseconds: 500));
    expect(endpoint(paint()), closeTo(50, .01));

    task.progress.downloaded = 1024;
    await show();
    expect(endpoint(paint()), 25);
    task.status = Status.pause;
    await show();
    expect(sheen(paint()), isNull);
    expect(tester.hasRunningAnimations, isFalse);
    task.status = Status.running;
    await show(stats: const TaskStats(phase: 'cooldown'));
    expect(sheen(paint()), isNull);
    await show(reduced: true);
    expect(sheen(paint()), isNull);
    await show(visible: false);
    expect(sheen(paint()), isNull);
    await show();
    expect(sheen(paint()), isNotNull);
    task.protocol = Protocol.media;
    task.progress.mediaPhase = 'merge';
    await show();
    expect(sheen(paint()), isNull);
    task.protocol = Protocol.bt;
    task.meta.res = null;
    await show();
    expect(track, findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    task.status = Status.done;
    await show();
    expect(track, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('torrent file details use the selected file indexes and sizes',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MacTaskFiles(
          files: [
            FileInfo(path: 'tracks', name: 'song.flac', size: 1024),
            FileInfo(name: 'readme.txt', size: 48),
          ],
          selection: const [0],
        ),
      ),
    ));
    expect(find.text('已选 1 / 2'), findsOneWidget);
    expect(find.text('tracks/song.flac'), findsOneWidget);
    expect(find.text('1.00 KiB'), findsOneWidget);
    expect(find.text('readme.txt'), findsOneWidget);
    expect(find.text('48 B'), findsOneWidget);
    expect(
        find.byIcon(CupertinoIcons.check_mark_circled_solid), findsOneWidget);
  });
}
