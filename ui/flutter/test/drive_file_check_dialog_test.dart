import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/app/modules/task/controllers/drive_groups.dart';
import 'package:gopeed/app/modules/task/views/drive_file_check.dart';
import 'package:gopeed/app/modules/task/views/task_view.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/identity/app_identity.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:gopeed/util/util.dart';
import 'package:hive/hive.dart';

import 'drive_group_test.dart' show member, kind;
import 'manual_task_batch_submission_test.dart' show spin;
import 'support/scoped_task_batch_fixture.dart';

void main() {
  // Only the macOS local Unix socket permits drive repair.
  if (!Platform.isMacOS) {
    return;
  }
  late Directory dir;
  late HttpServer server;
  final f = ScopedBatchFixture();
  final requests = <String>[];
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    dir = Directory('/tmp').createTempSync('drive-check-dialog-');
    await Util.initStorageDir(previewStorage: dir.path);
    Database.instance.box = await Hive.openBox('drive', path: dir.path);
    final sock = File('${dir.path}/${AppIdentity.apiSocket}');
    sock.parent.createSync(recursive: true);
    server = await HttpServer.bind(
        InternetAddress(sock.path, type: InternetAddressType.unix), 0);
    server.listen((req) async {
      req.response.persistentConnection = false;
      requests.add(req.uri.path);
      await req.drain();
      await f.handle(req);
    });
    api.init('unix', sock.path, 'fixture', taskBatchRoute: f.route());
  });
  tearDownAll(() async {
    await server.close(force: true);
    expect(Database.instance.box.isOpen, isFalse);
    await dir.delete(recursive: true);
  });
  testWidgets('missing-only, deselect, cancel, renamed top-level and undo',
      (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    try {
      final moved = Directory('${dir.path}/renamed')..createSync();
      final tasks = List.generate(
          4, (i) => member(i, root: dir.path, count: 4)..status = Status.done);
      for (final x in tasks) {
        final f = File(x.explorerUrl.replaceFirst('/合集/', '/renamed/'));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync('abc');
      }
      final found = File(tasks.last.explorerUrl);
      found.parent.createSync(recursive: true);
      found.writeAsStringSync('abc');
      final group = DriveGroup.collect(tasks).values.single;
      final actions = <String>[];
      messenger.setMockMethodCallHandler(MacPanel.channel, (c) async {
        if (c.method == 'previewDownload' || c.method == 'tagDownload') {
          actions.add("${c.method}:${c.arguments['path']}");
          return 'ok';
        }
        if (c.method == 'chooseDirectory') return moved.path;
        if (c.method == 'driveFileKind') return kind(c.arguments['path']);
        return null;
      });
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (ctx) => TextButton(
                      onPressed: () => showDriveCheck(ctx, group),
                      child: const Text('open'))))));
      Future<void> click(String name) async {
        await t.tap(find.text(name));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      }

      await click('open');
      await spin(t, () => find.text('只看待核对').evaluate().isNotEmpty);
      await click('只看待核对');
      expect(find.byType(Checkbox), findsNWidgets(3));
      await t.tap(find.byType(Checkbox).first);
      await t.pump();
      await click('补下载 2 项…');
      expect(find.text('补下载 2 项？'), findsOneWidget);
      await click('取消');
      await click('选择新目录…');
      await t.pumpAndSettle();
      await click('就是这个文件夹');
      await spin(t, () => find.text('关联 4 项').evaluate().isNotEmpty);
      await click('关联 4 项');
      await spin(t, () => find.text('恢复原位置').evaluate().isNotEmpty);
      expect(tasks.every((e) => e.explorerUrl.startsWith('${moved.path}/')),
          isTrue);
      final first = tasks.first;
      await first.inspectLocalFile();
      await first.inspectLocalFile(tag: true);
      first.status = Status.pause;
      await first.inspectLocalFile(tag: true);
      first.status = Status.done;
      expect(actions, [
        'previewDownload:${first.explorerUrl}',
        'tagDownload:${first.explorerUrl}'
      ]);
      await click('恢复原位置');
      await spin(t, () => find.text('本批文件已恢复使用原保存位置。').evaluate().isNotEmpty);
      expect(tasks.every((e) => e.explorerUrl.contains('/合集/')), isTrue);
      await click('关闭');
      expect(requests, isNotEmpty);
      expect(requests.toSet(), {'/api/v1/dataset/identity'});
    } finally {
      messenger.setMockMethodCallHandler(MacPanel.channel, null);
      // Hive writes complete in the widget's clock, so close before leaving it.
      var closed = false;
      Database.instance.box.close().then((_) {
        closed = true;
      });
      await spin(t, () => closed);
    }
  });
}
