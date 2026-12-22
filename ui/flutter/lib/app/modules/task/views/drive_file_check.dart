import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import '../../../../api/api.dart' as api;
import '../../../../api/model/task.dart';
import '../../../../api/task_batch_api.dart';
import '../../../../database/database.dart';
import '../../../../macos/mac_panel.dart';
import '../../../../util/util.dart';
import '../controllers/drive_files.dart';
import '../controllers/drive_groups.dart';
import '../controllers/drive_repair.dart';

Future<void> showDriveCheck(BuildContext context, DriveGroup group) =>
    showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _Check(group));

class _Check extends StatefulWidget {
  final DriveGroup group;
  const _Check(this.group);
  @override
  State<_Check> createState() => _CheckState();
}

class _CheckState extends State<_Check> {
  late final tasks =
      widget.group.members.where((t) => t.status == Status.done).toList();
  late final key =
      'drive.check.${sha256.convert(utf8.encode(widget.group.key))}';
  final states = <Task, DriveState>{};
  final snapshot = api.activeLocalSnapshot;
  bool running = false, stop = false;
  String? root, notice;
  bool get active => mounted && !stop && snapshot?.isCurrent == true;
  Future<bool> same() async =>
      active &&
      (await ScopedTaskBatchApi.readIdentity(snapshot!)).datasetId ==
          tasks.first.driveGroup!.dataset &&
      active;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) scan(null);
    });
  }

  Future<void> run(Future<void> Function() work) async {
    if (running) return;
    setState(() {
      running = true;
      stop = false;
      notice = null;
    });
    try {
      if (!await same()) throw StateError('changed');
      await work();
    } catch (_) {
      notice = '未能完成，请核对文件权限、下载服务和原账号。已提交的操作请在任务列表查看。';
    } finally {
      if (mounted)
        setState(() {
          running = false;
          if (stop) notice = '已停止，保留已核对的结果。';
        });
    }
  }

  Future<void> scan(String? selected) => run(() async {
        root = selected;
        states.clear();
        for (final t in tasks) {
          final result = await inspectDriveFile(
              t, selected ?? savedDriveRoot(t) ?? t.meta.opts.path,
              cancelled: () => !active);
          if (!active) return;
          setState(() => states[t] = result);
        }
        if (selected == null)
          await Database.instance.box
              .put(key, DateTime.now().millisecondsSinceEpoch);
      });
  Future<void> locate() async {
    final path = await MacPanel.chooseDirectory(title: '选择包含原相对目录的保存根目录');
    if (mounted && path != null) await scan(path);
  }

  Future<void> associate(List<Task> matched) => run(() async {
        final updates = <String, String>{};
        for (final t in matched) {
          if (!active) return;
          if (await inspectDriveFile(t, root!, cancelled: () => !active) ==
              DriveState.verified) updates[driveRecordKey(t)] = root!;
        }
        if (!await same()) return;
        await Database.instance.box.putAll(updates);
        notice = '已关联 ${updates.length} 项。文件和原始记录均保留，可恢复原位置。';
        root = null;
        states.clear();
      });
  Future<void> undo() => run(() async {
        await Database.instance.box.deleteAll(tasks.map(driveRecordKey));
        root = null;
        states.clear();
        notice = '本批文件已恢复使用原保存位置。';
      });
  Future<void> repair(List<Task> members) async {
    final size = members.fold<int>(0, (n, t) => n + t.meta.res!.size);
    final paths = members.map((t) => t.meta.opts.path).toSet().join('\n');
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text('补下载 ${members.length} 项？'),
                content: SingleChildScrollView(
                    child: Text(
                        '使用原百度账号直下，最多 ${Util.fmtByte(size)}。不转存。已恢复的文件将跳过，保留原任务。\n\n保存到 $paths\n\n${members.map((t) => t.memberLabel).join("\n")}')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('确认补下载'))
                ]));
    if (ok != true || !mounted) return;
    await run(() async {
      final n = await repairDriveMembers(members, () => active);
      notice = '已确认 $n 项补下载记录。已恢复或无法确认的项目不会重复提交。下载完成后请重新检查。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final matched =
        tasks.where((t) => states[t] == DriveState.verified).toList();
    final absent = tasks.where((t) => states[t] == DriveState.missing).toList();
    final eligible = absent.where(canRepair).toList();
    final last = Database.instance.box.get(key);
    return AlertDialog(
        title: const Text('检查已完成文件'),
        content: SizedBox(
            width: 530,
            height: 330,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '历史完成 ${tasks.length}/${widget.group.total} · 已检查 ${states.length} · 内容通过 ${matched.length} · 缺失 ${absent.length}'),
              if (root != null)
                Text('待关联目录  $root',
                    maxLines: 2, overflow: TextOverflow.ellipsis)
              else if (last is int)
                Text(
                    '上次完整检查  ${DateTime.fromMillisecondsSinceEpoch(last).toString().split(".").first}'),
              if (running)
                LinearProgressIndicator(
                    value: states.length < tasks.length
                        ? states.length / tasks.length
                        : null),
              const SizedBox(height: 8),
              Expanded(
                  child: ListView.builder(
                      itemCount: tasks.length,
                      itemBuilder: (_, i) {
                        final t = tasks[i];
                        return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(children: [
                              Expanded(
                                  child: Tooltip(
                                      message: drivePath(
                                              t,
                                              root ??
                                                  savedDriveRoot(t) ??
                                                  t.meta.opts.path) ??
                                          t.memberLabel,
                                      child: Text(t.memberLabel,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis))),
                              const SizedBox(width: 12),
                              Text(states[t]?.text ?? '待检查')
                            ]));
                      })),
              if (notice != null)
                Text(notice!)
              else if (root == null && absent.length > eligible.length)
                const Text('部分缺失项无法确认原账号或文件身份，仅提供本地核对。')
              else if (root != null)
                const Text('仅关联相对路径和内容均匹配的文件。不会移动文件或重新下载。')
            ])),
        actions: [
          if (!running) ...[
            TextButton(onPressed: () => scan(null), child: const Text('重新检查')),
            TextButton(onPressed: locate, child: const Text('选择新目录…')),
            if (tasks.any((t) => savedDriveRoot(t) != null))
              TextButton(onPressed: undo, child: const Text('恢复原位置')),
            if (root != null && matched.isNotEmpty)
              FilledButton(
                  onPressed: () => associate(matched),
                  child: Text('关联 ${matched.length} 项')),
            if (root == null && eligible.isNotEmpty)
              FilledButton(
                  onPressed: () => repair(eligible),
                  child: Text('补下载 ${eligible.length} 项…')),
          ],
          TextButton(
              onPressed: () {
                if (running) {
                  setState(() => stop = true);
                } else {
                  Navigator.pop(context);
                }
              },
              child: Text(running ? '停止' : '关闭'))
        ]);
  }
}
