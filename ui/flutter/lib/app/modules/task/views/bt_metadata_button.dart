import 'dart:typed_data';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../api/api.dart';
import '../../../../macos/mac_panel.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../util/message.dart';

/// A separate action from creating a new torrent. Never send a path for the
/// server to read and never replay an ambiguous response.
class BtMetadataButton extends StatefulWidget {
  final String taskId;
  final ActiveApiSnapshot scope;
  const BtMetadataButton(
      {super.key, required this.taskId, required this.scope});
  @override
  State<BtMetadataButton> createState() => _BtMetadataButtonState();
}

class _BtMetadataButtonState extends State<BtMetadataButton> {
  bool busy = false;
  Future<void> supply() async {
    final owner = widget.scope;
    final id = widget.taskId;
    bool current() =>
        mounted &&
        widget.taskId == id &&
        owner.isCurrent &&
        owner == activeLocalSnapshot;
    if (busy || !current()) return;
    setState(() => busy = true);
    try {
      final picked = await MacPanel.transient(() => MacPanel.chooseFiles(
          title: '选择与此磁力链接匹配的原始种子文件', extensions: const ['torrent']));
      if (!current() || picked == null || picked.length != 1) return;
      final file = File(picked.single);
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        if (current()) showErrorMessage('请选择本机上的普通种子文件。');
        return;
      }
      const limit = 8 << 20;
      final bytes = await file
          .openRead(0, limit + 1)
          .fold(BytesBuilder(copy: false), (b, part) => b..add(part));
      if (!current()) return;
      if (bytes.isEmpty || bytes.length > limit) {
        showErrorMessage('请选择不超过 8 MiB 的完整种子文件。');
        return;
      }
      await supplyMagnetMetadata(owner, id, bytes.takeBytes());
    } on TaskWriteRejected catch (e) {
      if (current()) showErrorMessage(e.message.msg ?? '原任务未接受此种子。');
    } on FileSystemException {
      if (current()) showErrorMessage('无法读取种子，请检查文件和访问权限。');
    } catch (_) {
      if (current()) showErrorMessage('未能确认补充结果，请查看原任务状态。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Tooltip(
      message: '从匹配的 .torrent 文件读取清单，保留原任务和下载目录。',
      child: MacButton(
          onPressed: busy ? null : supply,
          child: Text(busy ? '正在核对…' : '补充原种子…')));
}

class PublicTrackerButton extends StatefulWidget {
  final String taskId;
  final ActiveApiSnapshot scope;
  final int count;
  const PublicTrackerButton(
      {super.key,
      required this.taskId,
      required this.scope,
      required this.count});
  @override
  State<PublicTrackerButton> createState() => _PublicTrackerButtonState();
}

class _PublicTrackerButtonState extends State<PublicTrackerButton> {
  bool busy = false;
  Future<void> search() async {
    final owner = widget.scope;
    final id = widget.taskId;
    final count = widget.count;
    bool current() =>
        mounted &&
        widget.taskId == id &&
        widget.count == count &&
        owner.isCurrent &&
        owner == activeLocalSnapshot;
    if (busy || !current()) return;
    setState(() => busy = true);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认这是公开资源？'),
          content: SingleChildScrollView(
              child: Text(
                  '本次搜源会将资源哈希发送给已配置的 $count 个 HTTPS Tracker，沿用当前网络设置。私有种子或来源不明时请取消。')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认公开并搜源')),
          ],
        ),
      );
      if (ok != true || !current()) return;
      await tryPublicMagnetTrackers(owner, id);
    } on TaskWriteRejected catch (e) {
      if (current()) showErrorMessage(e.message.msg ?? '任务状态已变化，请刷新。');
    } catch (_) {
      if (current()) showErrorMessage('未能确认搜源结果，请查看任务的网络详情。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      MacButton(onPressed: busy ? null : search, child: const Text('扩展公开搜源…'));
}
