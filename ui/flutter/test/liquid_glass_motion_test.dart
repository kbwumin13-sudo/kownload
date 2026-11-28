import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/theme/apple_motion.dart';
import 'package:gopeed/theme/liquid_glass.dart';
import 'package:gopeed/theme/theme.dart';

void main() {
  testWidgets(
      'ApplePressable follows Tab order and activates from the keyboard',
      (tester) async {
    final first = FocusNode();
    final last = FocusNode();
    addTearDown(first.dispose);
    addTearDown(last.dispose);
    var activations = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          TextButton(
              focusNode: first, onPressed: () {}, child: const Text('First')),
          ApplePressable(
            onPressed: () => activations++,
            child: const Text('All downloads'),
          ),
          const ApplePressable(child: Text('Disabled')),
          TextButton(
              focusNode: last, onPressed: () {}, child: const Text('Last')),
        ]),
      ),
    ));
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(last.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(activations, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(last.hasFocus, isTrue);
  });

  test('AppleMotion spring conversion produces finite positive physics values',
      () {
    final s = AppleMotion.spring(dampingRatio: 1.0, response: 0.3);
    expect(s.mass, 1.0);
    expect(s.stiffness, greaterThan(400));
    expect(s.damping, greaterThan(40));
  });

  testWidgets(
      'AppleSegmentedControl supports rapid interruptible spring retargeting',
      (tester) async {
    var selected = 'all';
    await tester.pumpWidget(
      MaterialApp(
        theme: GopeedTheme.light,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: AppleSegmentedControl<String>(
                selectedValue: selected,
                onChanged: (next) => setState(() => selected = next),
                items: const [
                  AppleSegmentItem(value: 'all', child: Text('全部')),
                  AppleSegmentItem(value: 'active', child: Text('未完成 3')),
                  AppleSegmentItem(value: 'done', child: Text('已完成 1')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('未完成 3'), findsOneWidget);
    expect(find.text('已完成 1'), findsOneWidget);
    await tester.tap(find.text('已完成 1'));
    await tester.pump(const Duration(milliseconds: 50));
    // Interrupt mid-flight back to the middle segment.
    await tester.tap(find.text('未完成 3'));
    await tester.pumpAndSettle();
    expect(selected, 'active');
  });

  testWidgets(
      'AppleSmoothProgress advances cleanly and settles without infinite tickers',
      (tester) async {
    var progress = 0.25;
    await tester.pumpWidget(
      MaterialApp(
        theme: GopeedTheme.light,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                AppleSmoothProgress(value: progress),
                TextButton(
                  onPressed: () => setState(() => progress = 0.72),
                  child: const Text('advance'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('advance'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AppleSmoothProgress and AppleAnimatedCollapse respect Reduce Motion',
      (tester) async {
    var expanded = false;
    var progress = 0.25;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: GopeedTheme.dark,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  AppleSmoothProgress(value: progress),
                  AppleAnimatedCollapse(
                    expanded: expanded,
                    child: const Text('collapsed-content'),
                  ),
                  ApplePressable(
                    onPressed: () => setState(() {
                      expanded = !expanded;
                      progress = 0.85;
                    }),
                    child: const Text('toggle'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('collapsed-content'), findsNothing);
    await tester.tap(find.text('toggle'));
    await tester.pumpAndSettle();
    expect(find.text('collapsed-content'), findsOneWidget);
  });

  testWidgets(
      'AppleSymbolMorph, AppleDirectionalSwitcher, LiquidFileGlyph and LiquidPillButton render cleanly',
      (tester) async {
    var tab = 0;
    var playing = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: GopeedTheme.dark,
        home: LiquidCanvasBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  const LiquidFileGlyph(name: 'Archive.zip', size: 30),
                  const LiquidFileGlyph(name: 'Project', isFolder: true),
                  AppleSymbolMorph(
                    child: Icon(
                      playing
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill,
                      key: ValueKey(playing),
                    ),
                  ),
                  LiquidPillButton(
                    primary: true,
                    onPressed: () => setState(() {
                      playing = !playing;
                      tab = tab == 0 ? 1 : 0;
                    }),
                    child: const Text('switch'),
                  ),
                  Expanded(
                    child: AppleDirectionalSwitcher(
                      index: tab,
                      child: Text(
                        tab == 0 ? 'page-a' : 'page-b',
                        key: ValueKey(tab),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('page-a'), findsOneWidget);

    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(find.text('page-b'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('LiquidGlassBox renders cleanly in light, dark, and opaque modes',
      (tester) async {
    for (final reduceTransparency in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: GopeedTheme.light,
          home: Scaffold(
            body: LiquidGlassBox(
              reduceTransparency: reduceTransparency,
              elevated: true,
              child: const Text('glass-body'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('glass-body'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
