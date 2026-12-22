import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'http_completion_status.dart';

import '../../../../api/api.dart' as api;
import '../../../../api/model/task.dart';
import '../../../../api/model/task_batch_catalog.dart';
import '../../../../api/model/task_batch_operation.dart';
import '../../../../api/model/task_batch_scope.dart';
import '../../../../api/task_batch_api.dart';
import '../../../../database/database.dart';
import '../../../../database/task_batch_journal.dart';
import '../../../../database/task_batch_journal_store.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../theme/apple_motion.dart';

/// Displays creation receipts beside the task table. Reads are scoped to the
/// active dataset and download actions live in the task table.
class TaskBatchGroups extends StatefulWidget {
  static final _changes = ValueNotifier<int>(0);

  /// UI invalidation only; the journal/Core remain the source of truth.
  static void referencesChanged() {
    _changes.value++;
  }

  final List<Task> tasks;
  final TaskBatchJournalStore? journal;
  final bool initiallyExpanded;
  const TaskBatchGroups({super.key, required this.tasks, this.journal, this.initiallyExpanded = false});
  @override
  State<TaskBatchGroups> createState() => _TaskBatchGroupsState();
}

class _TaskBatchGroupsState extends State<TaskBatchGroups> {
  final _operations = <String, TaskBatchOperationRef>{};
  final _replies = <String, ScopedTaskBatchReply>{};
  final _unknown = <String>{};
  final _cursors = <String>{};
  final _historyFocus = FocusNode(debugLabel: 'Batch history');
  api.ActiveApiSnapshot? _snapshot;
  String? _dataset, _nextCursor, _notice, _expandedOperation;
  int _epoch = 0, _isolated = 0, _visible = 20;
  bool _expanded = false, _busy = false, _hasMore = false;
  bool _refreshPending = false;
  void _requestRefresh() {
    if (_busy) {
      _refreshPending = true;
    } else {
      _refresh();
    }
  }

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
    TaskBatchGroups._changes.addListener(_requestRefresh);
    _refresh();
  }

  @override
  void dispose() {
    ++_epoch;
    TaskBatchGroups._changes.removeListener(_requestRefresh);
    _historyFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool more = false}) async {
    if (_busy) return;
    final snapshot = api.activeApiSnapshot;
    if (snapshot?.taskBatchRoute?.supported != true) return;
    final epoch = ++_epoch;
    setState(() => _busy = true);
    try {
      final identity = await ScopedTaskBatchApi.readIdentity(snapshot!);
      final bound = ScopedTaskBatchApi(snapshot: snapshot, identity: identity);
      if (!mounted || epoch != _epoch || !snapshot.isCurrent) return;
      final sameScope =
          identical(snapshot, _snapshot) && identity.datasetId == _dataset;
      final continuing = more && sameScope;
      if (!continuing) {
        _operations.clear();
        _replies.clear();
        _unknown.clear();
        _cursors.clear();
        _nextCursor = null;
        _hasMore = false;
        _isolated = 0;
        _visible = 20;
      }
      if (!sameScope) _expandedOperation = null;
      _snapshot = snapshot;
      _dataset = identity.datasetId;
      final journal = (widget.journal ??
              TaskBatchJournalStore(
                box: Database.instance.box,
                capacity: 10000,
              ))
          .load();
      if (journal.quarantined) {
        _notice = '本地批次引用格式未知，已保留原值；未修改或重建。';
      } else {
        final scope = TaskBatchJournalScope(
          route: snapshot.taskBatchRoute!,
          dataset: identity,
        );
        _isolated = journal.journal!.isolated(scope).length;
        for (final ref in journal.journal!.queryable(scope)) {
          _operations[ref.operationId] = TaskBatchOperationRef(
            namespace: ref.namespace,
            operationId: ref.operationId,
          );
        }
        _notice = null;
      }
      if (!continuing || _hasMore) {
        final page = await bound.catalog(limit: 20, cursor: _nextCursor);
        if (page.hasMore && !_cursors.add(page.nextCursor!)) {
          throw const TaskBatchCatalogException('catalog_cursor_not_advancing');
        }
        _hasMore = page.hasMore;
        _nextCursor = page.nextCursor;
        for (final item in page.items) {
          if (item.operationId == null) {
            _unknown.add(item.keyHash);
            continue;
          }
          try {
            _operations[item.operationId!] = TaskBatchOperationRef(
              namespace: TaskBatchOperationRef.namespaceV1,
              operationId: item.operationId!,
            );
          } catch (_) {
            _unknown.add(item.keyHash);
          }
        }
      }
      if (continuing) _visible += 20;
      if (!await bound.stillSameDataset()) {
        throw const TaskBatchCatalogException('catalog_scope_changed');
      }
      for (final op in _operations.values.take(_visible)) {
        final reply = await bound.query(op);
        if (!mounted || epoch != _epoch || !snapshot.isCurrent) return;
        if (reply.envelope.message == 'dataset_mismatch') {
          throw const TaskBatchCatalogException('catalog_scope_changed');
        }
        _replies[op.operationId] = reply;
      }
    } catch (_) {
      if (mounted && epoch == _epoch) {
        _replies.clear();
        _notice = '批次数据域或查询结果尚未确认，请在原连接刷新；引用已保留。';
      }
    } finally {
      if (mounted && epoch == _epoch) {
        setState(() => _busy = false);
        if (_refreshPending) {
          _refreshPending = false;
          _refresh();
        }
      }
    }
  }

  Task? _presentTask(TaskBatchMemberReceipt member, Map<String, Task> tasks) =>
      member.state == 'created' &&
              member.taskPresent == true &&
              member.error == null
          ? tasks[member.taskId]
          : null;

  Widget _member(MacColors colors, TaskBatchMemberReceipt member, Task? task) {
    String detail;
    if (member.state == 'pending') {
      detail = '待创建 · 大小未知';
    } else if (member.state == 'failed') {
      detail = '创建失败${member.error == null ? '' : ' · ${member.error}'}';
    } else if (member.error != null) {
      detail = '创建关联尚未确认，未采用当前任务状态';
    } else if (member.taskPresent == false) {
      detail = '已创建，任务已移除';
    } else if (task == null) {
      detail = '已创建，任务状态尚未读取';
    } else {
      const states = {
        Status.ready: '准备中',
        Status.running: '下载中',
        Status.pause: '已暂停',
        Status.wait: '等待中',
        Status.error: '任务出错',
        Status.done: '已完成',
      };
      final completion = HttpCompletionView.forTask(
        task,
        expectedDataset: _dataset,
      );
      final state = completion?.labelFor(task.status) ?? states[task.status];
      detail = '$state · 已下载 ${task.progress.downloaded} 字节 · '
          '${(task.meta.res?.size ?? 0) <= 0 ? '大小未知' : '共 ${task.meta.res!.size} 字节'}';
    }
    return _detail(
      colors,
      detail,
      title: task?.name ?? '成员 ${(member.index ?? 0) + 1}',
      indented: true,
    );
  }

  String _overview(List<TaskBatchOperationRef> operations) {
    if (_busy) return '正在查询…';
    final count = operations.length + _unknown.length;
    final parts = <String>[];
    var failed = 0, pending = 0, unknown = _unknown.length;
    for (final operation in operations) {
      final receipt = _replies[operation.operationId]?.receipt;
      if (receipt == null || receipt.state == 'unknown') {
        unknown++;
      } else {
        failed += receipt.failedCount!;
        pending += receipt.pendingCount!;
        if (receipt.members.any(
          (member) => member.state == 'created' && member.error != null,
        )) {
          unknown++;
        }
      }
    }
    if (_notice != null) parts.add('查询提示');
    if (failed > 0) parts.add('$failed 项创建失败');
    if (pending > 0) parts.add('$pending 项待创建');
    if (unknown > 0) parts.add('$unknown 个待确认');
    if (_isolated > 0) parts.add('$_isolated 个其他连接引用');
    final more = _hasMore || _operations.length > _visible;
    if (count > 0) {
      parts.add('$count 个批次${more ? '（可加载更多）' : ''}');
    } else if (more) {
      parts.add('可加载更多');
    }
    return parts.isEmpty ? '暂无记录' : parts.join(' · ');
  }

  ButtonStyle _buttonStyle(MacColors colors) => ButtonStyle(
        alignment: Alignment.centerLeft,
        foregroundColor: WidgetStatePropertyAll(colors.text),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? colors.selection
              : colors.hoverFill,
        ),
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(color: colors.accent)
              : BorderSide.none,
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  Widget _disclosure(
    MacColors colors, {
    required Key key,
    required bool expanded,
    required VoidCallback onPressed,
    FocusNode? focusNode,
    required Widget child,
  }) =>
      MergeSemantics(
        child: Semantics(
          key: key,
          expanded: expanded,
          child: TextButton(
            focusNode: focusNode,
            style: _buttonStyle(colors),
            onPressed: onPressed,
            child: Row(children: [
              Icon(
                  expanded
                      ? CupertinoIcons.chevron_down
                      : CupertinoIcons.chevron_right,
                  size: 11,
                  color: colors.secondary),
              const SizedBox(width: 8),
              Expanded(child: child),
            ]),
          ),
        ),
      );

  Widget _detail(
    MacColors colors,
    String detail, {
    String? title,
    bool indented = false,
    Key? key,
  }) =>
      Padding(
        key: key,
        padding: EdgeInsets.fromLTRB(indented ? 35 : 19, 4, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null)
              Text(title, style: TextStyle(color: colors.text, fontSize: 12)),
            Text(detail,
                style: TextStyle(color: colors.secondary, fontSize: 11)),
          ],
        ),
      );

  Widget _operation(MacColors colors, String id, Map<String, Task> tasks) {
    final receipt = _replies[id]?.receipt;
    final count = receipt?.members.length ?? 0;
    String? name;
    for (final member in receipt?.members ?? const <TaskBatchMemberReceipt>[]) {
      final task = _presentTask(member, tasks);
      if (task != null && task.name.isNotEmpty) {
        name = count > 1 ? '${task.name} 等 $count 个文件' : task.name;
        break;
      }
    }
    final title = name ?? (count > 0 ? '$count 项创建记录' : '批次待确认');
    final subtitle = receipt == null || receipt.state == 'unknown'
        ? '结果未知，仅可查询'
        : '已创建 ${receipt.createdCount} · 失败 ${receipt.failedCount} · '
            '待创建 ${receipt.pendingCount}';
    final expanded = _expandedOperation == id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _disclosure(
          colors,
          key: ValueKey('batch-$id'),
          expanded: expanded,
          onPressed: () =>
              setState(() => _expandedOperation = expanded ? null : id),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                subtitle,
                style: TextStyle(color: colors.secondary, fontSize: 11),
              ),
            ],
          ),
        ),
        if (expanded) ...[
          for (final member
              in receipt?.members ?? const <TaskBatchMemberReceipt>[])
            _member(colors, member, _presentTask(member, tasks)),
          Padding(
            padding: const EdgeInsets.fromLTRB(35, 5, 8, 8),
            child: SelectableText(
              '批次编号 $id',
              style: TextStyle(color: colors.secondary, fontSize: 11),
            ),
          ),
        ],
      ],
    );
  }

  Widget _history(
    BuildContext context,
    MacColors colors,
    List<TaskBatchOperationRef> operations,
    bool stale,
  ) {
    final tasks = {for (final task in widget.tasks) task.id: task};
    final notice = stale ? '连接已变化，原批次引用已保留。' : _notice;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height * .32).clamp(0.0, 240.0),
      ),
      child: ListView(
        primary: false,
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
        children: [
          if (notice != null) _detail(colors, notice),
          if (!stale) ...[
            if (_isolated > 0) _detail(colors, '另有 $_isolated 个原连接引用已隔离保留。'),
            for (final op in operations)
              _operation(colors, op.operationId, tasks),
            for (final key in _unknown)
              _detail(
                colors,
                '记录不可识别。',
                key: ValueKey('unknown-$key'),
                title: '未知批次记录',
              ),
            if (_hasMore || _operations.length > _visible)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: _buttonStyle(colors),
                  onPressed: _busy ? null : () => _refresh(more: true),
                  child: const Text('显示更多批次'),
                ),
              )
            else if (operations.isEmpty &&
                _unknown.isEmpty &&
                notice == null &&
                _isolated == 0)
              _detail(colors, _busy ? '正在读取批次历史。' : '暂无批次记录。'),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stale = _snapshot?.isCurrent == false;
    final supported = api.activeApiSnapshot?.taskBatchRoute?.supported == true;
    if (!supported && !stale) return const SizedBox.shrink();
    final colors = MacColors.of(context);
    final operations = _operations.values.take(_visible).toList();
    final overview = stale ? '连接已变化' : _overview(operations);
    final reduced =
        AppleMotion.reduced(context) || MacAppearance.state.value.reduceMotion;
    final details = _expanded
        ? _history(context, colors, operations, stale)
        : const SizedBox.shrink();
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (_expanded &&
            event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _historyFocus.requestFocus();
          setState(() => _expanded = false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: DecoratedBox(
        key: const ValueKey('task-batch-groups'),
        decoration: BoxDecoration(
          color: colors.inspectorSurface,
          border: Border(
            bottom: BorderSide(
              color: colors.hairline,
              width: colors.highContrast ? 1 : .5,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: _disclosure(
                      colors,
                      key: const ValueKey('task-batch-history'),
                      expanded: _expanded,
                      focusNode: _historyFocus,
                      onPressed: () => setState(() => _expanded = !_expanded),
                      child: Row(
                        children: [
                          const Text(
                            '批次历史',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              overview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.secondary,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (supported)
                    Semantics(
                      container: true,
                      child: IconButton(
                        key: const ValueKey('task-batch-refresh'),
                        tooltip: '刷新批次',
                        onPressed: _busy ? null : _refresh,
                        color: colors.secondary,
                        icon: const Icon(
                          CupertinoIcons.arrow_clockwise,
                          size: 15,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (reduced)
              details
            else
              AnimatedSize(
                duration: AppleMotion.fast,
                curve: AppleMotion.easeOut,
                alignment: Alignment.topCenter,
                child: details,
              ),
          ],
        ),
      ),
    );
  }
}
