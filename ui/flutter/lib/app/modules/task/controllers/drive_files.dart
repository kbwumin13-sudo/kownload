import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../../../api/model/task.dart';
import '../../../../database/database.dart';
import '../../../../macos/mac_panel.dart';

enum DriveState {
  verified('内容核对通过'),
  sizeOnly('大小一致，缺少摘要'),
  changed('内容已更改'),
  wrongSize('大小不符'),
  missing('原位置缺失'),
  offline('保存目录不可用'),
  unavailable('无法读取或路径不安全'),
  placeholder('云端占位文件'),
  extracted('解压后设置为移除'),
  cancelled('已停止');

  const DriveState(this.text);
  final String text;
}

String driveRecordKey(Task t) =>
    'drive.location.${sha256.convert(utf8.encode(jsonEncode([
          t.driveKey,
          t.id,
          t.createdAt.toUtc().toIso8601String(),
          t.meta.opts.path,
          t.memberLabel
        ])))}';

String? drivePath(Task t, String root) {
  final name = t.name, relative = t.memberDirectory;
  if (t.driveKey == null ||
      t.status != Status.done ||
      !p.isAbsolute(root) ||
      name.isEmpty ||
      p.basename(name) != name ||
      name == '.' ||
      name == '..' ||
      p.isAbsolute(relative) ||
      p.split(relative).contains('..') ||
      [root, name, relative].any((s) => s.contains('\x00'))) return null;
  final path = p.normalize(p.join(root, relative, name));
  return p.isWithin(root, path) ? path : null;
}

String? savedDriveRoot(Task t) {
  if (t.driveKey == null || t.status != Status.done) return null;
  try {
    final root = Database.instance.box.get(driveRecordKey(t));
    return root is String && drivePath(t, root) != null ? root : null;
  } catch (_) {
    return null;
  }
}

String? savedDrivePath(Task t) {
  final root = savedDriveRoot(t);
  return root == null ? null : drivePath(t, root);
}

String? driveDigest(Task t) {
  final hash = t.meta.res?.hash.toLowerCase() ?? '';
  if (RegExp(r'^md5:[0-9a-f]{32}$').hasMatch(hash)) return hash.substring(4);
  final extra = t.meta.req.extra;
  final raw =
      extra is Map && extra['file'] is Map ? extra['file']['hash'] : null;
  if (raw is String && RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(raw))
    return raw.toLowerCase();
  return null;
}

typedef DriveProbe = Future<String> Function(String path);
Future<String> probeDrivePath(String path) async =>
    await MacPanel.channel
        .invokeMethod<String>('driveFileKind', {'path': path}) ??
    'unavailable';

Future<DriveState> inspectDriveFile(Task task, String root,
    {DriveProbe probe = probeDrivePath, bool Function()? cancelled}) async {
  final path = drivePath(task, root);
  if (path == null) return DriveState.unavailable;
  try {
    var current = p.normalize(root);
    final base = await probe(current);
    if (base == 'placeholder') return DriveState.placeholder;
    if (base == 'missing') return DriveState.offline;
    if (base != 'directory') return DriveState.unavailable;
    final parts = p.split(p.relative(path, from: current));
    for (final part in parts.indexed) {
      if (cancelled?.call() == true) return DriveState.cancelled;
      current = p.join(current, part.$2);
      final kind = await probe(current);
      if (kind == 'placeholder') return DriveState.placeholder;
      if (kind == 'missing') {
        final opts = task.meta.opts.extra;
        if (task.progress.extractStatus == ExtractStatus.done &&
            opts is Map &&
            opts['deleteAfterExtract'] == true) return DriveState.extracted;
        return await probe(root) == 'directory'
            ? DriveState.missing
            : DriveState.offline;
      }
      if (kind != (part.$1 == parts.length - 1 ? 'file' : 'directory'))
        return DriveState.unavailable;
    }
    final file = File(path);
    if (!p.isWithin(await Directory(root).resolveSymbolicLinks(),
        await file.resolveSymbolicLinks())) return DriveState.unavailable;
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file) return DriveState.unavailable;
    final size = task.meta.res?.size;
    if (size == null || size <= 0) return DriveState.unavailable;
    if (before.size != size) return DriveState.wrongSize;
    final expected = driveDigest(task);
    if (expected == null) return DriveState.sizeOnly;
    final actual = await md5
        .bind(file.openRead().takeWhile((_) => (cancelled?.call() != true)))
        .first;
    if (cancelled?.call() == true) return DriveState.cancelled;
    final after = await file.stat();
    if (before.modified != after.modified ||
        before.changed != after.changed ||
        before.size != after.size) return DriveState.changed;
    return actual.toString() == expected
        ? DriveState.verified
        : DriveState.changed;
  } catch (_) {
    return DriveState.unavailable;
  }
}
