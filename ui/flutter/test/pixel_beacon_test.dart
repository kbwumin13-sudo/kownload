import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/macos/pixel_beacon.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('all seven glyphs retain 81 borderless points $brightness',
        (t) async {
      Future<void> show(BeaconMode mode, bool reduced) =>
          t.pumpWidget(MaterialApp(
              theme: ThemeData(brightness: brightness),
              home: MediaQuery(
                  data: MediaQueryData(disableAnimations: reduced),
                  child: Center(child: PixelBeacon(mode: mode)))));
      for (final mode in BeaconMode.values) {
        await show(mode, true);
        final view = find.descendant(
            of: find.byType(PixelBeacon), matching: find.byType(CustomPaint));
        expect(t.getSize(view), const Size.square(26));
        final canvas = TestRecordingCanvas();
        t
            .widget<CustomPaint>(view)
            .painter!
            .paint(canvas, const Size.square(26));
        final dots = canvas.invocations
            .map((i) => i.invocation)
            .where((i) => i.memberName == #drawCircle);
        expect(dots.length, 81);
        expect(dots.first.positionalArguments.first, const Offset(2, 2));
        expect(dots.last.positionalArguments.first, const Offset(24, 24));
        expect(dots.where((d) => d.positionalArguments[1] > .88).length,
            [20, 20, 25, 31, 40, 30, 15][mode.index]);
        expect(t.hasRunningAnimations, isFalse);
      }
      await show(BeaconMode.live, false);
      await t.pump(const Duration(milliseconds: 50));
      expect(t.hasRunningAnimations, isTrue);
      await show(BeaconMode.done, true);
      expect(t.hasRunningAnimations, isFalse);
    });
  }
}
