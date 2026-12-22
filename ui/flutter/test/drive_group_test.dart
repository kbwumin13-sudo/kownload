import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/task.dart';
import 'package:gopeed/app/modules/task/controllers/drive_files.dart';
import 'package:gopeed/app/modules/task/controllers/drive_groups.dart';
import 'package:gopeed/app/modules/task/controllers/drive_repair.dart';
import 'package:gopeed/app/modules/task/controllers/task_controller.dart';
import 'package:gopeed/app/modules/task/views/drive_group_row.dart';
import 'package:gopeed/app/modules/task/views/task_view.dart';
import 'package:gopeed/database/database.dart';
import 'package:hive/hive.dart';

const hash = '900150983cd24fb0d6963f7d28e17f72';
Task member(int i,
    {String root = '/tmp',
    String batch = 'group',
    String? dir,
    int count = 41}) {
  final path = dir ?? '合集/目录${i % 7}';
  final name = '文件${i ~/ 7}.bin';
  return Task.fromJson({
    'id': 't$i',
    'status': i < 38
        ? 'done'
        : i == 40
            ? 'pause'
            : 'error',
    'uploading': false,
    'protocol': 'netdisk',
    'name': name,
    'createdAt': '2026-01-01T00:00:00Z',
    'updatedAt': '2026-01-01T00:00:00Z',
    'progress': {
      'downloaded': 3,
      'used': 1,
      'speed': 0,
      'uploadSpeed': 0,
      'uploaded': 0
    },
    'meta': {
      'req': {
        'url': 'https://pan.baidu.com/s/test',
        'extra': {
          'batchId': batch,
          'provider': 'baidu',
          'source': {'provider': 'baidu', 'shareId': 'test'},
          'accountId': 'uid',
          'accountConnectionId': 'account',
          'file': {
            'id': '$i',
            'name': name,
            'path': path,
            'size': 3,
            'hash': hash,
            'isDir': false
          }
        }
      },
      'res': {
        'size': 3,
        'hash': 'md5:$hash',
        'files': [
          {'name': name, 'size': 3, 'path': path}
        ]
      },
      'opts': {'path': root}
    },
    'driveGroup': {'batch': batch, 'dataset': 'a' * 32, 'count': count}
  });
}

Future<String> kind(String path) async =>
    switch (await FileSystemEntity.type(path, followLinks: false)) {
      FileSystemEntityType.file => 'file',
      FileSystemEntityType.directory => 'directory',
      FileSystemEntityType.notFound => 'missing',
      _ => 'unsupported'
    };

void main() {
  test('41 members, missing history, filters and duplicate identities', () {
    final all = List.generate(41, (i) => member(i));
    final g = DriveGroup.collect(all).values.single;
    expect(g.count(Status.done), 38);
    expect(g.targets('retry').map((t) => t.id), ['t38', 't39']);
    expect(g.targets('resume').single.id, 't40');
    expect(g.settled, isFalse);
    expect(DriveRows(all, all, {}).selectable, isEmpty);
    expect(DriveRows(all, all, {}).rows, [isA<DriveGroup>()]);
    final match = filterMacTasks(all, 2, '目录2');
    expect(DriveRows(all, match, {}, searching: true).selectable, match);
    expect(match.length, 6);
    expect(DriveGroup.collect(all.take(38)).values.single.missing, 3);
    expect(DriveGroup.collect([all.first, all.first]), isEmpty);
    expect(DriveGroup.collect([all.first, member(2, count: 22)]), isEmpty);
    expect(DriveGroup.collect([all.first, member(2, batch: 'other')]),
        hasLength(2));
    all.last.status = Status.done;
    expect(g.settled, isTrue);
  });
  testWidgets('group exposes scoped actions and a toggle', (tester) async {
    final g =
        DriveGroup.collect(List.generate(41, (i) => member(i))).values.single;
    var toggled = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DriveGroupRow(
                group: g,
                expanded: false,
                searching: false,
                toggle: () => toggled = true))));
    await tester.tap(find.text('合集'));
    expect(toggled, isTrue);
    await tester.tap(find.byTooltip('批次操作'));
    await tester.pumpAndSettle();
    expect(find.text('只重试失败项（2）'), findsOneWidget);
    expect(find.text('继续已暂停项（1）'), findsOneWidget);
    expect(find.text('检查本批文件…'), findsOneWidget);
  });
  test('41 paths, 3 missing, one restored, same-size edit and relocation',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    final box = Database.instance.box = await Hive.openBox('test');
    final all = List.generate(
        41, (i) => member(i, root: dir.path)..status = Status.done);
    final paths = all.map((t) => t.explorerUrl).toSet();
    expect(paths, hasLength(41));
    for (final t in all) {
      final file = File(t.explorerUrl);
      await file.parent.create(recursive: true);
      await file.writeAsString('abc');
      await File('${dir.path}/${t.name}').writeAsString('old');
    }
    Future<DriveState> inspect(Task t) =>
        inspectDriveFile(t, dir.path, probe: kind);
    for (final t in all) {
      expect(await inspect(t), DriveState.verified);
    }
    for (final t in all.take(3)) {
      await File(t.explorerUrl).delete();
    }
    final lost = [
      for (final t in all)
        if (await inspect(t) == DriveState.missing) t
    ];
    expect(lost, all.take(3));
    expect(lost.every(canRepair), isTrue);
    await File(lost.first.explorerUrl).writeAsString('abc');
    expect([
      for (final t in lost)
        if (await inspect(t) == DriveState.missing) t
    ], lost.skip(1));
    final id = repairId(lost.first);
    expect(id, repairId(member(0, root: dir.path)));
    expect(id, isNot(repairId(member(0, root: dir.path, batch: 'other'))));
    final edited = all.last;
    await File(edited.explorerUrl).writeAsString('xyz');
    expect(await inspect(edited), DriveState.changed);
    expect(
        await inspectDriveFile(edited, dir.path,
            probe: (_) async => 'placeholder'),
        DriveState.placeholder);
    expect(await inspectDriveFile(edited, '${dir.path}/offline', probe: kind),
        DriveState.offline);
    expect(
        await inspectDriveFile(edited, dir.path,
            probe: kind, cancelled: () => true),
        DriveState.cancelled);
    expect(await inspect(member(3, dir: '../escape')), DriveState.unavailable);
    final moved = await Directory('${dir.path}/new').create();
    await Directory('${dir.path}/合集').rename('${moved.path}/合集');
    final t = all.first;
    expect(await inspectDriveFile(t, moved.path, probe: kind),
        DriveState.verified);
    final original = t.explorerUrl;
    await box.put(driveRecordKey(t), moved.path);
    expect(await File(t.explorerUrl).readAsString(), 'abc');
    expect(t.meta.opts.path, dir.path);
    expect(canRepair(t), isFalse);
    await box.delete(driveRecordKey(t));
    expect(t.explorerUrl, original);
    await Link('${dir.path}/合集').create('${moved.path}/合集');
    expect(await inspect(t), DriveState.unavailable);
    final renamed =
        await Directory('${moved.path}/合集').rename('${moved.path}/改名后');
    expect(commonDriveFolder(all), '合集');
    expect(commonDriveFolder([t, member(1, dir: '其他/目录')]), isNull);
    expect(
        await inspectDriveFile(t, renamed.path, probe: kind, topFolder: '合集'),
        DriveState.verified);
    expect(
        await inspectDriveFile(t, renamed.path, probe: kind, topFolder: '其他'),
        DriveState.unavailable);
    await box.put(driveRecordKey(t), {'root': renamed.path, 'topFolder': '合集'});
    expect(await File(t.explorerUrl).readAsString(), 'abc');
    expect(canRepair(t), isFalse);
    await box.delete(driveRecordKey(t));
    expect(t.explorerUrl, original);
    (t.meta.req.extra as Map).remove('accountConnectionId');
    expect(canRepair(t), isFalse);
  });
}
