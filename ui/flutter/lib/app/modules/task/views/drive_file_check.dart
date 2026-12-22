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
  String? root, notice, topFolder;
  final omitted = <String>{};
  bool onlyIssues = false;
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

  Future<void> scan(String? selected, {String? folder}) => run(() async {
        topFolder = folder;
        onlyIssues = false;
        omitted.clear();
        root = selected;
        states.clear();
        for (final t in tasks) {
          final saved = selected == null ? savedDriveLocation(t) : null;
          final result = await inspectDriveFile(
              t, selected ?? saved?.root ?? t.meta.opts.path,
              topFolder: selected == null ? saved?.topFolder : folder,
              cancelled: () => !active);
          if (!active) return;
          setState(() => states[t] = result);
        }
        if (selected == null)
          await Database.instance.box
              .put(key, DateTime.now().millisecondsSinceEpoch);
      });
  Future<void> locate() async {
    final path = await MacPanel.chooseDirectory(title: '选择移动后的文件夹或保存根目录');
    if (!mounted || path == null) return;
    final folder = commonDriveFolder(tasks);
    if (folder == null) {
      await scan(path);
      return;
    }
    final inside = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text('所选目录就是原来的“$folder”吗？'),
                content: Text('所选目录为 $path。若该文件夹已经改名，仍可按内部相对路径核对。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('所选目录包含它')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('就是这个文件夹'))
                ]));
    if (mounted && inside != null)
      await scan(path, folder: inside ? folder : null);
  }

  Future<void> associate(List<Task> matched) => run(() async {
        final updates = <String, Object>{};
        for (final t in matched) {
          if (!active) return;
          if (await inspectDriveFile(t, root!,
                  topFolder: topFolder, cancelled: () => !active) ==
              DriveState.verified)
            updates[driveRecordKey(t)] = topFolder == null
                ? root!
                : {'root': root!, 'topFolder': topFolder};
        }
        if (!await same()) return;
        await Database.instance.box.putAll(updates);
        notice = '已关联 ${updates.length} 项。文件和原始记录均保留，可恢复原位置。';
        root = null;
        topFolder = null;
        onlyIssues = false;
        states.clear();
      });
  Future<void> undo() => run(() async {
        await Database.instance.box.deleteAll(tasks.map(driveRecordKey));
        root = null;
        topFolder = null;
        onlyIssues = false;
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
    final eligibleIds = eligible.map((t) => t.id).toSet();
    final chosen = eligible.where((t) => !omitted.contains(t.id)).toList();
    final shown = onlyIssues
        ? tasks.where((t) => states[t] != DriveState.verified).toList()
        : tasks;
    final last = Database.instance.box.get(key);
    return AlertDialog(
        title: const Text('检查已完成文件'),
        content: SizedBox(
            width: 530,
            height: 330,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                    child: Text(
                        '历史完成 ${tasks.length}/${widget.group.total} · 已检查 ${states.length} · 内容通过 ${matched.length} · 缺失 ${absent.length}')),
                if (!running && states.isNotEmpty)
                  TextButton(
                      onPressed: () => setState(() => onlyIssues = !onlyIssues),
                      child: Text(onlyIssues ? '显示全部' : '只看待核对'))
              ]),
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
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final t = shown[i];
                        return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(children: [
                              if (!running &&
                                  root == null &&
                                  eligibleIds.contains(t.id))
                                Checkbox(
                                    value: !omitted.contains(t.id),
                                    onChanged: (checked) => setState(() {
                                          if (checked == true) {
                                            omitted.remove(t.id);
                                          } else {
                                            omitted.add(t.id);
                                          }
                                        })),
                              Expanded(
                                  child: Tooltip(
                                      message: (root == null
                                              ? savedDrivePath(t) ??
                                                  drivePath(t, t.meta.opts.path)
                                              : drivePath(t, root!,
                                                  topFolder: topFolder)) ??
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
                  onPressed: chosen.isEmpty ? null : () => repair(chosen),
                  child: Text('补下载 ${chosen.length} 项…')),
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
