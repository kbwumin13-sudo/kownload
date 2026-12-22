import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Progress;
import 'package:hive/hive.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/api/model/create_task.dart';
import 'package:gopeed/api/model/media_inspection.dart';
import 'package:gopeed/api/model/request.dart';
import 'package:gopeed/api/model/options.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/api/model/meta.dart';
import 'package:gopeed/app/modules/task/controllers/task_controller.dart';
import 'package:gopeed/api/model/resolve_result.dart';
import 'package:gopeed/api/model/resolve_task.dart';
import 'package:gopeed/api/model/resource.dart';
import 'package:gopeed/app/modules/app/controllers/app_controller.dart';
import 'package:gopeed/app/modules/create/controllers/create_controller.dart';
import 'package:gopeed/app/modules/create/views/create_view.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:gopeed/macos/mac_theme.dart';
import 'package:gopeed/macos/mac_onboarding.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/util/util.dart';

import 'support/onboarding_check_fixture.dart';

class _App extends AppController {
  final browserResults = <Map<String, dynamic>>[];
  bool browserCompleted = false;
  @override
  Future<void> authorizeBrowserConfirmation(String id) async {
    if (browserCompleted)
      throw const BrowserCaptureEnded('浏览器已完成下载，未新建 kownload 任务。');
  }

  @override
  void completeBrowserConfirmation(String id,
      {List<String> taskIds = const [], bool cancelled = false}) {
    browserResults.add({'id': id, 'taskIds': taskIds, 'cancelled': cancelled});
  }

  @override
  void onReady() {}
  @override
  void onClose() {}
  @override
  Future<void> saveConfig() async {}
}

class _Box extends Fake implements Box {
  bool onboardingCompleted = false;
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      key == MacOnboarding.completedKey ? onboardingCompleted : defaultValue;
  @override
  Future<void> put(dynamic key, dynamic value) async {
    if (key == MacOnboarding.completedKey) onboardingCompleted = value == true;
  }
}

class _Tasks extends MacTaskListController {
  // This fixture has no polling timer.
  // ignore: must_call_super
  @override
  void onInit() {}
  // ignore: must_call_super
  @override
  void onClose() {}
}

Task _task(String id, Status status) => Task(
      id: id,
      name: '$id.bin',
      status: status,
      uploading: false,
      meta:
          Meta(req: Request(url: 'https://fixture.test/$id'), opts: Options()),
      progress: Progress(
          used: 0, speed: 0, downloaded: 0, uploadSpeed: 0, uploaded: 0),
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

void main() {
  for (final direct in [false, true]) {
    testWidgets(
        'Finder burst preserves names, selection and failures (direct=$direct)',
        (tester) async {
      if (!Platform.isMacOS) return;
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App()) as _App;
      app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = null;
      final files = [
        for (final name in ['中文 空格', '100% #1', '文件%20', '后续'])
          Uri.file('/tmp/$name.TORRENT').toString()
      ];
      var waiting = files.take(3).toList();
      final submitted = <String>[];
      final discarded = <String>[];
      final selections = <List<int>>[];
      app.downloaderConfig.value.extra.defaultDirectDownload = direct;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (call) async {
        if (call.method != 'takeTorrentFiles') return null;
        final ready = waiting;
        waiting = [];
        return ready;
      });
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
      });
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(
                  taskResolver: (task) async {
                    final url = task.req!.url;
                    if (url == files[1]) throw const FormatException();
                    return ResolveResult(
                        id: url,
                        res: Resource(files: [
                          FileInfo(name: 'file'),
                          FileInfo(name: 'other')
                        ]));
                  },
                  taskCreator: (task) async {
                    submitted.add(task.rid!);
                    selections.add(List.of(task.opts!.selectFiles));
                    return task.rid!;
                  },
                  resolvedTaskDiscarder: (id) async {
                    discarded.add(id);
                  },
                ))
      ]));
      await tester.pumpAndSettle();
      String draft() => tester
          .widget<TextFormField>(
              find.byKey(const ValueKey('panel-download-input')))
          .controller!
          .text;
      expect(draft(), files.take(3).join('\n'));
      MacPanel.finderEvents.value++;
      await tester.pumpAndSettle();
      expect(draft(), files.take(3).join('\n'));
      waiting = [files.last];
      MacPanel.finderEvents.value++;
      await tester.pumpAndSettle();
      expect(draft(), files.join('\n'));
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      if (!direct) {
        for (var i = 0; i < 3; i++) {
          expect(find.byKey(const ValueKey('path-native-file-selection')),
              findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('path-member-0')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump();
          await tester.tap(find.text('confirm'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump();
        }
        expect(selections, [
          [1],
          [1],
          [1]
        ]);
      }
      await tester.pumpAndSettle();
      expect(submitted, [files.first, files[2], files.last]);
      expect(discarded, submitted);
      expect(draft(), files[1]);
      expect(tester.takeException(), isNull);
    });
  }
  for (final scenario in [
    'multiple videos',
    'save webpage',
    'cancel inspection',
    'direct download',
    'resolved file',
    'explicit preview',
    'stale resolution',
  ]) {
    testWidgets('pasted web media keeps $scenario distinct', (tester) async {
      if (!Platform.isMacOS) return;
      const url = 'https://fixture.test/watch?token=one-use';
      final root = Directory('/tmp').createTempSync('create-web-media-');
      await tester
          .runAsync(() => Util.initStorageDir(previewStorage: root.path));
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App());
      app.downloaderConfig.value.downloadDir = root.path;
      app.downloaderConfig.value.extra.defaultDirectDownload =
          scenario == 'direct download' || scenario == 'explicit preview';
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = null;
      MacPanel.taskResult.value = null;
      final creates = <CreateTask>[];
      final inspections = <Request>[];
      final discards = <String>[];
      final pendingResolution = Completer<ResolveResult>();
      final pendingInspection = Completer<MediaInspection>();
      final page = ResolveResult(
          id: 'resolved-page',
          res: Resource(files: [FileInfo(name: 'watch')]),
          httpInlineHtml: scenario != 'resolved file');
      CancelToken? inspectionToken;
      var resolves = 0;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': url};
        return null;
      });
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        if (!pendingResolution.isCompleted) pendingResolution.complete(page);
        if (!pendingInspection.isCompleted) {
          pendingInspection.complete(MediaInspection.fromJson({}));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        await Util.initStorageDir();
        root.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(
                  taskCreator: (task) async {
                    creates.add(task);
                    return 'created';
                  },
                  taskResolver: (task) async {
                    resolves++;
                    expect(task.req?.url, url);
                    return scenario == 'stale resolution'
                        ? await pendingResolution.future
                        : page;
                  },
                  webMediaInspector: (task, cancel) async {
                    final request = task.req!;
                    inspections.add(request);
                    inspectionToken = cancel;
                    final extra = request.extra as Map;
                    expect(extra['sourceType'], 'pasted-page');
                    expect(request.url, url);
                    if (scenario == 'cancel inspection') {
                      return pendingInspection.future;
                    }
                    if (scenario == 'save webpage') {
                      return MediaInspection.fromJson({
                        'supported': false,
                        'reason': 'DRM media is unsupported',
                      });
                    }
                    if (scenario == 'multiple videos' &&
                        !extra.containsKey('pageCandidateId')) {
                      return MediaInspection.fromJson({
                        'supported': false,
                        'candidates': [
                          {'id': 'first', 'title': 'First video'},
                          {'id': 'second', 'title': 'Second video'},
                        ],
                      });
                    }
                    return MediaInspection.fromJson({
                      'supported': true,
                      'id': 'inspected-media-id',
                      'title': 'A selected player',
                      'formats': [
                        {
                          'id': 'v720',
                          'height': 720,
                          'ext': 'mp4',
                          'vcodec':
                              scenario == 'explicit preview' ? '' : 'h264',
                          'acodec': 'none'
                        },
                        if (scenario == 'explicit preview')
                          {
                            'id': 'unknown-tracks',
                            'height': 360,
                            'ext': 'webm',
                          }
                        else
                          {
                            'id': 'a1',
                            'ext': 'm4a',
                            'vcodec': 'none',
                            'acodec': 'aac'
                          },
                      ],
                    });
                  },
                  resolvedTaskDiscarder: (id) async => discards.add(id),
                ))
      ]));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('粘贴'));
      await tester.pumpAndSettle();
      expect(creates, isEmpty);
      expect(inspections, isEmpty);
      expect(resolves, 0);
      final explicit = find.byKey(const ValueKey('preview-web-media'));
      expect(explicit, findsOneWidget);
      Future<void> advanceTransition() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tester
          .tap(scenario == 'explicit preview' ? explicit : find.text('下载'));
      await advanceTransition();
      final preview = find.byKey(const ValueKey('web-media-preview'));
      final download = find.byKey(const ValueKey('web-media-download'));
      final savePage = find.byKey(const ValueKey('web-media-save-page'));
      switch (scenario) {
        case 'multiple videos':
          final candidate = find.byKey(const ValueKey('web-media-candidate'));
          expect(candidate, findsOneWidget);
          expect(tester.widget<FilledButton>(download).onPressed, isNull);
          expect(creates, isEmpty);
          await tester.tap(candidate);
          await advanceTransition();
          await tester.tap(find.text('2. Second video'));
          await advanceTransition();
          expect((inspections.last.extra as Map)['pageCandidateId'], 'second');
          expect(creates, isEmpty);
          await tester.tap(download);
          await tester.pumpAndSettle();
          final task = creates.single;
          expect(task.req?.url, url);
          expect(task.req?.protocol, 'media');
          expect(task.req?.extra, containsPair('pageCandidateId', 'second'));
          expect(task.req?.extra, isNot(contains('expectedMediaId')));
          expect(task.req?.extra, containsPair('format', 'v720+a1'));
          expect(task.req?.extra, containsPair('container', 'mp4'));
          expect(task.req?.extra, containsPair('mediaKind', 'video'));
          expect(task.opts?.path, root.path);
          expect(discards, ['resolved-page']);
        case 'save webpage':
          expect(tester.widget<FilledButton>(download).onPressed, isNull);
          expect(find.text('webMediaProtected'), findsOneWidget);
          expect(creates, isEmpty);
          await tester.tap(savePage);
          await tester.pumpAndSettle();
          expect(creates.single.rid, 'resolved-page');
          expect(discards, isEmpty);
        case 'cancel inspection':
          expect(preview, findsOneWidget);
          await tester
              .tap(find.descendant(of: preview, matching: find.text('cancel')));
          await tester.pumpAndSettle();
          expect(inspectionToken?.isCancelled, true);
          expect(discards, ['resolved-page']);
          expect(creates, isEmpty);
        case 'direct download':
          expect(creates.single.req?.url, url);
          expect(creates.single.req?.protocol, isNull);
          expect(inspections, isEmpty);
          expect(resolves, 0);
          expect(preview, findsNothing);
        case 'resolved file':
          expect(creates.single.rid, 'resolved-page');
          expect(inspections, isEmpty);
          expect(preview, findsNothing);
        case 'explicit preview':
          expect(preview, findsOneWidget);
          expect(savePage, findsNothing);
          expect(resolves, 0);
          expect(inspections, hasLength(1));
          expect(tester.widget<FilledButton>(download).onPressed, isNull);
          await tester.tap(find.byKey(const ValueKey('web-media-format')));
          await advanceTransition();
          expect(
              find.text('360p · webm · webMediaUnknownTracks'), findsOneWidget);
          await tester.tap(find.text('720p · mp4 · webMediaSilentVideo'));
          await advanceTransition();
          await tester.tap(download);
          await tester.pumpAndSettle();
          expect(creates.single.req?.protocol, 'media');
          expect(creates.single.req?.extra, containsPair('format', 'v720'));
          expect(creates.single.req?.extra,
              containsPair('expectedMediaId', 'inspected-media-id'));
        case 'stale resolution':
          await tester.enterText(
              find.byKey(const ValueKey('panel-download-input')),
              'https://fixture.test/changed');
          pendingResolution.complete(page);
          await tester.pumpAndSettle();
          expect(preview, findsNothing);
          expect(inspections, isEmpty);
          expect(creates, isEmpty);
          expect(discards, ['resolved-page']);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final preview in [true, false]) {
    testWidgets(
        'clipboard isolation preserves explicit paste; preview=$preview',
        (tester) async {
      if (!Platform.isMacOS) return;
      final root = Directory('/tmp').createTempSync('create-clipboard-');
      await tester.runAsync(() =>
          Util.initStorageDir(previewStorage: preview ? root.path : null));
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App());
      app.downloaderConfig.value.downloadDir = root.path;
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = null;
      MacPanel.taskResult.value = null;
      var clipboard = 'https://fixture.test/automatic';
      var reads = 0;
      var writes = 0;
      var creates = 0;
      var resolves = 0;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          reads++;
          expect(call.arguments, 'text/plain');
          return {'text': clipboard};
        }
        if (call.method == 'Clipboard.setData') writes++;
        return null;
      });
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        await Util.initStorageDir();
        root.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(
                  taskCreator: (_) async {
                    creates++;
                    return 'unexpected';
                  },
                  taskResolver: (_) async {
                    resolves++;
                    throw StateError('unexpected resolve');
                  },
                ))
      ]));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('panel-download-input'));
      expect(reads, preview ? 0 : 1);
      expect(tester.widget<TextFormField>(input).controller!.text,
          preview ? '' : clipboard);
      // Rebuilding an empty input retains the original once-only automatic contract.
      await tester.enterText(input, '');
      await tester.pumpAndSettle();
      expect(reads, preview ? 0 : 1);
      clipboard = 'https://fixture.test/explicit-paste';
      await tester.tap(find.byTooltip('粘贴'));
      await tester.pumpAndSettle();
      expect(reads, preview ? 1 : 2);
      expect(tester.widget<TextFormField>(input).controller!.text, clipboard);
      expect(writes, 0);
      expect(creates, 0);
      expect(resolves, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'native panel confirms the original operation and queues a second capture',
      (tester) async {
    if (!Platform.isMacOS) return;
    Database.instance.box = _Box()..onboardingCompleted = true;
    final app = Get.put<AppController>(_App()) as _App;
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    app.downloaderConfig.value.extra.defaultDirectDownload = true;
    Get.put(CreateController());
    final one = CreateTask(req: Request(url: 'https://example.test/one'))
      ..browserOperationId = 'browser-one';
    final two = CreateTask(req: Request(url: 'https://example.test/two'))
      ..browserOperationId = 'browser-two';
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = one;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 760));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.incoming.value = null;
      MacPanel.taskResult.value = null;
      MacPanel.cancelAutoHide();
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, null);
    });
    final requests = <CreateTask>[];
    await tester.pumpWidget(
        GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
      GetPage(
          name: '/',
          page: () => CreateView(taskCreator: (task) async {
                requests.add(task);
                return 'created-${requests.length}';
              })),
    ]));
    await tester.pumpAndSettle();
    await MacPanel.showPanel(task: two);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        one.req!.url);
    expect(app.browserResults, isEmpty);
    await tester.tap(find.byTooltip('开始下载'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single.req!.url, one.req!.url);
    expect(requests.single.toJson(), isNot(contains('browserOperationId')));
    expect(app.browserResults.single, {
      'id': 'browser-one',
      'taskIds': ['created-1'],
      'cancelled': false
    });
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('panel-download-input')))
            .controller!
            .text,
        two.req!.url);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(app.browserResults.last,
        {'id': 'browser-two', 'taskIds': [], 'cancelled': true});
    expect(requests, hasLength(1));
  });

  for (final passive in [false, true])
    testWidgets(
        'browser completion clears credentials before manual input; passive=$passive',
        (tester) async {
      if (!Platform.isMacOS) return;
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App()) as _App;
      app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
      app.downloaderConfig.value.extra.defaultDirectDownload = true;
      app.pendingUpdateTask.value =
          PendingUpdateTask(id: 'old-task', name: 'old');
      app.beginBrowserCapture();
      expect(app.pendingUpdateTask.value, isNull);
      app.browserCompleted = !passive;
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = CreateTask(
          req: Request(url: 'https://fixture.test/captured', extra: {
        'header': {'Cookie': 'fake-capture-only'}
      }))
        ..browserCapture = true
        ..browserOperationId = 'completed-capture';
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
      });
      final requests = <CreateTask>[];
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(taskCreator: (task) async {
                  requests.add(task);
                  return 'manual-task';
                }))
      ]));
      await tester.pumpAndSettle();
      if (passive) {
        app.browserCaptureCompleted('completed-capture');
      } else {
        await tester.tap(find.byTooltip('开始下载'));
      }
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.textContaining('浏览器已完成下载'), findsOneWidget);
      expect(MacPanel.incoming.value, isNull);
      await tester.enterText(find.byKey(const ValueKey('panel-download-input')),
          'https://fixture.test/manual');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));
      expect(jsonEncode(requests.single.toJson()),
          isNot(contains('fake-capture-only')));
      expect(app.browserResults, isEmpty);
    });

  for (final finishQueuedFirst in [false, true])
    testWidgets(
        'passive completion isolates current and queued captures; queued first=$finishQueuedFirst',
        (tester) async {
      if (!Platform.isMacOS) return;
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App()) as _App;
      app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
      app.downloaderConfig.value.extra.defaultDirectDownload = true;
      Get.put(CreateController());
      CreateTask capture(String id) => CreateTask(
              req: Request(url: 'https://fixture.test/$id', extra: {
            'header': {'Cookie': 'fake-$id'}
          }))
            ..browserCapture = true
            ..browserOperationId = id;
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = capture('A');
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
      });
      final requests = <CreateTask>[];
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(taskCreator: (task) async {
                  requests.add(task);
                  return 'created-B';
                }))
      ]));
      await tester.pumpAndSettle();
      await MacPanel.showPanel(task: capture('B'));
      await tester.pumpAndSettle();
      app.browserCaptureCompleted('unrelated');
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('panel-download-input'));
      expect(tester.widget<TextFormField>(input).controller!.text,
          'https://fixture.test/A');
      if (finishQueuedFirst) {
        app.browserCaptureCompleted('B');
        await tester.pumpAndSettle();
        expect(tester.widget<TextFormField>(input).controller!.text,
            'https://fixture.test/A');
      }
      app.browserCaptureCompleted('A');
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(tester.widget<TextFormField>(input).controller!.text,
          finishQueuedFirst ? '' : 'https://fixture.test/B');
      if (!finishQueuedFirst) {
        await tester.tap(find.byTooltip('开始下载'));
        await tester.pumpAndSettle();
        expect(requests, hasLength(1));
        expect(requests.single.req!.url, 'https://fixture.test/B');
        final request = jsonEncode(requests.single.toJson());
        expect(request, contains('fake-B'));
        expect(request, isNot(contains('fake-A')));
        expect(app.browserResults.single['id'], 'B');
      }
    });

  for (final phase in ['pending', 'failed', 'dialog'])
    testWidgets(
        'capture completion stops pending resolve or owned dialog; phase=$phase',
        (tester) async {
      final inDialog = phase == 'dialog';
      if (!Platform.isMacOS) return;
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = Get.put<AppController>(_App()) as _App;
      app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
      app.downloaderConfig.value.extra.defaultDirectDownload = false;
      final controller = Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value =
          CreateTask(req: Request(url: 'https://fixture.test/resolving'))
            ..browserCapture = true
            ..browserOperationId = 'resolving';
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(1024, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.incoming.value = null;
        MacPanel.taskResult.value = null;
        MacPanel.cancelAutoHide();
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
      });
      var resolves = 0, creates = 0;
      final pending = Completer<ResolveResult>();
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(taskResolver: (_) {
                  resolves++;
                  return pending.future;
                }, taskCreator: (_) async {
                  creates++;
                  return 'unexpected';
                }))
      ]));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pump();
      expect(resolves, 1);
      expect(controller.isConfirming.value, true);
      final result = ResolveResult(
          id: 'late',
          res: Resource(files: [
            FileInfo(name: 'late-file.bin'),
            FileInfo(name: 'second-file.bin')
          ]));
      if (inDialog) {
        pending.complete(result);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(AlertDialog), findsOneWidget);
      }
      app.browserCaptureCompleted('resolving');
      await tester.pump();
      expect(MacPanel.incoming.value, isNull);
      final input = find.byKey(const ValueKey('panel-download-input'));
      if (!inDialog) {
        await tester.enterText(input, 'https://fixture.test/new-manual');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(resolves, 1,
            reason:
                'the existing confirmation lock blocks a new generation until old resolve exits');
        expect(creates, 0);
        expect(controller.isConfirming.value, true);
        if (phase == 'failed')
          pending.completeError(StateError('late resolve failure'));
        else
          pending.complete(result);
      }
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(creates, 0);
      expect(app.browserResults, isEmpty);
      expect(controller.isConfirming.value, false);
      expect(find.text('late-file.bin'), findsNothing);
      expect(find.textContaining('浏览器已完成下载'), findsOneWidget);
      expect(
          tester
              .widget<TextFormField>(
                  find.byKey(const ValueKey('panel-download-input')))
              .controller!
              .text,
          inDialog ? '' : 'https://fixture.test/new-manual');
      if (!inDialog) {
        controller.directDownload.value = true;
        await tester.pump();
        await tester.tap(find.byTooltip('开始下载'));
        await tester.pumpAndSettle();
        expect(creates, 1);
        expect(resolves, 1);
        expect(app.browserResults, isEmpty,
            reason: 'manual create is not bound to the completed capture');
      }
    });

  testWidgets(
      'browser result selects the tab matching queued or completed tasks',
      (tester) async {
    if (!Platform.isMacOS) return;
    Database.instance.box = _Box()..onboardingCompleted = true;
    final app = _App();
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    Get.put<AppController>(app);
    Get.put(CreateController());
    final tasks = Get.put<MacTaskListController>(_Tasks());
    tasks.tasks.assignAll([
      for (var i = 0; i < 3; i++)
        _task(
            'existing-$i',
            i == 0
                ? Status.running
                : i == 1
                    ? Status.pause
                    : Status.error),
      _task('new-queued', Status.wait),
      _task('new-done', Status.done),
    ]);
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = null;
    MacPanel.taskResult.value = null;
    MacPanel.notice.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 760));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.taskResult.value = null;
      MacPanel.cancelAutoHide();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, null);
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(
        GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
      GetPage(name: '/', page: () => const CreateView()),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('new-queued.bin'), findsNothing);
    expect(find.text('进行中 4'), findsOneWidget);
    expect(find.textContaining('1 项下载中 · '), findsOneWidget);
    await tester.tap(find.textContaining('已完成').first);
    await tester.pumpAndSettle();
    expect(find.text('new-done.bin'), findsOneWidget);
    await MacPanel.showTaskResult(['new-queued'], null);
    await tester.pumpAndSettle();
    expect(find.text('new-queued.bin'), findsOneWidget);
    expect(find.text('new-done.bin'), findsNothing);
    await MacPanel.showTaskResult(['new-done'], null);
    await tester.pumpAndSettle();
    expect(find.text('new-done.bin'), findsOneWidget);
    expect(find.text('new-queued.bin'), findsNothing);
    await MacPanel.showTaskResult([], '添加下载失败：测试原因');
    await tester.pumpAndSettle();
    expect(find.text('添加下载失败：测试原因'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(MacPanel.visible.value, isTrue);
    expect(tester.takeException(), isNull);
  });
  for (final browser in [true, false])
    testWidgets(
        '${browser ? 'browser prefill' : 'manual paste'} stays on ongoing after confirm and shows submit errors',
        (tester) async {
      if (!Platform.isMacOS) return;
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = _App();
      app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
      app.downloaderConfig.value.extra.defaultDirectDownload = true;
      Get.put<AppController>(app);
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.taskResult.value = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await MacPanel.showPanel(
          task: browser
              ? CreateTask(req: Request(url: 'https://fixture.test/confirmed'))
              : null);
      if (!browser) MacPanel.incoming.value = null;
      await tester.binding.setSurfaceSize(const Size(640, 760));
      var reject = false;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.taskResult.value = null;
        MacPanel.incoming.value = null;
        MacPanel.cancelAutoHide();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
      });
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => CreateView(taskCreator: (_) async {
                  if (reject) throw StateError('测试提交失败');
                  return 'browser-confirmed';
                })),
      ]));
      await tester.pumpAndSettle();
      if (!browser)
        await tester.enterText(
            find.byKey(const ValueKey('panel-download-input')),
            'https://fixture.test/confirmed');
      await tester.pumpAndSettle();
      expect(find.text('https://fixture.test/confirmed'), findsOneWidget);
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      expect(MacPanel.visible.value, isTrue);
      expect(MacPanel.taskResult.value, isNotNull,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((t) => t.data)
              .join(' | '));
      expect(MacPanel.taskResult.value!.taskIds, ['browser-confirmed']);
      expect(MacPanel.notice.value, isNull);
      reject = true;
      await MacPanel.showPanel(
        task: CreateTask(req: Request(url: 'https://fixture.test/fail')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pumpAndSettle();
      expect(find.textContaining('测试提交失败'), findsOneWidget);
      expect(MacPanel.visible.value, isTrue);
    });
  testWidgets(
      'magnet background preview never auto-creates or uses a late result',
      (tester) async {
    if (!Platform.isMacOS) return;
    api.init("tcp", "127.0.0.1:1", "fixture");
    Database.instance.box = _Box()..onboardingCompleted = true;
    final app = _App();
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    app.downloaderConfig.value.extra.defaultDirectDownload = false;
    Get.put<AppController>(app);
    final controller = Get.put(CreateController());
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 400));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.cancelAutoHide();
      MacPanel.incoming.value = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, null);
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
    });
    final discarded = <String>[];
    final waits = <Completer<ResolveResult>>[];
    final tokens = <CancelToken>[];
    var submits = 0;
    await tester.pumpWidget(
        GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
      GetPage(
          name: '/',
          page: () => CreateView(
              taskResolver: (_) async =>
                  throw api.TimeoutException('获取种子信息超时，请检查网络或稍后重试'),
              taskCreator: (_) async {
                submits++;
                return 'unexpected';
              },
              resolvedTaskDiscarder: (id) async => discarded.add(id),
              magnetWaiter: (task, owner, token) {
                expect(owner.isCurrent, isTrue);
                expect(task.req?.url, startsWith('magnet:'));
                tokens.add(token);
                waits.add(Completer<ResolveResult>());
                return waits.last.future;
              }))
    ]));
    await tester.pumpAndSettle();
    const magnet =
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567';
    final input = find.byKey(const ValueKey('panel-download-input'));
    Future<void> preview() async {
      await tester.enterText(input, magnet);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('选择文件'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续后台搜源'));
      await tester.pump();
      expect(controller.isConfirming.value, isFalse);
      expect(find.textContaining('正在后台搜源'), findsOneWidget);
    }

    ResolveResult result(String id) => ResolveResult(
        id: id,
        res: Resource(name: 'sample', files: [FileInfo(name: 'one.bin')]));
    await preview();
    await tester.enterText(input, 'https://example.invalid/changed');
    await tester.pump();
    expect(tokens.first.isCancelled, isTrue);
    waits.first.complete(result('old'));
    await tester.pumpAndSettle();
    expect(discarded, ['old']);
    await preview();
    waits.last.complete(result('ready'));
    await tester.pumpAndSettle();
    expect(find.text('选择文件'), findsOneWidget);
    expect(submits, 0);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(discarded, ['old', 'ready']);
    expect(submits, 0);
  });

  testWidgets('magnet timeout preserves the draft and allows another resolve',
      (tester) async {
    if (!Platform.isMacOS) return;
    Database.instance.box = _Box()..onboardingCompleted = true;
    final app = _App();
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    app.downloaderConfig.value.extra.defaultDirectDownload = false;
    Get.put<AppController>(app);
    final controller = Get.put(CreateController());
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 400));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.cancelAutoHide();
      MacPanel.incoming.value = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, null);
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
    });
    final requests = <ResolveTask>[];
    var pending = Completer<ResolveResult>();
    await tester.pumpWidget(
        GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
      GetPage(
          name: '/',
          page: () => CreateView(taskResolver: (task) {
                requests.add(task);
                return pending.future;
              }))
    ]));
    await tester.pumpAndSettle();
    const magnet =
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567';
    const error = '获取种子信息超时，请检查网络或稍后重试';
    final input = find.byKey(const ValueKey('panel-download-input'));
    final button = find.descendant(
        of: find.byTooltip('开始下载'), matching: find.byType(MacButton));
    await tester.enterText(input, magnet);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('选择文件'));
    await tester.pump();
    expect(requests, hasLength(1));
    expect(controller.isConfirming.value, isTrue);
    expect(tester.widget<MacButton>(button).onPressed, isNull);
    // Submitting with Return while waiting must not start another resolve.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(requests, hasLength(1));
    pending.completeError(api.TimeoutException(error));
    await tester.pumpAndSettle();
    expect(find.text(error), findsOneWidget);
    expect(controller.isConfirming.value, isFalse);
    expect(tester.widget<MacButton>(button).onPressed, isNotNull);
    expect(tester.widget<TextFormField>(input).controller!.text, magnet);
    pending = Completer<ResolveResult>();
    await tester.tap(find.text('重新解析'));
    await tester.pump();
    expect(requests, hasLength(2));
    expect(requests.last.req!.url, magnet);
    expect(find.text(error), findsNothing);
    expect(controller.isConfirming.value, isTrue);
    pending.completeError(api.ConnectionException('无法连接下载服务'));
    await tester.pumpAndSettle();
    expect(find.text('无法连接下载服务'), findsOneWidget);
    expect(controller.isConfirming.value, isFalse);
    expect(tester.widget<MacButton>(button).onPressed, isNotNull);
    expect(tester.widget<TextFormField>(input).controller!.text, magnet);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'successful capture clears authentication for the next site and advanced errors stay visible',
      (tester) async {
    if (!Platform.isMacOS) return;
    MacOnboarding.checksOverride = FixtureOnboardingChecks();
    addTearDown(() => MacOnboarding.checksOverride = null);
    final requests = <Map<String, dynamic>>[];
    var reject = false;
    Future<String> submitTask(CreateTask request) async {
      requests.add(jsonDecode(jsonEncode(request.toJson())));
      if (reject) throw StateError('测试下载失败');
      return 'created';
    }

    Database.instance.box = _Box();
    final app = _App();
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    app.downloaderConfig.value.extra.defaultDirectDownload = true;
    Get.put<AppController>(app);
    Get.put(CreateController());
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = CreateTask(
        req: Request(
            url: 'https://site-a.example/file',
            proxy: RequestProxy(
                mode: RequestProxyMode.custom,
                scheme: 'socks5',
                host: '127.0.0.1:1080'),
            extra: {
          'header': {
            'Cookie': 'fixture-secret',
            'Referer': 'https://site-a.example/'
          }
        }));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 760));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.cancelAutoHide();
      MacPanel.incoming.value = null;
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(GetMaterialApp.router(
        theme: macTheme(Brightness.light),
        getPages: [
          GetPage(name: '/', page: () => CreateView(taskCreator: submitTask))
        ]));
    await tester.pumpAndSettle();
    Future<void> submit(Finder button) async {
      final expected = requests.length + 1;
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(requests.length, expected);
      await tester.pumpAndSettle();
      MacPanel.cancelAutoHide();
    }

    await tester.tap(find.byTooltip('开始下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('下载新手教程'), findsOneWidget);
    expect(requests, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('https://site-a.example/file'), findsOneWidget);
    expect(requests, isEmpty);
    await tester.tap(find.byTooltip('开始下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byKey(const ValueKey('onboarding-directory')),
        '/tmp/first-download');
    await checkOnboardingDirectory(tester, settle: false);
    await tester.tap(find.text('完成并继续'));
    await tester.pumpAndSettle();
    MacPanel.cancelAutoHide();
    expect(requests, hasLength(1));
    expect(requests.single['opts']['path'], '/tmp/first-download');
    expect(find.text('下载新手教程'), findsNothing);
    expect(
        requests.single['req']['extra']['header']['Cookie'], 'fixture-secret');
    expect(requests.single['req']['proxy']['scheme'], 'socks5');
    expect(requests.single['req']['proxy']['host'], '127.0.0.1:1080');
    await tester.enterText(find.byKey(const ValueKey('panel-download-input')),
        'https://site-b.example/file');
    await submit(find.byTooltip('开始下载'));
    expect(jsonEncode(requests.last), isNot(contains('fixture-secret')));
    expect(jsonEncode(requests.last), isNot(contains('site-a.example')));
    await tester.enterText(find.byKey(const ValueKey('panel-download-input')),
        'https://site-c.example/file');
    await tester.tap(find.text('更多选项'));
    await tester.pumpAndSettle();
    reject = true;
    await submit(find.text('confirm'));
    expect(find.textContaining('测试下载失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final customPath in <String?>[null, '/tmp/custom-draft']) {
    testWidgets(
        'persistent panel follows changed Settings default while preserving custom path $customPath',
        (tester) async {
      if (!Platform.isMacOS) return;
      final requests = <CreateTask>[];
      Database.instance.box = _Box()..onboardingCompleted = true;
      final app = _App();
      app.downloaderConfig.value.downloadDir = '/tmp/old-default';
      app.downloaderConfig.value.extra.defaultDirectDownload = true;
      Get.put<AppController>(app);
      Get.put(CreateController());
      MacPanel.presentation.value = 'panel';
      MacPanel.incoming.value = CreateTask(
          req: Request(url: 'https://example.com/draft.zip'),
          opts: customPath == null ? null : Options(path: customPath));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(640, 760));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        MacPanel.cancelAutoHide();
        MacPanel.incoming.value = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(MacPanel.channel, null);
        Get.reset();
        Get.routerDelegate = null;
        Get.routeInformationParser = null;
        await tester.binding.setSurfaceSize(null);
      });
      // Keep the exact same CreateView instance offstage, as RootView does.
      final panel = CreateView(taskCreator: (request) async {
        requests.add(request);
        return 'created';
      });
      await tester.pumpWidget(
          GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
        GetPage(
            name: '/',
            page: () => ValueListenableBuilder<String>(
                valueListenable: MacPanel.presentation,
                builder: (_, mode, __) => Stack(children: [
                      Offstage(offstage: mode == 'settings', child: panel),
                      if (mode == 'settings') const Text('settings'),
                    ])))
      ]));
      await tester.pumpAndSettle();
      final originalState = tester.state(find.byType(CreateView));
      MacPanel.presentation.value = 'settings';
      await tester.pumpAndSettle();
      app.downloaderConfig.value.downloadDir = '/tmp/new-default';
      app.downloaderConfig.refresh();
      await tester.pumpAndSettle();
      MacPanel.presentation.value = 'panel';
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(CreateView)), same(originalState));
      expect(find.text('https://example.com/draft.zip'), findsOneWidget);
      await tester.tap(find.byTooltip('开始下载'));
      await tester.pumpAndSettle();
      MacPanel.cancelAutoHide();
      expect(requests, hasLength(1));
      expect(requests.single.opts!.path, customPath ?? '/tmp/new-default');
      expect(find.text('下载新手教程'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      'typing only converts a complete 40-digit hexadecimal hash to magnet',
      (tester) async {
    if (!Platform.isMacOS) return;
    Database.instance.box = _Box()..onboardingCompleted = true;
    final app = _App();
    app.downloaderConfig.value.downloadDir = '/tmp/kownload-test';
    Get.put<AppController>(app);
    Get.put(CreateController());
    MacPanel.presentation.value = 'panel';
    MacPanel.incoming.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await tester.binding.setSurfaceSize(const Size(640, 400));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      MacPanel.cancelAutoHide();
      MacPanel.incoming.value = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MacPanel.channel, null);
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(GetMaterialApp.router(
        theme: macTheme(Brightness.light),
        getPages: [GetPage(name: '/', page: () => const CreateView())]));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('panel-download-input'));
    String currentText() =>
        tester.widget<TextFormField>(input).controller!.text;
    const url = 'https://example.com/download/archive-2026.zip';
    expect(url.length, greaterThan(40));
    for (var length = 1; length <= url.length; length++) {
      final prefix = url.substring(0, length);
      await tester.enterText(input, prefix);
      await tester.pump();
      expect(currentText(), prefix,
          reason: 'URL prefix of length $length must remain unchanged');
    }
    const hash = '0123456789abcdef0123456789ABCDEF01234567';
    expect(hash.length, 40);
    await tester.enterText(input, hash);
    await tester.pump();
    expect(currentText(), 'magnet:?xt=urn:btih:$hash');
    final nonHex = '${hash.substring(0, 39)}z';
    await tester.enterText(input, nonHex);
    await tester.pump();
    expect(currentText(), nonHex);
    expect(tester.takeException(), isNull);
  });
}
