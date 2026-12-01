import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/task_stats.dart';
import 'package:gopeed/app/modules/task/views/mac_task_segment_bar.dart';

Map<String, Object> segment(int start, int end, int downloaded) => {
      'start': start,
      'end': end,
      'downloaded': downloaded,
    };

Map<String, Object> fixture(List<Object> segments, {int length = 100}) => {
      'length': length,
      'segments': segments,
    };

void main() {
  test('positional stats sort sparse intervals and accept adjacent ranges', () {
    final stats = TaskStats.fromJson({
      'segmentMap': fixture([
        segment(70, 100, 0),
        segment(30, 55, 20),
        segment(55, 65, 10),
      ]),
    });
    final map = stats.segmentMap!;
    expect(map.length, 100);
    expect(map.segments.map((row) => (row.start, row.end, row.downloaded)),
        [(30, 55, 20), (55, 65, 10), (70, 100, 0)]);
    expect(() => map.segments.clear(), throwsUnsupportedError);
  });

  test('inconsistent positional data leaves other diagnostics readable', () {
    for (final invalid in [
      null,
      fixture([]),
      fixture([segment(0, 1, 0)], length: 0),
      fixture([segment(-1, 100, 1)]),
      fixture([segment(10, 10, 0)]),
      fixture([segment(60, 101, 1)]),
      fixture([segment(60, 100, -1)]),
      fixture([segment(60, 100, 41)]),
      fixture([segment(60, 100, 20), segment(10, 61, 2)]),
      fixture([
        {'start': 60.5, 'end': 100, 'downloaded': 5}
      ]),
      fixture([
        {'start': 60, 'end': 100}
      ]),
    ]) {
      final stats = TaskStats.fromJson({
        'segmentMap': invalid,
        'connections': [
          {'downloaded': 11}
        ],
      });
      expect(stats.segmentMap, isNull, reason: '$invalid');
      expect(stats.connections.single.downloaded, 11);
    }
    expect(
        TaskStats.fromJson({
          'totalPeers': 7,
          'totalPieces': 10,
          'verifiedPieces': 4,
          'availablePieces': 9,
        }).segmentMap,
        isNull);
  });

  test('netdisk HTTP wrapper keeps a validated map and provider diagnostics',
      () {
    final nested = fixture([segment(20, 80, 15)]);
    final stats = TaskStats.fromJson({
      'phase': '预取完成',
      'linkMs': 7,
      'queueMs': 8,
      'http': {'segmentMap': nested, 'activeStreams': 1},
    });
    expect(stats.segmentMap?.segments.single.start, 20);
    expect(stats.runningStreams, 1);
    expect(stats.netdiskPhase, '预取完成');
    expect(stats.linkMs, 7);
    expect(stats.timings['queueMs'], 8);

    final outer = TaskStats.fromJson({
      'transfers': [],
      'segmentMap': fixture([segment(80, 100, 2)]),
    });
    expect(outer.segmentMap?.segments.single.start, 80);
  });

  final boundary = GlobalKey();
  Future<void> mount(WidgetTester tester, Map<String, Object> value,
      {double width = 100,
      double height = 9,
      bool reduced = false,
      bool animates = true,
      bool visible = true}) async {
    final stats = TaskStats.fromJson({'segmentMap': value});
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Center(
        child: RepaintBoundary(
          key: boundary,
          child: ColoredBox(
            color: Colors.white,
            child: SizedBox(
              width: width,
              child: TickerMode(
                enabled: visible,
                child: MacTaskSegmentBar(
                    segmentMap: stats.segmentMap!,
                    fill: const Color(0xffff0000),
                    animates: animates,
                    height: height),
              ),
            ),
          ),
        ),
      ),
    ));
  }

  Future<List<int>> samples(WidgetTester t, List<int> offsets) async {
    final render = t.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
    return (await t.runAsync(() async {
      final frame = await render.toImage(pixelRatio: 1);
      try {
        final data = (await frame.toByteData(format: ImageByteFormat.rawRgba))!;
        return [
          for (final x in offsets)
            data.getUint32(
                (frame.height ~/ 2 * frame.width + x) * 4, Endian.big)
        ];
      } finally {
        frame.dispose();
      }
    }))!;
  }

  const fill = 0xff0000ff;
  final allOffsets = List.generate(100, (i) => i);
  bool downloaded(int pixel) =>
      pixel >> 24 == 0xff && (pixel >> 16 & 0xff) < 150;
  bool highlighted(int pixel) => pixel != fill && downloaded(pixel);

  testWidgets('a track can close before receiving any update', (t) async {
    await mount(t, fixture([segment(10, 25, 15)]));
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpWidget(const SizedBox.shrink());
    expect(t.takeException(), isNull);
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('sparse offsets share one axis and scale on window resize',
      (t) async {
    final map = fixture([
      segment(0, 20, 8),
      segment(43, 64, 10),
      segment(87, 98, 3),
      segment(98, 100, 0),
    ]);
    await mount(t, map, animates: false);
    final positions = [4, 12, 28, 44, 57, 75, 88, 93, 98];
    final short = await samples(t, positions);
    expect(short[0], fill);
    expect(short[3], fill);
    expect(short[6], fill);
    expect(short[1], short[4]);
    expect(short[1], short[7]);
    expect(short[1], short[8]);
    expect(short[2], short[5]);
    expect(short[2], isNot(short[1]));
    expect(short[1], isNot(fill));
    expect(t.getSize(find.byType(MacTaskSegmentBar)), const Size(100, 9));

    await mount(t, map, width: 200, animates: false);
    final wide = await samples(t, positions.map((x) => x * 2).toList());
    expect(wide, short);
    expect(t.getSize(find.byType(MacTaskSegmentBar)), const Size(200, 9));
  });

  testWidgets('dense one-piece ranges keep their real positions', (t) async {
    await mount(
        t,
        fixture([
          for (var i = 0; i < 100; i++) segment(i, i + 1, i % 4 < 2 ? 1 : 0),
        ]),
        animates: false);
    final pixels = await samples(t, [40, 41, 42, 43, 44, 45, 46, 47]);
    expect(pixels, [
      fill,
      fill,
      isNot(fill),
      isNot(fill),
      fill,
      fill,
      isNot(fill),
      isNot(fill)
    ]);
    expect(pixels[2], pixels[6]);
    expect(t.getSize(find.byType(MacTaskSegmentBar)), const Size(100, 9));
  });

  testWidgets(
      'grows from each reported start and immediately corrects rollback',
      (t) async {
    await mount(t, fixture([segment(10, 45, 5), segment(55, 100, 5)]));
    final before = await samples(t, [12, 35, 57, 81]);
    expect(before.map(downloaded), [true, false, true, false]);
    await mount(t, fixture([segment(10, 45, 30), segment(55, 100, 35)]));
    expect(await samples(t, [12, 35, 57, 81]), before);
    await t.pump(const Duration(milliseconds: 850));
    expect((await samples(t, [12, 35, 57, 81])).every(downloaded), isTrue);

    await mount(t, fixture([segment(10, 45, 5), segment(55, 100, 35)]));
    expect((await samples(t, [12, 35, 57, 81])).map(downloaded),
        [true, false, true, true]);

    await mount(t, fixture([segment(70, 100, 10)]));
    expect((await samples(t, [12, 75])).map(downloaded), [false, true]);
  });

  testWidgets('rapid retargets keep their fill and never run ahead of data',
      (t) async {
    Map<String, Object> map(int bytes) =>
        fixture([segment(10, 83, bytes), segment(86, 99, 4)]);
    await mount(t, map(10));
    expect((await samples(t, allOffsets)).any(highlighted), isTrue);
    await mount(t, map(35));
    await t.pump(const Duration(milliseconds: 70));
    final first = await samples(t, allOffsets);
    expect(first.any(highlighted), isTrue);
    expect(downloaded(first[88]), isTrue);
    expect(first.getRange(45, 85).any(downloaded), isFalse);

    await mount(t, map(53));
    expect(await samples(t, allOffsets), first);
    await t.pump(const Duration(milliseconds: 40));
    final second = await samples(t, allOffsets);
    expect(second.any(highlighted), isTrue);
    expect(second.getRange(63, 85).any(downloaded), isFalse);
    expect(second.take(83).where(downloaded).length,
        greaterThan(first.take(83).where(downloaded).length));

    await mount(t, map(62));
    expect(await samples(t, allOffsets), second);
    await t.pump(const Duration(milliseconds: 350));
    await mount(t, map(62)); // Same data must leave both clocks alone.
    await t.pump(const Duration(milliseconds: 500));
    final settled = await samples(t, allOffsets);
    expect(settled.getRange(10, 72).every(downloaded), isTrue);
    expect(downloaded(settled[72]), isFalse);
    expect(t.hasRunningAnimations, isTrue);
    await t.pump(const Duration(milliseconds: 280));
    final flowing = await samples(t, allOffsets);
    expect(flowing, isNot(settled));
    expect(flowing.map(downloaded), settled.map(downloaded));
  });

  testWidgets('BT insertions and merged coverage keep earlier pieces painted',
      (t) async {
    await mount(
        t,
        fixture(
            [segment(10, 25, 15), segment(45, 60, 15), segment(75, 88, 13)]));
    await mount(
        t,
        fixture(
            [segment(10, 60, 50), segment(67, 69, 2), segment(75, 88, 13)]));
    const stable = [15, 23, 49, 56, 76, 86];
    expect((await samples(t, stable)).every(downloaded), isTrue);
    expect((await samples(t, [30, 66, 68, 70])).any(downloaded), isFalse);

    await t.pump(const Duration(milliseconds: 115));
    final moving = await samples(t, allOffsets);
    expect(moving.any(highlighted), isTrue);
    expect(moving.getRange(60, 67).any(downloaded), isFalse);
    expect(moving.getRange(69, 75).any(downloaded), isFalse);
    expect((await samples(t, stable)).every(downloaded), isTrue);
    await t.pump(const Duration(milliseconds: 750));
    expect((await samples(t, [25, 43, 66, 68, 70])).map(downloaded),
        [true, true, false, true, false]);
  });

  testWidgets('pause and reduced motion immediately settle an active edge',
      (t) async {
    Map<String, Object> map(int bytes) => fixture([segment(10, 90, bytes)]);
    await mount(t, map(10));
    await mount(t, map(45));
    await t.pump(const Duration(milliseconds: 80));
    expect((await samples(t, allOffsets)).any(highlighted), isTrue);
    await mount(t, map(45), animates: false);
    final paused = await samples(t, allOffsets);
    expect(paused.any(highlighted), isFalse);
    expect(paused[54], fill);
    expect(paused[55], isNot(fill));
    expect(t.hasRunningAnimations, isFalse);
    await t.pump(const Duration(milliseconds: 120));
    expect(await samples(t, allOffsets), paused);

    await mount(t, map(45));
    expect(
        (await samples(t, allOffsets)).map(downloaded), paused.map(downloaded));
    expect(t.hasRunningAnimations, isTrue); // Resume with no new bytes.
    await mount(t, map(64));
    await t.pump(const Duration(milliseconds: 80));
    expect((await samples(t, allOffsets)).any(highlighted), isTrue);
    await mount(t, map(64), reduced: true);
    final reduced = await samples(t, allOffsets);
    expect(reduced.any(highlighted), isFalse);
    expect(reduced[73], fill);
    expect(reduced[74], isNot(fill));
    expect(t.hasRunningAnimations, isFalse);
    await t.pump(const Duration(milliseconds: 150));
    expect(await samples(t, allOffsets), reduced);
  });

  testWidgets('a three-point track visibly moves the crest to the right',
      (t) async {
    final map = fixture([segment(10, 97, 68)]);
    final region = List.generate(20, (i) => i + 29);
    await mount(t, map, height: 3);
    final first = await samples(t, region);
    expect(first.toSet().length, greaterThan(5));
    int green(int pixel) => pixel >> 16 & 0xff;
    final channels = first.map(green).toList()..sort();
    expect(channels.last - channels.first, greaterThan(22));
    await t.pump(const Duration(microseconds: 287500));
    final shifted = await samples(t, region.map((x) => x + 12).toList());
    for (var i = 0; i < first.length; i++) {
      expect((green(shifted[i]) - green(first[i])).abs(), lessThanOrEqualTo(1));
    }
    expect(await samples(t, region), isNot(first));
    expect((await samples(t, [79, 83, 90])).any(downloaded), isFalse);
    await t.pump(const Duration(microseconds: 862500));
    expect(await samples(t, region), first);
  });

  testWidgets('offstage and hidden windows stop requesting frames', (t) async {
    final map = fixture([segment(10, 85, 45)]);
    await mount(t, map);
    await t.pump(const Duration(milliseconds: 90));
    expect(t.hasRunningAnimations, isTrue);
    await mount(t, map, visible: false);
    final hidden = await samples(t, allOffsets);
    expect(hidden.any(highlighted), isFalse);
    expect(t.hasRunningAnimations, isFalse);
    await t.pump(const Duration(milliseconds: 200));
    expect(await samples(t, allOffsets), hidden);

    await mount(t, map);
    expect(t.hasRunningAnimations, isTrue);
    final binding = t.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    expect(t.hasRunningAnimations, isFalse);
    expect(await samples(t, allOffsets), hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(t.hasRunningAnimations, isTrue);
  });

  testWidgets('a task with no received bytes uses no wave ticker', (t) async {
    await mount(t, fixture([segment(20, 80, 0)]));
    final starting = await samples(t, allOffsets);
    expect(starting.any(downloaded), isFalse);
    expect(t.hasRunningAnimations, isFalse);
    await mount(t, fixture([segment(20, 80, 12)]));
    expect(await samples(t, allOffsets), starting);
    expect(t.hasRunningAnimations, isTrue);
    await t.pump(const Duration(milliseconds: 850));
    expect(
        (await samples(t, [19, 25, 33])).map(downloaded), [false, true, false]);
  });

  testWidgets('reduce motion displays the updated exact offsets on one frame',
      (t) async {
    await mount(t, fixture([segment(50, 100, 5)]), reduced: true);
    expect(await samples(t, [20, 53, 73]), [isNot(fill), fill, isNot(fill)]);
    await mount(t, fixture([segment(50, 100, 30)]), reduced: true);
    expect(await samples(t, [20, 53, 73]), [isNot(fill), fill, fill]);
  });
}
