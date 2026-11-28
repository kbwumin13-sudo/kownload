import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;

import '../../../../api/api.dart';
import '../../../../api/model/task.dart';
import '../../../../api/model/task_stats.dart';
import '../../../../util/file_explorer.dart';
import '../../../../util/util.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/macos/mac_glass.dart';
import 'package:gopeed/macos/mac_appearance.dart';
import 'package:gopeed/macos/mac_panel.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../../routes/app_pages.dart';
import '../../../views/copy_button.dart';
import '../../../views/buid_task_list_view.dart';
import '../controllers/task_controller.dart';
import '../controllers/task_downloaded_controller.dart';
import '../controllers/task_downloading_controller.dart';
import 'task_downloaded_view.dart';
import 'task_batch_groups.dart';
import 'http_completion_status.dart';
import 'task_downloading_view.dart';

class TaskView extends GetView<TaskController> {
  final Map<String, HttpCompletionView> httpCompletions;
  const TaskView({Key? key, this.httpCompletions = const {}}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (Util.isMacos()) return _MacTaskView(httpCompletions: httpCompletions);
    final selectTask = controller.selectTask;
    final palette = LiquidPalette.of(context);
    final topInset = MediaQuery.of(context).padding.top;

    return Scaffold(
      key: controller.scaffoldKey,
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          Container(
            padding: EdgeInsets.fromLTRB(20, topInset + 10, 20, 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: palette.hairline, width: .5),
              ),
            ),
            child: Row(
              children: [
                Obx(
                  () => AppleSegmentedControl<int>(
                    height: 28,
                    compact: true,
                    radius: 999,
                    itemPadding: const EdgeInsets.symmetric(horizontal: 13),
                    selectedValue: controller.tabIndex.value,
                    selectedForeground: palette.text,
                    unselectedForeground: palette.secondary,
                    onChanged: (index) {
                      if (controller.tabIndex.value != index) {
                        controller.tabIndex.value = index;
                        final downloadingController =
                            Get.find<TaskDownloadingController>();
                        final downloadedController =
                            Get.find<TaskDownloadedController>();
                        switch (index) {
                          case 0:
                            downloadingController.start();
                            downloadedController.stop();
                            break;
                          case 1:
                            downloadingController.stop();
                            downloadedController.start();
                            break;
                        }
                      }
                    },
                    items: [
                      AppleSegmentItem<int>(
                        value: 0,
                        child: Text('downloading'.tr),
                      ),
                      AppleSegmentItem<int>(
                        value: 1,
                        child: Text('downloaded'.tr),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Tooltip(
                  message: 'create'.tr,
                  child: LiquidPillButton(
                    primary: true,
                    height: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    onPressed: () => Get.rootDelegate.toNamed(Routes.CREATE),
                    child: Text('create'.tr),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Obx(
              () => AppleDirectionalSwitcher(
                index: controller.tabIndex.value,
                child: controller.tabIndex.value == 0
                    ? const TaskDownloadingView(key: ValueKey('tab-downloading'))
                    : const TaskDownloadedView(key: ValueKey('tab-downloaded')),
              ),
            ),
          ),
          if (MediaQuery.sizeOf(context).width >= 600)
            Container(
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: palette.hairline, width: .5),
                ),
              ),
              child: Row(
                children: [
                  Obx(() {
                    final count = controller.tabIndex.value == 0
                        ? (Get.isRegistered<TaskDownloadingController>()
                            ? Get.find<TaskDownloadingController>().tasks.length
                            : 0)
                        : (Get.isRegistered<TaskDownloadedController>()
                            ? Get.find<TaskDownloadedController>().tasks.length
                            : 0);
                    return Text(
                      '$count ${'items'.trParams({'count': '$count'}).replaceAll('$count', '').trim().isEmpty ? '项' : ''}'
                          .trim(),
                      style: LiquidType.numeric(
                        palette.secondary.withValues(alpha: .72),
                        size: 11,
                      ),
                    );
                  }),
                ],
              ),
            ),
        ],
      ),
      endDrawer: Drawer(
        backgroundColor: Colors.transparent,
        elevation: 0,
        width: 312,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
            child: LiquidGlassBox(
              radius: 16,
              blurSigma: 26,
              elevated: true,
              child: Obx(() {
                final task = selectTask.value;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LiquidFileGlyph(
                          name: task?.name ?? '',
                          isFolder: task?.isFolder ?? false,
                          isBitTorrent: task?.protocol == Protocol.bt,
                          size: 34,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: SelectableText(
                              task?.name ?? 'taskDetail'.tr,
                              style: LiquidType.rowTitle(palette.text).copyWith(
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ApplePressable(
                          radius: 999,
                          padding: const EdgeInsets.all(5),
                          hoverColor: palette.hoverFill,
                          onPressed: () => Navigator.of(context).maybePop(),
                          child: Icon(
                            CupertinoIcons.xmark,
                            size: 13.5,
                            color: palette.secondary,
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Divider(
                          color: palette.hairline, height: 1, thickness: .5),
                    ),
                    _detailField(
                      palette: palette,
                      label: 'taskUrl'.tr,
                      value: task?.meta.req.url ?? '',
                      action: CopyButton(task?.meta.req.url),
                    ),
                    _detailField(
                      palette: palette,
                      label: 'downloadPath'.tr,
                      value: task?.explorerUrl ?? '',
                      action: ApplePressable(
                        radius: 999,
                        padding: const EdgeInsets.all(5),
                        hoverColor: palette.hoverFill,
                        onPressed: () => task?.explorer(),
                        child: Icon(
                          CupertinoIcons.folder,
                          size: 15,
                          color: palette.secondary,
                        ),
                      ),
                    ),
                  ],
                );
              }),
            ),
          ),
        ),
      ),
    );
  }

  Widget _detailField({
    required LiquidPalette palette,
    required String label,
    required String value,
    Widget? action,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: LiquidType.sectionLabel(
              palette.secondary.withValues(alpha: .82),
            ),
          ),
          const SizedBox(height: 5),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
            decoration: BoxDecoration(
              color: palette.field,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: palette.hairline, width: .5),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SelectableText(
                    value,
                    style: TextStyle(
                      color: palette.text,
                      fontSize: 12,
                      height: 1.38,
                    ),
                  ),
                ),
                if (action != null) ...[
                  const SizedBox(width: 4),
                  action,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget buildTooltipSubtitle(String? text) {
    final showText = text ?? "";
    return Tooltip(
      message: showText,
      child: Text(showText, overflow: TextOverflow.ellipsis),
    );
  }
}

class _MacTaskView extends StatefulWidget {
  final Map<String, HttpCompletionView> httpCompletions;
  const _MacTaskView({required this.httpCompletions});

  @override
  State<_MacTaskView> createState() => _MacTaskViewState();
}

class _MacTaskViewState extends State<_MacTaskView> {
  late final MacTaskListController taskList;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  final listFocus = FocusNode();
  List<Task> visibleTasks = const [];
  int filter = 0;
  bool inspectorOpen = false;
  double inspectorWidth = 278;
  bool? _sentInspectorVisible;
  bool? _sentInspectorEnabled;

  @override
  void initState() {
    super.initState();
    taskList = Get.put(MacTaskListController());
    if (MacAppearance.state.value.nativeToolbar) {
      search.text = MacAppearance.toolbarSearchQuery.value;
    }
    MacAppearance.toolbarSearchQuery.addListener(_toolbarSearchChanged);
    MacAppearance.searchRequests.addListener(_focusSearch);
    MacAppearance.selectAllRequests.addListener(_selectVisible);
    MacAppearance.inspectorRequests.addListener(_toggleInspector);
  }

  void _focusSearch() {
    if (mounted) {
      searchFocus.requestFocus();
    }
  }

  void _toolbarSearchChanged() {
    final query = MacAppearance.toolbarSearchQuery.value;
    if (mounted && search.text != query) {
      setState(() => search.text = query);
    }
  }

  void _selectVisible() {
    if (mounted && listFocus.hasFocus) {
      taskList.selectVisible(visibleTasks.map((task) => task.id).toList());
    }
  }

  void _toggleInspector() {
    if (mounted && Get.find<TaskController>().selectTask.value != null) {
      setState(() => inspectorOpen = !inspectorOpen);
    }
  }

  void _syncInspectorState(bool visible, bool enabled) {
    if (_sentInspectorVisible == visible && _sentInspectorEnabled == enabled) {
      return;
    }
    _sentInspectorVisible = visible;
    _sentInspectorEnabled = enabled;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        MacAppearance.setInspectorState(visible: visible, enabled: enabled);
      }
    });
  }

  KeyEventResult _handleListKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !node.hasFocus) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final ids = visibleTasks.map((task) => task.id).toList();
    if (keyboard.isMetaPressed && event.logicalKey == LogicalKeyboardKey.keyA) {
      taskList.selectVisible(ids);
      return KeyEventResult.handled;
    }
    if (keyboard.isMetaPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final direction = key == LogicalKeyboardKey.arrowUp
        ? -1
        : key == LogicalKeyboardKey.arrowDown
            ? 1
            : key == LogicalKeyboardKey.home
                ? -2
                : key == LogicalKeyboardKey.end
                    ? 2
                    : null;
    if (direction == null) return KeyEventResult.ignored;
    final id = taskList.moveSelection(ids,
        direction: direction, shift: keyboard.isShiftPressed);
    if (id != null) {
      for (final task in visibleTasks) {
        if (task.id == id) {
          Get.find<TaskController>().selectTask.value = task;
          break;
        }
      }
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    MacAppearance.toolbarSearchQuery.removeListener(_toolbarSearchChanged);
    MacAppearance.searchRequests.removeListener(_focusSearch);
    MacAppearance.selectAllRequests.removeListener(_selectVisible);
    MacAppearance.inspectorRequests.removeListener(_toggleInspector);
    search.dispose();
    searchFocus.dispose();
    listFocus.dispose();
    MacAppearance.setInspectorState(visible: false, enabled: false);
    // Application owns the shared collection used by the lightweight panel.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    final nativeToolbar = MacAppearance.state.value.nativeToolbar;
    final selection = Get.find<TaskController>().selectTask;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            inspectorOpen &&
            !searchFocus.hasFocus) {
          setState(() => inspectorOpen = false);
          return KeyEventResult.handled;
        }
        if (event is! KeyDownEvent ||
            !HardwareKeyboard.instance.isMetaPressed) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.keyF) {
          if (nativeToolbar) {
            MacAppearance.focusToolbarSearch();
          } else {
            searchFocus.requestFocus();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: LayoutBuilder(builder: (context, pageConstraints) {
        final compact = pageConstraints.maxWidth < 750;
        return MacPage(
          title: '',
          headerHeight: 46,
          leading: _segments(context, compact),
          actions: [
            if (!nativeToolbar) ...[
              SizedBox(
                width: compact ? 156 : 216,
                child: MacSearchField(
                  controller: search,
                  focusNode: searchFocus,
                  hint: '搜索下载',
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Tooltip(
                message: 'create'.tr,
                child: MacButton(
                  pill: true,
                  height: MacMetrics.controlHeight,
                  onPressed: () => MacPanel.showPanel(),
                  child: const Text('新建'),
                ),
              ),
            ],
          ],
          child: Obx(() {
            final all = taskList.tasks.toList();
            final query = search.text.trim();
            final visible = filterMacTasks(all, filter, query);
            visibleTasks = visible;
            final visibleIds = visible.map((task) => task.id).toList();
            final visibleSet = visibleIds.toSet();
            if (taskList.selectedTaskIds
                    .any((id) => !visibleSet.contains(id)) ||
                (taskList.selectionAnchor != null &&
                    !visibleSet.contains(taskList.selectionAnchor)) ||
                (taskList.selectionCursor != null &&
                    !visibleSet.contains(taskList.selectionCursor))) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) taskList.reconcileSelection(visibleIds);
              });
            }
            final current = selection.value;
            Task? selected;
            for (final task in visible) {
              if (task.id == current?.id) {
                selected = task;
                break;
              }
            }
            if (current != null && selected == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && selection.value?.id == current.id) {
                  selection.value = null;
                  if (inspectorOpen) setState(() => inspectorOpen = false);
                }
              });
            }
            final canShowInspector =
                selected != null && pageConstraints.maxWidth >= 541;
            final maxInspectorWidth =
                (pageConstraints.maxWidth - 301).clamp(240.0, 360.0);
            final shownInspectorWidth =
                inspectorWidth.clamp(240.0, maxInspectorWidth);
            _syncInspectorState(
                inspectorOpen && canShowInspector, selected != null);
            return Column(children: [
              TaskBatchGroups(tasks: all),
              Expanded(
                  child: Row(
                children: [
                  Expanded(
                    child: Container(
                      color: Colors.transparent,
                      child: taskList.isLoading.value
                          ? const Center(child: CupertinoActivityIndicator())
                          : taskList.error.value != null && visible.isEmpty
                              ? MacEmptyState(
                                  icon: CupertinoIcons.exclamationmark_circle,
                                  title: '加载失败',
                                  message: taskList.error.value,
                                  action: MacButton(
                                    onPressed: taskList.getTasksState,
                                    child: const Text('重试'),
                                  ),
                                )
                              : visible.isEmpty
                                  ? MacEmptyState(
                                      icon: query.isEmpty
                                          ? CupertinoIcons.arrow_down_to_line
                                          : CupertinoIcons.search,
                                      title: query.isEmpty ? '暂无任务' : '没有匹配的任务',
                                      message: query.isEmpty
                                          ? '点击新建任务开始下载'
                                          : '试试其他关键词',
                                      action: query.isEmpty
                                          ? MacButton(
                                              primary: true,
                                              icon: CupertinoIcons.add,
                                              onPressed: MacPanel.showPanel,
                                              child: Text('create'.tr))
                                          : null,
                                    )
                                  : Column(
                                      children: [
                                        if (taskList.error.value != null)
                                          MaterialBanner(
                                            content: const Text('刷新失败，正在重试'),
                                            actions: [
                                              TextButton(
                                                onPressed:
                                                    taskList.getTasksState,
                                                child: const Text('重试'),
                                              ),
                                            ],
                                          ),
                                        Expanded(
                                          child: Focus(
                                            focusNode: listFocus,
                                            onKeyEvent: _handleListKey,
                                            child: Listener(
                                              behavior: HitTestBehavior.opaque,
                                              onPointerDown: (_) =>
                                                  listFocus.requestFocus(),
                                              child: BuildTaskListView(
                                                tasks: visible,
                                                httpCompletions:
                                                    widget.httpCompletions,
                                                selectedTaskIds:
                                                    taskList.selectedTaskIds,
                                                macos: true,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: AppleMotion.duration(context, AppleMotion.fast),
                    switchInCurve: AppleMotion.easeOut,
                    switchOutCurve: AppleMotion.easeOut,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: child,
                    ),
                    child: (inspectorOpen && canShowInspector)
                        ? Row(
                            key: const ValueKey('mac-task-inspector-open'),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(width: 1, color: colors.hairline),
                              SizedBox(
                                width: shownInspectorWidth,
                                child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      MouseRegion(
                                        cursor:
                                            SystemMouseCursors.resizeLeftRight,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onHorizontalDragUpdate: (details) =>
                                              setState(() {
                                            inspectorWidth = (inspectorWidth -
                                                    details.delta.dx)
                                                .clamp(
                                                    240.0, maxInspectorWidth);
                                          }),
                                          child: const SizedBox(width: 6),
                                        ),
                                      ),
                                      Expanded(
                                          child: _MacTaskInspector(
                                        task: selected,
                                        onClose: _toggleInspector,
                                      )),
                                    ]),
                              ),
                            ],
                          )
                        : const SizedBox.shrink(
                            key: ValueKey('mac-task-inspector-closed')),
                  ),
                ],
              )),
              Container(
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                decoration: BoxDecoration(
                    border: Border(
                        top: BorderSide(color: colors.hairline, width: .5))),
                child: Row(children: [
                  Text('${visible.length} 项',
                      style: TextStyle(
                          fontSize: 11,
                          color: colors.secondary.withValues(alpha: .72))),
                ]),
              ),
            ]);
          }),
        );
      }),
    );
  }

  Widget _segments(BuildContext context, bool compact) {
    final c = MacColors.of(context);
    return AppleSegmentedControl<int>(
      height: MacMetrics.controlHeight,
      compact: true,
      radius: 999,
      itemPadding: const EdgeInsets.symmetric(horizontal: 12),
      selectedValue: filter,
      selectedForeground: c.text,
      unselectedForeground: c.secondary,
      onChanged: (next) {
        if (next == filter) return;
        MacPanel.haptic('alignment');
        setState(() => filter = next);
      },
      items: const [
        AppleSegmentItem<int>(value: 2, child: Text('全部')),
        AppleSegmentItem<int>(value: 0, child: Text('未完成')),
        AppleSegmentItem<int>(value: 1, child: Text('已完成')),
      ],
    );
  }
}

class _MacTaskInspector extends StatelessWidget {
  final Task task;
  final VoidCallback onClose;
  const _MacTaskInspector({required this.task, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);
    Widget field(String label, String value, {Widget? action}) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(
                      color: colors.secondary.withValues(alpha: .82),
                      fontSize: 11,
                      fontWeight: FontWeight.w500)),
              const SizedBox(height: 5),
              Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                decoration: BoxDecoration(
                  color: colors.field,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: colors.hairline, width: .5),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: SelectableText(
                        value,
                        style: TextStyle(
                          color: colors.text,
                          fontSize: 12,
                          height: 1.38,
                        ),
                      ),
                    ),
                    if (action != null) ...[
                      const SizedBox(width: 4),
                      action,
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
    return Container(
      color: colors.inspectorSurface,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      child: ListView(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MacFileIcon(name: task.name, isFolder: task.isFolder, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: SelectableText(
                    task.name,
                    style: TextStyle(
                      color: colors.text,
                      fontSize: 13.5,
                      height: 1.3,
                      letterSpacing: -0.1,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              ApplePressable(
                radius: 999,
                padding: const EdgeInsets.all(5),
                hoverColor: colors.hoverFill,
                onPressed: onClose,
                child: MacSymbol('xmark',
                    fallback: CupertinoIcons.xmark,
                    size: 12.5,
                    weight: 'medium',
                    color: colors.secondary),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Divider(color: colors.hairline, height: 1, thickness: .5),
          ),
          field(
            'taskUrl'.tr,
            task.meta.req.url,
            action: CopyButton(task.meta.req.url),
          ),
          field(
            'downloadPath'.tr,
            task.explorerUrl,
            action: ApplePressable(
              radius: 999,
              padding: const EdgeInsets.all(5),
              hoverColor: colors.hoverFill,
              onPressed: task.explorer,
              child: MacSymbol('folder',
                  fallback: CupertinoIcons.folder,
                  size: 14.5,
                  weight: 'regular',
                  color: colors.secondary),
            ),
          ),
          if (task.protocol == null ||
              task.protocol == Protocol.http ||
              task.protocol == Protocol.netdisk)
            _MacTaskDiagnostics(key: ValueKey(task.id), task: task),
        ],
      ),
    );
  }
}

/// Explains how a download is running: phase, streams in use against the
/// limit, whether the server allows segments and why, and the latest failure.
/// Network details stay folded until asked for.
class _MacTaskDiagnostics extends StatefulWidget {
  final Task task;
  const _MacTaskDiagnostics({super.key, required this.task});

  @override
  State<_MacTaskDiagnostics> createState() => _MacTaskDiagnosticsState();
}

class _MacTaskDiagnosticsState extends State<_MacTaskDiagnostics> {
  TaskStats? stats;
  bool details = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.task.status == Status.running) _load();
    });
  }

  Future<void> _load() async {
    try {
      final next = await getTaskStats(widget.task.id);
      if (mounted) setState(() => stats = next);
    } catch (_) {
      // Older cores or removed tasks have no diagnostics to show.
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = stats;
    if (s == null) return const SizedBox.shrink();
    final colors = MacColors.of(context);
    Widget row(String label, String? value) => value == null || value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 72,
                  child: Text(label,
                      style: TextStyle(color: colors.secondary, fontSize: 12)),
                ),
                Expanded(
                  child: SelectableText(value,
                      style: TextStyle(color: colors.text, fontSize: 12)),
                ),
              ],
            ),
          );
    String? ms(String key) {
      final v = s.timings[key];
      if (v == null || v <= 0) return null;
      return v >= 1000 ? '${(v / 1000).toStringAsFixed(1)} 秒' : '$v 毫秒';
    }

    final running = s.runningStreams;
    final limit = s.streamLimit;
    final streams = running == null
        ? null
        : limit == null
            ? '$running'
            : '$running / $limit';
    final reused = s.reusedConnections;
    final created = s.newConnections;
    final timing = [
      if (ms('queueMs') != null) '排队 ${ms('queueMs')}',
      if (s.linkMs != null && s.linkMs! > 0)
        '取链 ${s.linkMs! >= 1000 ? '${(s.linkMs! / 1000).toStringAsFixed(1)} 秒' : '${s.linkMs} 毫秒'}',
      if (ms('resolveMs') != null) '首个响应 ${ms('resolveMs')}',
      if (ms('connectMs') != null) '建连 ${ms('connectMs')}',
      if (ms('tlsMs') != null) 'TLS ${ms('tlsMs')}',
      if (ms('firstByteMs') != null) '首字节 ${ms('firstByteMs')}',
      if (ms('transferMs') != null) '传输 ${ms('transferMs')}',
      if (ms('cooldownMs') != null) '限流等待 ${ms('cooldownMs')}',
    ].join('，');
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('下载诊断', style: TextStyle(color: colors.secondary, fontSize: 12)),
          const SizedBox(height: 8),
          row('阶段', s.netdiskPhase ?? s.phaseLabel),
          row('下载流', streams),
          row('分段', s.rangeLabel),
          row('最近错误', s.lastError),
          ApplePressable(
            radius: 8,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            onPressed: () => setState(() => details = !details),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedRotation(
                  turns: details ? 0.25 : 0.0,
                  duration: AppleMotion.duration(context, AppleMotion.fast),
                  curve: AppleMotion.snappy,
                  child: Icon(CupertinoIcons.chevron_right,
                      size: 12, color: colors.secondary),
                ),
                const SizedBox(width: 4),
                Text('网络细节',
                    style: TextStyle(color: colors.secondary, fontSize: 12)),
              ],
            ),
          ),
          AppleAnimatedCollapse(
            expanded: details,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row('协议', s.protocol),
                  row(
                      '连接',
                      created == null && reused == null
                          ? null
                          : '新建 ${created ?? 0}，复用 ${reused ?? 0}'),
                  row('请求', s.requests?.toString()),
                  row('限流', s.rateLimits == null ? null : '${s.rateLimits} 次'),
                  row('耗时', timing),
                  row(
                      '自适应',
                      s.adaptivePhase == null
                          ? null
                          : '${s.adaptivePhase}${s.adaptiveTarget != null && s.adaptiveTarget! > 0 ? '，目标 ${s.adaptiveTarget}' : ''}'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

extension TaskEnhance on Task {
  bool get isFolder {
    return meta.res?.name.isNotEmpty ?? false;
  }

  String get explorerUrl {
    return path.join(Util.safeDir(meta.opts.path), Util.safeDir(name));
  }

  Future<void> explorer() async {
    if (Util.isDesktop()) {
      await FileExplorer.openAndSelectFile(explorerUrl);
    } else {
      Get.rootDelegate.toNamed(Routes.TASK_FILES, parameters: {'id': id});
    }
  }

  Future<void> open() async {
    if (status != Status.done) {
      return;
    }

    if (isFolder) {
      await explorer();
    } else {
      await OpenFilex.open(explorerUrl);
    }
  }
}
