import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../api/api.dart' as api;
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../../../util/browser_download/browser_download.dart';
import '../../../../util/util.dart';
import '../../../views/breadcrumb_view.dart';
import '../controllers/task_files_controller.dart';

class TaskFilesView extends GetView<TaskFilesController> {
  const TaskFilesView({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = LiquidPalette.of(context);
    final topInset = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          Container(
            padding: EdgeInsets.fromLTRB(12, topInset + 8, 16, 8),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: palette.hairline, width: .5),
              ),
            ),
            child: Row(
              children: [
                ApplePressable(
                  radius: 999,
                  padding: const EdgeInsets.all(6),
                  hoverColor: palette.hoverFill,
                  onPressed: () => Get.rootDelegate.popRoute(),
                  child: Icon(
                    CupertinoIcons.chevron_left,
                    size: 16,
                    color: palette.text,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Obx(
                    () => Text(
                      controller.task.value?.meta.res?.name ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LiquidType.title(palette.text),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Obx(() {
              final fileList = controller.fileList;
              final breadcrumbItems = ['/'];
              if (fileList.isNotEmpty) {
                final file = fileList.first;
                final path = file.path.substring(1);
                if (path.isNotEmpty) {
                  final pathArr = path.split('/');
                  for (int i = 0; i < pathArr.length; i++) {
                    breadcrumbItems.add(pathArr[i]);
                  }
                }
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Breadcrumb(
                    items: breadcrumbItems,
                    onItemTap: (index) {
                      final targetDirArr = <String>[];
                      for (int i = 0; i <= index; i++) {
                        targetDirArr.add(breadcrumbItems[i]);
                      }
                      controller
                          .toDir(targetDirArr.join('/').replaceFirst('//', '/'));
                    },
                  ).paddingOnly(left: 20, top: 12, bottom: 8, right: 20),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                      itemCount: fileList.length,
                      separatorBuilder: (_, __) => Padding(
                        padding: const EdgeInsets.only(left: 48, right: 10),
                        child: Divider(
                            color: palette.hairline, height: 1, thickness: .5),
                      ),
                      itemBuilder: (context, index) {
                        final meta = controller.task.value!.meta;
                        final file = fileList[index];
                        final realFileName = meta.res!.name.isEmpty
                            ? (meta.opts.name.isEmpty
                                ? file.name
                                : meta.opts.name)
                            : '';
                        final fileRelativePath = file.filePath(realFileName);
                        final filePath = Util.safePathJoin(
                            [meta.opts.path, meta.res!.name, fileRelativePath]);
                        final fileName = basename(filePath);
                        return AppleHoverSurface(
                          builder: (context, hovered) => Container(
                            decoration: BoxDecoration(
                              color: hovered
                                  ? palette.hoverFill
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: file.isDirectory
                                  ? () => controller.toDir(file.fullPath)
                                  : null,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 9),
                                child: Row(
                                  children: [
                                    LiquidFileGlyph(
                                      name: fileName,
                                      isFolder: file.isDirectory,
                                      size: 28,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            fileName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: LiquidType.rowTitle(
                                                palette.text),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            file.isDirectory
                                                ? 'items'.trParams({
                                                    'count': controller
                                                        .dirItemCount(
                                                            file.fullPath)
                                                        .toString()
                                                  })
                                                : Util.fmtByte(file.size),
                                            style: LiquidType.numeric(
                                                palette.secondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (!file.isDirectory)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: Util.isWeb()
                                            ? () {
                                                final accessUrl = api.join(
                                                    '/fs/tasks/${controller.task.value!.id}$fileRelativePath');
                                                return [
                                                  ApplePressable(
                                                    radius: 999,
                                                    padding:
                                                        const EdgeInsets.all(6),
                                                    hoverColor:
                                                        palette.hoverFill,
                                                    onPressed: () => launchUrl(
                                                      Uri.parse(accessUrl),
                                                      webOnlyWindowName:
                                                          '_blank',
                                                    ),
                                                    child: Icon(
                                                      CupertinoIcons
                                                          .arrow_up_right_square,
                                                      size: 16,
                                                      color: palette.secondary,
                                                    ),
                                                  ),
                                                  ApplePressable(
                                                    radius: 999,
                                                    padding:
                                                        const EdgeInsets.all(6),
                                                    hoverColor:
                                                        palette.hoverFill,
                                                    onPressed: () => download(
                                                        accessUrl, fileName),
                                                    child: Icon(
                                                      CupertinoIcons
                                                          .arrow_down_to_line,
                                                      size: 16,
                                                      color: palette.secondary,
                                                    ),
                                                  ),
                                                ];
                                              }()
                                            : [
                                                ApplePressable(
                                                  radius: 999,
                                                  padding:
                                                      const EdgeInsets.all(6),
                                                  hoverColor: palette.hoverFill,
                                                  onPressed: () async {
                                                    await OpenFilex.open(
                                                        filePath);
                                                  },
                                                  child: Icon(
                                                    CupertinoIcons
                                                        .arrow_up_right_square,
                                                    size: 16,
                                                    color: palette.secondary,
                                                  ),
                                                ),
                                                ApplePressable(
                                                  radius: 999,
                                                  padding:
                                                      const EdgeInsets.all(6),
                                                  hoverColor: palette.hoverFill,
                                                  onPressed: () {
                                                    final xfile =
                                                        XFile(filePath);
                                                    Share.shareXFiles([xfile]);
                                                  },
                                                  child: Icon(
                                                    CupertinoIcons.share,
                                                    size: 16,
                                                    color: palette.secondary,
                                                  ),
                                                ),
                                              ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            }),
          ),
        ],
      ),
    );
  }
}
