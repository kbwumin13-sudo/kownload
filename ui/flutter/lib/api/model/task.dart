import 'package:json_annotation/json_annotation.dart';

import 'meta.dart';
import 'browser_handoff.dart';
import 'http_completion_projection.dart';

part 'task.g.dart';

enum Status { ready, running, pause, wait, error, done }

enum Protocol { http, bt, ed2k, media, netdisk }

// ExtractStatus enum matching Go backend
enum ExtractStatus {
  @JsonValue('')
  none,
  @JsonValue('extracting')
  extracting,
  @JsonValue('done')
  done,
  @JsonValue('error')
  error,
  @JsonValue('waitingParts')
  waitingParts
}

@JsonSerializable(explicitToJson: true)
class Task {
  @JsonKey(includeFromJson: false, includeToJson: false)
  TaskHandoff? handoff;

  /// Read-only capability hint for the existing task PATCH operation.
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool sourceFrozen = false;
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool managedQB = false;
  @JsonKey(includeFromJson: false, includeToJson: false)
  HttpCompletionProjection? completionView;
  @JsonKey(includeFromJson: false, includeToJson: false)
  ({String dataset, String batch, int count})? driveGroup;

  String id;
  String name;
  Protocol? protocol;
  Meta meta;
  Status status;
  bool uploading;
  Progress progress;
  DateTime createdAt;
  DateTime updatedAt;

  Task({
    this.handoff,
    required this.id,
    required this.name,
    required this.meta,
    required this.status,
    required this.uploading,
    required this.progress,
    required this.createdAt,
    required this.updatedAt,
  });

  // Keep the existing generated model intact while accepting the new protocol.
  factory Task.fromJson(Map<String, dynamic> json) {
    final task = json['protocol'] == 'netdisk'
        ? (_$TaskFromJson({...json, 'protocol': null})
          ..protocol = Protocol.netdisk)
        : _$TaskFromJson(json);
    task.managedQB = task.protocol == Protocol.bt && json['qb'] is Map;
    final group = json['driveGroup'];
    final extra = task.meta.req.extra;
    if (task.protocol == Protocol.netdisk &&
        group is Map &&
        extra is Map &&
        group['batch'] is String &&
        group['batch'] == extra['batchId'] &&
        (group['batch'] as String).isNotEmpty &&
        group['count'] is int &&
        group['count'] >= 2 &&
        group['count'] <= 10000 &&
        group['dataset'] is String &&
        RegExp(r'^[0-9a-f]{32}$').hasMatch(group['dataset']) &&
        extra['file'] is Map &&
        extra['file']['id'] is String &&
        extra['file']['id'] != '') {
      task.driveGroup = (
        dataset: group['dataset'] as String,
        batch: group['batch'] as String,
        count: group['count'] as int
      );
    }
    task.sourceFrozen = json['pathFreeze'] != null;
    if (json['handoff'] is Map)
      task.handoff = TaskHandoff.fromJson(json['handoff']);
    if (task.protocol == Protocol.http &&
        (json.containsKey('completionView') ||
            json.containsKey('completion'))) {
      task.completionView = HttpCompletionProjection.fromJson(
          json['completionView'],
          taskId: task.id);
    }
    return task;
  }

  Map<String, dynamic> toJson() => {
        ..._$TaskToJson(this),
        if (protocol == Protocol.netdisk) 'protocol': 'netdisk',
        if (handoff != null) 'handoff': handoff!.toJson(),
      };
}

extension TaskTorrentInfo on Task {
  /// A magnet task runs before any peer has sent its metadata; until then it
  /// has no files or size to show, and it waits without a deadline.
  bool get fetchingTorrentInfo =>
      protocol == Protocol.bt && status == Status.running && meta.res == null;

  String? get diskImageStatusKey =>
      switch ((status, progress.diskImageStatus)) {
        (Status.running, 'checking') => 'diskImageChecking',
        (Status.done, 'verified') => 'diskImageVerified',
        (Status.done, 'unverified') => 'diskImageUnverified',
        (Status.error, 'failed') => 'diskImageFailed',
        _ => null,
      };
}

@JsonSerializable()
class Progress {
  int used;
  int speed;
  int downloaded;
  String mediaPhase;
  String diskImageStatus;
  int uploadSpeed;
  int uploaded;
  ExtractStatus extractStatus;
  int extractProgress;

  Progress({
    required this.used,
    required this.speed,
    required this.downloaded,
    this.mediaPhase = '',
    this.diskImageStatus = '',
    required this.uploadSpeed,
    required this.uploaded,
    this.extractStatus = ExtractStatus.none,
    this.extractProgress = 0,
  });

  factory Progress.fromJson(Map<String, dynamic> json) =>
      _$ProgressFromJson(json);

  Map<String, dynamic> toJson() => _$ProgressToJson(this);
}

extension DriveTask on Task {
  String? get driveKey {
    final g = driveGroup;
    return g == null ? null : '${g.dataset}/${g.batch}';
  }

  String get memberDirectory {
    final files = meta.res?.files;
    if (protocol != Protocol.netdisk) return '';
    if (files != null && files.length == 1 && files.first.path.isNotEmpty)
      return files.first.path;
    final extra = meta.req.extra;
    if (extra is Map && extra['file'] is Map && extra['file']['path'] is String)
      return extra['file']['path'];
    return '';
  }

  String get memberLabel =>
      memberDirectory.isEmpty ? name : '$memberDirectory/$name';
}
