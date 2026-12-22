import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:gopeed/app/modules/app/controllers/app_controller.dart';
import 'package:gopeed/api/model/downloader_config.dart';
import 'package:gopeed/api/model/media_tools_status.dart';
import 'package:gopeed/core/common/start_config.dart';
import 'package:gopeed/app/modules/extension/controllers/extension_controller.dart';
import 'package:gopeed/app/modules/extension/views/extension_view.dart';
import 'package:gopeed/app/modules/setting/controllers/setting_controller.dart';
import 'package:gopeed/app/modules/setting/views/setting_view.dart';
import 'package:gopeed/app/routes/app_pages.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/identity/browser_connection.dart';
import 'package:gopeed/identity/app_identity.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:gopeed/macos/mac_onboarding.dart';
import 'package:gopeed/macos/mac_appearance.dart';
import 'package:gopeed/macos/mac_shell.dart';
import 'package:gopeed/macos/mac_theme.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/util/package_info.dart';
import 'package:gopeed/util/util.dart';

import 'support/onboarding_check_fixture.dart';

const _mediaToolsFixture = MediaToolsStatus(
    ytDlp: MediaToolStatus(MediaToolState.ready,
        setting: '/custom/resolver',
        path: '/daemon/configured-yt-dlp',
        defaultPath: '/daemon/default-yt-dlp',
        version: '2026.10.26',
        enabled: true,
        custom: true),
    ffmpeg: MediaToolStatus(MediaToolState.missing),
    node: MediaToolStatus(MediaToolState.inactive),
    bridge: MediaBridgeStatus(MediaToolState.unsupported));

ManifestEvidence _manifest(String name, String owner) => ManifestEvidence(name,
    present: owner != 'missing',
    schemaValid: owner != 'missing' && owner != 'unknown',
    allowedOrigin: owner == 'this_app',
    owner: owner,
    executable: owner == 'this_app' ? 'current_asset' : 'unavailable');
BrowserConnectionReport _report(String browser,
        {String owner = 'missing',
        String alias = 'foreign',
        List<String> issues = const []}) =>
    BrowserConnectionReport(browser, _manifest(AppIdentity.hostName, owner),
        _manifest(AppIdentity.legacyHostName, alias),
        issues: issues);

class _App extends AppController {
  @override
  void onReady() {}
  @override
  void onClose() {}

  bool failSave = false;
  Completer<void>? holdSave;
  final savedConfigs = <Map<String, dynamic>>[];
  final savedStarts = <Map<String, String>>[];
  final trackerRequests = <List<String>>[];
  bool failTracker = false;
  Completer<void>? trackerGate;
  bool produceTrackerResult = false;

  @override
  Future<void> trackerUpdate() async {
    trackerRequests
        .add(List.of(downloaderConfig.value.extra.bt.trackerSubscribeUrls));
    if (failTracker) throw StateError('fixture update failed');
    final captured = downloaderConfig.value.extra.bt;
    await trackerGate?.future;
    if (produceTrackerResult) {
      captured.subscribeTrackers = ['fresh-auto'];
      captured.lastTrackerUpdateTime = DateTime.utc(2026, 1, 2);
      downloaderConfig.value.protocolConfig.bt.trackers = [
        ...captured.subscribeTrackers,
        ...captured.customTrackers
      ];
      await saveConfig();
    }
  }

  Completer<void>? holdStartSave;

  @override
  Future<void> saveStartConfig() async {
    savedStarts.add({
      'network': startConfig.value.network,
      'address': startConfig.value.address,
      'apiToken': startConfig.value.apiToken
    });
    if (failSave) throw StateError('fixture preference write failed');
    await holdStartSave?.future;
  }

  @override
  Future<void> saveConfig() async {
    savedConfigs.add(jsonDecode(jsonEncode(downloaderConfig.value.toJson()))
        as Map<String, dynamic>);
    if (failSave) throw StateError('service unavailable');
    final hold = holdSave;
    holdSave = null;
    await hold?.future;
  }
}

class _PolicyStart extends StartConfig {
  final policy = 'fixture-policy-must-survive';
}

class _Extensions extends ExtensionController {
  @override
  Future<void> loadInitialData() async {}
}

class _Settings extends SettingController {
  @override
  void fetchLatestVersion() {}
}

class _Box extends Fake implements Box {
  final _storedValues = <dynamic, dynamic>{};

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _storedValues[key] ?? defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    _storedValues[key] = value;
  }
}

Future<_App> _mountSettings(WidgetTester tester, String section,
    {bool shell = false,
    Future<void> Function(String)? webhookTest,
    Future<MediaToolsStatus> Function()? mediaToolsProbe}) async {
  await tester.binding.setSurfaceSize(const Size(900, 700));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  Database.instance.box = _Box();
  packageInfo = PackageInfo(
      appName: 'kownload',
      packageName: 'com.gopeed.gopeed',
      version: 'test',
      buildNumber: '1');
  final app = _App();
  app.downloaderConfig.value.downloadDir = '/downloads';
  app.downloaderConfig.value.maxRunning = 3;
  app.downloaderConfig.value.archive.autoExtract = false;
  app.downloaderConfig.value.protocolConfig.media.ytDlpPath =
      '/custom/resolver';
  app.downloaderConfig.value.protocolConfig.http.userAgent = 'preserved-agent';
  app.downloaderConfig.value.protocolConfig.netdisk = {'connections': 7};
  app.downloaderConfig.value.extra.themeMode = 'system';
  app.downloaderConfig.value.extra.locale = 'en_US';
  app.startConfig.value.network = 'tcp';
  app.startConfig.value.address = '127.0.0.1:9999';
  app.startConfig.value.apiToken = '';
  Get.put<AppController>(app);
  Get.put<SettingController>(_Settings());
  MacPanel.settingsSection.value = section;
  MacPanel.presentation.value = 'settings';
  Widget settings() {
    final view = SettingView(
        webhookTest: webhookTest, mediaToolsProbe: mediaToolsProbe);
    return shell ? MacShell(selectedIndex: 2, child: view) : view;
  }

  await tester.pumpWidget(
      GetMaterialApp.router(theme: macTheme(Brightness.light), getPages: [
    GetPage(name: '/', page: settings),
    GetPage(name: Routes.SETTING, page: settings),
    GetPage(
        name: Routes.EXTENSION,
        page: () => const ExtensionView(),
        binding:
            BindingsBuilder(() => Get.put<ExtensionController>(_Extensions()))),
  ]));
  await tester.pumpAndSettle();
  return app;
}

Future<void> _reveal(WidgetTester tester, String text) async {
  final finder = find.text(text);
  await tester.scrollUntilVisible(finder, 220,
      scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
}

/// Stands in for the host's stored Dock choice (UserDefaults): it outlives
/// the settings view the way the choice outlives a restart.
void _dockHost(Map<String, bool> stored,
    {bool refuse = false, List<MethodCall>? calls}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(MacPanel.channel, (call) async {
    calls?.add(call);
    switch (call.method) {
      case 'getShowInDock':
        return stored['ShowInDock'] ?? false;
      case 'setShowInDock':
        if (refuse) return stored['ShowInDock'] ?? false;
        final show = (call.arguments as Map)['show'] as bool;
        stored['ShowInDock'] = show;
        return show;
    }
    return null;
  });
}

Finder _dockSwitch() => find.descendant(
    of: find
        .ancestor(of: find.text('在程序坞中显示 kownload'), matching: find.byType(Row))
        .first,
    matching: find.byType(Switch));

bool _dockShown(WidgetTester tester) =>
    tester.widget<Switch>(_dockSwitch()).value;

void main() {
  setUp(() {
    Get.testMode = true;
    // Settings must never read or write the real browser directories.
    BrowserConnection.routes =
        () async => throw StateError('combined presentation forbidden');
    BrowserConnection.connect =
        () async => throw StateError('combined registration forbidden');
    BrowserConnection.inspect = (browser) async => _report(browser);
    BrowserConnection.connectOne = (browser,
            {bool legacyCompatibility = false}) async =>
        throw StateError('unexpected registration');
    BrowserConnection.restoreOne = (browser,
            {String hostName = AppIdentity.hostName}) async =>
        throw StateError('unexpected restore');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (call) async => null);
  });
  tearDown(() {
    BrowserConnection.routes = browserRoutes;
    BrowserConnection.connect = connectBrowsers;
    BrowserConnection.inspect = inspectBrowser;
    BrowserConnection.connectOne = connectBrowser;
    BrowserConnection.restoreOne = restoreBrowser;
    Get.reset();
    Get.routerDelegate = null;
    Get.routeInformationParser = null;
    MacPanel.settingsSection.value = 'general';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, null);
  });

  Future<void> openEditor(WidgetTester tester, String section) async {
    final button = find.byKey(ValueKey('settings-$section'));
    if (button.evaluate().isEmpty) {
      await _reveal(tester, '协议、媒体与代理');
      await tester.tap(find.text('协议、媒体与代理'));
      await tester.pumpAndSettle();
    }
    await tester.scrollUntilVisible(
      button,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('settings-editor-$section')), findsOneWidget);
  }

  Finder field(String label) => find.descendant(
        of: find
            .ancestor(of: find.text(label), matching: find.byType(Row))
            .first,
        matching: find.byType(TextField),
      );

  testWidgets(
    'ordinary navigation opens media editor; cancel keeps config; save preserves unknown protocols',
    (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, 'general',
          shell: true, mediaToolsProbe: () async => _mediaToolsFixture);
      final protocol = app.downloaderConfig.value.protocolConfig.toJson();
      protocol['futureProvider'] = {
        'value': [1, null, true],
      };
      protocol['media']['futureMedia'] = {'mode': 'keep'};
      app.downloaderConfig.value.protocolConfig = ProtocolConfig.fromJson(
        protocol,
      );
      final before = app.downloaderConfig.value.toJson();
      await tester.tap(find.text('下载').first);
      await tester.pumpAndSettle();
      await openEditor(tester, 'media');
      Finder resolver() => find.byWidgetPredicate(
            (w) => w is TextField && w.controller?.text == '/custom/resolver',
          );
      await tester.enterText(resolver(), '/edited/resolver');
      await tester.pumpAndSettle();
      expect(find.text('/daemon/configured-yt-dlp'), findsOneWidget);
      expect(
          find.text('限定域请求头与共享恢复桥 · 需要使用绝对 Python 解释器的 yt-dlp 入口'),
          findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(app.savedConfigs, isEmpty);
      expect(app.downloaderConfig.value.toJson(), before);
      await openEditor(tester, 'media');
      await tester.enterText(resolver(), '/saved/resolver');
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(app.savedConfigs, hasLength(1));
      final saved = app.savedConfigs.single;
      expect(saved['protocolConfig']['media']['ytDlpPath'], '/saved/resolver');
      expect(saved['protocolConfig']['media']['futureMedia'], {'mode': 'keep'});
      expect(saved['protocolConfig']['futureProvider'], {
        'value': [1, null, true],
      });
      expect(saved['protocolConfig']['netdisk'], {'connections': 7});
      expect(saved['protocolConfig']['http']['userAgent'], 'preserved-agent');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('media tool failure is unknown, while choose and reset edit draft',
      (tester) async {
    if (!Platform.isMacOS) return;
    var calls = 0;
    final app =
        await _mountSettings(tester, 'download', mediaToolsProbe: () async {
      if (calls++ == 0) throw StateError('fixture offline');
      return _mediaToolsFixture;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (call) async =>
            call.method == 'chooseFiles' ? ['/selected/new-tool'] : null);
    await openEditor(tester, 'media');
    expect(find.text('无法取得下载服务的工具状态。'), findsOneWidget);
    expect(find.text('未找到'), findsNothing);
    await tester.tap(find.text('重新检测'));
    await tester.pumpAndSettle();
    final resolver = find.byKey(const ValueKey('media-path-yt-dlp'));
    final choose = find.text('选择 yt-dlp…');
    final reset = find.text('恢复 yt-dlp 默认');
    await tester.ensureVisible(choose);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(resolver).controller!.text, '/selected/new-tool');
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(resolver).controller!.text,
        '/daemon/default-yt-dlp');
    expect(find.text('/daemon/configured-yt-dlp'), findsOneWidget);
    expect(app.savedConfigs, isEmpty);
  });

  for (final section in ['http', 'bt', 'ed2k']) {
    testWidgets(
      'ordinary download navigation edits and saves $section settings',
      (tester) async {
        if (!Platform.isMacOS) return;
        final app = await _mountSettings(tester, 'general', shell: true);
        final before = app.downloaderConfig.value.protocolConfig.toJson();
        await tester.tap(find.text('下载').first);
        await tester.pumpAndSettle();
        await openEditor(tester, section);
        final label = section == 'http'
            ? 'User-Agent'
            : section == 'bt'
                ? 'port'
                : 'ed2kTcpPort';
        await tester.enterText(
          field(label),
          section == 'http' ? 'edited-agent' : '12345',
        );
        await tester.tap(find.text('保存').last);
        await tester.pumpAndSettle();
        final saved = app.savedConfigs.single['protocolConfig'];
        expect(
          saved[section][section == 'http' ? 'userAgent' : 'listenPort'],
          section == 'http' ? 'edited-agent' : 12345,
        );
        expect(saved['media'], before['media']);
        expect(saved['netdisk'], before['netdisk']);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'proxy editor saves only its draft and extension management remains reachable',
    (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, 'general', shell: true);
      final original = app.downloaderConfig.value.protocolConfig.toJson();
      await tester.tap(find.text('下载').first);
      await tester.pumpAndSettle();
      await openEditor(tester, 'proxy');
      expect(tester.takeException(), isNull, reason: 'proxy open layout');
      await tester.tap(find.text('proxy').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<ProxyModeEnum>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('customProxy').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'custom proxy layout');
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('HTTP').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'server'),
        '127.0.0.1',
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'port'),
        '7890',
      );
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'proxy save layout');
      expect(app.savedConfigs.single['proxy']['host'], '127.0.0.1:7890');
      expect(app.savedConfigs.single['protocolConfig'], original);
      final button = find.byKey(const ValueKey('settings-extensions'));
      await tester.scrollUntilVisible(
        button,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(ExtensionView), findsOneWidget);
      expect(app.savedConfigs, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed section save keeps draft for retry and cancel restores live values',
    (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, 'download');
      await openEditor(tester, 'http');
      await tester.enterText(field('User-Agent'), 'retry-agent');
      app.failSave = true;
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(find.text('更改尚未保存，请检查下载服务后重试。'), findsOneWidget);
      expect(
        app.downloaderConfig.value.protocolConfig.http.userAgent,
        'preserved-agent',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is TextField && w.controller?.text == 'retry-agent',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(
        app.downloaderConfig.value.protocolConfig.http.userAgent,
        'preserved-agent',
      );
      expect(app.savedConfigs, hasLength(1));
      await openEditor(tester, 'http');
      await tester.enterText(field('User-Agent'), 'saved-after-retry');
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      app.failSave = false;
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-editor-http')), findsNothing);
      expect(
        app.downloaderConfig.value.protocolConfig.http.userAgent,
        'saved-after-retry',
      );
      expect(app.savedConfigs, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  Future<String> apiStorage(WidgetTester tester) async {
    final root = Directory('/tmp').createTempSync('settings-api-review-');
    await tester.runAsync(() => Util.initStorageDir(previewStorage: root.path));
    addTearDown(() async {
      await Util.initStorageDir();
      await root.delete(recursive: true);
    });
    return '${root.path}/${AppIdentity.apiSocket}';
  }

  Future<void> selectApiProtocol(WidgetTester tester, String label) async {
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> nestedEntry(WidgetTester tester, String value,
      {bool chooseScript = false}) async {
    await tester.tap(find.widgetWithText(OutlinedButton, 'add').last);
    await tester.pumpAndSettle();
    if (chooseScript) {
      await tester.tap(find.byIcon(Icons.folder_open).last);
      await tester.pumpAndSettle();
    } else {
      final nested = find.byType(AlertDialog).last;
      await tester.enterText(
          find
              .descendant(of: nested, matching: find.byType(TextFormField))
              .last,
          value);
    }
    await tester.tap(find.text('confirm').last);
    await tester.pumpAndSettle();
  }

  for (final scheme in ['https', 'future-proxy']) {
    testWidgets('remaining proxy preserves existing $scheme selection',
        (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, 'download');
      app.downloaderConfig.value.proxy
        ..proxyMode = ProxyModeEnum.customProxy
        ..scheme = scheme;
      await openEditor(tester, 'proxy');
      await tester.tap(find.text('proxy').last);
      await tester.pumpAndSettle();
      final dropdown = tester.widget<DropdownButtonFormField<String>>(
          find.byType(DropdownButtonFormField<String>));
      expect(dropdown.initialValue, scheme == 'https' ? scheme : null);
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(app.savedConfigs.single['proxy']['scheme'], scheme);
      expect(app.downloaderConfig.value.proxy.scheme, scheme);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'remaining settings API saves three fields on the same current start object',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'general', shell: true);
    final current = _PolicyStart()
      ..network = 'tcp'
      ..address = '127.0.0.1:9999'
      ..apiToken = 'fixture-original';
    app.startConfig.value = current;
    final json = app.downloaderConfig.value.protocolConfig.toJson();
    json['futureProvider'] = {
      'unknown': [1, null, 'kept']
    };
    json['http']['futureHttp'] = {'rule': false};
    app.downloaderConfig.value.protocolConfig = ProtocolConfig.fromJson(json);
    final original = app.downloaderConfig.value.toJson();
    await tester.tap(find.text('下载').first);
    await tester.pumpAndSettle();
    await openEditor(tester, 'api');
    await tester.tap(find.text('protocol').last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'IP'), '127.0.0.2');
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'port'), '0');
    await tester.pumpAndSettle();
    await tester.enterText(field('apiToken'), 'fixture-new');
    expect(tester.widget<TextField>(field('apiToken')).obscureText, isTrue);
    expect(app.savedConfigs, isEmpty);
    expect(current.address, '127.0.0.1:9999');
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(app.savedStarts, isEmpty);
    expect(current.apiToken, 'fixture-original');
    await openEditor(tester, 'api');
    await tester.enterText(field('apiToken'), 'fixture-saved');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.savedStarts, [
      {
        'network': 'tcp',
        'address': '127.0.0.1:9999',
        'apiToken': 'fixture-saved'
      }
    ]);
    expect(identical(app.startConfig.value, current), isTrue);
    expect(current.policy, 'fixture-policy-must-survive');
    expect(app.savedConfigs, isEmpty);
    expect(app.downloaderConfig.value.toJson(), original);
    expect(app.trackerRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'remaining settings API failure restores current values and keeps retry draft',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final unixAddress = await apiStorage(tester);
    final current = app.startConfig.value;
    final original = (current.network, current.address, current.apiToken);
    await openEditor(tester, 'api');
    await tester.enterText(field('apiToken'), 'fixture-retry');
    await tester.tap(find.text('protocol').last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'IP'), '127.0.0.9');
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'port'), '12345');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unix').last);
    await tester.pumpAndSettle();
    app.failSave = true;
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect((current.network, current.address, current.apiToken), original);
    expect(identical(current, app.startConfig.value), isTrue);
    expect(find.text('启动设置保存未完成，请重试。'), findsOneWidget);
    expect(app.savedStarts.single, {
      'network': 'unix',
      'address': unixAddress,
      'apiToken': 'fixture-retry'
    });
    expect(app.savedConfigs, isEmpty);
    app.failSave = false;
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(current.apiToken, 'fixture-retry');
    expect(current.network, 'unix');
    expect(current.address, unixAddress);
    expect(app.savedStarts, hasLength(2));
    expect(app.savedStarts.last, app.savedStarts.first);
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final network in ['unix', 'tcp']) {
    testWidgets(
        'review API switches $network endpoint before saving without address edits',
        (tester) async {
      if (!Platform.isMacOS) return;
      final unixAddress = await apiStorage(tester);
      final app = await _mountSettings(tester, 'download');
      app.startConfig.value.network = network;
      app.startConfig.value.address =
          network == 'unix' ? unixAddress : '127.0.0.1:9999';
      await openEditor(tester, 'api');
      await tester.tap(find.text('protocol').last);
      await tester.pumpAndSettle();
      await selectApiProtocol(tester, network == 'unix' ? 'TCP' : 'Unix');
      if (network == 'unix') {
        expect(
            tester
                .widget<TextFormField>(find.widgetWithText(TextFormField, 'IP'))
                .controller!
                .text,
            '127.0.0.1');
        expect(
            tester
                .widget<TextFormField>(
                    find.widgetWithText(TextFormField, 'port'))
                .controller!
                .text,
            '0');
      } else {
        expect(
            tester
                .widget<TextFormField>(
                    find.byKey(const ValueKey('api-unix-address')))
                .controller!
                .text,
            unixAddress);
      }
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(app.savedStarts.single['network'],
          network == 'unix' ? 'tcp' : 'unix');
      expect(app.savedStarts.single['address'],
          network == 'unix' ? '127.0.0.1:0' : unixAddress);
      expect(app.savedConfigs, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'review API preserves TCP draft while Unix is read only and managed',
      (tester) async {
    if (!Platform.isMacOS) return;
    final unixAddress = await apiStorage(tester);
    final app = await _mountSettings(tester, 'download');
    app.startConfig.value.network = 'unix';
    app.startConfig.value.address = unixAddress;
    await openEditor(tester, 'api');
    await tester.tap(find.text('protocol').last);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.descendant(
                of: find.byKey(const ValueKey('api-unix-address')),
                matching: find.byType(TextField)))
            .readOnly,
        isTrue);
    await selectApiProtocol(tester, 'TCP');
    await tester.enterText(find.widgetWithText(TextFormField, 'port'), '43210');
    await tester.pumpAndSettle();
    await selectApiProtocol(tester, 'Unix');
    expect(
        tester
            .widget<TextFormField>(
                find.byKey(const ValueKey('api-unix-address')))
            .controller!
            .text,
        unixAddress);
    await selectApiProtocol(tester, 'TCP');
    expect(
        tester
            .widget<TextFormField>(find.widgetWithText(TextFormField, 'port'))
            .controller!
            .text,
        '43210');
    await tester.enterText(find.widgetWithText(TextFormField, 'port'), '');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('TCP 地址须包含'), findsOneWidget);
    expect(app.savedStarts, isEmpty);
    await selectApiProtocol(tester, 'Unix');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(
        app.savedStarts, isEmpty); // returned to the original pair: no write.
    expect(app.startConfig.value.address, unixAddress);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'review Unix legacy file path is read only and unchanged Save or Cancel writes nothing',
      (tester) async {
    if (!Platform.isMacOS) return;
    final canonical = await apiStorage(tester);
    final original = File('${File(canonical).parent.parent.path}/existing.txt')
      ..writeAsStringSync('user bytes must survive');
    final app = await _mountSettings(tester, 'download');
    app.startConfig.value.network = 'unix';
    app.startConfig.value.address = original.path;
    for (final action in ['取消', '保存']) {
      await openEditor(tester, 'api');
      await tester.tap(find.text('protocol').last);
      await tester.pumpAndSettle();
      final field = tester.widget<TextFormField>(
          find.byKey(const ValueKey('api-unix-address')));
      expect(
          tester
              .widget<TextField>(find.descendant(
                  of: find.byKey(const ValueKey('api-unix-address')),
                  matching: find.byType(TextField)))
              .readOnly,
          isTrue);
      expect(field.controller!.text, original.path);
      expect(find.textContaining('已有自定义地址仅展示、未验证'), findsOneWidget);
      await tester.tap(find.text(action).last);
      await tester.pumpAndSettle();
      expect(app.startConfig.value.address, original.path);
      expect(app.savedStarts, isEmpty);
      expect(app.savedConfigs, isEmpty);
      expect(original.readAsStringSync(), 'user bytes must survive');
    }
    await openEditor(tester, 'api');
    await tester.tap(find.text('protocol').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('api-use-managed-unix')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.savedStarts.single['address'], canonical);
    expect(original.readAsStringSync(), 'user bytes must survive');
    expect(tester.takeException(), isNull);
  });

  for (final kind in ['file', 'directory', 'link']) {
    testWidgets(
        'review Unix occupied managed $kind target is never saved or deleted',
        (tester) async {
      if (!Platform.isMacOS) return;
      final canonical = await apiStorage(tester);
      File(canonical).parent.createSync(recursive: true);
      final bytes = [70, 0, 71, 255];
      final original =
          File('${File(canonical).parent.parent.path}/original.bin')
            ..writeAsBytesSync(bytes);
      if (kind == 'file') File(canonical).writeAsBytesSync(bytes);
      if (kind == 'directory') Directory(canonical).createSync();
      if (kind == 'link') Link(canonical).createSync(original.path);
      final type = FileSystemEntity.typeSync(canonical, followLinks: false);
      final app = await _mountSettings(tester, 'download');
      final originalAddress = app.startConfig.value.address;
      await openEditor(tester, 'api');
      await tester.tap(find.text('protocol').last);
      await tester.pumpAndSettle();
      await selectApiProtocol(tester, 'Unix');
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('IPC 路径已有非 socket 对象'), findsOneWidget);
      expect(app.savedStarts, isEmpty);
      expect(app.startConfig.value.address, originalAddress);
      expect(FileSystemEntity.typeSync(canonical, followLinks: false), type);
      if (kind == 'file') expect(File(canonical).readAsBytesSync(), bytes);
      if (kind == 'link') expect(Link(canonical).targetSync(), original.path);
      expect(original.readAsBytesSync(), bytes);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'remaining settings Webhook edits stay local and only explicit test invokes its substitute',
      (tester) async {
    if (!Platform.isMacOS) return;
    final calls = <String>[];
    var failWebhook = false;
    final app =
        await _mountSettings(tester, 'download', webhookTest: (url) async {
      calls.add(url);
      if (failWebhook) throw StateError('fixture webhook failed');
    });
    final protocol = app.downloaderConfig.value.protocolConfig.toJson();
    await openEditor(tester, 'webhook');
    await tester.tap(find.text('webhook').last);
    await tester.pumpAndSettle();
    await nestedEntry(tester, 'https://fixture.invalid/hook');
    expect(app.savedConfigs, isEmpty);
    expect(app.downloaderConfig.value.webhook.urls, isEmpty);
    expect(calls, isEmpty);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs, isEmpty);
    await openEditor(tester, 'webhook');
    await tester.tap(find.text('webhook').last);
    await tester.pumpAndSettle();
    await nestedEntry(tester, 'https://fixture.invalid/hook');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs.single['webhook']['urls'],
        ['https://fixture.invalid/hook']);
    expect(app.savedConfigs.single['protocolConfig'], protocol);
    expect(calls, isEmpty);
    await openEditor(tester, 'webhook');
    await tester.tap(find.text('webhook').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('edit').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('webhookTest').last);
    await tester.pumpAndSettle();
    expect(calls, ['https://fixture.invalid/hook']);
    expect(find.text('webhookTestSuccess'), findsOneWidget);
    failWebhook = true;
    await tester.tap(find.text('webhookTest').last);
    await tester.pumpAndSettle();
    expect(calls, hasLength(2));
    expect(find.text('webhookTestFail'), findsOneWidget);
    await tester.tap(find.text('cancel').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs, hasLength(1));
    expect(app.trackerRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'remaining settings completion script picker and nested edits never execute or save before apply',
      (tester) async {
    if (!Platform.isMacOS) return;
    var pickerCalls = 0;
    var webhookCalls = 0;
    final app =
        await _mountSettings(tester, 'download', webhookTest: (_) async {
      webhookCalls++;
    });
    final before = app.downloaderConfig.value.protocolConfig.toJson();
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (call) async {
      if (call.method == 'chooseFiles') {
        pickerCalls++;
        return ['/tmp/fixture-not-executed.sh'];
      }
      return null;
    });
    await openEditor(tester, 'script');
    await tester.tap(find.text('script').last);
    await tester.pumpAndSettle();
    expect(pickerCalls, 0);
    await nestedEntry(tester, '', chooseScript: true);
    expect(pickerCalls, 1);
    expect(app.savedConfigs, isEmpty);
    expect(app.downloaderConfig.value.script.paths, isEmpty);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs, isEmpty);
    await openEditor(tester, 'script');
    await tester.tap(find.text('script').last);
    await tester.pumpAndSettle();
    await nestedEntry(tester, '/tmp/fixture-not-executed.sh');
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs.single['script'], {
      'enable': true,
      'paths': ['/tmp/fixture-not-executed.sh']
    });
    expect(app.savedConfigs.single['protocolConfig'], before);
    expect(webhookCalls, 0);
    expect(app.trackerRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'remaining settings GitHub mirror confirms nested draft then applies only mirror fields',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final before = app.downloaderConfig.value.protocolConfig.toJson();
    await openEditor(tester, 'mirrors');
    await tester.tap(find.text('githubMirror').last);
    await tester.pumpAndSettle();
    await nestedEntry(tester, 'https://fixture.invalid/mirror');
    expect(app.savedConfigs, isEmpty);
    expect(app.downloaderConfig.value.extra.githubMirror.mirrors, isEmpty);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    await openEditor(tester, 'mirrors');
    await tester.tap(find.text('githubMirror').last);
    await tester.pumpAndSettle();
    await nestedEntry(tester, 'https://fixture.invalid/mirror');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.savedConfigs, hasLength(1));
    expect(app.downloaderConfig.value.extra.githubMirror.mirrors.single.url,
        'https://fixture.invalid/mirror');
    expect(app.savedConfigs.single['protocolConfig'], before);
    expect(app.trackerRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'remaining settings BT update uses saved subscriptions and requires its explicit button',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    app.downloaderConfig.value.extra.bt.trackerSubscribeUrls = [
      'https://fixture.invalid/saved-trackers'
    ];
    await openEditor(tester, 'bt');
    await tester.tap(find.text('subscribeTracker').last);
    await tester.pumpAndSettle();
    await tester.tap(find
        .descendant(
            of: find.byKey(const ValueKey('settings-editor-bt')),
            matching: find.byType(Checkbox))
        .first);
    await tester.pumpAndSettle();
    expect(app.trackerRequests, isEmpty);
    expect(app.downloaderConfig.value.extra.bt.trackerSubscribeUrls,
        ['https://fixture.invalid/saved-trackers']);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    await openEditor(tester, 'bt');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(app.trackerRequests, isEmpty);
    final update = find.byKey(const ValueKey('settings-tracker-update'));
    await tester.ensureVisible(update);
    await tester.pumpAndSettle();
    expect(app.trackerRequests, isEmpty);
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(app.trackerRequests, [
      ['https://fixture.invalid/saved-trackers']
    ]);
    expect(app.savedConfigs, hasLength(1));
    app.failTracker = true;
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(app.trackerRequests, hasLength(2));
    expect(find.text('未能更新 Tracker，请检查网络后重试。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review BT manual update and editor are mutually exclusive',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    await openEditor(tester, 'bt');
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    final btButton = find.byKey(const ValueKey('settings-bt'));
    final oldOpen = tester.widget<MacButton>(btButton).onPressed!;
    final updateButton = find.byKey(const ValueKey('settings-tracker-update'));
    app.trackerGate = Completer<void>();
    app.produceTrackerResult = true;
    await tester.ensureVisible(updateButton);
    await tester.pumpAndSettle();
    await tester.tap(updateButton);
    await tester.pumpAndSettle();
    expect(tester.widget<MacButton>(btButton).onPressed, isNull);
    oldOpen();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-editor-bt')), findsNothing);
    expect(app.trackerRequests, hasLength(1));
    app.trackerGate!.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<MacButton>(btButton).onPressed, isNotNull);
    final oldUpdate = tester.widget<MacButton>(updateButton).onPressed!;
    await openEditor(tester, 'bt');
    oldUpdate();
    await tester.pumpAndSettle();
    expect(app.trackerRequests, hasLength(1));
    await tester.tap(find.text('port').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('port'), '43210');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(
        app.downloaderConfig.value.protocolConfig.bt.trackers, ['fresh-auto']);
    expect(app.downloaderConfig.value.protocolConfig.bt.listenPort, 43210);
    expect(app.savedConfigs, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final updateFirst in [true, false]) {
    testWidgets(
        'review BT automatic update finishing ${updateFirst ? 'before' : 'after'} save retains current objects and generated fields',
        (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, 'download');
      final current = app.downloaderConfig.value;
      current.protocolConfig.bt = BtConfig.fromJson({
        ...current.protocolConfig.bt.toJson(),
        'futureBt': {'keep': true}
      });
      current.extra.bt.subscribeTrackers = ['old-auto'];
      current.protocolConfig.bt.trackers = ['old-auto'];
      final capturedExtra = current.extra.bt,
          capturedProtocol = current.protocolConfig.bt;
      app.trackerGate = Completer<void>();
      app.produceTrackerResult = true;
      final updating = app
          .trackerUpdate(); // existing automatic path, not the manual button.
      await openEditor(tester, 'bt');
      await tester.tap(find.text('port').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('port'), '43210');
      if (updateFirst) {
        app.trackerGate!.complete();
        await updating;
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      if (!updateFirst) {
        app.trackerGate!.complete();
        await updating;
        await tester.pumpAndSettle();
      }
      expect(identical(current.extra.bt, capturedExtra), isTrue);
      expect(identical(current.protocolConfig.bt, capturedProtocol), isTrue);
      expect(current.protocolConfig.bt.trackers, ['fresh-auto']);
      expect(current.extra.bt.subscribeTrackers, ['fresh-auto']);
      expect(current.extra.bt.lastTrackerUpdateTime, DateTime.utc(2026, 1, 2));
      expect(current.protocolConfig.bt.listenPort, 43210);
      expect(current.protocolConfig.bt.toJson()['futureBt'], {'keep': true});
      expect(app.savedConfigs.last['protocolConfig']['bt']['trackers'],
          ['fresh-auto']);
      expect(
          app.savedConfigs.last['protocolConfig']['bt']['listenPort'], 43210);
      expect(app.savedConfigs, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'remaining extra API waits for preference persistence before acknowledging',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final pending = Completer<void>();
    app.holdStartSave = pending;
    await openEditor(tester, 'api');
    await tester.enterText(field('apiToken'), 'fixture-pending');
    await tester.tap(find.text('保存').last);
    await tester.pump();
    expect(app.savedStarts, hasLength(1));
    expect(app.savedConfigs, isEmpty);
    expect(find.byKey(const ValueKey('settings-editor-api')), findsOneWidget);
    expect(find.text('正在保存…'), findsOneWidget);
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '取消').last)
            .onPressed,
        isNull);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-editor-api')), findsNothing);
    expect(app.startConfig.value.apiToken, 'fixture-pending');
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final section in ['script', 'webhook', 'mirrors']) {
    testWidgets(
        'remaining extra $section save failure retains draft without executing actions',
        (tester) async {
      if (!Platform.isMacOS) return;
      var webhookCalls = 0;
      final app =
          await _mountSettings(tester, 'download', webhookTest: (_) async {
        webhookCalls++;
      });
      final protocol = app.downloaderConfig.value.protocolConfig.toJson();
      Map<String, dynamic> values() => switch (section) {
            'script' => app.downloaderConfig.value.script.toJson(),
            'webhook' => app.downloaderConfig.value.webhook.toJson(),
            _ => app.downloaderConfig.value.extra.githubMirror.toJson(),
          };
      final before = values();
      await openEditor(tester, section);
      await tester
          .tap(find.text(section == 'mirrors' ? 'githubMirror' : section).last);
      await tester.pumpAndSettle();
      final editor = find.byKey(ValueKey('settings-editor-$section'));
      final toggle =
          find.descendant(of: editor, matching: find.byType(Switch)).last;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final draftEnabled = tester.widget<Switch>(toggle).value;
      app.failSave = true;
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(values(), before);
      expect(tester.widget<Switch>(toggle).value, draftEnabled);
      expect(find.text('更改尚未保存，请检查下载服务后重试。'), findsOneWidget);
      expect(webhookCalls, 0);
      expect(app.trackerRequests, isEmpty);
      app.failSave = false;
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(app.savedConfigs, hasLength(2));
      expect(app.savedConfigs.last['protocolConfig'], protocol);
      expect(webhookCalls, 0);
      expect(app.trackerRequests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'remaining extra mirror deletion still requires confirmation and outer cancel keeps original',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final original = GithubMirror(
        type: GithubMirrorType.jsdelivr,
        url: 'https://fixture.invalid/builtin',
        isBuiltIn: true);
    app.downloaderConfig.value.extra.githubMirror.mirrors = [original];
    await openEditor(tester, 'mirrors');
    await tester.tap(find.text('githubMirror').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('delete').last);
    await tester.pumpAndSettle();
    expect(find.text('confirmDelete'), findsOneWidget);
    await tester.tap(find.text('cancel').last);
    await tester.pumpAndSettle();
    expect(find.text('https://fixture.invalid/builtin'), findsOneWidget);
    await tester.tap(find.byTooltip('delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('confirm').last);
    await tester.pumpAndSettle();
    expect(find.text('https://fixture.invalid/builtin'), findsNothing);
    expect(original.isDeleted, isFalse);
    expect(app.savedConfigs, isEmpty);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(
        identical(app.downloaderConfig.value.extra.githubMirror.mirrors.single,
            original),
        isTrue);
    expect(original.isDeleted, isFalse);
    expect(app.trackerRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings switch immediately under reduced motion and keep the directory editable',
      (tester) async {
    if (!Platform.isMacOS) return;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _mountSettings(tester, 'general');
    MacPanel.settingsSection.value = 'download';
    await tester.pump();
    final field = find.byType(TextFormField);
    final label = find.text('保存位置');
    expect(field.hitTestable(), findsOneWidget);
    expect(tester.getRect(label).right, lessThan(tester.getRect(field).left));
    await tester.binding.setSurfaceSize(const Size(430, 600));
    await tester.pumpAndSettle();
    expect(tester.getRect(label).bottom, lessThan(tester.getRect(field).top));
    MacPanel.settingsSection.value = 'general';
    await tester.pump();
    expect(find.text('登录项…').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('general offers ordinary preferences and the shared guide',
      (tester) async {
    if (!Platform.isMacOS) return;
    await _mountSettings(tester, 'general');
    expect(find.byType(MacHotKeyEditor), findsOneWidget);
    expect(find.text('登录项…'), findsOneWidget);
    expect(find.text('保存位置'), findsNothing);
    await _reveal(tester, '外观');
    expect(find.text('语言'), findsOneWidget);
    await _reveal(tester, '重新打开…');
    expect(find.text('版本 test'), findsOneWidget);
    expect(find.text('版本 test（1）'), findsNothing);
    expect(find.byType(ExtensionView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<void> openBrowser(WidgetTester tester, String browser) async {
    final button = find.byKey(ValueKey('browser-open-$browser'));
    await tester.scrollUntilVisible(button, 160,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
        find.byKey(ValueKey('browser-diagnostics-$browser')), findsOneWidget);
  }

  testWidgets(
      'browser diagnostics inspect only disk and never claim a live connection',
      (tester) async {
    if (!Platform.isMacOS) return;
    final reads = <String>[];
    BrowserConnection.inspect = (browser) async {
      reads.add(browser);
      return _report(browser, owner: 'this_app', alias: 'unknown');
    };
    final app = await _mountSettings(tester, 'general');
    expect(reads, ['chrome', 'edge']);
    await openBrowser(tester, 'chrome');
    expect(find.textContaining('归属：本应用'), findsOneWidget);
    expect(find.textContaining('归属未知，保留原文件'), findsWidgets);
    expect(find.textContaining('App IPC：未测试'), findsOneWidget);
    expect(find.textContaining('绑定冲突及当前权限：未检测'), findsOneWidget);
    expect(app.savedConfigs, isEmpty);
    expect(app.savedStarts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('browser-inspect-chrome')));
    await tester.pumpAndSettle();
    expect(reads, ['chrome', 'edge', 'chrome', 'chrome']);
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final browser in ['chrome', 'edge']) {
    testWidgets(
        'browser diagnostics register only $browser after explicit confirmation',
        (tester) async {
      if (!Platform.isMacOS) return;
      final calls = <(String, bool)>[];
      final alias = _manifest(AppIdentity.legacyHostName, 'foreign');
      BrowserConnection.connectOne =
          (selected, {bool legacyCompatibility = false}) async {
        calls.add((selected, legacyCompatibility));
        return BrowserConnectionReport(
            selected, _manifest(AppIdentity.hostName, 'this_app'), alias,
            changedHostNames: const [AppIdentity.hostName]);
      };
      final app = await _mountSettings(tester, 'general');
      await openBrowser(tester, browser);
      final register = find.byKey(ValueKey('browser-register-$browser'));
      await tester.tap(register);
      await tester.pumpAndSettle();
      expect(find.textContaining('均不修改'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(register);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '注册'));
      await tester.pumpAndSettle();
      expect(calls, [(browser, false)]);
      expect(find.textContaining('磁盘注册已准备好'), findsOneWidget);
      expect(find.textContaining('App IPC：未测试'), findsOneWidget);
      expect(find.textContaining('归属：其他程序，保留原文件'), findsOneWidget);
      expect(alias.owner, 'foreign');
      expect(app.savedConfigs, isEmpty);
      await tester.tap(find.text('完成').last);
      await tester.pumpAndSettle();
      await openBrowser(tester, browser == 'chrome' ? 'edge' : 'chrome');
      expect(find.textContaining('配置文件：缺失'), findsOneWidget);
      expect(calls, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final owner in ['foreign', 'unknown']) {
    testWidgets('browser diagnostics preserve $owner new-host ownership',
        (tester) async {
      if (!Platform.isMacOS) return;
      BrowserConnection.inspect =
          (browser) async => _report(browser, owner: owner, alias: 'this_app');
      final app = await _mountSettings(tester, 'general');
      await openBrowser(tester, 'chrome');
      final button = tester.widget<TextButton>(
          find.byKey(const ValueKey('browser-register-chrome')));
      expect(button.onPressed, isNull);
      expect(find.textContaining('已禁止覆盖'), findsOneWidget);
      expect(find.textContaining('旧名称不受本操作影响'), findsOneWidget);
      expect(find.textContaining('归属：本应用'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('browser-inspect-chrome')));
      await tester.pumpAndSettle();
      expect(app.savedConfigs, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'browser diagnostics registration failure keeps explicit retry and never changes settings',
      (tester) async {
    if (!Platform.isMacOS) return;
    var calls = 0;
    BrowserConnection.connectOne =
        (browser, {bool legacyCompatibility = false}) async {
      calls++;
      if (calls == 1) {
        throw const FileSystemException('fixture permission denied');
      }
      return _report(browser, owner: 'this_app');
    };
    final app = await _mountSettings(tester, 'general');
    await openBrowser(tester, 'chrome');
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.tap(find.byKey(const ValueKey('browser-register-chrome')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '注册'));
      await tester.pumpAndSettle();
      expect(calls, attempt + 1);
      if (attempt == 0) expect(find.textContaining('注册失败。请检查'), findsOneWidget);
    }
    expect(find.textContaining('磁盘注册已准备好'), findsOneWidget);
    expect(find.textContaining('Native 实际会话：未测试'), findsOneWidget);
    expect(app.savedConfigs, isEmpty);
    expect(app.savedStarts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'browser diagnostics read failure is unknown and retry affects only selected browser',
      (tester) async {
    if (!Platform.isMacOS) return;
    var fail = true;
    final reads = <String>[];
    BrowserConnection.inspect = (browser) async {
      reads.add(browser);
      if (browser == 'chrome' && fail) {
        throw const FileSystemException('fixture cannot read');
      }
      return _report(browser);
    };
    final app = await _mountSettings(tester, 'general');
    await openBrowser(tester, 'chrome');
    expect(find.text('磁盘状态尚未取得，请点“重新检查”。'), findsOneWidget);
    expect(
        tester
            .widget<TextButton>(
                find.byKey(const ValueKey('browser-register-chrome')))
            .onPressed,
        isNull);
    await tester.tap(find.byKey(const ValueKey('browser-inspect-chrome')));
    await tester.pumpAndSettle();
    expect(find.textContaining('上次结果不能代表当前状态'), findsOneWidget);
    fail = false;
    await tester.tap(find.byKey(const ValueKey('browser-inspect-chrome')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextButton>(
                find.byKey(const ValueKey('browser-register-chrome')))
            .onPressed,
        isNotNull);
    expect(reads, ['chrome', 'edge', 'chrome', 'chrome', 'chrome']);
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'browser diagnostics do not acknowledge registration before pending service result',
      (tester) async {
    if (!Platform.isMacOS) return;
    final pending = Completer<BrowserConnectionReport>();
    var calls = 0;
    BrowserConnection.connectOne =
        (browser, {bool legacyCompatibility = false}) {
      calls++;
      return pending.future;
    };
    await _mountSettings(tester, 'general');
    await openBrowser(tester, 'edge');
    await tester.tap(find.byKey(const ValueKey('browser-register-edge')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '注册'));
    await tester.pump();
    expect(calls, 1);
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '完成'))
            .onPressed,
        isNull);
    expect(
        tester
            .widget<TextButton>(
                find.byKey(const ValueKey('browser-register-edge')))
            .onPressed,
        isNull);
    pending.complete(_report('edge', owner: 'this_app'));
    await tester.pumpAndSettle();
    expect(find.textContaining('磁盘注册已准备好'), findsOneWidget);
    expect(find.textContaining('Core 交接能力：未检测'), findsOneWidget);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'browser diagnostics route mismatch asks to inspect binding without resetting helper data',
      (tester) async {
    if (!Platform.isMacOS) return;
    BrowserConnection.inspect = (browser) async =>
        _report(browser, owner: 'this_app', issues: const ['route_mismatch']);
    final app = await _mountSettings(tester, 'general');
    await openBrowser(tester, 'chrome');
    expect(find.textContaining('助手绑定与当前注册不一致'), findsOneWidget);
    expect(find.textContaining('不自动清除助手数据或迁移未决操作'), findsOneWidget);
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'browser diagnostics ignore late initial disk evidence after a fresh check',
      (tester) async {
    if (!Platform.isMacOS) return;
    final initial = Completer<BrowserConnectionReport>();
    var chromeReads = 0;
    BrowserConnection.inspect = (browser) {
      if (browser == 'chrome' && ++chromeReads == 1) return initial.future;
      return Future.value(_report(browser, owner: 'this_app'));
    };
    final app = await _mountSettings(tester, 'general');
    await openBrowser(tester, 'chrome');
    expect(find.textContaining('归属：本应用'), findsOneWidget);
    initial.complete(_report('chrome'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成').last);
    await tester.pumpAndSettle();
    expect(find.text('新名称的磁盘注册可用 · Native 未测试'), findsNWidgets(2));
    expect(app.savedConfigs, isEmpty);
    expect(app.savedStarts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'browser preferences retain each profile and save independently of engine config',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'general');
    await app.browserIntegration.command({
      'action': 'sync',
      'clientId': 'chrome-one',
      'browser': 'chrome',
      'downloadsPermission': true,
      'version': '0.4.3',
      'legacySettings': {
        'downloadCapture': {'enabled': true, 'confirm': false},
        'showAll': true
      },
    });
    await app.browserIntegration.command({
      'action': 'sync',
      'clientId': 'edge-one',
      'browser': 'edge',
      'legacySettings': {
        'downloadCapture': {'enabled': false, 'confirm': true},
        'showAll': false
      },
    });
    await _reveal(tester, '普通下载');
    DropdownButton<String> mode() =>
        tester.widget<DropdownButton<String>>(find.byWidgetPredicate((w) =>
            w is DropdownButton<String> &&
            w.items!.any((i) => i.value == 'confirm')));
    expect(find.textContaining('最近一次上报（本机时间）'), findsOneWidget);
    expect(find.textContaining('助手版本 0.4.3'), findsOneWidget);
    expect(find.textContaining('下载权限：上报为允许；当前权限和连接未检测。'), findsOneWidget);
    expect(mode().value, 'direct');
    mode().onChanged!('confirm');
    await tester.pumpAndSettle();
    expect(app.browserIntegration.clients.first.preferences.confirmDownloads,
        true);
    expect(
        app.browserIntegration.clients.first.preferences.captureEnabled, true);
    expect(app.browserIntegration.clients.first.preferences.showAll, true);
    final browsers = tester.widget<DropdownButton<String>>(
        find.byWidgetPredicate(
            (w) => w is DropdownButton<String> && w.value == 'chrome-one'));
    browsers.onChanged!('edge-one');
    await tester.pumpAndSettle();
    expect(mode().value, 'browser');
    expect(find.textContaining('下载权限：未确认；当前权限和连接未检测。'), findsOneWidget);
    expect(app.browserIntegration.clients.last.preferences.showAll, false);
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dock switch starts off and applies each change through the host',
      (tester) async {
    if (!Platform.isMacOS) return;
    final stored = <String, bool>{};
    final calls = <MethodCall>[];
    _dockHost(stored, calls: calls);
    final app = await _mountSettings(tester, 'general');
    expect(_dockShown(tester), isFalse);
    expect(find.text('关闭时只在菜单栏显示，不出现在程序坞和 ⌘Tab 中。'), findsOneWidget);
    await tester.tap(_dockSwitch());
    await tester.pumpAndSettle();
    expect(_dockShown(tester), isTrue);
    expect(stored['ShowInDock'], isTrue);
    await tester.tap(_dockSwitch());
    await tester.pumpAndSettle();
    expect(_dockShown(tester), isFalse);
    expect(stored['ShowInDock'], isFalse);
    expect(
        calls
            .where((c) => c.method == 'setShowInDock')
            .map((c) => (c.arguments as Map)['show']),
        [true, false]);
    // The choice belongs to the host, not the download service's settings.
    expect(app.savedConfigs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stored dock choice is shown again after a restart',
      (tester) async {
    if (!Platform.isMacOS) return;
    final stored = <String, bool>{'ShowInDock': true};
    _dockHost(stored);
    await _mountSettings(tester, 'general');
    expect(_dockShown(tester), isTrue);
    await tester.tap(_dockSwitch());
    await tester.pumpAndSettle();
    expect(stored['ShowInDock'], isFalse);
    // Remount everything the way a new launch does; only the host keeps state.
    await tester.pumpWidget(const SizedBox());
    Get.reset();
    Get.routerDelegate = null;
    Get.routeInformationParser = null;
    await _mountSettings(tester, 'general');
    expect(_dockShown(tester), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refused or unavailable dock change keeps the actual state',
      (tester) async {
    if (!Platform.isMacOS) return;
    final stored = <String, bool>{};
    _dockHost(stored, refuse: true);
    await _mountSettings(tester, 'general');
    await tester.tap(_dockSwitch());
    await tester.pumpAndSettle();
    expect(_dockShown(tester), isFalse);
    expect(find.text('没有切换成功，请重试。'), findsOneWidget);
    expect(stored, isEmpty);
    // A host that cannot answer at all leaves the default: off.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (call) async => null);
    await tester.tap(_dockSwitch());
    await tester.pumpAndSettle();
    expect(_dockShown(tester), isFalse);
    expect(find.text('没有切换成功，请重试。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final legacy in ['connections', 'advanced']) {
    testWidgets('$legacy links expose existing advanced settings in download',
        (tester) async {
      if (!Platform.isMacOS) return;
      final app = await _mountSettings(tester, legacy);
      expect(find.text('保存位置'), findsOneWidget);
      await openEditor(tester, 'media');
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.byType(ExtensionView), findsNothing);
      await openEditor(tester, 'api');
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(app.savedConfigs, isEmpty);
      expect(app.savedStarts, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'reopened guide synchronizes its saved directory back to settings',
      (tester) async {
    if (!Platform.isMacOS) return;
    MacOnboarding.checksOverride = FixtureOnboardingChecks();
    addTearDown(() => MacOnboarding.checksOverride = null);
    final app = await _mountSettings(tester, 'general');
    await Database.instance.box.put(MacOnboarding.completedKey, true);
    await _reveal(tester, '重新打开…');
    await tester.tap(find.text('重新打开…'));
    await tester.pumpAndSettle();
    expect(find.text('下载新手教程'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('onboarding-directory')), '/guide-downloads');
    await checkOnboardingDirectory(tester);
    await tester.tap(find.text('完成并继续'));
    await tester.pumpAndSettle();
    expect(find.text('下载新手教程'), findsNothing);
    MacPanel.settingsSection.value = 'download';
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField))
            .controller!
            .text,
        '/guide-downloads');
    expect(app.savedConfigs.last['downloadDir'], '/guide-downloads');
    expect(tester.takeException(), isNull);
  });

  testWidgets('download saves everyday choices and preserves engine config',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    expect(find.text('保存位置'), findsOneWidget);
    expect(find.byType(MacHotKeyEditor), findsNothing);
    expect(find.text('User-Agent'), findsNothing);
    expect(find.text('HTTP'), findsNothing);
    expect(find.text('BitTorrent'), findsNothing);
    expect(find.text('ed2k'), findsNothing);
    await tester.tap(find.byType(DropdownButton<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('4 个').last);
    await tester.pumpAndSettle();
    expect(app.downloaderConfig.value.maxRunning, 4);
    await _reveal(tester, '自动解压压缩包');
    await tester.tap(find.descendant(
        of: find
            .ancestor(of: find.text('自动解压压缩包'), matching: find.byType(Row))
            .first,
        matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(app.downloaderConfig.value.archive.autoExtract, isTrue);
    expect(find.text('解压成功后删除压缩包'), findsOneWidget);
    final saved = app.savedConfigs.last;
    expect(saved['maxRunning'], 4);
    expect(saved['archive']['autoExtract'], isTrue);
    expect(saved['protocolConfig']['media']['ytDlpPath'], '/custom/resolver');
    expect(saved['protocolConfig']['http']['userAgent'], 'preserved-agent');
    expect(saved['protocolConfig']['netdisk'], {'connections': 7});
    await _reveal(tester, '已保存');
    expect(find.text('已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('directory edits save, empty paths keep the previous location',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final path = find.byType(TextFormField);
    await tester.enterText(path, '/new-downloads');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(app.savedConfigs.last['downloadDir'], '/new-downloads');
    await tester.enterText(path, '  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('请选择保存位置。'), findsOneWidget);
    expect(app.downloaderConfig.value.downloadDir, '/new-downloads');
    expect(app.savedConfigs.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed saves provide a retry that writes the changed value',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    app.failSave = true;
    // The compact visual still accepts clicks across the full control target.
    await tester.tapAt(
        tester.getCenter(find.byType(Switch).first) + const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(find.text('更改尚未保存，请检查下载服务后重试。'), findsOneWidget);
    expect(find.text('已保存'), findsNothing);
    app.failSave = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(app.savedConfigs.length, 2);
    expect(app.savedConfigs.last['extra']['defaultDirectDownload'], isTrue);
    await _reveal(tester, '已保存');
    expect(find.text('已保存'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid changes serialize saves and retain the latest choices',
      (tester) async {
    if (!Platform.isMacOS) return;
    final app = await _mountSettings(tester, 'download');
    final hold = Completer<void>();
    app.holdSave = hold;
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.tap(find.byType(Switch).at(1));
    await tester.pump();
    expect(app.savedConfigs.length, 1);
    await _reveal(tester, '正在保存…');
    expect(find.text('正在保存…'), findsOneWidget);
    hold.complete();
    await tester.pumpAndSettle();
    expect(app.savedConfigs.length, 2);
    expect(app.savedConfigs.last['extra']['defaultDirectDownload'], isTrue);
    expect(app.savedConfigs.last['extra']['autoStartTasks'], isTrue);
    await _reveal(tester, '已保存');
    expect(find.text('已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'shell has three ordinary destinations and returns through MacPanel',
      (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(MacPanel.channel, null));
    await tester.binding.setSurfaceSize(const Size(640, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(GetMaterialApp.router(
      theme: macTheme(Brightness.light),
      getPages: [
        GetPage(
            name: '/',
            page: () =>
                const MacShell(selectedIndex: 0, child: Text('task child'))),
        GetPage(
            name: Routes.SETTING,
            page: () => const MacShell(
                selectedIndex: 2, child: Text('settings child'))),
        GetPage(
            name: Routes.TASK,
            page: () =>
                const MacShell(selectedIndex: 0, child: Text('task child'))),
      ],
    ));
    await tester.pumpAndSettle();
    for (final label in ['下载列表', '通用', '下载']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('task child'), findsOneWidget);
    expect(find.text('资料库'), findsNothing);
    expect(find.text('extensions'), findsNothing);
    await tester.tap(find.text('通用'));
    await tester.pumpAndSettle();
    expect(MacPanel.settingsSection.value, 'general');
    expect(find.text('settings child'), findsOneWidget);
    expect(find.text('功能'), findsNothing);
    expect(find.text('高级'), findsNothing);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(MacPanel.settingsSection.value, 'download');
    await tester.tap(find.text('下载列表'));
    await tester.pumpAndSettle();
    expect(Get.rootDelegate.currentConfiguration?.uri.path, Routes.TASK);
    expect(find.text('task child'), findsOneWidget);
    final searches = MacAppearance.searchRequests.value;
    MacAppearance.onCommand?.call('settings');
    await tester.pumpAndSettle();
    expect(MacPanel.settingsSection.value, 'general');
    MacAppearance.onCommand?.call('search');
    await tester.pumpAndSettle();
    expect(Get.rootDelegate.currentConfiguration?.uri.path, Routes.TASK);
    expect(MacAppearance.searchRequests.value, searches + 1);
    MacAppearance.onCommand?.call('newTask');
    await tester.pumpAndSettle();
    expect(MacPanel.presentation.value, 'panel');
    await tester.tap(find.byTooltip('返回轻面板'));
    await tester.pumpAndSettle();
    final show = calls.lastWhere((c) => c.method == 'setPresentation');
    expect(show.arguments['mode'], 'panel');
    expect(show.arguments['show'], true);
    expect(tester.takeException(), isNull);
  });
}
