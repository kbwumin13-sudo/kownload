import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/app/modules/task/views/bt_metadata_button.dart';
import 'package:gopeed/identity/app_identity.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:gopeed/util/util.dart';

import 'manual_task_batch_submission_test.dart' show spin;
import 'support/scoped_task_batch_fixture.dart';

void main() {
  if (!Platform.isMacOS) {
    return;
  }
  late Directory root;
  late HttpServer server;
  final bodies = <List<int>>[];
  final requests = <String>[];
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
      requests.add(
          '${request.method} ${request.uri.path} ${request.headers.contentType?.mimeType}');
      bodies.add(await request
          .fold<List<int>>([], (bytes, part) => bytes..addAll(part)));
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'code': 0}));
      await request.response.close();
    });
    api.init('unix', path, 'test',
        taskBatchRoute: ScopedBatchFixture().route());
  });
  tearDownAll(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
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
}
