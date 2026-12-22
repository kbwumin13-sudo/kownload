import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/macos/mac_appearance.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/app/modules/task/views/mac_task_segment_bar.dart';

void main() {
  testWidgets('release at 949ms cancels and a fresh hold commits once',
      (t) async {
    int calls = 0;
    await t.pumpWidget(
        MaterialApp(home: Center(child: MacHoldDelete(onConfirm: () async {
      calls++;
    }))));
    final center = t.getCenter(find.byType(MacHoldDelete));
    final press = await t.startGesture(center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 949));
    await press.up();
    await t.pumpAndSettle();
    expect(calls, 0);
    final again = await t.startGesture(center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 950));
    await again.up();
    await t.pumpAndSettle();
    expect(calls, 1);
  });
  test(
      '64 slots conserve exact progress and use demo distribution only without positions',
      () {
    for (final n in [0, 1, 7, 17, 41, 63, 64]) {
      final slots = btSlotCoverage(projectedProgress(n / 64, bt: true));
      expect(slots.length, 64);
      for (int i = 0; i < 64; i++) {
        expect(slots[(i * 23 + 7) % 64], i < n ? 1 : 0);
      }
    }
    expect(
        btSlotCoverage(projectedProgress(.321, bt: true))
                .reduce((a, b) => a + b) /
            64,
        closeTo(.321, 1e-7));
  });
  for (final brightness in Brightness.values) {
    testWidgets(
        'coast, one completion sweep, reduced motion and solid glass $brightness',
        (t) async {
      addTearDown(() => MacAppearance.state.value = const MacAppearanceState());
      Future<void> show(Status status) => t.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Center(
              child: MacTaskSegmentBar(
                  fill: Colors.blue,
                  segmentMap: projectedProgress(status == Status.done ? 1 : .5,
                      bt: false),
                  status: status,
                  animates: status == Status.running))));
      await show(Status.running);
      await t.pump(const Duration(milliseconds: 300));
      await show(Status.pause);
      expect(t.hasRunningAnimations, isTrue);
      await t.pump(const Duration(milliseconds: 1200));
      expect(t.hasRunningAnimations, isFalse);
      await show(Status.done);
      expect(t.hasRunningAnimations, isTrue);
      await t.pump(const Duration(milliseconds: 1200));
      expect(t.hasRunningAnimations, isFalse);
      MacAppearance.state.value = const MacAppearanceState(
          reduceMotion: true, reduceTransparency: true);
      await show(Status.running);
      expect(t.hasRunningAnimations, isFalse);
      expect(MacColors(brightness == Brightness.dark).panelTint.a, 1);
    });
  }
}
