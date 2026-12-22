import '../../../../api/api.dart' as api;
import '../../../../api/model/options.dart';
import '../../../../api/model/task.dart';
import '../../../../api/model/task_batch_operation.dart';
import '../../../../api/netdisk.dart';
import '../../../../api/task_batch_api.dart';
import '../../../../database/database.dart';
import 'drive_files.dart';

bool canRepair(Task t) {
  final e = t.meta.req.extra;
  if (t.driveKey == null ||
      t.status != Status.done ||
      e is! Map ||
      e['provider'] != 'baidu' ||
      e['source'] is! Map ||
      e['source']['provider'] != 'baidu' ||
      e['source']['shareId'] is! String ||
      e['source']['shareId'] == '' ||
      e['accountConnectionId'] is! String ||
      e['accountConnectionId'] == '' ||
      e['accountId'] is! String ||
      e['accountId'] == '' ||
      e['file'] is! Map ||
      driveDigest(t) == null) return false;
  final f = e['file'];
  return f['hash'] is String &&
      (f['hash'] as String).length == 32 &&
      f['name'] == t.name &&
      (f['path'] ?? '') == t.memberDirectory &&
      f['size'] == t.meta.res?.size &&
      f['isDir'] == false &&
      drivePath(t, t.meta.opts.path) != null &&
      savedDriveRoot(t) == null;
}

String repairId(Task t) =>
    driveRecordKey(t).replaceFirst('drive.location.', 'repair-');

// Each original task has one durable operation. A lost receipt or a second
// click may query it, never submit a different selection under a fresh ID.
Future<int> repairDriveMembers(List<Task> tasks, bool Function() active) async {
  final snapshot = api.activeLocalSnapshot;
  if (snapshot == null || tasks.isEmpty) return 0;
  final identity = await ScopedTaskBatchApi.readIdentity(snapshot);
  final core = ScopedTaskBatchApi(snapshot: snapshot, identity: identity);
  final disk = NetdiskApi();
  final accounts = await disk.accounts();
  if (!snapshot.isCurrent || !active()) return 0;
  final current = {for (final t in await api.getTasks([])) t.id: t};
  var accepted = 0;
  for (final t in tasks) {
    final now = current[t.id];
    if (!snapshot.isCurrent || !active()) break;
    if (now == null ||
        !canRepair(now) ||
        identity.datasetId != now.driveGroup!.dataset ||
        repairId(now) != repairId(t) ||
        driveDigest(now) != driveDigest(t)) continue;
    final e = now.meta.req.extra as Map;
    final account = e['accountConnectionId'] as String;
    if (!accounts.any((a) =>
        a.provider == 'baidu' &&
        a.id == account &&
        a.accountId == e['accountId'] &&
        a.identityVerified)) continue;
    final id = repairId(now);
    final ref = TaskBatchOperationRef(
        namespace: TaskBatchOperationRef.namespaceV1, operationId: id);
    final box = Database.instance.box;
    if (box.containsKey(id)) {
      final prior = await core.query(ref);
      if (!prior.requiresQuery && prior.createdTaskIds.length == 1) accepted++;
      continue;
    }
    if (await inspectDriveFile(now, now.meta.opts.path) != DriveState.missing ||
        !active() ||
        !snapshot.isCurrent) continue;
    final source =
        NetdiskSource.fromJson(Map<String, dynamic>.from(e['source']));
    final file = NetdiskFile.fromJson(Map<String, dynamic>.from(e['file']));
    final plan = await disk.prepare(
        source, '', [file], Options(path: now.meta.opts.path),
        operationId: id,
        accountConnectionId: account,
        allowTemporaryTransfer: false,
        proxy: now.meta.req.proxy);
    if (plan.operationId != id || plan.reqs.length != 1 || !snapshot.isCurrent)
      continue;
    final item = plan.reqs.single;
    final extra = item['req']['extra'];
    final selected = extra['file'];
    if (extra['accountConnectionId'] != account ||
        extra['accountId'] != e['accountId'] ||
        selected['id'] != file.id ||
        selected['hash'] != file.hash ||
        selected['size'] != file.size ||
        selected['name'] != file.name ||
        (selected['path'] ?? '') != file.path ||
        item['opts']['path'] != now.meta.opts.path ||
        item['opts']['name'] != file.name) continue;
    if (!await core.stillSameDataset() ||
        await inspectDriveFile(now, now.meta.opts.path) != DriveState.missing ||
        !active() ||
        !snapshot.isCurrent ||
        box.containsKey(id)) continue;
    await box.put(id, true);
    if (!active() || !snapshot.isCurrent) {
      await box.delete(id);
      break;
    }
    var reply = await core.createPreparedNetdisk(ref, plan.reqs);
    if (reply.requiresQuery && snapshot.isCurrent)
      reply = await core.query(ref);
    if (!reply.requiresQuery && reply.createdTaskIds.length == 1) accepted++;
  }
  return accepted;
}
