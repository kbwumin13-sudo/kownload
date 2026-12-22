import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Progress;
import 'package:gopeed/api/model/meta.dart';
import 'package:gopeed/api/model/options.dart';
import 'package:gopeed/api/model/request.dart';
import 'package:gopeed/api/model/resource.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/app/modules/task/controllers/task_controller.dart';
import 'package:gopeed/app/modules/task/views/task_view.dart';
import 'package:gopeed/app/modules/task/views/mac_task_progress.dart';
import 'package:gopeed/app/modules/app/controllers/app_controller.dart';
import 'package:gopeed/macos/mac_appearance.dart';
import 'package:gopeed/macos/mac_widgets.dart';

Task makeTask(String id, String name, String url, Status status) => Task(
      id: id,
      name: name,
      meta: Meta(
        req: Request(url: url),
        opts: Options(),
      )..res = Resource(files: const []),
      status: status,
      uploading: false,
      progress: Progress(
        used: 0,
        speed: 0,
        downloaded: 0,
        uploadSpeed: 0,
        uploaded: 0,
      ),
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

void main() {
  final panel = find.byKey(const ValueKey('mac-task-details-panel'));
  final archiveRow = find.byKey(const ValueKey('run'));
  final tasks = [
    makeTask('run', 'Archive.ZIP', 'https://example.com/one', Status.running),
    makeTask('pause', 'Video', 'https://example.com/TWO', Status.pause),
    makeTask('ready', 'Queued', 'https://example.com/four', Status.ready),
    makeTask('wait', 'Waiting', 'https://example.com/five', Status.wait),
    makeTask('error', 'Failed', 'https://example.com/six', Status.error),
    makeTask('done', 'Report', 'https://example.com/three', Status.done),
  ];

  test('macOS segments keep active, completed and all tasks distinct', () {
    expect(filterMacTasks(tasks, 0, '').map((task) => task.id), [
      'run',
      'pause',
      'ready',
      'wait',
      'error',
    ]);
    expect(filterMacTasks(tasks, 1, '').map((task) => task.id), ['done']);
    expect(filterMacTasks(tasks, 2, '').map((task) => task.id), [
      'run',
      'pause',
      'ready',
      'wait',
      'error',
      'done',
    ]);
  });

  test('macOS local search matches name and URL without case sensitivity', () {
    expect(filterMacTasks(tasks, 2, ' archive ').map((task) => task.id), [
      'run',
    ]);
    expect(filterMacTasks(tasks, 0, 'two').map((task) => task.id), ['pause']);
    expect(filterMacTasks(tasks, 1, 'archive'), isEmpty);
  });

  testWidgets('native toolbar search filters the current task segment',
      (tester) async {
    if (!Platform.isMacOS) return;
    final appearance = MacAppearance.state.value;
    addTearDown(() {
      MacAppearance.state.value = appearance;
      MacAppearance.toolbarSearchQuery.value = '';
      Get.reset();
    });
    MacAppearance.state.value = const MacAppearanceState(nativeToolbar: true);
    Get.put<AppController>(_FakeAppController());
    Get.put<TaskController>(TaskController());
    Get.put<MacTaskListController>(_FakeMacTaskListController(tasks));
    await tester
        .pumpWidget(const GetMaterialApp(home: Scaffold(body: TaskView())));
    await tester.pump();
    expect(find.byType(CupertinoTextField), findsNothing);
    expect(archiveRow, findsOneWidget);
    MacAppearance.toolbarSearchQuery.value = 'missing';
    await tester.pump();
    expect(find.text('Archive.ZIP'), findsNothing);
    expect(find.text('没有匹配的任务'), findsOneWidget);
    MacAppearance.toolbarSearchQuery.value = 'two';
    await tester.pump();
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Archive.ZIP'), findsNothing);
  });

  test('macOS selection keeps an anchor across ranges and keyboard moves', () {
    final list = _FakeMacTaskListController(tasks);
    final ids = tasks.map((task) => task.id).toList();
    list.selectRow(ids, 'pause');
    list.selectRow(ids, 'wait', shift: true);
    expect(list.selectedTaskIds, ['pause', 'ready', 'wait']);
    list.selectRow(ids, 'run', toggle: true);
    expect(list.selectedTaskIds, ['pause', 'ready', 'wait', 'run']);
    list.selectRow(ids, 'ready', shift: true);
    expect(list.selectedTaskIds, ['run', 'pause', 'ready']);
    expect(list.moveSelection(ids, direction: 1, shift: true), 'wait');
    expect(list.selectedTaskIds, ['run', 'pause', 'ready', 'wait']);
    expect(list.moveSelection(ids, direction: 2), 'done');
    expect(list.selectedTaskIds, ['done']);
    list.selectVisible(ids.sublist(0, 3));
    expect(list.selectedTaskIds, ['run', 'pause', 'ready']);
    list.reconcileSelection(['pause', 'ready']);
    expect(list.selectedTaskIds, ['pause', 'ready']);
    expect(list.selectionAnchor, isNull);
  });

  testWidgets(
    'macOS task page filters, focuses search, selects visible rows and toggles inspector',
    (tester) async {
      if (!Platform.isMacOS) return;
      final list = _FakeMacTaskListController(tasks);
      Get.put<AppController>(_FakeAppController());
      Get.put<TaskController>(TaskController());
      Get.put<MacTaskListController>(list);
      addTearDown(Get.reset);
      final inspectorStates = <Map<dynamic, dynamic>>[];
      const channel = MethodChannel('gopeed/macos_appearance');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          if (call.method == 'inspector') {
            inspectorStates.add(call.arguments as Map<dynamic, dynamic>);
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        const GetMaterialApp(home: Scaffold(body: TaskView())),
      );
      await tester.pump();

      expect(archiveRow, findsOneWidget);
      expect(find.text('Report'), findsNothing);
      list.error.value = 'offline';
      await tester.pump();
      expect(archiveRow, findsOneWidget);
      expect(find.text('刷新失败，正在重试'), findsOneWidget);
      list.error.value = null;
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(
        tester
            .widget<CupertinoTextField>(find.byType(CupertinoTextField))
            .focusNode!
            .hasFocus,
        isTrue,
      );

      await tester.enterText(find.byType(CupertinoTextField), 'archive');
      await tester.pump();
      expect(archiveRow, findsOneWidget);
      expect(find.text('Video'), findsNothing);
      await tester.tap(archiveRow);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(inspectorStates.last, {'visible': true, 'enabled': true});
      expect(find.text('https://example.com/one'), findsNothing);
      await tester.tap(find.text('信息'));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/one'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(inspectorStates.last, {'visible': false, 'enabled': true});
      MacAppearance.inspectorRequests.value++;
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(list.selectedTaskIds, ['run']);

      await tester.tap(find.widgetWithText(TextButton, '已完成'));
      await tester.pump();
      expect(find.text('Report'), findsNothing);
      expect(Get.find<TaskController>().selectTask.value, isNull);
      expect(list.selectedTaskIds, isEmpty);
      expect(find.text('https://example.com/one'), findsNothing);
      await tester.enterText(find.byType(CupertinoTextField), '');
      await tester.pump();
      expect(find.text('Report'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '全部'));
      await tester.pump();
      await tester.tap(find.text('Video'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.byKey(const ValueKey('wait')));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(list.selectedTaskIds, ['pause', 'ready', 'wait']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.tap(archiveRow);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump(const Duration(milliseconds: 350));
      expect(list.selectedTaskIds, ['pause', 'ready', 'wait', 'run']);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(list.selectedTaskIds, ['pause']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(list.selectedTaskIds, ['pause', 'ready']);
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      expect(list.selectedTaskIds, ['run']);
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      expect(list.selectedTaskIds, ['done']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(list.selectedTaskIds, tasks.map((task) => task.id).toList());

      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      MacAppearance.inspectorRequests.value++;
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      await tester.tap(find.text('信息'));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/three'), findsOneWidget);

      list.selectedTaskIds([]);
      await tester.tap(find.byTooltip('搜索下载 (⌘F)'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CupertinoTextField));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(list.selectedTaskIds, isEmpty);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('macOS details stay above the list in $brightness',
        (tester) async {
      if (!Platform.isMacOS) return;
      final appearance = MacAppearance.state.value;
      MacAppearance.state.value = const MacAppearanceState(nativeToolbar: true);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.setSurfaceSize(null);
        MacAppearance.state.value = appearance;
        Get.reset();
      });
      // Live transfer bars keep ticking while these layout transitions finish.
      Future<void> finishDetailsTransition() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
      }

      final first = makeTask(
          'partial', 'Archive.zip', 'https://fixture.invalid/a', Status.running)
        ..protocol = Protocol.http;
      first.meta.res!.size = 4096;
      first.progress.downloaded = 1024;
      first.progress.speed = 512;
      final second = makeTask(
          'waiting', 'Download.iso', 'https://fixture.invalid/b', Status.pause)
        ..protocol = Protocol.http;
      second.meta.res!.size = 8192;
      second.progress.downloaded = 4096;
      Get.put<AppController>(_FakeAppController());
      Get.put<TaskController>(TaskController());
      final list = Get.put<MacTaskListController>(
          _FakeMacTaskListController([first, second]));
      await tester.binding.setSurfaceSize(const Size(500, 700));
      await tester.pumpWidget(GetMaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: brightness == Brightness.dark),
          child: child!,
        ),
        home: const Scaffold(body: TaskView()),
      ));
      await finishDetailsTransition();

      final firstRow = find.byKey(const ValueKey('partial'));
      final secondRow = find.byKey(const ValueKey('waiting'));
      final close = find.byTooltip('收起任务详情');
      Finder inPanel(String text) =>
          find.descendant(of: panel, matching: find.text(text));

      expect(inPanel('25%'), findsOneWidget);
      expect(inPanel('512 B/s'), findsOneWidget);
      expect(tester.getBottomLeft(panel).dy,
          lessThanOrEqualTo(tester.getTopLeft(firstRow).dy));
      expect(tester.getSize(panel).height, lessThanOrEqualTo(312));
      expect(list.selectedTaskIds, isEmpty);
      await tester.tap(close);
      await finishDetailsTransition();
      list.tasks.refresh();
      await finishDetailsTransition();
      expect(panel, findsNothing);

      await tester.binding.setSurfaceSize(const Size(900, 700));
      await finishDetailsTransition();
      final closedTop = tester.getTopLeft(firstRow).dy;
      final rowWidth = tester.getSize(firstRow).width;
      final pause =
          find.descendant(of: firstRow, matching: find.byTooltip('pause'.tr));
      final actionX = tester.getCenter(pause).dx;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(firstRow));
      await finishDetailsTransition();
      expect(tester.getCenter(pause).dx, actionX);
      await mouse.removePointer();
      await tester.tap(firstRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      final midTop = tester.getTopLeft(firstRow).dy;
      await finishDetailsTransition();
      final openTop = tester.getTopLeft(firstRow).dy;
      expect(openTop, greaterThan(closedTop));
      expect(tester.getSize(firstRow).width, rowWidth);
      expect(tester.getCenter(pause).dx, actionX);
      if (brightness == Brightness.light) {
        expect(midTop, inExclusiveRange(closedTop, openTop));
      } else {
        expect(midTop, openTop);
      }
      expect(find.byType(Dialog), findsNothing);

      final palette = MacColors(brightness == Brightness.dark);
      final name =
          find.descendant(of: firstRow, matching: find.text('Archive.zip'));
      expect(tester.widget<Text>(name).style?.color, palette.text);
      final selectedFill = find.descendant(
          of: firstRow,
          matching: find.byWidgetPredicate((widget) =>
              widget is AnimatedContainer &&
              (widget.decoration as BoxDecoration?)?.color ==
                  palette.selection));
      expect(selectedFill, findsOneWidget);
      expect(
        find.descendant(
            of: firstRow, matching: find.byType(MacTaskProgressBar)),
        findsOneWidget,
      );

      await tester.tap(find.text('信息'));
      await finishDetailsTransition();
      expect(inPanel(first.meta.req.url), findsOneWidget);
      await tester.tap(secondRow);
      await finishDetailsTransition();
      expect(inPanel('25%'), findsNothing);
      expect(inPanel('50%'), findsOneWidget);
      expect(inPanel(first.meta.req.url), findsNothing);
      expect(inPanel(second.meta.req.url), findsNothing);
      await tester.tap(find.text('信息'));
      await finishDetailsTransition();
      expect(inPanel(second.meta.req.url), findsOneWidget);
      await tester.tap(close);
      await finishDetailsTransition();
      expect(panel, findsNothing);
      expect(tester.getTopLeft(firstRow).dy, closedTop);
      expect(tester.takeException(), isNull);
    });
  }
}

class _FakeAppController extends AppController {
  @override
  void onReady() {}

  @override
  void onClose() {}
}

class _FakeMacTaskListController extends MacTaskListController {
  final List<Task> initialTasks;
  _FakeMacTaskListController(this.initialTasks);

  @override
  // The fake deliberately replaces the real controller's network timer.
  // ignore: must_call_super
  void onInit() {
    tasks.assignAll(initialTasks);
    isLoading.value = false;
  }

  @override
  void onClose() {}
}
