import '../../../../macos/mac_glass.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../../api/api.dart' as api;
import '../../../../api/http_recovery_api.dart';
import '../../../../api/model/task.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../util/util.dart';
import '../controllers/drive_groups.dart';
import '../controllers/task_controller.dart';
import 'http_task_retry_button.dart';
import 'drive_file_check.dart';

class DriveGroupRow extends StatefulWidget {
  final DriveGroup group;
  final bool expanded, searching;
  final VoidCallback toggle;
  const DriveGroupRow(
      {super.key,
      required this.group,
      required this.expanded,
      required this.searching,
      required this.toggle});
  @override
  State<DriveGroupRow> createState() => _DriveGroupRowState();
}

class _DriveGroupRowState extends State<DriveGroupRow> {
  bool busy = false;
  String? notice;
  Future<void> act(String command) async {
    if (busy) return;
    final group = widget.group;
    if (command == 'check') {
      await showDriveCheck(context, group);
      return;
    }
    final snapshot = api.activeApiSnapshot;
    if (snapshot == null) return;
    final list = Get.find<MacTaskListController>();
    final targets = group.targets(command);
    if (targets.isEmpty) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final identity = await HttpRecoveryApi.readIdentity(snapshot);
      if (!mounted ||
          !snapshot.isCurrent ||
          identity?.datasetId != group.members.first.driveGroup!.dataset) {
        throw StateError('changed');
      }
      final current = {for (final t in list.tasks) t.id: t};
      final valid = targets.where((t) {
        final now = current[t.id];
        return now != null &&
            now.driveKey == group.key &&
            now.status == t.status &&
            !list.recovery.blocksWrite(now) &&
            !hasUnconfirmedHttpRetry(now);
      }).toList();
      if (valid.isEmpty) throw StateError('changed');
      var n = 0;
      if (command == 'retry') {
        for (final t in valid) {
          if (!mounted || !snapshot.isCurrent) break;
          try {
            if (await retryDriveMember(t, list.recovery)) n++;
          } catch (_) {
            // Preserve each member's feedback and continue with other failures.
          }
        }
      } else {
        final ids = valid.map((t) => t.id).toList();
        if (command == 'pause') {
          await api.pauseAllTasks(ids);
        } else {
          await api.continueAllTasks(ids);
        }
        n = ids.length;
      }
      if (mounted && n != targets.length)
        setState(() => notice = '已受理 $n 项，其他项请展开单独核对');
    } catch (_) {
      if (mounted) setState(() => notice = '操作结果待核对，请展开查看各项状态');
    } finally {
      if (mounted) setState(() => busy = false);
      if (snapshot.isCurrent) await list.getTasksState();
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final c = MacColors.of(context);
    final size =
        group.members.fold<int>(0, (n, t) => n + (t.meta.res?.size ?? 0));
    final downloaded =
        group.members.fold<int>(0, (n, t) => n + t.progress.downloaded);
    final known = group.missing == 0 &&
        group.members.every((t) => (t.meta.res?.size ?? 0) > 0);
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(
              child: InkWell(
                  onTap: widget.searching ? null : widget.toggle,
                  borderRadius: BorderRadius.circular(9),
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          vertical: 7, horizontal: 6),
                      child: Row(children: [
                        Icon(
                            widget.expanded
                                ? CupertinoIcons.chevron_down
                                : CupertinoIcons.chevron_right,
                            size: 13,
                            color: c.secondary),
                        const SizedBox(width: 10),
                        const MacFileIcon(name: '', isFolder: true, size: 26),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(group.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 14,
                                      color: c.text,
                                      fontWeight: FontWeight.w500)),
                              Text(
                                  notice ??
                                      '${group.summary} · ${Util.fmtByte(downloaded)}${known ? " / ${Util.fmtByte(size)}" : ""}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, color: c.secondary))
                            ]))
                      ])))),
          if (busy)
            const CupertinoActivityIndicator()
          else if (group.count(Status.done) > 0 ||
              ['pause', 'resume', 'retry']
                  .any((cmd) => group.targets(cmd).isNotEmpty))
            PopupMenuButton<String>(
                tooltip: '批次操作',
                onSelected: act,
                icon: Icon(CupertinoIcons.ellipsis_circle,
                    size: 19, color: c.secondary),
                itemBuilder: (_) => [
                      for (final item in const {
                        'pause': '暂停下载',
                        'resume': '继续已暂停项',
                        'retry': '只重试失败项'
                      }.entries)
                        if (group.targets(item.key).isNotEmpty)
                          PopupMenuItem(
                              value: item.key,
                              child: Text(
                                  '${widget.searching ? '整批 · ' : ''}${item.value}（${group.targets(item.key).length}）')),
                      if (group.count(Status.done) > 0)
                        const PopupMenuItem(
                            value: 'check', child: Text('检查本批文件…')),
                    ])
        ]));
  }
}
