import 'package:flutter/cupertino.dart';

/// This choice applies to this task only. Closing the dialog never changes
/// the application's default engine or the network configuration.
Future<bool?> confirmPublicQB(BuildContext context) =>
    showCupertinoDialog<bool>(
      context: context,
      builder: (dialog) => CupertinoAlertDialog(
        title: const Text('用 qBittorrent 下载公开磁力？'),
        content: const Text('仅限公开资源。此任务由 qBittorrent 5.2.3 独立运行，'
            '不使用应用内代理，节点可看到网络出口 IP。下载期间会向其他节点上传。'
            '\n将在所选位置新建子目录，下载全部文件，完成后停止做种。独立任务逐个运行。'
            '\n需要已安装的 Apple Silicon 版 qBittorrent，且同意其使用提示。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('确认公开并下载'),
          ),
        ],
      ),
    );
