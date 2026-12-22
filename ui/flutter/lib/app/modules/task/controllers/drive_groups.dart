import '../../../../api/model/task.dart';

class DriveGroup {
  final String key;
  final List<Task> members;
  final int total;
  DriveGroup(this.key, this.members) : total = members.first.driveGroup!.count;
  int count(Status s) => members.where((t) => t.status == s).length;
  int get missing => total - members.length;
  bool get settled =>
      missing == 0 && count(Status.done) + count(Status.error) == total;
  String get title {
    final dirs = members.map((m) => m.memberDirectory.split('/').first).toSet();
    if (dirs.length == 1 && dirs.first.isNotEmpty && dirs.first != '.')
      return dirs.first;
    final extra = members.first.meta.req.extra as Map;
    final provider = switch (extra['provider']) {
      'baidu' => '百度网盘',
      'quark' => '夸克网盘',
      _ => '网盘'
    };
    return '$provider · $total 个文件';
  }

  String get summary => [
        '已完成 ${count(Status.done)}/$total',
        if (count(Status.running) > 0) '${count(Status.running)} 项下载中',
        if (count(Status.error) > 0) '${count(Status.error)} 项失败',
        if (count(Status.pause) > 0) '${count(Status.pause)} 项暂停',
        if (missing > 0) '$missing 项记录待核对',
      ].join(' · ');
  List<Task> targets(String command) => members.where((task) {
        if (task.handoff?.blocked == true) return false;
        return switch (command) {
          'pause' => const {Status.ready, Status.running, Status.wait}
              .contains(task.status),
          'resume' => task.status == Status.pause,
          'retry' => task.status == Status.error,
          _ => false
        };
      }).toList();

  static Map<String, DriveGroup> collect(Iterable<Task> tasks) {
    final grouped = <String, List<Task>>{};
    for (final t in tasks) {
      if (t.driveKey case final key?) (grouped[key] ??= []).add(t);
    }
    final groups = <String, DriveGroup>{};
    for (final e in grouped.entries) {
      final list = e.value;
      final count = list.first.driveGroup!.count;
      if (list.length > count || list.any((t) => t.driveGroup!.count != count))
        continue;
      final ids =
          list.map((t) => (t.meta.req.extra as Map)['file']['id']).toSet();
      if (ids.length != list.length) continue;
      groups[e.key] = DriveGroup(e.key, list);
    }
    return groups;
  }
}

class DriveRows {
  final List<Object> rows = [];
  final List<Task> selectable = [];
  DriveRows(List<Task> all, List<Task> visible, Set<String> expanded,
      {bool searching = false}) {
    final groups = DriveGroup.collect(all);
    final shown = <String>{};
    final filtered = <String, List<Task>>{};
    for (final task in visible) {
      if (task.driveKey case final key?) (filtered[key] ??= []).add(task);
    }
    for (final task in visible) {
      final group = groups[task.driveKey];
      if (group == null) {
        rows.add(task);
        selectable.add(task);
        continue;
      }
      if (!shown.add(group.key)) continue;
      rows.add(group);
      if (searching || expanded.contains(group.key)) {
        final parts = filtered[group.key]!;
        rows.addAll(parts);
        selectable.addAll(parts);
      }
    }
  }
}
