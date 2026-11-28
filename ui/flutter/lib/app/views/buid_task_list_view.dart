import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:gopeed/macos/mac_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_context_menu/flutter_context_menu.dart';
import 'package:get/get.dart';

import '../../api/api.dart';
import '../../api/model/request.dart';
import '../../api/model/resolve_task.dart';
import '../../api/model/task.dart';
import '../modules/task/views/http_completion_status.dart';
import '../modules/task/views/http_task_retry_button.dart';
import '../../api/model/task_stats.dart';
import '../../util/message.dart';
import '../../util/util.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/macos/mac_glass.dart';
import 'package:gopeed/macos/mac_appearance.dart';
import '../../theme/apple_motion.dart';
import '../../theme/liquid_glass.dart';
import 'package:flutter/gestures.dart';
import '../modules/app/controllers/app_controller.dart';
import '../modules/task/controllers/task_controller.dart';
import '../modules/task/controllers/task_downloaded_controller.dart';
import '../modules/task/controllers/task_downloading_controller.dart';
import '../modules/task/views/task_view.dart';
import '../routes/app_pages.dart';
import 'mac_task_failure.dart';

/// Compact diagnostics for a running row: streams in use against the limit,
/// or the rate-limit wait that explains a stall.
String streamsLabel(TaskStats? stats) {
  if (stats == null) return '';
  if (stats.coolingDown) return stats.phaseLabel ?? '';
  final running = stats.runningStreams;
  final limit = stats.streamLimit;
  if (running == null) return '';
  return limit == null ? '$running 连接' : '$running/$limit 连接';
}

class BuildTaskListView extends GetView {
  final List<Task> tasks;
  final List<String> selectedTaskIds;
  final bool macos;
  final Map<String, HttpCompletionView> httpCompletions;

  const BuildTaskListView({
    Key? key,
    required this.tasks,
    required this.selectedTaskIds,
    this.macos = false,
    this.httpCompletions = const {},
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (macos && Util.isMacos()) {
      return buildTaskList(context, tasks);
    }
    return Obx(() {
      if (tasks.isEmpty) {
        return LiquidEmptyState(
          icon: CupertinoIcons.arrow_down_to_line,
          title: 'noTasks'.tr == 'noTasks' ? '暂无任务' : 'noTasks'.tr,
          action: LiquidPillButton(
            primary: true,
            height: 30,
            onPressed: () => Get.rootDelegate.toNamed(Routes.CREATE),
            child: Text('create'.tr),
          ),
        );
      }
      return buildTaskList(context, tasks);
    });
  }

  Widget buildTaskList(BuildContext context, tasks) {
    if (macos) {
      return ListView.builder(
        physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
        itemCount: tasks.length,
        itemBuilder: (context, index) => item(context, tasks[index]),
      );
    }
    final isNarrow = MediaQuery.sizeOf(context).width < 600;
    final palette = LiquidPalette.of(context);
    return ListView.separated(
      physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics()),
      padding: EdgeInsets.fromLTRB(
        isNarrow ? 10 : 16,
        10,
        isNarrow ? 10 : 16,
        isNarrow ? 96 : 20,
      ),
      itemCount: tasks.length,
      separatorBuilder: (context, index) => Padding(
        padding: const EdgeInsets.only(left: 52, right: 10),
        child: Divider(color: palette.hairline, height: 1, thickness: .5),
      ),
      itemBuilder: (context, index) => item(context, tasks[index]),
    );
  }

  Widget item(BuildContext context, Task task) {
    final appController = Get.find<AppController>();
    final taskController = Get.find<TaskController>();
    final taskListController = macos
        ? Get.find<MacTaskListController>()
        : taskController.tabIndex.value == 0
            ? Get.find<TaskDownloadingController>()
            : Get.find<TaskDownloadedController>();
    final macList =
        taskListController is MacTaskListController ? taskListController : null;
    Task? currentTask() => taskListController.tasks
        .firstWhereOrNull((current) => current.id == task.id);
    Future<void> openRecovery() =>
        showTaskRecovery(context, task, macList!.recovery,
            refresh: taskListController.getTasksState,
            currentTask: currentTask);

    bool isDone() {
      return task.status == Status.done;
    }

    bool isRunning() {
      return task.status == Status.running;
    }

    bool isSelect() {
      return selectedTaskIds.contains(task.id);
    }

    bool isFolderTask() {
      return task.isFolder;
    }

    Future<void> showDeleteDialog(List<String> ids) {
      final appController = Get.find<AppController>();

      final context = Get.context!;

      return showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          title: Text('deleteTask'.trParams({'count': ids.length.toString()})),
          content: Obx(
            () => CheckboxListTile(
              value:
                  appController.downloaderConfig.value.extra.lastDeleteTaskKeep,
              title: Text(
                'deleteTaskTip'.tr,
                style: context.textTheme.bodyLarge,
              ),
              onChanged: (v) {
                appController.downloaderConfig.update((val) {
                  val!.extra.lastDeleteTaskKeep = v!;
                });
              },
            ),
          ),
          actions: [
            TextButton(child: Text('cancel'.tr), onPressed: () => Get.back()),
            TextButton(
              child: Text(
                'confirm'.tr,
                style: const TextStyle(color: Colors.redAccent),
              ),
              onPressed: () async {
                try {
                  final force = !appController
                      .downloaderConfig.value.extra.lastDeleteTaskKeep;
                  await appController.saveConfig();
                  await deleteTasks(ids, force);
                  Get.back();
                } catch (e) {
                  showErrorMessage(e);
                }
              },
            ),
          ],
        ),
      );
    }

    Future<void> showUpdateUrlDialog(BuildContext context, Task task) async {
      final urlController = TextEditingController(text: task.meta.req.url);
      final headerControllers =
          <MapEntry<TextEditingController, TextEditingController>>[];

      // Initialize with existing headers if available
      if (task.meta.req.extra != null && task.meta.req.extra is Map) {
        final extra = task.meta.req.extra as Map<String, dynamic>;
        if (extra.containsKey('header') && extra['header'] is Map) {
          final headers = extra['header'] as Map<String, dynamic>;
          for (final entry in headers.entries) {
            headerControllers.add(
              MapEntry(
                TextEditingController(text: entry.key),
                TextEditingController(text: entry.value.toString()),
              ),
            );
          }
        }
      }

      // Add one empty header row by default if none exists
      if (headerControllers.isEmpty) {
        headerControllers.add(
          MapEntry(TextEditingController(), TextEditingController()),
        );
      }

      return showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: Text('updateUrl'.tr),
              content: SizedBox(
                width: 400,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: urlController,
                        decoration: InputDecoration(
                          labelText: 'downloadLink'.tr,
                          hintText: 'updateUrlDialogHint'.tr,
                          icon: const Icon(Icons.link),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'httpHeader'.tr,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      ...headerControllers.asMap().entries.map((entry) {
                        final index = entry.key;
                        final controllers = entry.value;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: controllers.key,
                                  decoration: InputDecoration(
                                    hintText: 'httpHeaderName'.tr,
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: controllers.value,
                                  decoration: InputDecoration(
                                    hintText: 'httpHeaderValue'.tr,
                                    isDense: true,
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.add),
                                onPressed: () {
                                  setState(() {
                                    headerControllers.add(
                                      MapEntry(
                                        TextEditingController(),
                                        TextEditingController(),
                                      ),
                                    );
                                  });
                                },
                                iconSize: 20,
                              ),
                              IconButton(
                                icon: const Icon(Icons.remove),
                                onPressed: () {
                                  if (headerControllers.length <= 1) {
                                    return;
                                  }
                                  setState(() {
                                    headerControllers.removeAt(index);
                                  });
                                },
                                iconSize: 20,
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  child: Text('cancel'.tr),
                  onPressed: () => Get.back(),
                ),
                TextButton(
                  child: Text('confirm'.tr),
                  onPressed: () async {
                    try {
                      // Build headers map
                      final headers = <String, String>{};
                      for (final entry in headerControllers) {
                        final key = entry.key.text.trim();
                        final value = entry.value.text.trim();
                        if (key.isNotEmpty) {
                          headers[key] = value;
                        }
                      }

                      final reqExtra = {
                        'header': headers,
                      };

                      // Create patch request
                      final patchData = ResolveTask(
                        req: Request(
                          url: urlController.text.trim(),
                          protocol: task.meta.req.protocol,
                          extra: reqExtra,
                        ),
                      );

                      await patchTask(task.id, patchData);
                      if (task.handoff?.blocked == true) {
                        final result = await Get.find<AppController>()
                            .checkBrowserHandoff(task);
                        showMessage('浏览器交接', result.message);
                      } else {
                        await continueTask(task.id);
                      }
                      Get.back();
                    } catch (e) {
                      showErrorMessage(e);
                    }
                  },
                ),
              ],
            );
          },
        ),
      );
    }

    double getProgress() {
      final totalSize = task.meta.res?.size ?? 0;
      return totalSize <= 0 ? 0 : task.progress.downloaded / totalSize;
    }

    String getExtractionStatusText() {
      switch (task.progress.extractStatus) {
        case ExtractStatus.extracting:
          return '${'extracting'.tr} ${task.progress.extractProgress}%';
        case ExtractStatus.done:
          return 'extractDone'.tr;
        case ExtractStatus.error:
          return 'extractError'.tr;
        case ExtractStatus.waitingParts:
          return 'waitingParts'.tr;
        default:
          return '';
      }
    }

    String getProgressText() {
      if (task.handoff?.blocked == true)
        return macos ? '' : task.handoff!.label;
      if (isDone()) {
        return Util.fmtByte(task.meta.res!.size);
      }
      if (task.meta.res == null) {
        return "";
      }
      final total = task.meta.res!.size;
      return Util.fmtByte(task.progress.downloaded) +
          (total > 0 ? " / ${Util.fmtByte(total)}" : "");
    }

    // Get percentage text, e.g. " (50.5%)"
    String getPercentText() {
      final total = task.meta.res?.size ?? 0;
      if (total <= 0 || isDone()) return "";
      double p = getProgress();
      return "(${(p * 100).toStringAsFixed(1)}%)";
    }

    // Get ETA text, e.g. "00:05:30"
    String getEtaText() {
      if (isDone()) return "";
      if (!isRunning()) return "";

      final total = task.meta.res?.size ?? 0;
      final downloaded = task.progress.downloaded;
      final speed = task.progress.speed;

      // If speed is 0 or total unknown, don't show time
      if (total <= 0 || speed <= 0) {
        return "";
      }

      final remainingBytes = total - downloaded;
      // If remaining bytes <= 0, download is essentially complete
      if (remainingBytes <= 0) {
        return "";
      }

      // Use ceiling division to avoid showing 0 seconds when there's still data remaining
      final remainingSeconds = (remainingBytes + speed - 1) ~/ speed;

      // If time is too long (e.g. > 1 day), return > 1d
      if (remainingSeconds > 86400) return "> 1d";

      Duration duration = Duration(seconds: remainingSeconds);
      String twoDigits(int n) => n.toString().padLeft(2, "0");

      if (duration.inHours > 0) {
        return "${twoDigits(duration.inHours)}:${twoDigits(duration.inMinutes.remainder(60))}:${twoDigits(duration.inSeconds.remainder(60))}";
      } else {
        return "${twoDigits(duration.inMinutes.remainder(60))}:${twoDigits(duration.inSeconds.remainder(60))}";
      }
    }

    // Filter selected task ids that are still in the task list
    filterSelectedTaskIds(Iterable<String> selectedTaskIds) => selectedTaskIds
        .where((id) => tasks.any((task) => task.id == id))
        .toList();

    // Build context menu entries
    final contextMenuEntries = <ContextMenuEntry>[
      MenuItem(
        icon: const Icon(Icons.checklist),
        label: Text('selectAll'.tr),
        onSelected: (_) {
          if (tasks.isEmpty) return;
          if (macos
              ? tasks.every((task) => selectedTaskIds.contains(task.id))
              : selectedTaskIds.isNotEmpty) {
            taskListController.selectedTaskIds([]);
          } else {
            taskListController.selectedTaskIds(tasks.map((e) => e.id).toList());
          }
        },
      ),
      MenuItem(
        icon: const Icon(Icons.check),
        label: Text('select'.tr),
        onSelected: (_) {
          if (isSelect()) {
            taskListController.selectedTaskIds(
              taskListController.selectedTaskIds
                  .where((element) => element != task.id)
                  .toList(),
            );
          } else {
            taskListController.selectedTaskIds([
              ...taskListController.selectedTaskIds,
              task.id,
            ]);
          }
        },
      ),
      const MenuDivider(),
      MenuItem(
        icon: const Icon(Icons.play_arrow),
        label: Text(task.handoff?.blocked == true ? '检查交接' : 'continue'.tr),
        enabled: !isDone() && !isRunning(),
        onSelected: (_) async {
          try {
            if (task.handoff?.blocked == true) {
              final result =
                  await Get.find<AppController>().checkBrowserHandoff(task);
              showMessage('浏览器交接', result.message);
              return;
            }
            final ids = filterSelectedTaskIds({
              ...taskListController.selectedTaskIds,
              task.id,
            })
                .where((id) => tasks.any((t) =>
                    t.id == id &&
                    t.handoff?.blocked != true &&
                    macList?.recovery.blocksWrite(t) != true &&
                    !hasUnconfirmedHttpRetry(t) &&
                    t.status != Status.done &&
                    t.status != Status.running))
                .toList();
            if (ids.isNotEmpty) await continueAllTasks(ids);
          } catch (e) {
            showErrorMessage(e);
          } finally {
            taskListController.selectedTaskIds([]);
          }
        },
      ),
      MenuItem(
        icon: const Icon(Icons.pause),
        label: Text('pause'.tr),
        enabled: !isDone() && isRunning(),
        onSelected: (_) async {
          try {
            await pauseAllTasks(
              filterSelectedTaskIds({
                ...taskListController.selectedTaskIds,
                task.id,
              })
                  .where(
                    (id) => tasks.any(
                      (t) => t.id == id && t.status == Status.running,
                    ),
                  )
                  .toList(),
            );
          } catch (e) {
            showErrorMessage(e);
          } finally {
            taskListController.selectedTaskIds([]);
          }
        },
      ),
      MenuItem(
        icon: const Icon(Icons.delete),
        label: Text('delete'.tr),
        onSelected: (_) async {
          try {
            await showDeleteDialog(
              filterSelectedTaskIds({
                ...taskListController.selectedTaskIds,
                task.id,
              }),
            );
          } finally {
            taskListController.selectedTaskIds([]);
          }
        },
      ),
      if (task.status == Status.error && macList != null)
        MenuItem(
          icon: const Icon(Icons.info_outline),
          label: Text('taskRecoveryDetails'.tr),
          onSelected: (_) => openRecovery(),
        ),
      if (canSyncTaskLogin(task))
        MenuItem(
          icon: const Icon(Icons.login),
          label: Text('taskRecoverySyncDrive'.tr),
          enabled: macList?.recovery.blocksWrite(task) != true,
          onSelected: (_) => openTaskLogin(task),
        ),
      const MenuDivider(),
      if (canReplaceTaskLink(task, null) &&
          (task.status == Status.pause || macList == null))
        MenuItem.submenu(
          icon: const Icon(Icons.link),
          label: Text('updateUrl'.tr),
          enabled: !hasUnconfirmedHttpRetry(task) &&
              macList?.recovery.blocksWrite(task) != true,
          items: [
            MenuItem(
              icon: const Icon(Icons.edit_note),
              label: Text('updateUrlManual'.tr),
              onSelected: (_) async {
                await showUpdateUrlDialog(context, task);
              },
            ),
            MenuItem(
              icon: Icon(
                appController.pendingUpdateTask.value?.id == task.id
                    ? Icons.cancel
                    : Icons.sensors,
              ),
              label: Text(
                appController.pendingUpdateTask.value?.id == task.id
                    ? 'updateUrlCancelListen'.tr
                    : 'updateUrlListen'.tr,
              ),
              onSelected: (_) {
                if (appController.pendingUpdateTask.value?.id == task.id) {
                  appController.pendingUpdateTask.value = null;
                } else {
                  appController.pendingUpdateTask.value = PendingUpdateTask(
                    id: task.id,
                    name: task.name,
                  );
                }
              },
            ),
          ],
        ),
    ];

    final contextMenu = ContextMenu(
      entries: contextMenuEntries,
      padding: const EdgeInsets.all(8.0),
    );

    if (macos && Util.isMacos()) {
      final colors = MacColors.of(context);
      final extraction = getExtractionStatusText();
      final httpCompletion = HttpCompletionView.forTask(task) ??
          (task.protocol == Protocol.http ? httpCompletions[task.id] : null);
      var status = task.handoff?.blocked == true
          ? task.handoff!.label
          : isDone()
              ? 'downloaded'.tr
              : isRunning()
                  ? (task.progress.mediaPhase == 'merge'
                      ? (Get.locale?.languageCode == 'zh' ? '合并中' : 'Merging')
                      : task.fetchingTorrentInfo
                          ? (Get.locale?.languageCode == 'zh'
                              ? '正在获取种子信息'
                              : 'Fetching torrent info')
                          : 'downloading'.tr)
                  : task.status == Status.pause
                      ? 'pause'.tr
                      : task.status == Status.error
                          ? 'error'.tr
                          : task.status == Status.wait
                              ? (Get.locale?.languageCode == 'zh'
                                  ? '等待中'
                                  : 'Waiting')
                              : (Get.locale?.languageCode == 'zh'
                                  ? '准备中'
                                  : 'Ready');
      if (task.handoff?.blocked != true && httpCompletion != null) {
        status = httpCompletion.labelFor(task.status);
      }
      void selectRow({bool pointer = false}) {
        (taskListController as MacTaskListController).selectRow(
          tasks.map<String>((Task item) => item.id).toList(),
          task.id,
          shift: HardwareKeyboard.instance.isShiftPressed ||
              (pointer && MacAppearance.pointerShift),
          toggle: HardwareKeyboard.instance.isMetaPressed ||
              (pointer && MacAppearance.pointerMeta),
        );
        taskController.selectTask.value = task;
      }

      Widget rowAction({
        required String tooltip,
        required String symbol,
        required IconData fallback,
        required Color color,
        required VoidCallback? onPressed,
      }) =>
          Tooltip(
            message: tooltip,
            child: ApplePressable(
              radius: 999,
              padding: const EdgeInsets.all(6),
              hoverColor: isSelect()
                  ? Colors.white.withValues(alpha: .16)
                  : colors.hoverFill,
              onPressed: onPressed,
              child: AppleSymbolMorph(
                child: MacSymbol(
                  symbol,
                  key: ValueKey(symbol),
                  fallback: fallback,
                  size: 15,
                  weight: 'medium',
                  color:
                      onPressed == null ? color.withValues(alpha: .38) : color,
                ),
              ),
            ),
          );

      return ContextMenuRegion(
        contextMenu: contextMenu,
        child: Obx(
          () {
            final selected = isSelect();
            return AppleHoverSurface(
              builder: (context, hovered) => AnimatedContainer(
                duration: AppleMotion.duration(context, AppleMotion.fast),
                curve: AppleMotion.snappy,
                margin: const EdgeInsets.symmetric(vertical: 1.5),
                constraints: const BoxConstraints(minHeight: 62),
                decoration: BoxDecoration(
                  color: selected
                      ? colors.accent
                      : (hovered ? colors.hoverFill : Colors.transparent),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Listener(
                  onPointerDown: (event) {
                    if (event.buttons & kPrimaryMouseButton != 0) {
                      selectRow(pointer: true);
                    }
                  },
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      if (taskController.selectTask.value?.id != task.id) {
                        selectRow();
                      }
                    },
                    onDoubleTap: task.open,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 9),
                      child: Row(
                        children: [
                          MacFileIcon(
                            name: task.name,
                            isFolder: isFolderTask(),
                            size: 32,
                            fallbackColor: selected
                                ? Colors.white
                                : (task.status == Status.error
                                    ? colors.danger
                                    : colors.secondary),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        task.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: selected
                                              ? Colors.white
                                              : colors.text,
                                          fontSize: 13.5,
                                          letterSpacing: -0.1,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    if (appController
                                            .pendingUpdateTask.value?.id ==
                                        task.id)
                                      Tooltip(
                                        message: 'updateUrlListeningTip'.tr,
                                        child: Icon(
                                          Icons.hearing,
                                          size: 14,
                                          color: selected
                                              ? Colors.white
                                              : colors.accent,
                                        ),
                                      ),
                                  ],
                                ),
                                if (!isDone() &&
                                    task.handoff?.blocked != true &&
                                    (isRunning() ||
                                        task.progress.downloaded > 0)) ...[
                                  const SizedBox(height: 5),
                                  AppleSmoothProgress(
                                    value: getProgress()
                                        .clamp(0.0, 1.0)
                                        .toDouble(),
                                    height: 3,
                                    highlighted: selected,
                                    color: selected
                                        ? Colors.white
                                        : (task.status == Status.error
                                            ? colors.danger
                                            : (isRunning()
                                                ? colors.accent
                                                : colors.secondary
                                                    .withValues(alpha: .36))),
                                    trackColor: selected
                                        ? Colors.white.withValues(alpha: .28)
                                        : colors.hairline,
                                  ),
                                ],
                                if (task.progress.extractStatus ==
                                    ExtractStatus.extracting) ...[
                                  const SizedBox(height: 4),
                                  AppleSmoothProgress(
                                    value: (task.progress.extractProgress / 100)
                                        .clamp(0.0, 1.0)
                                        .toDouble(),
                                    height: 2.5,
                                    highlighted: selected,
                                    color: selected
                                        ? Colors.white
                                        : colors.success,
                                  ),
                                ],
                                const SizedBox(height: 4),
                                if (task.status == Status.error &&
                                    httpCompletion == null &&
                                    task.diskImageStatusKey == null)
                                  MacTaskFailure(
                                      key: ValueKey('failure-${task.id}'),
                                      task: task,
                                      stage: macList!.recovery.stage(task),
                                      afterLinkUpdate:
                                          macList.recovery.isLinkUpdate(task),
                                      suffix: getProgressText(),
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: selected
                                              ? Colors.white
                                              : colors.danger))
                                else
                                  Text(
                                    [
                                      if (macList!.recovery.stage(task)
                                          case final stage?)
                                        stage.label,
                                      task.diskImageStatusKey?.tr ?? status,
                                      getProgressText(),
                                      getPercentText(),
                                      if (isRunning() && task.progress.speed > 0)
                                        '${Util.fmtByte(task.progress.speed)}/s',
                                      if (getEtaText().isNotEmpty)
                                        '剩余 ${getEtaText()}',
                                      if (isRunning())
                                        streamsLabel((taskListController
                                                as MacTaskListController)
                                            .stats[task.id]),
                                      if (extraction.isNotEmpty) extraction,
                                    ]
                                        .where((part) => part.isNotEmpty)
                                        .join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: selected
                                          ? Colors.white.withValues(alpha: .85)
                                          : task.status == Status.error
                                              ? colors.danger
                                              : colors.secondary
                                                  .withValues(alpha: .84),
                                      fontSize: 11.5,
                                      letterSpacing: 0.02,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (task.status == Status.error)
                            rowAction(
                              tooltip: 'taskRecoveryDetails'.tr,
                              symbol: 'info.circle',
                              fallback: CupertinoIcons.info_circle,
                              color: selected ? Colors.white : colors.secondary,
                              onPressed: openRecovery,
                            ),
                          if (isDone())
                            rowAction(
                              tooltip: 'downloadPath'.tr,
                              symbol: 'folder',
                              fallback: CupertinoIcons.folder,
                              color: selected ? Colors.white : colors.secondary,
                              onPressed: task.explorer,
                            )
                          else if (task.protocol == Protocol.http &&
                              task.status == Status.error &&
                              task.handoff?.blocked != true)
                            HttpTaskRetryButton(
                                key: ValueKey('retry-${task.id}'),
                                task: task,
                                feedback: macList.recovery,
                                color:
                                    selected ? Colors.white : colors.secondary,
                                legacyContinue: () => continueTask(task.id,
                                    distinguishRejection: true),
                                refresh: () async {
                                  await taskListController.getTasksState();
                                },
                                notice: (message) =>
                                    showMessage('httpRetry'.tr, message))
                          else if (task.status == Status.error &&
                              task.handoff?.blocked != true &&
                              (task.protocol == Protocol.media ||
                                  task.protocol == Protocol.netdisk))
                            rowAction(
                              tooltip: (canSyncTaskLogin(task)
                                      ? 'taskRecoverySyncDrive'
                                      : 'httpRetry')
                                  .tr,
                              symbol: canSyncTaskLogin(task)
                                  ? 'person.crop.circle'
                                  : 'arrow.clockwise',
                              fallback: canSyncTaskLogin(task)
                                  ? CupertinoIcons.person_crop_circle
                                  : CupertinoIcons.arrow_clockwise,
                              color: selected ? Colors.white : colors.secondary,
                              onPressed: macList.recovery.blocksWrite(task)
                                  ? null
                                  : () {
                                      MacPanel.haptic('alignment');
                                      if (canSyncTaskLogin(task)) {
                                        openTaskLogin(task);
                                      } else {
                                        continueFailedTask(
                                            task,
                                            macList.recovery,
                                            taskListController.getTasksState);
                                      }
                                    },
                            )
                          else
                            rowAction(
                              tooltip: task.handoff?.blocked == true
                                  ? '检查交接'
                                  : isRunning()
                                      ? 'pause'.tr
                                      : 'continue'.tr,
                              symbol: task.handoff?.blocked == true
                                  ? 'arrow.clockwise'
                                  : isRunning()
                                      ? 'pause.fill'
                                      : 'play.fill',
                              fallback: task.handoff?.blocked == true
                                  ? CupertinoIcons.arrow_clockwise
                                  : isRunning()
                                      ? CupertinoIcons.pause_fill
                                      : CupertinoIcons.play_fill,
                              color: selected ? Colors.white : colors.secondary,
                              onPressed: !isRunning() &&
                                      task.handoff?.blocked != true &&
                                      (macList.recovery.blocksWrite(task) ||
                                          hasUnconfirmedHttpRetry(task))
                                  ? null
                                  : () async {
                                      MacPanel.haptic('alignment');
                                      try {
                                        if (isRunning()) {
                                          await pauseTask(task.id);
                                        } else {
                                          if (task.handoff?.blocked == true) {
                                            final result = await Get.find<
                                                    AppController>()
                                                .checkBrowserHandoff(task);
                                            showMessage(
                                                '浏览器交接', result.message);
                                          } else {
                                            await continueTask(task.id);
                                          }
                                        }
                                        await taskListController
                                            .getTasksState();
                                      } catch (e) {
                                        showErrorMessage(e);
                                      }
                                    },
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    final palette = LiquidPalette.of(context);
    final extraction = getExtractionStatusText();

    Widget quietAction({
      required String tooltip,
      required IconData icon,
      required Color color,
      required VoidCallback? onPressed,
    }) =>
        Tooltip(
          message: tooltip,
          child: ApplePressable(
            radius: 999,
            padding: const EdgeInsets.all(6),
            hoverColor: isSelect()
                ? Colors.white.withValues(alpha: .16)
                : palette.hoverFill,
            onPressed: onPressed,
            child: AppleSymbolMorph(
              child: Icon(
                icon,
                key: ValueKey(icon.codePoint),
                size: 15.5,
                color: onPressed == null ? color.withValues(alpha: .35) : color,
              ),
            ),
          ),
        );

    return ContextMenuRegion(
      contextMenu: contextMenu,
      child: Obx(
        () {
          final selected = isSelect();
          final isPendingUpdate =
              appController.pendingUpdateTask.value?.id == task.id;
          final showProgressBar = !isDone() &&
              task.handoff?.blocked != true &&
              (isRunning() || task.progress.downloaded > 0);
          final statusText = task.handoff?.blocked == true
              ? task.handoff!.label
              : isDone()
                  ? ''
                  : isRunning()
                      ? ''
                      : task.status == Status.pause
                          ? 'pause'.tr
                          : task.status == Status.error
                              ? 'error'.tr
                              : '';

          final metaLine = [
            if (statusText.isNotEmpty) statusText,
            getProgressText(),
            if (isRunning() && task.progress.speed > 0)
              '${Util.fmtByte(task.progress.speed)}/s',
            if (getEtaText().isNotEmpty) getEtaText(),
            if (extraction.isNotEmpty) extraction,
          ].where((part) => part.isNotEmpty).join(' · ');

          return AppleHoverSurface(
            builder: (context, hovered) => AnimatedContainer(
              duration: AppleMotion.duration(context, AppleMotion.fast),
              curve: AppleMotion.snappy,
              margin: const EdgeInsets.symmetric(vertical: 1.5),
              constraints: const BoxConstraints(minHeight: 58),
              decoration: BoxDecoration(
                color: selected
                    ? palette.accent
                    : (hovered ? palette.hoverFill : Colors.transparent),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    taskController.scaffoldKey.currentState?.openEndDrawer();
                    taskController.selectTask.value = task;
                  },
                  onDoubleTap: () {
                    task.open();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 9),
                    child: Row(
                      children: [
                        LiquidFileGlyph(
                          name: task.name,
                          isFolder: isFolderTask(),
                          isBitTorrent: task.protocol == Protocol.bt,
                          size: 30,
                          color: selected
                              ? Colors.white
                              : (task.status == Status.error
                                  ? palette.danger
                                  : null),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      task.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: LiquidType.rowTitle(
                                        selected ? Colors.white : palette.text,
                                      ),
                                    ),
                                  ),
                                  if (isPendingUpdate)
                                    Tooltip(
                                      message: 'updateUrlListeningTip'.tr,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.only(left: 6),
                                        child: Icon(
                                          Icons.hearing,
                                          size: 14,
                                          color: selected
                                              ? Colors.white
                                              : palette.accent,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (showProgressBar) ...[
                                const SizedBox(height: 5),
                                AppleSmoothProgress(
                                  value:
                                      getProgress().clamp(0.0, 1.0).toDouble(),
                                  height: 3,
                                  highlighted: selected,
                                  color: selected
                                      ? Colors.white
                                      : (task.status == Status.error
                                          ? palette.danger
                                          : (isRunning()
                                              ? palette.accent
                                              : palette.secondary
                                                  .withValues(alpha: .36))),
                                  trackColor: selected
                                      ? Colors.white.withValues(alpha: .28)
                                      : palette.hairline,
                                ),
                              ],
                              if (task.progress.extractStatus ==
                                  ExtractStatus.extracting) ...[
                                const SizedBox(height: 4),
                                AppleSmoothProgress(
                                  value: (task.progress.extractProgress / 100.0)
                                      .clamp(0.0, 1.0),
                                  height: 2.5,
                                  highlighted: selected,
                                  color: selected
                                      ? Colors.white
                                      : palette.success,
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                metaLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LiquidType.numeric(
                                  selected
                                      ? Colors.white.withValues(alpha: .86)
                                      : (task.status == Status.error
                                          ? palette.danger
                                          : palette.secondary
                                              .withValues(alpha: .84)),
                                  size: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isDone())
                              quietAction(
                                tooltip: 'downloadPath'.tr,
                                icon: CupertinoIcons.folder,
                                color: selected
                                    ? Colors.white
                                    : palette.secondary,
                                onPressed: () => task.explorer(),
                              )
                            else if (isRunning())
                              quietAction(
                                tooltip: 'pause'.tr,
                                icon: CupertinoIcons.pause_fill,
                                color: selected
                                    ? Colors.white
                                    : palette.secondary,
                                onPressed: () async {
                                  try {
                                    await pauseTask(task.id);
                                  } catch (e) {
                                    showErrorMessage(e);
                                  }
                                },
                              )
                            else if (task.protocol == Protocol.http &&
                                task.status == Status.error &&
                                task.handoff?.blocked != true)
                              HttpTaskRetryButton(
                                key: ValueKey('retry-${task.id}'),
                                task: task,
                                color: selected
                                    ? Colors.white
                                    : palette.secondary,
                                legacyContinue: () => continueTask(task.id),
                                refresh: () async {
                                  await taskListController.getTasksState();
                                },
                                notice: (message) => showMessage('重试', message),
                              )
                            else
                              quietAction(
                                tooltip: task.handoff?.blocked == true
                                    ? '检查交接'
                                    : 'continue'.tr,
                                icon: task.handoff?.blocked == true
                                    ? CupertinoIcons.arrow_clockwise
                                    : CupertinoIcons.play_fill,
                                color: selected
                                    ? Colors.white
                                    : palette.secondary,
                                onPressed: () async {
                                  try {
                                    if (task.handoff?.blocked == true) {
                                      final result = await Get.find<
                                              AppController>()
                                          .checkBrowserHandoff(task);
                                      showMessage('浏览器交接', result.message);
                                    } else {
                                      await continueTask(task.id);
                                    }
                                  } catch (e) {
                                    showErrorMessage(e);
                                  }
                                },
                              ),
                            quietAction(
                              tooltip: 'delete'.tr,
                              icon: CupertinoIcons.trash,
                              color: selected
                                  ? Colors.white.withValues(alpha: .82)
                                  : palette.secondary
                                      .withValues(alpha: hovered ? .85 : .48),
                              onPressed: () => showDeleteDialog([task.id]),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
