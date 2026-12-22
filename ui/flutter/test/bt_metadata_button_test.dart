import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:gopeed/app/modules/app/controllers/app_controller.dart';
import 'package:gopeed/app/modules/create/controllers/create_controller.dart';
import 'package:gopeed/app/modules/create/views/create_view.dart';
import 'package:gopeed/app/modules/task/controllers/task_controller.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/macos/mac_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/app/modules/task/views/bt_metadata_button.dart';
import 'package:gopeed/identity/app_identity.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:gopeed/util/util.dart';

import 'manual_task_batch_submission_test.dart'
    show spin, App, SettingsBox, Tasks;
import 'support/scoped_task_batch_fixture.dart';

void main() {
  if (!Platform.isMacOS) {
    return;
  }
  late Directory root;
  late HttpServer server;
  final bodies = <List<int>>[];
  final requests = <String>[];
  final confirmations = <String?>[];
  final lengths = <int>[];
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    root = Directory('/tmp').createTempSync('kw-metadata-');
    await Util.initStorageDir(previewStorage: root.path);
    final path = '${root.path}/${AppIdentity.apiSocket}';
    File(path).parent.createSync(recursive: true);
    server = await HttpServer.bind(
        InternetAddress(path, type: InternetAddressType.unix), 0);
    server.listen((request) async {
      request.response.persistentConnection = false;
      lengths.add(request.contentLength);
      confirmations.add(request.headers.value('X-Kownload-Public-Magnet'));
      requests.add(
          '${request.method} ${request.uri.path} ${request.headers.contentType?.mimeType}');
      bodies.add(await request
          .fold<List<int>>([], (bytes, part) => bytes..addAll(part)));
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'code': 0,
        if (request.uri.path.endsWith('/public-qb')) 'data': 'external'
      }));
      await request.response.close();
    });
    api.init('unix', path, 'test',
        taskBatchRoute: ScopedBatchFixture().route());
  });
  setUp(() {
    requests.clear();
    confirmations.clear();
    lengths.clear();
    bodies.clear();
  });
  tearDownAll(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
  });
  test('only submit a single explicitly confirmed hash to the local socket',
      () async {
    const url = 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567';
    expect(api.isPublicQBInput('$url&dn=Linux'), isTrue);
    for (final suffix in [
      '&tr=http://example.test',
      '&xt=extra',
      '&x.pe=a',
      '\n$url'
    ]) {
      expect(api.isPublicQBInput('$url$suffix'), isFalse);
    }
    final id =
        await api.createPublicQB(api.activeLocalSnapshot!, url, root.path);
    expect(id, 'external');
    expect(requests.single, 'POST /api/v1/bt/public-qb application/json');
    expect(confirmations.single, 'direct-qb');
    expect(jsonDecode(utf8.decode(bodies.single)),
        {'url': url, 'path': root.path});
  });
  testWidgets('the local public magnet action preserves a cancelled draft',
      (t) async {
    Database.instance.box = SettingsBox();
    Get.put<AppController>(App()).downloaderConfig.value.downloadDir =
        root.path;
    Get.put(CreateController());
    Get.put<MacTaskListController>(Tasks());
    MacPanel.presentation.value = 'panel';
    MacPanel.visible.value = false;
    MacPanel.incoming.value = null;
    MacPanel.taskResult.value = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MacPanel.channel, (_) async => null);
    await t.binding.setSurfaceSize(const Size(620, 330));
    addTearDown(() async {
      await t.pumpWidget(const SizedBox.shrink());
      MacPanel.cancelAutoHide();
      messenger.setMockMethodCallHandler(MacPanel.channel, null);
      Get.reset();
      Get.routerDelegate = null;
      Get.routeInformationParser = null;
      await t.binding.setSurfaceSize(null);
    });
    // The panel beacon keeps animating while the dialog is open.
    Future<void> animatePanel() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
    }

    await t.pumpWidget(GetMaterialApp.router(
        theme: macTheme(Brightness.light),
        getPages: [GetPage(name: '/', page: () => CreateView())]));
    await animatePanel();
    final field = find.byKey(const ValueKey('panel-download-input'));
    final action = find.text('用 qBittorrent…');
    const magnet =
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567';
    await t.enterText(field, '$magnet&tr=https://fixture.invalid');
    await animatePanel();
    expect(action, findsNothing);
    await t.enterText(field, magnet);
    await animatePanel();
    expect(action, findsOneWidget);
    await t.tap(action);
    await animatePanel();
    expect(find.text('确认公开并下载'), findsOneWidget);
    await t.tap(find.text('取消').last);
    await animatePanel();
    expect(t.widget<TextFormField>(field).controller?.text, magnet);
    expect(requests, isEmpty);
    expect(find.text('确认公开并下载'), findsNothing);
  });

  testWidgets('cancel or supply one binary torrent to its original task',
      (t) async {
    final file = File('${root.path}/普通 % #.torrent')
      ..writeAsBytesSync([0, 1, 254, 255, 128]);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var cancel = true;
    messenger.setMockMethodCallHandler(MacPanel.channel, (call) async {
      if (call.method == 'chooseFiles' && !cancel) return [file.path];
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(MacPanel.channel, null));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: BtMetadataButton(
                taskId: 'original', scope: api.activeLocalSnapshot!))));
    await t.tap(find.text('补充原种子…'));
    await t.pumpAndSettle();
    expect(bodies, isEmpty);
    cancel = false;
    await t.tap(find.text('补充原种子…'));
    await t.pump();
    await spin(t,
        () => bodies.isNotEmpty && find.text('补充原种子…').evaluate().isNotEmpty);
    expect(requests,
        ['POST /api/v1/tasks/original/bt-metadata application/x-bittorrent']);
    expect(bodies.single, file.readAsBytesSync());
  });
  testWidgets(
      'public tracker search needs confirmation and stays on original local task',
      (t) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PublicTrackerButton(
      taskId: 'waiting',
      scope: api.activeLocalSnapshot!,
      count: 25,
    ))));
    await t.tap(find.text('扩展公开搜源…'));
    await t.pumpAndSettle();
    expect(find.textContaining('25 个 HTTPS Tracker'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(requests, isEmpty);
    await t.tap(find.text('扩展公开搜源…'));
    await t.pumpAndSettle();
    await t.tap(find.text('确认公开并搜源'));
    await t.pump();
    await spin(t, () => bodies.isNotEmpty);
    expect(requests.single,
        startsWith('POST /api/v1/tasks/waiting/bt-public-trackers '));
    expect(confirmations.single, 'confirmed');
    expect(lengths.single, 0);
    expect(bodies.single, isEmpty);
    await t.pumpAndSettle();
  });
}
