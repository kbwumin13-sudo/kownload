import 'dart:async';
import 'bt_metadata_button.dart';
import 'http_task_retry_button.dart';
import 'dart:math' as math;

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
import '../../../../util/message.dart';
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
import '../controllers/drive_groups.dart';
import '../controllers/drive_files.dart';
import 'task_batch_groups.dart';
import 'http_completion_status.dart';
import 'mac_task_details.dart';
import 'mac_task_progress.dart';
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
                    ? const TaskDownloadingView(
                        key: ValueKey('tab-downloading'))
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
                      '$count ${'items'.trParams({
                                    'count': '$count'
                                  }).replaceAll('$count', '').trim().isEmpty ? '项' : ''}'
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
  final _expandedGroups = <String>{};
  List<Task> visibleTasks = const [];
  int filter = 0;
  bool _searchOpen = false;
  bool? _detailsPreference;
  bool _detailsVisible = false;
  String? _automaticTaskId;
  ActiveApiSnapshot? _apiScope;
  bool? _sentInspectorVisible;
  bool? _sentInspectorEnabled;

  @override
  void initState() {
    super.initState();
    taskList = Get.put(MacTaskListController());
    searchFocus.addListener(_searchBlur);
    if (MacAppearance.state.value.nativeToolbar) {
      search.text = MacAppearance.toolbarSearchQuery.value;
    }
    MacAppearance.toolbarSearchQuery.addListener(_toolbarSearchChanged);
    MacAppearance.searchRequests.addListener(_focusSearch);
    MacAppearance.selectAllRequests.addListener(_selectVisible);
    MacAppearance.inspectorRequests.addListener(_toggleInspector);
    _apiScope = activeApiSnapshot;
    activeApiSnapshotChanges.addListener(_updateDetailsScope);
  }

  void _updateDetailsScope() {
    final previous = _apiScope;
    final current = activeApiSnapshot;
    if (previous == null) {
      _apiScope = current;
      return;
    }
    setState(() {
      _apiScope = current;
      _expandedGroups.clear();
      _detailsPreference = false;
      _detailsVisible = false;
      _automaticTaskId = null;
    });
    Get.find<TaskController>().selectTask.value = null;
  }

  void _focusSearch() {
    if (mounted) {
      setState(() => _searchOpen = true);
      searchFocus.requestFocus();
    }
  }

  void _searchBlur() {
    if (mounted && !searchFocus.hasFocus && search.text.isEmpty) {
      setState(() => _searchOpen = false);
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
    if (mounted &&
        (Get.find<TaskController>().selectTask.value != null ||
            _automaticTaskId != null)) {
      setState(() => _detailsPreference = !_detailsVisible);
    }
  }

  void _showTaskDetails() {
    if (_detailsPreference != true) setState(() => _detailsPreference = true);
  }

  void _hideTaskDetails() {
    setState(() => _detailsPreference = false);
    listFocus.requestFocus();
  }

  HttpCompletionView? _completionFor(Task task) =>
      HttpCompletionView.forTask(task) ??
      (task.protocol == Protocol.http ? widget.httpCompletions[task.id] : null);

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
    if (key == LogicalKeyboardKey.space &&
        node.hasPrimaryFocus &&
        !keyboard.isShiftPressed &&
        taskList.selectedTaskIds.length == 1) {
      final selected = taskList.selectedTaskIds.single;
      for (final item in visibleTasks) {
        if (item.id == selected && item.supportsFileActions) {
          unawaited(item.inspectLocalFile());
          return KeyEventResult.handled;
        }
      }
    }
    if (key == LogicalKeyboardKey.enter &&
        node.hasPrimaryFocus &&
        Get.find<TaskController>().selectTask.value != null) {
      _showTaskDetails();
      return KeyEventResult.handled;
    }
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
    activeApiSnapshotChanges.removeListener(_updateDetailsScope);
    search.dispose();
    searchFocus.removeListener(_searchBlur);
    searchFocus.dispose();
    listFocus.dispose();
    MacAppearance.setInspectorState(visible: false, enabled: false);
    // Application owns the shared collection used by the lightweight panel.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = MacColors.of(context);

    final selection = Get.find<TaskController>().selectTask;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            _searchOpen &&
            searchFocus.hasFocus) {
          setState(() {
            search.clear();
            _searchOpen = false;
          });
          listFocus.requestFocus();
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            _detailsVisible &&
            !searchFocus.hasFocus) {
          _hideTaskDetails();
          return KeyEventResult.handled;
        }
        if (event is! KeyDownEvent ||
            !HardwareKeyboard.instance.isMetaPressed) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.keyF) {
          _focusSearch();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: LayoutBuilder(builder: (context, pageConstraints) {
        final compact = pageConstraints.maxWidth < 750;
        final separateSearch = pageConstraints.maxWidth < 440;
        final searchField = MacSearchField(
          controller: search,
          focusNode: searchFocus,
          hint: '搜索下载',
          onChanged: (_) => setState(() {}),
        );
        return MacPage(
          title: '',
          headerHeight: 46,
          leading: _segments(context, compact),
          bottom: separateSearch && _searchOpen ? searchField : null,
          actions: [
            if (activeApiSnapshot?.taskBatchRoute?.supported == true)
              MenuAnchor(
                  style: MenuStyle(
                      backgroundColor: WidgetStatePropertyAll(colors.cardGlass),
                      shape: WidgetStatePropertyAll(RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)))),
                  menuChildren: [
                    SizedBox(
                        width: 420,
                        height: 288,
                        child: Obx(() => TaskBatchGroups(
                            tasks: taskList.tasks.toList(),
                            initiallyExpanded: true))),
                  ],
                  builder: (context, menu, _) => MacButton(
                      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                      child: const Text('批次 ⌄'))),
            AnimatedSize(
              duration: AppleMotion.duration(context, AppleMotion.fast),
              alignment: Alignment.centerRight,
              curve: AppleMotion.easeOut,
              child: _searchOpen && !separateSearch
                  ? SizedBox(width: compact ? 156 : 216, child: searchField)
                  : IconButton(
                      tooltip: '搜索下载 (⌘F)',
                      icon: const Icon(CupertinoIcons.search),
                      onPressed: _focusSearch),
            ),
          ],
          child: Obx(() {
            final all = taskList.tasks.toList();
            final query = search.text.trim();
            final visible = filterMacTasks(all, filter, query);
            final grouped = DriveRows(all, visible, _expandedGroups,
                searching: query.isNotEmpty);
            visibleTasks = grouped.selectable;
            final visibleIds = visibleTasks.map((task) => task.id).toList();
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
            for (final task in visibleTasks) {
              if (task.id == current?.id) {
                selected = task;
                break;
              }
            }
            if (current != null && selected == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && selection.value?.id == current.id) {
                  selection.value = null;
                }
              });
            }
            final automatic = selected == null && query.isEmpty
                ? visibleTasks.firstWhereOrNull((task) =>
                        task.id == _automaticTaskId &&
                        task.status == Status.running) ??
                    visibleTasks.firstWhereOrNull(
                        (task) => task.status == Status.running)
                : null;
            _automaticTaskId = automatic?.id;
            final detailsTask = selected ?? automatic;
            final taskRows = _buildTaskList(visible, query, grouped);
            final showDetails = detailsTask != null &&
                (_detailsPreference ?? (automatic != null || _detailsVisible));
            _detailsVisible = showDetails;
            _syncInspectorState(showDetails, detailsTask != null);
            return Column(children: [
              Expanded(
                child: LayoutBuilder(builder: (context, constraints) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (detailsTask != null)
                        MacTaskDetailsReveal(
                          key: ObjectKey(_apiScope),
                          child: !showDetails
                              ? null
                              : ConstrainedBox(
                                  key: const ValueKey('mac-task-details-panel'),
                                  constraints: BoxConstraints(
                                    maxHeight: math.min(
                                        312, constraints.maxHeight * .50),
                                  ),
                                  child: _MacTaskDetailsPanel(
                                    key: ValueKey('details-${detailsTask.id}'),
                                    task: detailsTask,
                                    completion: _completionFor(detailsTask),
                                    onClose: _hideTaskDetails,
                                  ),
                                ),
                        ),
                      Expanded(child: taskRows),
                    ],
                  );
                }),
              ),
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

  Widget _buildTaskList(List<Task> visible, String query, DriveRows grouped) {
    final error = taskList.error.value;
    if (taskList.isLoading.value) {
      return const Center(child: CupertinoActivityIndicator());
    }
    if (error != null && visible.isEmpty) {
      return MacEmptyState(
        icon: CupertinoIcons.exclamationmark_circle,
        title: '加载失败',
        message: error,
        action: MacButton(
          onPressed: taskList.getTasksState,
          child: const Text('重试'),
        ),
      );
    }
    if (visible.isEmpty) {
      return MacEmptyState(
        icon: query.isEmpty
            ? CupertinoIcons.arrow_down_to_line
            : CupertinoIcons.search,
        title: query.isEmpty ? '暂无任务' : '没有匹配的任务',
        message: query.isEmpty ? '点击新建任务开始下载' : '试试其他关键词',
        action: query.isEmpty
            ? MacButton(
                primary: true,
                icon: CupertinoIcons.add,
                onPressed: MacPanel.showPanel,
                child: Text('create'.tr))
            : null,
      );
    }
    return Column(
      children: [
        if (error != null)
          MaterialBanner(
            content: const Text('刷新失败，正在重试'),
            actions: [
              TextButton(
                  onPressed: taskList.getTasksState, child: const Text('重试')),
            ],
          ),
        Expanded(
          child: Focus(
            focusNode: listFocus,
            onKeyEvent: _handleListKey,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => listFocus.requestFocus(),
              child: BuildTaskListView(
                tasks: grouped.selectable,
                groupedRows: grouped.rows,
                searching: query.isNotEmpty,
                expandedGroups: _expandedGroups,
                toggleGroup: (key) => setState(() {
                  if (!_expandedGroups.remove(key)) _expandedGroups.add(key);
                }),
                httpCompletions: widget.httpCompletions,
                selectedTaskIds: taskList.selectedTaskIds,
                onShowDetails: _showTaskDetails,
                macos: true,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _segments(BuildContext context, bool compact) {
    final c = MacColors.of(context);
    return AppleSegmentedControl<int>(
      height: MacMetrics.controlHeight,
      compact: true,
      radius: 999,
      itemPadding: EdgeInsets.symmetric(horizontal: compact ? 9 : 12),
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
        AppleSegmentItem<int>(value: 0, child: Text('进行中')),
        AppleSegmentItem<int>(value: 1, child: Text('已完成')),
      ],
    );
  }
}

enum _MacTaskDetailSection { source, files, network }

class _MacTaskDetailsPanel extends StatefulWidget {
  final Task task;
  final HttpCompletionView? completion;
  final VoidCallback onClose;

  const _MacTaskDetailsPanel({
    super.key,
    required this.task,
    required this.completion,
    required this.onClose,
  });

  @override
  State<_MacTaskDetailsPanel> createState() => _MacTaskDetailsPanelState();
}

class _MacTaskDetailsPanelState extends State<_MacTaskDetailsPanel> {
  TaskStats? stats;
  final _history = <int>[];
  _MacTaskDetailSection? section;
  Timer? timer;
  bool _loading = false;
  late final ActiveApiSnapshot? _scope;

  bool get _shouldPoll =>
      widget.task.status == Status.running || widget.task.uploading;

  @override
  void initState() {
    super.initState();
    _scope = activeApiSnapshot;
    _load();
    _syncPolling();
  }

  @override
  void didUpdateWidget(covariant _MacTaskDetailsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.status != widget.task.status ||
        oldWidget.task.uploading != widget.task.uploading ||
        oldWidget.task.protocol != widget.task.protocol) {
      stats = null;
      _load();
      _syncPolling();
    }
  }

  void _syncPolling() {
    if (_shouldPoll) {
      timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _load());
    } else {
      timer?.cancel();
      timer = null;
    }
  }

  Future<void> _load() async {
    final scope = _scope;
    if (_loading ||
        scope == null ||
        !scope.isCurrent ||
        (widget.task.protocol == Protocol.ed2k && !_shouldPoll)) {
      return;
    }
    final requested = widget.task;
    bool changed() =>
        requested.status != widget.task.status ||
        requested.protocol != widget.task.protocol ||
        requested.uploading != widget.task.uploading;
    _loading = true;
    try {
      final next = await getTaskStats(requested.id);
      if (mounted && scope.isCurrent && !changed()) {
        setState(() {
          stats = next;
          if (requested.status == Status.running) {
            _history.add(requested.progress.speed);
            if (_history.length > 32) _history.removeAt(0);
          }
        });
      }
    } catch (_) {
      // Older cores or removed tasks have no diagnostics to show.
    } finally {
      _loading = false;
      if (mounted && scope.isCurrent && changed()) _load();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final colors = MacColors.of(context);
    final files = task.meta.res?.files ?? const [];
    final hasFiles =
        files.isNotEmpty && (task.protocol == Protocol.bt || files.length > 1);
    Widget disclosure(_MacTaskDetailSection item, String label) =>
        MacTaskDisclosureButton(
          title: label,
          expanded: section == item,
          onPressed: () =>
              setState(() => section = section == item ? null : item),
        );
    final content = switch (section) {
      _MacTaskDetailSection.source => _sourceFields(context),
      _MacTaskDetailSection.files when hasFiles =>
        MacTaskFiles(files: files, selection: task.meta.opts.selectFiles),
      _MacTaskDetailSection.network when stats != null =>
        _diagnostics(context, stats!),
      _MacTaskDetailSection.network => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text('当前没有可用诊断',
              style: TextStyle(color: colors.secondary, fontSize: 12)),
        ),
      _ => null,
    };
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      foregroundDecoration: glassRim(14, colors.dark),
      decoration: BoxDecoration(
        color: colors.cardGlass,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: colors.dark ? .16 : .05),
              blurRadius: 12,
              offset: const Offset(0, 3))
        ],
        border: Border.all(color: colors.hairline, width: .5),
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: .8, end: 1),
        duration: AppleMotion.duration(context, AppleMotion.fast,
            reducedDuration: Duration.zero),
        curve: AppleMotion.easeOut,
        builder: (context, opacity, child) =>
            Opacity(opacity: opacity, child: child),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 9, 20, 8),
          primary: false,
          shrinkWrap: true,
          children: [
            Row(
              children: [
                MacTaskFileIcon(task: task, size: 25),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: task.name,
                    child: Text(
                      task.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: colors.text,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (task.handoff?.blocked != true &&
                    (task.status == Status.running ||
                        task.status == Status.pause ||
                        (task.status == Status.done &&
                            (widget.completion
                                    ?.isConfirmedDoneFor(task.status) ??
                                true))))
                  MacButton(
                      pill: true,
                      height: 27,
                      icon: task.status == Status.done
                          ? CupertinoIcons.folder
                          : task.status == Status.running
                              ? CupertinoIcons.pause_fill
                              : CupertinoIcons.play_fill,
                      onPressed: () async {
                        if (task.status == Status.done) {
                          await task.explorer();
                          return;
                        }
                        final list = Get.find<MacTaskListController>();
                        try {
                          if (task.status == Status.running) {
                            await pauseTask(task.id);
                            if (context.mounted) macHud(context, '已暂停');
                          } else if (!list.recovery.blocksWrite(task) &&
                              !hasUnconfirmedHttpRetry(task)) {
                            await continueTask(task.id);
                          }
                          await list.getTasksState();
                        } catch (e) {
                          showErrorMessage(e);
                        }
                      },
                      child: Text(task.status == Status.done
                          ? '显示'
                          : task.status == Status.running
                              ? '暂停'
                              : '继续')),
                Tooltip(
                  message: '收起任务详情',
                  child: ApplePressable(
                    radius: 8,
                    padding: const EdgeInsets.all(6),
                    hoverColor: colors.hoverFill,
                    onPressed: widget.onClose,
                    child: MacSymbol('chevron.up',
                        fallback: CupertinoIcons.chevron_up,
                        size: 12,
                        weight: 'medium',
                        color: colors.secondary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            MacTaskProgressSummary(
              history: List.unmodifiable(_history),
              transfer: MacTaskTransfer(task,
                  completion: widget.completion, stats: stats),
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              children: [
                disclosure(_MacTaskDetailSection.source, '信息'),
                if (task.managedQB)
                  const Text('qBittorrent · 独立任务', style: TextStyle(fontSize: 12)),
                if (!task.managedQB && task.status == Status.running &&
                    task.protocol == Protocol.bt &&
                    task.meta.req.url.toLowerCase().startsWith('magnet:?') &&
                    stats?.bt?.metadataReady == false &&
                    _scope != null &&
                    _scope == activeLocalSnapshot)
                  ...[
                    BtMetadataButton(
                        key: ValueKey(task.id), taskId: task.id, scope: _scope!),
                    if (stats?.bt?.publicTrackerCount case final count? when count > 0)
                      PublicTrackerButton(taskId: task.id, scope: _scope!, count: count),
                  ],
                if (hasFiles)
                  disclosure(
                      _MacTaskDetailSection.files, '文件 · ${files.length}'),
                disclosure(_MacTaskDetailSection.network,
                    task.protocol == Protocol.media ? '媒体详情' : '分段'),
              ],
            ),
            MacTaskDetailsReveal(
              child: content == null
                  ? null
                  : Padding(
                      key: ValueKey(section),
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
                      child: content,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceFields(BuildContext context) {
    final colors = MacColors.of(context);
    final task = widget.task;
    Widget field(String label, String value, Widget action) => Padding(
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
                    style: TextStyle(
                        color: colors.text, fontSize: 12, height: 1.38)),
              ),
              const SizedBox(width: 8),
              action,
            ],
          ),
        );
    return Column(
      children: [
        field('taskUrl'.tr, task.meta.req.url, CopyButton(task.meta.req.url)),
        field(
          'downloadPath'.tr,
          task.explorerUrl,
          Tooltip(
            message: 'downloadPath'.tr,
            child: ApplePressable(
              radius: 8,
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
        ),
      ],
    );
  }

  Widget _diagnostics(BuildContext context, TaskStats s) {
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
    if (s.ed2k case final e?) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        row('阶段',
            e.activityLabel ?? (e.state == 'FINISHED' ? '已完成' : '正在接收数据')),
        row('文件来源',
            '已发现 ${e.totalPeers} · 连接中 ${e.dialing ?? 0} · 已连接 ${e.activePeers}'),
        if (e.supplying != null) row('实际供数', '近 15 秒 ${e.supplying} 个节点'),
        if (e.queued != null && e.queued! > 0)
          row('对端排队', '${e.queued} 个节点 · 最前排位 ${e.bestRank ?? "未知"}'),
        if (e.serversReady != null)
          row('服务器',
              '已登录 ${e.serversReady} / ${e.serversKnown ?? "未知"}${e.lowId ? " · Low ID，入站连接受限" : ""}'),
        if (e.kadLive != null)
          row('Kad',
              '路由节点 ${e.kadLive} · 已知 ${e.kadKnown ?? "未知"} · 已发起 ${e.kadSearches ?? 0} 次搜源'),
        if (e.kadReplies != null) row('Kad 回复', '本次会话收到 ${e.kadReplies} 次匹配回复'),
        if (e.serverReplies != null)
          row('服务响应',
              '已收到 ${e.serverReplies} 次回复 · 已请求 ${e.serverSearches ?? 0} 次'),
        if (e.exchangeRequests != null)
          row('来源交换',
              '请求 ${e.exchangeRequests} 次 · 回复 ${e.exchangeReplies ?? 0} 次 · 发现 ${e.exchangeSources ?? 0} 个来源（新增 ${e.exchangeAdded ?? 0}）'),
        if ((e.lowIdOffers ?? 0) > 0 || (e.callbackRequests ?? 0) > 0)
          row('低 ID 回调',
              '发起 ${e.callbackRequests ?? 0} 次（含 Kad ${e.kadCallbacks ?? 0} 次）· 等待 ${e.callbackPending ?? 0} · 已回连 ${e.callbackMatched ?? 0} · 超时或失败 ${e.callbackFailed ?? 0}'),
        if (e.linkSources != null)
          row('来源途径',
              '服务器 ${e.serverSources} · Kad ${e.kadSources} · 链接 ${e.linkSources}（可能重复）'),
        row('数据量',
            '已接收 ${Util.fmtByte(e.totalReceived)} · 完整块 ${Util.fmtByte(e.totalDone)}'),
        if ((e.lowIdBlocked ?? 0) > 0 && (e.supplying ?? 0) == 0)
          row(
              '提示',
              e.lowId
                  ? '部分来源和本机都处于低 ID，无法通过对应服务器回连。可检查入站端口，其他来源仍在查找。'
                  : '部分来源需要回连，本机尚未确认可接受入站连接。仍会查找其他来源。')
        else if (e.totalPeers == 0)
          row('提示', '服务器在线也可能暂时没有文件来源，可保留任务等待，或核对链接和网络。'),
      ]);
    }
    if (s.bt case final bt?) {
      final phase = widget.task.status == Status.running
          ? switch (bt.metadataReady) {
              _ when bt.discoveryQueued => '正在排队搜源，已有连接仍可接收种子信息',
              false when bt.activePeers > 0 => '已连接，但还未收到清单。若是私有资源，可补充原种子。',
              false => bt.discoveryHint ?? '等待种子元数据',
              true when bt.waitingForSlot => '种子信息已就绪，等待下载名额',
              true when bt.activityLabel != null => bt.activityLabel,
              true when bt.activePeers == 0 && bt.recentPeers == null =>
                '等待可用节点',
              _ => null,
            }
          : null;
      final total = bt.totalPieces;
      final available = bt.availablePieces;
      return Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            row('阶段', phase),
            row(
                '节点',
                [
                  '已发现 ${bt.totalPeers}',
                  if (bt.connectingPeers case final count?) '连接中 $count',
                  '已连接 ${bt.activePeers}',
                ].join('，')),
            row('做种节点', bt.connectedSeeders?.toString()),
            if (bt.metadataReady == false && bt.dhtReplies != null && bt.dhtCandidates != null)
              row('DHT 搜源', '回复 ${bt.dhtReplies} 次，返回地址 ${bt.dhtCandidates} 条'),
            if (bt.extraDhtLookups case final n? when n > 0)
              row('DHT 补查', '$n 次'),
            if (bt.recentPeers case final n?) row('近 15 秒供数', '$n 个当前节点'),
            if (bt.lastPayloadSeconds case final n?)
              row('最近有效数据', n == 0 ? '刚刚' : '$n 秒前'),
            if (bt.trackerPeers != null &&
                bt.dhtPeers != null &&
                bt.pexPeers != null)
              row('连接来源',
                  'Tracker ${bt.trackerPeers} · DHT ${bt.dhtPeers} · PEX ${bt.pexPeers}'),
            if (bt.uncoveredPieces case final n? when n > 0)
              row('所选分片', '$n 块暂未在已连节点发现'),
            if (bt.redundantBytes case final n? when n > 0)
              row('重复数据', Util.fmtByte(n)),
            if (bt.usefulBytes case final bytes?)
              row('本次有效数据', Util.fmtByte(bytes)),
            if (bt.wastedChunks case final chunks? when chunks > 0)
              row('未采用数据块', chunks.toString()),
            row('出站拨号失败', bt.peerAttempts?.dialLabel),
            row('出站握手失败', bt.peerAttempts?.handshakeLabel),
            if (bt.peerAttempts?.limited == true)
              row('节点诊断', '共享连接的后续失败无法按任务归属'),
            if (bt.trackerSucceeded != null && bt.trackerFailed != null)
              row('Tracker',
                  '成功 ${bt.trackerSucceeded} 次，失败 ${bt.trackerFailed} 次'),
            if (bt.trackerFailure != null)
              row(
                  '最近失败',
                  switch (bt.trackerFailure) {
                    'dns' => 'Tracker 域名解析失败',
                    'timeout' => 'Tracker 请求超时',
                    'refused' => 'Tracker 连接被拒绝',
                    'closed' => 'Tracker 连接中断',
                    _ => 'Tracker 请求失败',
                  }),
            if (total != null && bt.verifiedPieces != null)
              row('分片校验', '${bt.verifiedPieces} / $total'),
            if (total != null && total > 0 && available != null)
              row('节点有片率', '${(available * 100 / total).toStringAsFixed(1)}%'),
          ],
        ),
      );
    }
    if (s.media case final media?) {
      return row('媒体格式', media.format);
    }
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
    final hasNetworkDetails = s.connections.isNotEmpty ||
        s.protocol != null ||
        created != null ||
        reused != null ||
        s.requests != null ||
        s.rateLimits != null ||
        timing.isNotEmpty ||
        s.adaptivePhase != null;
    if (s.netdiskPhase == null &&
        s.phaseLabel == null &&
        streams == null &&
        s.rangeLabel == null &&
        s.lastError == null &&
        !hasNetworkDetails) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row('阶段', s.netdiskPhase ?? s.phaseLabel),
        row('下载流', streams),
        row('分段', s.rangeLabel),
        row('最近错误', s.lastError),
        row('协议', s.protocol),
        if (s.connections.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: MacTaskConnections(connections: s.connections),
            ),
          ),
          const SizedBox(height: 8),
        ],
        row(
            '连接',
            [
              if (created != null) '新建 $created',
              if (reused != null) '复用 $reused',
            ].join('，')),
        row('请求', s.requests?.toString()),
        row('限流', s.rateLimits == null ? null : '${s.rateLimits} 次'),
        row('耗时', timing),
        row(
            '自适应',
            s.adaptivePhase == null
                ? null
                : '${s.adaptivePhase}${s.adaptiveTarget != null && s.adaptiveTarget! > 0 ? '，目标 ${s.adaptiveTarget}' : ''}'),
      ],
    );
  }
}

extension TaskEnhance on Task {
  bool get isFolder {
    return meta.res?.name.isNotEmpty ?? false;
  }

  String get explorerUrl {
    final root = Util.safeDir(meta.opts.path);
    final files = meta.res?.files;
    if (protocol == Protocol.netdisk && !isFolder && files?.length == 1) {
      final relative = Util.safeDir(files!.single.path);
      if (path.isAbsolute(relative) ||
          path.split(relative).contains('..') ||
          path.basename(name) != name ||
          name == '.' ||
          name == '..') {
        return '';
      }
      return savedDrivePath(this) ?? path.join(root, relative, name);
    }
    return path.join(root, Util.safeDir(name));
  }

  bool get supportsFileActions =>
      status == Status.done &&
      !isFolder &&
      activeLocalSnapshot != null &&
      path.isAbsolute(explorerUrl) &&
      !path.split(explorerUrl).contains('..') &&
      name.isNotEmpty &&
      path.basename(name) == name;

  Future<void> inspectLocalFile({bool tag = false}) async {
    if (!supportsFileActions) return;
    try {
      final outcome = await MacPanel.channel.invokeMethod<String>(
          tag ? 'tagDownload' : 'previewDownload', {'path': explorerUrl});
      if (outcome == 'ok' || outcome == 'cancel') return;
      if (outcome == 'busy') {
        showErrorMessage('请先关闭当前对话框。');
      } else if (outcome == 'failed') {
        showErrorMessage('未能确认标签。请检查标签名称、文件位置和写入权限。');
      } else {
        showErrorMessage('请检查文件是否仍在原位置，且已完整保存在本机。');
      }
    } on PlatformException {
      showErrorMessage('无法访问本地文件，请检查文件位置和权限。');
    } on MissingPluginException {
      showErrorMessage('当前客户端不支持此文件操作。');
    }
  }

  Future<void> explorer() async {
    if (Util.isDesktop()) {
      if (explorerUrl.isEmpty) {
        showErrorMessage('无法确认文件位置，请检查下载记录。');
        return;
      }
      final found = await FileExplorer.openAndSelectFile(explorerUrl,
          fallbackToParent: status != Status.done);
      if (!found) showErrorMessage('原位置未找到文件或暂时无法访问，请检查磁盘和目录权限。');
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
      if (explorerUrl.isEmpty) {
        showErrorMessage('无法确认文件位置，请检查下载记录。');
        return;
      }
      final result = await OpenFilex.open(explorerUrl);
      if (result.type != ResultType.done) {
        showErrorMessage(result.type == ResultType.fileNotFound
            ? '原位置未找到文件，请检查文件是否已移动。'
            : '无法打开文件，请检查访问权限和默认应用。');
      }
    }
  }
}
