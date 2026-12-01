import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/api/model/create_task.dart';
import 'package:gopeed/api/model/options.dart';
import 'package:gopeed/api/model/request.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/api/netdisk.dart';
import 'package:gopeed/app/modules/task/controllers/task_controller.dart';
import 'package:gopeed/app/modules/task/controllers/task_recovery_feedback.dart';
import 'package:gopeed/app/modules/app/controllers/app_controller.dart';
import 'package:gopeed/app/modules/create/bindings/create_binding.dart';
import 'package:gopeed/app/modules/create/views/create_view.dart';
import 'package:gopeed/app/modules/create/views/netdisk_view.dart';
import 'package:gopeed/app/routes/app_pages.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/database/task_batch_journal_store.dart';
import 'package:gopeed/macos/mac_theme.dart';
import 'package:gopeed/i18n/message.dart' as i18n;

import 'netdisk_test_support.dart';
import 'support/scoped_task_batch_fixture.dart';

class _App extends AppController {
  @override
  void onReady() {}
  @override
  void onClose() {}
}

class _RecoveryList extends MacTaskListController {
  @override
  Future<void> getTasksState() async {}
}

class _HistoryBox extends Fake implements Box {
  final stored = <dynamic, dynamic>{};
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      key == 'macDownloadOnboarding.v1' ? true : stored[key] ?? defaultValue;
  @override
  Future<void> put(dynamic key, dynamic value) async {
    stored[key] = value;
  }
}

Future<_HistoryBox> _mountCreate(
    WidgetTester tester, MockNetdiskTransport transport,
    {CreateTask? request,
    Task? pendingTask,
    MockBrowserTool? browser,
    _RecoveryList? recoveryList,
    String presentation = 'panel'}) async {
  MacPanel.incoming.value = null;
  MacPanel.presentation.value = presentation;
  MacPanel.cancelAutoHide();
  addTearDown(MacPanel.cancelAutoHide);
  await tester.binding.setSurfaceSize(const Size(800, 600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    MacPanel.cancelAutoHide();
    Get.reset();
    // Get.reset in the pinned 4.6.6 release leaves these delegates cached.
    Get.routerDelegate = null;
    Get.routeInformationParser = null;
  });
  final history = _HistoryBox();
  Database.instance.box = history;
  final app = _App();
  app.downloaderConfig.value.downloadDir = '/downloads';
  app.downloaderConfig.value.extra.defaultDirectDownload = true;
  if (pendingTask != null) {
    transport.task = pendingTask;
    app.pendingUpdateTask.value =
        PendingUpdateTask(id: pendingTask.id, name: pendingTask.name);
  }
  Get.put<AppController>(app);
  if (recoveryList != null) {
    api.init('tcp', '127.0.0.1:1', '');
    Get.put<MacTaskListController>(recoveryList);
  }
  await tester.pumpWidget(GetMaterialApp.router(
      translations: i18n.messages,
      locale: const Locale('zh', 'CN'),
      fallbackLocale: const Locale('en', 'US'),
      theme: macTheme(Brightness.light),
      getPages: [
        GetPage(name: '/', page: () => const Scaffold(body: Text('首页'))),
        GetPage(
            name: Routes.CREATE,
            page: () => CreateView(
                netdiskApi: transport.api,
                netdiskBrowserTool: browser ?? MockBrowserTool()),
            binding: CreateBinding(),
            transition: Transition.noTransition),
        GetPage(
            name: Routes.TASK, page: () => const Scaffold(body: Text('任务列表'))),
      ]));
  await tester.pumpAndSettle();
  Get.rootDelegate.toNamed(Routes.CREATE, arguments: request);
  await tester.pumpAndSettle();
  return history;
}

Future<void> _settleNetwork(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ScopedBatchFixture();
  setUpAll(() async {
    HttpOverrides.global = null;
    await fixture.start();
  });
  tearDownAll(fixture.close);
  setUp(() {
    fixture.reset();
    fixture.matchMemberCount = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
  });
  tearDown(() {
    MacPanel.cancelAutoHide();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, null);
  });
  testWidgets(
      'restart recovery resumes the original ID without preparing, creating, listing or patching',
      (tester) async {
    final transport = MockNetdiskTransport();
    final original = mockExistingTask(sessionId: '');
    final snapshot = original.toJson();
    transport.handler = (path, method, data) async =>
        path.contains('/browser/requests/') && method == 'GET'
            ? transport.envelope({
                'id': 'request',
                'source': {...mockSource.toJson(), 'shareId': 'share'},
                'state': 'ready',
                'sessionId': 'new-session'
              })
            : null;
    final browser = MockBrowserTool();
    final history = await _mountCreate(tester, transport,
        pendingTask: original,
        browser: browser,
        // A new webpage selection must not supersede the saved task.
        request: CreateTask(
            req: Request(url: mockSource.url, protocol: 'netdisk', extra: {
          'source': {...mockSource.toJson(), 'shareId': 'share'},
          'files': [
            const {'id': 'different', 'name': '其他文件.txt'}
          ],
          'sessionId': 'capture',
        })));
    expect(find.text('夸克网盘 · 恢复下载'), findsOneWidget);
    expect(find.text(mockFile.name), findsOneWidget);
    expect(find.text('其他文件.txt'), findsNothing);
    expect(find.text('/original-downloads'), findsOneWidget);
    expect(find.text('确认下载'), findsNothing);
    expect(transport.at('/tasks/original-task/continue'), isEmpty);
    await tester.tap(find.text('重新同步登录'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(transport.at('/browser/request').single.$3,
        {'source': mockSource.toJson(), 'allowAutoTransfer': false});
    expect(browser.launches.single, contains(mockSource.url));
    expect(transport.at('/tasks/original-task/continue'), isEmpty);
    await tester.tap(find.text('继续原任务'));
    await tester.pumpAndSettle();
    final resumed = transport.at('/tasks/original-task/continue').single;
    expect(resumed.$2, 'PUT');
    expect(resumed.$3, isNull);
    expect(transport.at('/prepare'), isEmpty);
    expect(transport.at('/tasks/batch'), isEmpty);
    expect(transport.at('/tasks'), isEmpty);
    expect(transport.at('/list'), isEmpty);
    expect(transport.calls.where((c) => c.$2 == 'PATCH'), isEmpty);
    expect(original.toJson(), snapshot);
    expect(Get.find<AppController>().pendingUpdateTask.value, isNull);
    expect(history.stored, isEmpty);
    expect(find.byKey(const ValueKey('panel-download-input')), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelled recovery retains pending task and confirm reopens it',
      (tester) async {
    final transport = MockNetdiskTransport();
    final original = mockExistingTask();
    await _mountCreate(tester, transport, pendingTask: original);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(Get.find<AppController>().pendingUpdateTask.value?.id, original.id);
    // Recovery works without any pasted link or ordinary form validation.
    await tester.tap(find.byTooltip('开始下载'));
    await tester.pump(const Duration(milliseconds: 300));
    // The underlying confirm button stays animated while its dialog is open.
    await tester.pump();
    expect(find.text('夸克网盘 · 恢复下载'), findsOneWidget);
    expect(transport.at('/prepare'), isEmpty);
    expect(transport.at('/tasks/batch'), isEmpty);
    expect(transport.at('/tasks/original-task/continue'), isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(Get.find<AppController>().pendingUpdateTask.value?.id, original.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed continue keeps recovery and pending state until success',
      (tester) async {
    final transport = MockNetdiskTransport();
    final original = mockExistingTask();
    var failResume = true;
    transport.handler = (path, method, data) async {
      if (path.contains('/browser/requests/') && method == 'GET') {
        return transport.envelope({
          'id': 'request',
          'source': mockSource.toJson(),
          'state': 'ready',
          'sessionId': 'new-session'
        });
      }
      if (path.endsWith('/continue') && failResume) {
        return transport
            .envelope({'reasonCode': 'login_required'}, code: 1, msg: '请登录原账号');
      }
      return null;
    };
    await _mountCreate(tester, transport, pendingTask: original);
    await tester.tap(find.text('重新同步登录'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续原任务'));
    await tester.pumpAndSettle();
    expect(find.textContaining('恢复请求被拒绝'), findsOneWidget);
    expect(Get.find<AppController>().pendingUpdateTask.value?.id, original.id);
    expect(find.byType(NetdiskView), findsOneWidget);
    failResume = false;
    await tester.tap(find.text('重新同步登录'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续原任务'));
    await tester.pumpAndSettle();
    expect(transport.at('/tasks/original-task/continue'), hasLength(2));
    expect(Get.find<AppController>().pendingUpdateTask.value, isNull);
    expect(transport.at('/prepare'), isEmpty);
    expect(transport.at('/tasks/batch'), isEmpty);
    expect(transport.at('/list'), isEmpty);
    expect(find.byKey(const ValueKey('panel-download-input')), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unknown netdisk Continue stays blocked after closing recovery',
      (tester) async {
    final transport = MockNetdiskTransport();
    final original = mockExistingTask();
    final list = _RecoveryList();
    transport.handler = (path, method, data) async {
      if (path.contains('/browser/requests/') && method == 'GET') {
        return transport.envelope({
          'id': 'request',
          'source': mockSource.toJson(),
          'state': 'ready',
          'sessionId': 'new-session'
        });
      }
      if (path.endsWith('/continue')) {
        throw const NetdiskException('unknown fixture', 'receive_timeout');
      }
      return null;
    };
    await _mountCreate(tester, transport,
        pendingTask: original, recoveryList: list);
    try {
      await tester.tap(find.text('重新同步登录'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续原任务'));
      await tester.pumpAndSettle();
      expect(find.text('恢复结果尚未确认，请查看原任务状态'), findsOneWidget);
      expect(list.recovery.stage(original), RecoveryStage.unknown);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pumpAndSettle();
      expect(find.byType(NetdiskView), findsNothing);
      expect(transport.at('/tasks/original-task/continue'), hasLength(1));
      expect(transport.at('/tasks/batch'), isEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      Get.delete<MacTaskListController>(force: true);
    }
  });

  testWidgets(
      'mixed links intercept the multiline/direct shortcut before ordinary history or HTML download',
      (tester) async {
    final transport = MockNetdiskTransport();
    final history = await _mountCreate(tester, transport);
    const prose =
        'https://example.com/file.zip\n分享：https://pan.quark.cn/s/share 提取码：a123\n'
        'https://www.alipan.com/s/second 密码：b234';
    final url = find
        .descendant(
            of: find.byType(CreateView), matching: find.byType(TextFormField))
        .first;
    await tester.enterText(url, prose);
    await tester.pump();
    await tester.tap(find.byTooltip('开始下载'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.byType(NetdiskView), findsOneWidget);
    expect(find.text('夸克网盘 · 确认下载'), findsOneWidget);
    expect(transport.at('/prepare'), isEmpty);
    expect(history.stored, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(url).controller!.text, prose);
    expect(history.stored, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'native protocol opens the same confirmation and uses capture.files',
      (tester) async {
    final transport = MockNetdiskTransport();
    final history = await _mountCreate(tester, transport,
        request: CreateTask(
            req: Request(url: mockSource.url, protocol: 'netdisk', extra: {
              'provider': 'quark',
              'source': mockSource.toJson(),
              'sessionId': 'native',
              'files': [mockFile.toJson()],
            }),
            opts: Options(path: '/native-downloads')));
    expect(find.byType(NetdiskView), findsOneWidget);
    expect(find.text('报告.pdf'), findsOneWidget);
    expect(transport.at('/list'), isEmpty);
    expect(transport.at('/prepare'), isEmpty);
    expect(history.stored, isEmpty);
    await tester.tap(find.text('确认下载'));
    await _settleNetwork(
        tester, () => find.byType(NetdiskView).evaluate().isEmpty);
    expect(transport.at('/prepare').single.$3['sessionId'], 'native');
    expect(transport.at('/prepare').single.$3['opts']['path'],
        '/native-downloads');
    expect(fixture.posts, 1);
    expect(transport.at('/tasks/batch'), isEmpty);
    await tester.pump(const Duration(seconds: 1));
    MacPanel.cancelAutoHide();
    await tester.pumpAndSettle();
    expect(history.stored.keys, [TaskBatchJournalStore.storageKey]);
    expect(find.byKey(const ValueKey('panel-download-input')), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final (presentation, mode, url, shareId, passcode) in [
    (
      'panel',
      'success',
      'https://pan.baidu.com/s/1baiduFixture',
      '1baiduFixture',
      'b123'
    ),
    (
      'main',
      'lostAck',
      'https://pan.quark.cn/s/quarkFixture',
      'quarkFixture',
      'q123'
    ),
  ]) {
    testWidgets(
        '$presentation pasted share renders selection and confirms with one Enter ($mode)',
        (tester) async {
      fixture.mode = mode;
      final transport = MockNetdiskTransport();
      transport.handler = (path, method, data) async {
        if (!path.endsWith('/list')) return null;
        expect(data['source']['shareId'], shareId);
        expect(data['source']['password'], passcode);
        return transport.envelope({
          'source': data['source'],
          'sessionId': 'remembered-session',
          'accountConnectionId': 'remembered-account',
          'accountRemembered': true,
          'files': [mockFile.toJson()],
        });
      };
      final history =
          await _mountCreate(tester, transport, presentation: presentation);
      final input = find
          .descendant(
              of: find.byType(CreateView), matching: find.byType(TextFormField))
          .first;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData')
          return {'text': '分享链接 $url 提取码 $passcode'};
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      if (presentation == 'panel') {
        await tester.tap(find.byTooltip('粘贴'));
      } else {
        await tester.tap(input);
        final editor = tester.state<EditableTextState>(
            find.descendant(of: input, matching: find.byType(EditableText)));
        await editor.pasteText(SelectionChangedCause.keyboard);
      }
      await tester.pumpAndSettle();
      expect(find.byType(NetdiskView), findsOneWidget);
      expect(
          find.byKey(const ValueKey('netdisk-share-source')), findsOneWidget);
      expect(find.text(mockFile.name), findsOneWidget);
      expect(find.textContaining('已选 1 项'), findsOneWidget);
      expect(transport.at('/prepare'), isEmpty);
      expect(fixture.posts, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settleNetwork(
          tester, () => find.byType(NetdiskView).evaluate().isEmpty);
      final prepare = transport.at('/prepare').single.$3;
      final id = prepare['operationId'];
      final post = fixture.requests.singleWhere((r) => r['method'] == 'POST');
      expect(post['body']['operationId'], id);
      expect(post['body']['reqs'], transport.preparedResponses.single['reqs']);
      expect(post['body']['reqs'].single['req']['extra']['file']['id'],
          mockFile.id);
      expect(prepare['allowTemporaryTransfer'], isFalse);
      expect(fixture.scopedGets, mode == 'lostAck' ? 2 : 1);
      final scopedPaths = fixture.requests.where((r) =>
          r['method'] == 'GET' && r['uri'].toString().contains('/operations/'));
      expect(scopedPaths.every((r) => r['uri'].toString().endsWith('/$id')),
          isTrue);
      expect(history.stored.keys, [TaskBatchJournalStore.storageKey]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'partial create reopens the same scoped operation and only reads it back',
      (tester) async {
    fixture.mode = 'partial';
    final transport = MockNetdiskTransport();
    transport.handler = (path, method, data) async => path.endsWith('/list')
        ? transport.envelope({
            'source': data['source'],
            'sessionId': 'remembered',
            'files': [mockFile.toJson(), mockFolder.toJson()],
          })
        : null;
    await _mountCreate(tester, transport);
    final field = find.byKey(const ValueKey('panel-download-input'));
    const share = 'https://pan.quark.cn/s/partialFixture';
    await tester.enterText(field, share);
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选 / 取消全选'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('netdisk-download-allow-transfer')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    final query = find.byKey(const ValueKey('netdisk-query-original'));
    await _settleNetwork(
        tester, () => find.textContaining('已创建 1 个任务').evaluate().isNotEmpty);
    final prepare = transport.at('/prepare').single.$3;
    final id = prepare['operationId'] as String;
    expect(prepare['allowTemporaryTransfer'], isTrue);
    expect(fixture.posts, 1);
    expect(fixture.scopedGets, 2);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(field).controller!.text, share);
    await tester.tap(find.byTooltip('开始下载'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(query, findsOneWidget);
    fixture.receipts[id] = fixture.receipt(id);
    await tester.tap(find.descendant(of: query, matching: find.byType(Text)));
    await _settleNetwork(
        tester, () => find.byType(NetdiskView).evaluate().isEmpty);
    expect(fixture.posts, 1);
    expect(fixture.scopedGets, 3);
    expect(
        fixture.requests.last['uri'].toString(), endsWith('/operations/$id'));
    expect(transport.at('/prepare'), hasLength(1));
  });

  testWidgets('a dataset switch during prepare prevents batch creation',
      (tester) async {
    final transport = MockNetdiskTransport();
    transport.handler = (path, method, data) async {
      if (path.endsWith('/prepare')) fixture.dataset = 'c' * 32;
      if (!path.endsWith('/list')) return null;
      return transport.envelope({
        'source': data['source'],
        'sessionId': 'remembered',
        'files': [mockFile.toJson()],
      });
    };
    final history = await _mountCreate(tester, transport);
    await tester.enterText(find.byKey(const ValueKey('panel-download-input')),
        'https://pan.quark.cn/s/scopeFixture');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settleNetwork(
        tester,
        () =>
            find.byKey(const ValueKey('netdisk-error')).evaluate().isNotEmpty);
    expect(transport.at('/prepare'), hasLength(1));
    expect(fixture.posts, 0);
    expect(history.stored, isEmpty);
    expect(find.byType(NetdiskView), findsOneWidget);
  });
  testWidgets(
      'cancelling automatic netdisk confirmation consumes queued HTTP input',
      (tester) async {
    final transport = MockNetdiskTransport();
    await _mountCreate(tester, transport,
        request: CreateTask(
            req: Request(url: mockSource.url, protocol: 'netdisk', extra: {
          'provider': 'quark',
          'source': mockSource.toJson(),
          'sessionId': 'native',
          'files': [mockFile.toJson()],
        })));
    expect(find.byType(NetdiskView), findsOneWidget);
    await MacPanel.showPanel(
        task: CreateTask(req: Request(url: 'https://example.com/next.bin')));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(NetdiskView), findsNothing);
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        'https://example.com/next.bin');
    expect(transport.at('/prepare'), isEmpty);
  });
}
