import '../../../services/browser_handoff.dart';
import '../../../../api/model/browser_handoff.dart';
import '../../../../api/model/task.dart' as task_model;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:app_links/app_links.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:get/get.dart' hide Response;
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_handler/share_handler.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:uri_to_file/uri_to_file.dart';
import 'package:window_manager/window_manager.dart';

import '../../../../api/api.dart';
import '../../../../api/model/create_task.dart';
import '../../../../api/model/create_task_batch.dart';
import '../../../../api/model/http_path_create.dart';
import '../../../../api/http_path_api.dart';
import '../../../../api/task_batch_api.dart';
import '../../../../api/model/downloader_config.dart';
import '../../../../api/model/install_extension.dart';
import '../../../../api/model/request.dart';
import '../../../../core/common/start_config.dart';
import '../../../../core/libgopeed_boot.dart';
import '../../../../identity/app_identity.dart';
import '../../../../identity/managed_ipc_directory.dart';
import '../../../../database/database.dart';
import '../../../../database/entity.dart';
import '../../../../i18n/message.dart';
import '../../../../main.dart';
import '../../../../util/github_mirror.dart';
import '../../../../util/locale_manager.dart';
import '../../../../util/local_server_config.dart';
import '../../../../util/log_util.dart';
import '../../../../util/package_info.dart';
import '../../../../util/release_updates.dart';
import '../../../../util/util.dart';
import '../../../routes/app_pages.dart';
import '../../../rpc/browser_submission.dart';
import '../../../rpc/rpc.dart';
import '../../../services/batch_preview.dart';
import '../../../services/browser_integration.dart';
import '../../../services/media_path_submission.dart';
import '../../../../identity/app_identity_rpc.dart';
import '../../redirect/views/redirect_view.dart';
import '../../../services/notification_service.dart';
import '../../../../macos/mac_panel.dart';
import '../../../../macos/mac_onboarding.dart';
import '../../task/controllers/task_controller.dart';

const unixSocketPath = 'gopeed.sock';

const allTrackerSubscribeUrls = [
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all_http.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all_https.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all_ip.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all_udp.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all_ws.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt',
  'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best_ip.txt',
  'https://raw.githubusercontent.com/XIU2/TrackersListCollection/master/all.txt',
  'https://raw.githubusercontent.com/XIU2/TrackersListCollection/master/best.txt',
  'https://raw.githubusercontent.com/XIU2/TrackersListCollection/master/http.txt',
];
final allTrackerSubscribeUrlCdns = {
  for (var v in allTrackerSubscribeUrls)
    v: githubMirrorUrls(v, MirrorType.githubSource)
};

/// Represents a task that is pending URL update via listen mode.
class PendingUpdateTask {
  final String id;
  final String name;

  PendingUpdateTask({required this.id, required this.name});
}

class BrowserCaptureEnded implements Exception {
  final String message;
  const BrowserCaptureEnded(this.message);
  @override
  String toString() => message;
}

class AppController extends GetxController with WindowListener, TrayListener {
  static StartConfig? _defaultStartConfig;

  final batchPreviewInbox = BatchPreviewInbox();

  /// Command line --hidden flag passed from main.dart
  final bool hiddenFromArgs;

  AppController({this.hiddenFromArgs = false});

  final autoStartup = false.obs;
  final startConfig = StartConfig().obs;
  final runningPort = 0.obs;
  final downloaderConfig = DownloaderConfig().obs;
  BrowserSubmissionRpc? _browserRpc;
  late final BrowserIntegration browserIntegration =
      BrowserIntegration.database(
    handoffCommand: handleBrowserHandoff,
    showMedia: () async {
      await MacPanel.showPanel();
      await MacPanel.resize(
          browserIntegration.media.active?.view == 'single' ? 280 : 620);
    },
    openSettings: () => MacPanel.showSettings(section: 'browser'),
    submission: (id) =>
        _browserRpc?.confirmationStatus(id) ??
        {'state': 'unknown', 'taskIds': <String>[]},
    observeSubmission: (id, clientId, browser, browserState) =>
        _browserRpc?.observeBrowserState(id, clientId, browser, browserState) ??
        {'state': 'unknown', 'taskIds': <String>[]},
    decideSubmission: (id, token, decision, browserState) =>
        _browserRpc?.decideConfirmation(id, token, decision, browserState) ??
        {'state': 'unknown', 'taskIds': <String>[]},
  );

  int _handoffPresentation = 0;
  Future<Map<String, dynamic>> handleBrowserHandoff(
      Map<String, dynamic> value) async {
    final result = await browserHandoff.command(value);
    if ((value['action'] == 'handoffPrepare' &&
            const ['prepared', 'committed'].contains(result['state'])) ||
        (value['action'] == 'handoffCommit' &&
            result['state'] == 'committed')) {
      final generation = ++_handoffPresentation;
      unawaited(
          _presentHandoff(BrowserHandoffResult.fromJson(result), generation)
              .catchError((_) {}));
    }
    return result;
  }

  Future<void> _presentHandoff(
      BrowserHandoffResult result, int generation) async {
    if (!Util.isMacos() || !MacOnboarding.completed) return;
    if (Get.isRegistered<MacTaskListController>())
      await Get.find<MacTaskListController>().getTasksState();
    if (generation != _handoffPresentation) return;
    await MacPanel.showTaskResult(result.taskIds, null);
    if (generation == _handoffPresentation)
      MacPanel.notice.value = result.message;
  }

  Map<String, bool>? browserCapturePreferences(
      String clientId, String browser) {
    final client = browserIntegration.clients
        .where((c) => c.id == clientId && c.browser == browser)
        .firstOrNull;
    return client == null
        ? null
        : {
            'enabled': client.preferences.captureEnabled,
            'confirm': client.preferences.confirmDownloads ||
                (Util.isMacos() && !MacOnboarding.completed)
          };
  }

  late final BrowserHandoff browserHandoff = BrowserHandoff(
    request: browserHandoffRequest,
    preferences: browserCapturePreferences,
    begin: beginBrowserCapture,
    ended: (id, reason) => browserCaptureCompleted(id, reason: reason),
    confirm: (task) async {
      if (Util.isMacos()) {
        await MacPanel.showPanel(task: task);
      } else {
        await windowManager.show();
        _handleToCreate0(task);
      }
    },
  );
  Future<BrowserHandoffResult> prepareBrowserHandoff(CreateTask task,
      {HttpPathCreateRequest? pathCreate}) async {
    final id = task.browserOperationId, context = task.browserHandoff;
    if (id == null || context == null) throw StateError('交接上下文已失效，请检查原下载。');
    if (pathCreate == null) {
      return browserHandoff.prepareConfirmed(id, context, task);
    }
    if (pathCreate.variant != PathCreateVariant.http ||
        !pathCreate.matchesBatch(CreateTaskBatch(
            reqs: [CreateTaskBatchItem(req: task.req, opts: task.opts)]))) {
      throw StateError('原下载与路径意图不一致，请保留原操作并查询。');
    }
    final snapshot = activeApiSnapshot;
    if (snapshot == null || !snapshot.isCurrent) {
      throw StateError('下载服务连接已变更，请查询原操作。');
    }
    final identity = await ScopedTaskBatchApi.readIdentity(snapshot);
    final pathApi = HttpPathApi(
        snapshot: snapshot, identity: identity, request: pathCreate);
    if (!await pathApi.supported() || !snapshot.isCurrent) {
      throw StateError('当前服务不支持此路径交接，请保留浏览器下载。');
    }
    return browserHandoff.prepareConfirmed(id, context, task,
        pathCreate: pathCreate.toJson(id),
        datasetId: identity.datasetId,
        pathRequest: (method, data) =>
            browserHandoffRequest(method, data, snapshot: snapshot));
  }

  Future<BrowserHandoffResult> checkBrowserHandoff(task_model.Task task) async {
    final context = task.handoff;
    if (context == null || context.version != 1)
      throw StateError('无法识别交接状态，请检查浏览器原下载。');
    return BrowserHandoffResult.fromJson(
        await browserHandoff.command({
          'action': 'handoffQuery',
          'operationId': context.operationId,
          'clientId': context.clientId,
          'browser': context.browser
        }),
        operationId: context.operationId,
        allowLocalAbort: true);
  }

  void completeBrowserConfirmation(String id,
      {List<String> taskIds = const [], bool cancelled = false}) {
    _browserRpc?.completeConfirmation(id,
        taskIds: taskIds, cancelled: cancelled);
  }

  Future<void> authorizeBrowserConfirmation(String id) async {
    if (await _browserRpc?.requestCommit(id) == true) return;
    final state = _browserRpc?.confirmationStatus(id)['state'];
    if (state == 'browser_completed' || state == 'browser_retained') {
      throw BrowserCaptureEnded(state == 'browser_completed'
          ? '浏览器已完成下载，未新建 kownload 任务。'
          : '此下载仍由浏览器处理，未新建 kownload 任务。');
    }
    throw StateError('未收到浏览器的确认，请检查原下载后重试。');
  }

  Future<void> authorizeBrowserPathSubmission(CreateTask task) async {
    final id = task.browserOperationId;
    if (id == null ||
        task.browserHandoff != null ||
        _browserRpc?.confirmationStatus(id)['state'] != 'accepted') {
      throw StateError('原捕获交接尚未确认，请查询原操作，勿重新创建。');
    }
    await authorizeBrowserConfirmation(id);
  }

  /// The task that is pending URL update via listen mode.
  /// Stored here in AppController to persist across page navigations.
  final pendingUpdateTask = Rxn<PendingUpdateTask>();
  final browserCaptureRequests = 0.obs;
  final completedBrowserOperation = RxnString();
  String browserCaptureCompletionMessage =
      handoffEndMessage('browser_completed');

  void browserCaptureCompleted(String id,
      {String reason = 'browser_completed'}) {
    browserCaptureCompletionMessage = handoffEndMessage(reason);
    completedBrowserOperation.value = id;
    final incoming = MacPanel.incoming.value;
    if (incoming?.browserCapture == true &&
        incoming?.browserOperationId == id) {
      MacPanel.incoming.value = null;
    }
  }

  void beginBrowserCapture() {
    // Clear the UI binding, never update or delete the old task.
    pendingUpdateTask.value = null;
    browserCaptureRequests.value++;
  }

  late AppLinks _appLinks;
  StreamSubscription<Uri>? _linkSubscription;

  @override
  void onReady() {
    super.onReady();

    _initDeepLinks().onError((error, stackTrace) =>
        logger.w("initDeepLinks error", error, stackTrace));

    _initWindows().onError((error, stackTrace) =>
        logger.w("initWindows error", error, stackTrace));

    if (Util.isDesktop()) {
      Get.put(NotificationService());
    }

    _initTray().onError(
        (error, stackTrace) => logger.w("initTray error", error, stackTrace));

    _initRpcServer().onError((error, stackTrace) =>
        logger.w("initRpcServer error", error, stackTrace));

    _initForegroundTask().onError((error, stackTrace) =>
        logger.w("initForegroundTask error", error, stackTrace));

    if (!Util.isIsolatedPreview) {
      _initTrackerUpdate().onError((error, stackTrace) =>
          logger.w("initTrackerUpdate error", error, stackTrace));
    }

    if (!Util.isIsolatedPreview) {
      _initLaunchAtStartup().onError((error, stackTrace) =>
          logger.w("initLaunchAtStartup error", error, stackTrace));
      _initCheckUpdate().onError((error, stackTrace) =>
          logger.w("initCheckUpdate error", error, stackTrace));
    }
  }

  @override
  void onClose() {
    _linkSubscription?.cancel();
    trayManager.removeListener(this);
    LibgopeedBoot.instance.stop();
  }

  @override
  void onWindowClose() async {
    final isPreventClose = await windowManager.isPreventClose();
    if (isPreventClose) {
      if (Util.isMacos()) {
        MacPanel.hide();
      } else {
        windowManager.hide();
      }
    }
  }

  // According to the system_manager document, make sure to call setState once on the onWindowFocus event.
  @override
  void onWindowFocus() {
    if (!Util.isMacos()) refresh();
  }

  @override
  void onTrayIconMouseDown() {
    if (Util.isMacos()) {
      MacPanel.toggle();
    } else {
      windowManager.show();
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu(bringAppToFront: true);
  }

  @override
  void onWindowMaximize() {
    Database.instance.saveWindowState(WindowStateEntity(isMaximized: true));
  }

  @override
  void onWindowUnmaximize() {
    Database.instance.saveWindowState(WindowStateEntity(isMaximized: false));
  }

  final _windowsResizeSave = Util.debounce(() async {
    if (Util.isMacos()) {
      await MacPanel.rememberSettingsSize();
      return;
    }
    final size = await windowManager.getSize();
    Database.instance.saveWindowState(
        WindowStateEntity(width: size.width, height: size.height));
  }, 500);

  @override
  void onWindowResize() {
    if (!Util.isMacos() || MacPanel.presentation.value == 'settings') {
      _windowsResizeSave();
    }
  }

  Future<void> _initDeepLinks() async {
    if (Util.isWeb()) {
      // For web, just show window
      return;
    }

    // Handle deep link
    _appLinks = AppLinks();

    // Handle link when app is in warm state (front or background)
    _linkSubscription = _appLinks.uriLinkStream.listen((uri) async {
      await _handleDeepLink(uri);
    });

    // Get initial link for cold start - this works after runApp()
    Uri? initialLink;
    try {
      initialLink = await _appLinks.getInitialLink();
    } catch (e) {
      // ignore errors
    }

    // Determine if window should be hidden
    // Priority 1: gopeed: URL scheme hidden parameter
    // Priority 2: Command line --hidden flag
    bool shouldHide = hiddenFromArgs;
    if (initialLink != null &&
        [AppIdentity.scheme, AppIdentity.legacyScheme]
            .contains(initialLink.scheme)) {
      shouldHide = initialLink.queryParameters["hidden"] == "true";
    }

    // Show window if not hidden (desktop only)
    if (Util.isDesktop() && !shouldHide) {
      if (Util.isMacos()) {
        await MacPanel.showPanel();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    }

    // On macOS app_links replays the initial URL on listen. The explicit
    // read above is only for the startup visibility flag on that platform.
    if (initialLink != null && !Util.isMacos()) {
      _handleDeepLink(initialLink);
    }

    // Handle shared media, e.g. shared link from browser
    if (Util.isMobile()) {
      () async {
        final handler = ShareHandlerPlatform.instance;

        handler.sharedMediaStream.listen((SharedMedia media) {
          if (media.content?.isNotEmpty == true) {
            final uri = Uri.parse(media.content!);
            // content uri will be handled by the app_links plugin
            if (uri.scheme != "content") {
              _handleDeepLink(uri);
            }
          }
        });

        final media = await handler.getInitialSharedMedia();
        if (media?.content?.isNotEmpty == true) {
          _handleDeepLink(Uri.parse(media!.content!));
        }
      }();
    }
  }

  Future<void> _initWindows() async {
    if (!Util.isDesktop()) {
      return;
    }
    windowManager.addListener(this);
  }

  Future<void> _initTray() async {
    if (!Util.isDesktop()) {
      return;
    }
    if (Util.isWindows()) {
      await trayManager.setIcon('assets/tray_icon/icon.ico');
    } else if (Util.isMacos()) {
      // AppKit owns the single status item. Reuse the commands below.
    } else if (Platform.environment.containsKey('FLATPAK_ID') ||
        Platform.environment.containsKey('SNAP')) {
      await trayManager.setIcon('com.gopeed.Gopeed');
    } else {
      await trayManager.setIcon('assets/tray_icon/icon.png');
    }
    final menu = Menu(items: [
      MenuItem(
        label: "show".tr,
        onClick: (menuItem) async => {
          if (Util.isMacos())
            await MacPanel.showPanel()
          else
            await windowManager.show(),
        },
      ),
      MenuItem.separator(),
      MenuItem(
        label: "create".tr,
        onClick: (menuItem) async => {
          if (Util.isMacos())
            await MacPanel.showPanel()
          else ...[
            await windowManager.show(),
            await Get.rootDelegate.offAndToNamed(Routes.CREATE)
          ],
        },
      ),
      MenuItem(
        label: "startAll".tr,
        onClick: (menuItem) async => {continueAllTasks(null)},
      ),
      MenuItem(
        label: "pauseAll".tr,
        onClick: (menuItem) async => {pauseAllTasks(null)},
      ),
      MenuItem(
        label: 'setting'.tr,
        onClick: (menuItem) async => {
          if (Util.isMacos())
            await MacPanel.showSettings()
          else ...[
            await windowManager.show(),
            await Get.rootDelegate.offAndToNamed(Routes.SETTING)
          ],
        },
      ),
      MenuItem.separator(),
      MenuItem(
        label: '${"version".tr}（${packageInfo.version}）',
      ),
      MenuItem.separator(),
      MenuItem(
        label: 'exit'.tr,
        onClick: (menuItem) async {
          try {
            await LibgopeedBoot.instance.stop();
          } catch (e) {
            logger.w("libgopeed stop fail", e);
          }
          windowManager.destroy();
        },
      ),
    ]);
    if (Util.isMacos()) {
      if (await MacPanel.installMenu(menu)) return;
      await trayManager.setIcon('assets/tray_icon/icon_mac.png', isTemplate: true);
    }
    if (!Util.isLinux()) {
      // Linux seems not support setToolTip, refer to: https://github.com/GopeedLab/gopeed/issues/241
      await trayManager.setToolTip('kownload');
    }
    await trayManager.setContextMenu(menu);
    trayManager.addListener(this);
  }

  Future<void> _initRpcServer() async {
    if (!Util.isDesktop()) {
      return;
    }
    try {
      final browserRpc = _browserRpc = BrowserSubmissionRpc(
        beginBrowserCapture: beginBrowserCapture,
        onBrowserCaptureCompleted: browserCaptureCompleted,
        capturePreferences: (clientId, browser) {
          final client = browserIntegration.clients
              .where((c) => c.id == clientId && c.browser == browser)
              .firstOrNull;
          return client == null
              ? null
              : {
                  'enabled': client.preferences.captureEnabled,
                  'confirm': client.preferences.confirmDownloads,
                };
        },
        send: (body, operationId, budget) => forwardBrowserRequest(
          body,
          operationId: operationId,
          receiveTimeout: budget,
          preserveStatus: true,
        ),
        showCreate: (params) async {
          final task = CreateTask.fromJson(params);
          if (Util.isMacos()) {
            await MacPanel.showPanel(task: task);
            return;
          }
          await windowManager.show();
          _handleToCreate0(task);
        },
        showConfirmation: (params, operationId, browserCapture) async {
          final task = CreateTask.fromJson(params)
            ..browserOperationId = operationId
            ..browserCapture = browserCapture;
          if (Util.isMacos()) {
            await MacPanel.showPanel(task: task);
          } else {
            await windowManager.show();
            _handleToCreate0(task);
          }
        },
        log: (event) => logger.i(jsonEncode(event)),
        showResult: (ids, error) async {
          if (!Util.isMacos() || !MacOnboarding.completed) return;
          if (Get.isRegistered<MacTaskListController>()) {
            unawaited(Get.find<MacTaskListController>().getTasksState());
          }
          await MacPanel.showTaskResult(ids, error);
        },
      );
      final identityRpc = AppIdentityRpc(
        socket: await Util.homePathJoin(AppIdentity.hostSocket),
        preview: Util.isIsolatedPreview,
      );
      final mediaPath = MediaPathSubmission(
        claim: browserIntegration.media.claimPathCreate,
        ready: () => !Util.isMacos() || MacOnboarding.completed,
      );
      await startRpcServer({
        "/identity": identityRpc.handle,
        if (Util.isMacos()) "/batchPreview": batchPreviewInbox.handle,
        "/create": (ctx) async {
          final params = await ctx.readJSON();
          if (browserIntegration.media.hasPendingPathCreate &&
              (params['req'] as Map?)?['protocol'] == 'media') {
            final reply = BrowserRpcReply.failure(
                ctx.request.headers[operationHeader]?.firstOrNull,
                'path_confirmation_required',
                status: 409);
            await ctx.writeJSON(reply.body, statusCode: reply.status);
            return;
          }
          return browserRpc.handle(
            ctx,
            create: true,
            forceCaptureConfirmation:
                Util.isMacos() && !MacOnboarding.completed,
            forceConfirmation: pendingUpdateTask.value != null ||
                (Util.isMacos() && !MacOnboarding.completed),
          );
        },
        "/mediaPathCreate": (ctx) => mediaPath.handle(ctx, create: true),
        "/mediaPathQuery": (ctx) => mediaPath.handle(ctx, create: false),
        "/forward": (ctx) => browserRpc.handle(ctx, create: false),
        "/browser": browserIntegration.handle,
      });
    } catch (e) {
      logger.w("start rpc server fail", e, StackTrace.current);
    }
  }

  /// The native host has a 60-second deadline. Do not leave a task submission
  /// pending while the user reads the tutorial, then create it after a timeout.
  Future<Response> forwardBrowserRequest(Map<String, dynamic> body,
      {String? operationId,
      Duration? receiveTimeout,
      bool preserveStatus = false}) async {
    final method = (body['method'] as String?)?.toUpperCase() ?? 'GET';
    final target = (body['path'] as String?) ?? '/';
    final endpoint = Uri.tryParse(target)?.path.replaceAll(RegExp(r'/+$'), '');
    if (Util.isMacos() &&
        method == 'POST' &&
        const {'/tasks', '/tasks/batch', '/api/v1/tasks', '/api/v1/tasks/batch'}
            .contains(endpoint) &&
        !MacOnboarding.completed) {
      unawaited(_showIncomingDownloadSetup());
      throw StateError('请先在 kownload 完成首次设置，再回到网页点击下载。');
    }
    return forward(target,
        method: method,
        data: body['data'],
        queryParameters: body['query'] as Map<String, dynamic>?,
        operationId: operationId,
        receiveTimeout: receiveTimeout,
        preserveStatus: preserveStatus);
  }

  Future<void> _showIncomingDownloadSetup() async {
    try {
      await MacPanel.showPanel();
      await WidgetsBinding.instance.endOfFrame;
      final context = Get.context;
      if (context != null && context.mounted) {
        await MacOnboarding.show(context);
      }
    } catch (_) {
      MacPanel.notice.value = '暂时无法打开使用引导，请从设置重新打开。';
    }
  }

  Future<void> _initForegroundTask() async {
    if (!Util.isMobile()) {
      return;
    }

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'gopeed_service',
        channelName: 'kownload Background Service',
        channelImportance: NotificationChannelImportance.LOW,
        showWhen: true,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: const ForegroundTaskOptions(
        interval: 5000,
        isOnceEvent: false,
        autoRunOnBoot: true,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );

    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.restartService();
    } else {
      FlutterForegroundTask.startService(
        notificationTitle: "serviceTitle".tr,
        notificationText: "serviceText".tr,
        notificationIcon: const NotificationIconData(
          resType: ResourceType.mipmap,
          resPrefix: ResourcePrefix.ic,
          name: 'launcher',
        ),
      );
    }
  }

  Future<void> _handleDeepLink(Uri uri) async {
    if ([AppIdentity.scheme, AppIdentity.legacyScheme].contains(uri.scheme)) {
      // gopeed:///create?params=eyJyZXEiOnsidXJsIjoiaHR0cHM6Ly9leGFtcGxlLmNvbS9maWxlLnR4dCJ9fQ==
      if (uri.path == "/create") {
        final params = uri.queryParameters["params"];
        if (params?.isNotEmpty == true) {
          _handleToCreate(params!);
          return;
        }
        if (Util.isMacos()) {
          await MacPanel.showPanel();
        } else {
          Get.rootDelegate.offAndToNamed(Routes.CREATE);
        }
        return;
      }
      // gopeed:///extension?params=eyJ1cmwiOiJodHRwczovL2dpdGh1Yi5jb20vbW9ua2V5V2llL2dvcGVlZC1leHRlbnNpb24tYmlsaWJpbGkiLCJkZXZNb2RlIjpmYWxzZX0=
      if (uri.path == "/extension") {
        final params = uri.queryParameters["params"];
        if (params?.isNotEmpty == true) {
          _handleToExtension(params!);
          return;
        }
        if (Util.isMacos()) {
          await MacPanel.showSettings(section: 'advanced');
        } else {
          Get.rootDelegate.offAndToNamed(Routes.EXTENSION);
        }
        return;
      }
      Get.rootDelegate.offAndToNamed(Routes.HOME);
      return;
    }

    String path;
    if (uri.scheme == "magnet" ||
        uri.scheme == "http" ||
        uri.scheme == "https") {
      path = uri.toString();
    } else if (uri.scheme == "file") {
      path = Util.isMacos() && uri.path.toLowerCase().endsWith('.torrent')
          ? uri.toString()
          : Util.isWindows() ? Uri.decodeFull(uri.path.substring(1)) : uri.path;
    } else {
      path = (await toFile(uri.toString())).path;
    }
    if (Util.isMacos()) {
      await MacPanel.showPanel(task: CreateTask(req: Request(url: path)));
    } else {
      Get.rootDelegate.offAndToNamed(Routes.REDIRECT,
          arguments: RedirectArgs(Routes.CREATE,
              arguments: CreateTask(req: Request(url: path))));
    }
  }

  String runningAddress() {
    if (startConfig.value.network == 'unix') {
      return startConfig.value.address;
    }
    return '${startConfig.value.address.split(':').first}:$runningPort';
  }

  Future<StartConfig> _initDefaultStartConfig() async {
    if (Util.isMacos()) {
      await ensureManagedIpcDirectory(storageRoot: Util.getStorageDir());
    }
    if (_defaultStartConfig != null) {
      return _defaultStartConfig!;
    }
    _defaultStartConfig = StartConfig();
    if (!Util.supportUnixSocket()) {
      // not support unix socket, use tcp
      _defaultStartConfig!.network = "tcp";
      _defaultStartConfig!.address = "127.0.0.1:0";
    } else {
      _defaultStartConfig!.network = "unix";
      _defaultStartConfig!.address = Util.isIsolatedPreview || Util.isMacos()
          ? path.join(Util.getStorageDir(),
              Util.isMacos() ? AppIdentity.apiSocket : unixSocketPath)
          : "${(await getTemporaryDirectory()).path}/$unixSocketPath";
    }
    _defaultStartConfig!.apiToken = '';
    if (Util.isMacos()) {
      if (utf8.encode(_defaultStartConfig!.address).length >= 104) {
        throw StateError('IPC 路径过长，请使用更短的数据目录');
      }
    }
    return _defaultStartConfig!;
  }

  Future<StartConfig> loadStartConfig() async {
    final defaultCfg = await _initDefaultStartConfig();
    final saveCfg = resolveLocalServerConfig(
      defaults: StartConfigEntity(
          network: defaultCfg.network,
          address: defaultCfg.address,
          apiToken: defaultCfg.apiToken),
      saved: Util.isIsolatedPreview ? null : Database.instance.getStartConfig(),
      legacyUnixAddress: Util.isMacos()
          ? path.join((await getTemporaryDirectory()).path, unixSocketPath)
          : defaultCfg.address,
      additionalLegacyUnixAddresses: Util.isMacos()
          ? [
              path.join(Util.getStorageDir(), unixSocketPath),
              path.join(
                  Platform.environment['HOME']!,
                  'Library',
                  'Application Support',
                  AppIdentity.legacyBundleId,
                  unixSocketPath),
            ]
          : const [],
    );
    startConfig.value.network = saveCfg.network;
    startConfig.value.address = saveCfg.address;
    startConfig.value.apiToken = saveCfg.apiToken;
    return startConfig.value;
  }

  Future<DownloaderConfig> loadDownloaderConfig() async {
    try {
      downloaderConfig.value = await getConfig();
    } catch (e) {
      logger.w("load downloader config fail", e, StackTrace.current);
      downloaderConfig.value = DownloaderConfig();
    }
    await _initDownloaderConfig();
    return downloaderConfig.value;
  }

  Future<void> trackerUpdate() async {
    final btExtConfig = downloaderConfig.value.extra.bt;
    final result = <String>[];
    for (var u in btExtConfig.trackerSubscribeUrls) {
      final cdns = allTrackerSubscribeUrlCdns[u];
      if (cdns == null) {
        continue;
      }
      try {
        final trackers =
            await Util.anyOk(cdns.map((cdn) => _fetchTrackers(cdn)));
        result.addAll(trackers);
      } catch (e) {
        logger.w("subscribe trackers fail, url: $u", e);
        return;
      }
    }
    btExtConfig.subscribeTrackers.clear();
    btExtConfig.subscribeTrackers.addAll(result);
    downloaderConfig.update((val) {
      val!.extra.bt.lastTrackerUpdateTime = DateTime.now();
    });
    refreshTrackers();

    await saveConfig();
  }

  refreshTrackers() {
    final btConfig = downloaderConfig.value.protocolConfig.bt;
    final btExtConfig = downloaderConfig.value.extra.bt;
    btConfig.trackers.clear();
    btConfig.trackers.addAll(btExtConfig.subscribeTrackers);
    btConfig.trackers.addAll(btExtConfig.customTrackers);
    // remove duplicate
    btConfig.trackers.toSet().toList();
  }

  Future<void> _initTrackerUpdate() async {
    final btExtConfig = downloaderConfig.value.extra.bt;
    final lastUpdateTime = btExtConfig.lastTrackerUpdateTime;
    // if last update time is null or more than 1 day, update trackers
    if (btExtConfig.autoUpdateTrackers &&
        (lastUpdateTime == null ||
            lastUpdateTime.difference(DateTime.now()).inDays < 0)) {
      try {
        await trackerUpdate();
      } catch (e) {
        logger.w("tracker update fail", e);
      }
    }
  }

  Future<List<String>> _fetchTrackers(String subscribeUrl) async {
    final resp = await proxyRequest(subscribeUrl);
    if (resp.statusCode != 200) {
      throw Exception(
          'Failed to get trackers, status code: ${resp.statusCode}');
    }
    if (resp.data == null || resp.data!.isEmpty) {
      throw Exception('Failed to get trackers, data is null');
    }
    const ls = LineSplitter();
    return ls.convert(resp.data!).where((e) => e.isNotEmpty).toList();
  }

  _initDownloaderConfig() async {
    final config = downloaderConfig.value;
    final extra = config.extra;
    if (extra.themeMode.isEmpty) {
      extra.themeMode =
          Util.isMacos() ? ThemeMode.system.name : ThemeMode.dark.name;
    }
    if (extra.locale.isEmpty) {
      final systemLocale = getLocaleKey(PlatformDispatcher.instance.locale);
      extra.locale = messages.keys.containsKey(systemLocale)
          ? systemLocale
          : getLocaleKey(fallbackLocale);
    }
    if (extra.bt.trackerSubscribeUrls.isEmpty) {
      // default select all tracker subscribe urls
      extra.bt.trackerSubscribeUrls.addAll(allTrackerSubscribeUrls);
    }

    final proxy = config.proxy;
    if (proxy.scheme.isEmpty) {
      proxy.scheme = 'http';
    }

    if (config.downloadDir.isEmpty) {
      if (Util.isDesktop()) {
        config.downloadDir = (await getDownloadsDirectory())?.path ?? "./";
      } else if (Util.isAndroid()) {
        config.downloadDir = (await getExternalStorageDirectory())?.path ??
            (await getApplicationDocumentsDirectory()).path;
      } else if (Util.isIOS()) {
        config.downloadDir = (await getApplicationDocumentsDirectory()).path;
      } else {
        config.downloadDir = './';
      }
    }

    // Initialize default download categories if empty
    if (extra.downloadCategories.isEmpty) {
      _initDefaultDownloadCategories();
    }

    // Initialize default GitHub mirrors if empty
    if (extra.githubMirror.mirrors.isEmpty) {
      _initDefaultGithubMirrors();
    }
  }

  void _initDefaultDownloadCategories() {
    final extra = downloaderConfig.value.extra;
    final downloadDir = downloaderConfig.value.downloadDir;

    // Add default built-in categories with i18n keys
    // No need to set initial name value, it will be retrieved via nameKey
    extra.downloadCategories = [
      DownloadCategory(
        name: '',
        path: path.join(downloadDir, 'Music'),
        isBuiltIn: true,
        nameKey: 'categoryMusic',
      ),
      DownloadCategory(
        name: '',
        path: path.join(downloadDir, 'Video'),
        isBuiltIn: true,
        nameKey: 'categoryVideo',
      ),
      DownloadCategory(
        name: '',
        path: path.join(downloadDir, 'Document'),
        isBuiltIn: true,
        nameKey: 'categoryDocument',
      ),
      DownloadCategory(
        name: '',
        path: path.join(downloadDir, 'Program'),
        isBuiltIn: true,
        nameKey: 'categoryProgram',
      ),
    ];
  }

  void _initDefaultGithubMirrors() {
    final extra = downloaderConfig.value.extra;

    // Add default built-in GitHub mirrors
    extra.githubMirror.mirrors = [
      GithubMirror(
        type: GithubMirrorType.jsdelivr,
        url: 'https://fastly.jsdelivr.net/gh',
        isBuiltIn: true,
      ),
      GithubMirror(
        type: GithubMirrorType.ghProxy,
        url: 'https://fastgit.cc',
        isBuiltIn: true,
      ),
    ];
  }

  Future<void> _initLaunchAtStartup() async {
    if (!Util.isWindows() && !Util.isLinux()) {
      return;
    }
    launchAtStartup.setup(
        appName: packageInfo.appName,
        appPath: Platform.resolvedExecutable,
        args: ['--${StartupArgs.flagHidden}']);
    autoStartup.value = await launchAtStartup.isEnabled();
  }

  Future<void> _initCheckUpdate() async {
    // Check if auto check update is enabled
    if (!downloaderConfig.value.extra.notifyWhenNewVersion) {
      return;
    }

    final versionInfo = await checkUpdate();
    if (versionInfo != null) {
      await showUpdateDialog(Get.context!, versionInfo);
    }
  }

  /// Save only next-launch API settings. Keep the current engine options and
  /// object identity; this does not submit DownloaderConfig or restart the core.
  Future<void> saveStartConfig() async {
    await Database.instance.saveStartConfig(StartConfigEntity(
        network: startConfig.value.network,
        address: startConfig.value.address,
        apiToken: startConfig.value.apiToken));
  }

  Future<void> saveConfig() async {
    await saveStartConfig();
    await putConfig(downloaderConfig.value);
  }

  Map<String, dynamic> _decodeParams(String params) {
    final safeParams = params.replaceAll('"', "").replaceAll(" ", "+");
    final paramsJson =
        String.fromCharCodes(base64Decode(base64.normalize(safeParams)));
    return jsonDecode(paramsJson);
  }

  _handleToCreate(String params) {
    final createTaskParams = CreateTask.fromJson(_decodeParams(params));
    _handleToCreate0(createTaskParams);
  }

  _handleToCreate0(CreateTask createTaskParams) {
    if (Util.isMacos()) {
      MacPanel.showPanel(task: createTaskParams);
      return;
    }
    Get.rootDelegate.offAndToNamed(Routes.REDIRECT,
        arguments: RedirectArgs(Routes.CREATE, arguments: createTaskParams));
  }

  _handleToExtension(String params) {
    final installExtension = InstallExtension.fromJson(_decodeParams(params));
    if (Util.isMacos()) {
      MacPanel.showSettings(section: 'advanced').then((_) {
        Get.rootDelegate.toNamed(Routes.EXTENSION, arguments: installExtension);
      });
      return;
    }
    Get.rootDelegate.offAndToNamed(Routes.REDIRECT,
        arguments: RedirectArgs(Routes.EXTENSION, arguments: installExtension));
  }
}
