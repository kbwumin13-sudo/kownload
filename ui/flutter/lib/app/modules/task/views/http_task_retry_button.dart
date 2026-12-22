import 'dart:async';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../../api/api.dart' as api;
import '../../../../api/http_recovery_api.dart';
import '../../../../api/model/http_recovery.dart';
import '../../../../api/model/task.dart';
import '../controllers/task_recovery_feedback.dart';

/// Reuses the existing error task action. Only an explicit click can start a
/// new action; retained actions are query-only, including after local stop.
class HttpTaskRetryButton extends StatefulWidget {
  final Task task;
  final Future<void> Function() legacyContinue, refresh;
  final void Function(String) notice;
  final Color? color;
  final bool compact;
  final HttpRetrySession? session;
  final TaskRecoveryFeedback? feedback;
  const HttpTaskRetryButton(
      {super.key,
      required this.task,
      required this.legacyContinue,
      required this.refresh,
      required this.notice,
      this.color,
      this.session,
      this.feedback,
      this.compact = false});
  @override
  State<HttpTaskRetryButton> createState() => _HttpTaskRetryButtonState();
}

class _Attempt {
  final HttpRecoveryApi api;
  final HttpRetryAction action;
  bool acknowledged = false;
  _Attempt(this.api, this.action);
}

/// Application-session RAM only. Widget disposal never removes an action.
/// Keep the original client epoch as well as transport/dataset/task association;
/// neither a new button nor an API reinit grants another POST for that entry.
class HttpRetrySession extends ChangeNotifier {
  final _attempts = <_Attempt>{};
  final _latest = <(Object, String, String), _Attempt>{};
  static const _capacity = 2048;

  _Attempt? _forTask(api.ActiveApiSnapshot? snapshot, String taskId) {
    if (snapshot == null) return null;
    for (final attempt in _latest.values) {
      if (attempt.api.taskId == taskId &&
          identical(attempt.api.snapshot.httpRecoveryScope,
              snapshot.httpRecoveryScope)) {
        // Also retain a different dataset's reference. The caller must hold it,
        // never reinterpret it as permission to send in the new dataset.
        return attempt;
      }
    }
    return null;
  }

  void _acknowledge(_Attempt attempt, HttpRecoveryReply reply) {
    final receipt = reply.recovery?.receipt;
    if (receipt == null ||
        !const ['accepted', 'replayed'].contains(receipt.state) ||
        receipt.newEpisode == attempt.action.expectedEpisode ||
        !_attempts.contains(attempt)) {
      return;
    }
    if (!attempt.acknowledged) {
      attempt.acknowledged = true;
      notifyListeners();
    }
  }

  _Attempt _retain(_Attempt candidate, {_Attempt? previous}) {
    final existing = _forTask(candidate.api.snapshot, candidate.api.taskId);
    if (existing != null &&
        (!identical(existing, previous) ||
            !existing.acknowledged ||
            candidate.action.expectedEpisode ==
                existing.action.expectedEpisode)) {
      return existing;
    }
    if (previous != null && existing == null) {
      throw StateError('retry_state_changed');
    }
    if (_attempts.length >= _capacity) throw StateError('retry_session_full');
    final key = (
      candidate.api.snapshot.httpRecoveryScope,
      candidate.api.identity.datasetId,
      candidate.api.taskId
    );
    _attempts.add(candidate);
    _latest[key] = candidate;
    notifyListeners();
    return candidate;
  }
}

final _applicationRetrySession = HttpRetrySession();

bool hasUnconfirmedHttpRetry(Task task) =>
    _applicationRetrySession
        ._forTask(api.activeApiSnapshot, task.id)
        ?.acknowledged ==
    false;

class _HttpTaskRetryButtonState extends State<HttpTaskRetryButton> {
  int _epoch = 0;
  bool _busy = false;
  _Attempt? _attempt;
  CancelToken? _cancel;
  TaskRecoveryAttempt? _feedbackAttempt;
  bool _sendingLegacy = false;

  void _report(RecoveryStage stage) {
    final attempt = _feedbackAttempt;
    if (attempt != null) widget.feedback?.report(attempt, stage);
  }

  void _finishWaiting({HttpTaskRetryButton? previous, bool defer = false}) {
    final attempt = _feedbackAttempt;
    if (attempt == null || attempt.stage != RecoveryStage.checking) return;
    final source = previous ?? widget;
    final stage = _sendingLegacy
        ? RecoveryStage.unknown
        : _attempt?.acknowledged == false
            ? RecoveryStage.queryRetry
            : RecoveryStage.rejected;
    void finish() {
      if (attempt.stage == RecoveryStage.checking) {
        source.feedback?.report(attempt, stage);
      }
    }

    if (defer) {
      scheduleMicrotask(finish);
    } else {
      finish();
    }
  }

  HttpRetrySession get _session => widget.session ?? _applicationRetrySession;
  _Attempt? get _retained =>
      _session._forTask(api.activeApiSnapshot, widget.task.id) ?? _attempt;
  void _sessionChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _session.addListener(_sessionChanged);
  }

  @override
  void didUpdateWidget(covariant HttpTaskRetryButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      (oldWidget.session ?? _applicationRetrySession)
          .removeListener(_sessionChanged);
      _session.addListener(_sessionChanged);
    }
    if (oldWidget.task.id != widget.task.id ||
        oldWidget.task.protocol != widget.task.protocol ||
        oldWidget.session != widget.session ||
        oldWidget.feedback != widget.feedback) {
      _stop(previous: oldWidget);
      _attempt = null;
      _feedbackAttempt = null;
    }
  }

  @override
  void dispose() {
    _finishWaiting(defer: true);
    ++_epoch;
    _cancel?.cancel();
    _session.removeListener(_sessionChanged);
    super.dispose();
  }

  void _stop({HttpTaskRetryButton? previous}) {
    _finishWaiting(previous: previous, defer: previous != null);
    ++_epoch;
    _cancel?.cancel();
    _cancel = null;
    _busy = false;
  }

  bool get _supportsRetry =>
      widget.task.protocol == Protocol.http ||
      widget.task.protocol == Protocol.netdisk;

  bool _current(int epoch, api.ActiveApiSnapshot snapshot, String taskId) =>
      mounted &&
      epoch == _epoch &&
      snapshot.isCurrent &&
      widget.task.id == taskId &&
      _supportsRetry &&
      widget.task.handoff?.blocked != true;
  void _message(HttpRecoveryReply reply) {
    final r = reply.recovery;
    final state = r?.receipt?.state;
    if (r?.management == 'managed' && r?.reason == 'cooldown') {
      _report(RecoveryStage.cooldown);
      widget.notice('httpRecoveryCooldown'.tr);
    } else if ((state == 'accepted' || state == 'replayed') &&
        _attempt?.acknowledged == true) {
      _report(RecoveryStage.submitted);
      widget.notice(RecoveryStage.submitted.label);
    } else if (state == 'stale') {
      _report(RecoveryStage.rejected);
      widget.notice('httpRetryStale'.tr);
    } else if (_attempt != null) {
      _report(RecoveryStage.queryRetry);
      widget.notice(RecoveryStage.queryRetry.label);
    } else {
      _report(RecoveryStage.rejected);
      widget.notice(
          (r?.management == 'held' ? 'httpRetryHeld' : 'httpRetryUnavailable')
              .tr);
    }
  }

  Future<void> _queryOriginal(_Attempt retained, api.ActiveApiSnapshot snapshot,
      int epoch, String taskId, CancelToken cancel) async {
    _attempt = retained;
    if (!identical(retained.api.snapshot, snapshot) ||
        !await retained.api.sameDataset(cancelToken: cancel)) {
      if (_current(epoch, snapshot, taskId)) {
        widget.notice('httpRetryScopeChanged'.tr);
      }
      return;
    }
    if (!_current(epoch, snapshot, taskId)) return;
    final reply =
        await retained.api.query(action: retained.action, cancelToken: cancel);
    if (!_current(epoch, snapshot, taskId)) return;
    _session._acknowledge(retained, reply);
    if (!identical(_retained, retained)) return;
    _message(reply);
    await widget.refresh();
  }

  Future<void> _run() async {
    if (_busy) {
      setState(() => _stop());
      return;
    }
    final snapshot = api.activeApiSnapshot;
    if (snapshot == null) {
      widget.notice('httpRetryNoConnection'.tr);
      return;
    }
    final taskId = widget.task.id;
    if (!_supportsRetry || widget.task.handoff?.blocked == true) {
      return;
    }
    // Capture intent at the click, not after a concurrent action's ACK arrives.
    final atClick = _retained;
    final nextIntent = atClick?.acknowledged == true;
    _sendingLegacy = false;
    _feedbackAttempt =
        widget.feedback?.begin(widget.task, queryRetry: atClick != null);
    if (widget.feedback != null && _feedbackAttempt == null) return;
    final epoch = ++_epoch;
    final cancel = CancelToken();
    _cancel = cancel;
    setState(() => _busy = true);
    try {
      final retained = atClick;
      if (retained != null) {
        _attempt = retained;
        if (!nextIntent || !identical(retained.api.snapshot, snapshot)) {
          await _queryOriginal(retained, snapshot, epoch, taskId, cancel);
          return;
        }
      }
      if (widget.task.status != Status.error) return;
      final identity =
          await HttpRecoveryApi.readIdentity(snapshot, cancelToken: cancel);
      if (!_current(epoch, snapshot, taskId)) return;
      if (identity == null) {
        widget.notice('httpRetryUnavailable'.tr);
        return;
      }
      final duringIdentity = _retained;
      if (duringIdentity != null &&
          (!nextIntent || !identical(duringIdentity, atClick))) {
        await _queryOriginal(duringIdentity, snapshot, epoch, taskId, cancel);
        return;
      }
      if (atClick != null &&
          identity.datasetId != atClick.api.identity.datasetId) {
        widget.notice('httpRetryScopeChanged'.tr);
        return;
      }
      final client = HttpRecoveryApi(
          snapshot: snapshot, identity: identity, taskId: taskId);
      final read = await client.query(cancelToken: cancel);
      if (!_current(epoch, snapshot, taskId)) return;
      final state = read.recovery;
      if (state == null ||
          state.status != 'error' ||
          widget.task.status != Status.error ||
          !await client.sameDataset(cancelToken: cancel)) {
        if (_current(epoch, snapshot, taskId)) {
          if (state != null && state.status != 'error') {
            widget.notice('httpRetryNotFailed'.tr);
          } else {
            _message(read);
          }
        }
        return;
      }
      if (!_current(epoch, snapshot, taskId)) return;
      if (widget.task.status != Status.error) return;
      final duringPreflight = _retained;
      if (duringPreflight != null &&
          (!nextIntent || !identical(duringPreflight, atClick))) {
        await _queryOriginal(duringPreflight, snapshot, epoch, taskId, cancel);
        return;
      }
      if (atClick != null &&
          (state.management != 'managed' ||
              state.episode == atClick.action.expectedEpisode)) {
        await _queryOriginal(atClick, snapshot, epoch, taskId, cancel);
        return;
      }
      if (state.management == 'legacy') {
        _sendingLegacy = true;
        await widget.legacyContinue();
        if (_current(epoch, snapshot, taskId)) {
          _report(RecoveryStage.submitted);
          await widget.refresh();
        }
        return;
      }
      if (state.management != 'managed' || !state.retryAllowed) {
        _message(read);
        return;
      }
      final random = Random.secure();
      final id = List.generate(
              16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
          .join();
      final action =
          HttpRetryAction('user-$id', state.episode!, state.sourceRevision!);
      // Synchronous consumption before the only POST. Cancellation, late ACK,
      // repeated click or a not_recorded query cannot recreate this permission.
      final candidate = _Attempt(client, action);
      final selected =
          _session._retain(candidate, previous: nextIntent ? atClick : null);
      _attempt = selected;
      if (!identical(selected, candidate)) {
        await _queryOriginal(selected, snapshot, epoch, taskId, cancel);
        return;
      }
      final reply = await client.retry(action, cancelToken: cancel);
      if (!_current(epoch, snapshot, taskId)) return;
      _session._acknowledge(candidate, reply);
      if (!identical(_retained, candidate)) return;
      _message(reply);
      await widget.refresh();
    } on api.TaskWriteRejected {
      if (_current(epoch, snapshot, taskId)) {
        _report(RecoveryStage.rejected);
        widget.notice(RecoveryStage.rejected.label);
      }
    } catch (_) {
      if (_current(epoch, snapshot, taskId)) {
        _finishWaiting();
        widget.notice(_sendingLegacy
            ? RecoveryStage.unknown.label
            : _attempt == null
                ? 'httpRetryCheckFailed'.tr
                : RecoveryStage.queryRetry.label);
      }
    } finally {
      if (mounted && epoch == _epoch) {
        _finishWaiting();
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
      tooltip: _busy
          ? 'httpRetryStop'.tr
          : _retained == null
              ? 'httpRetry'.tr
              : _retained!.acknowledged
                  ? 'httpRetryAgain'.tr
                  : 'httpRetryQuery'.tr,
      color: widget.color,
      constraints: widget.compact
          ? const BoxConstraints.tightFor(width: 24, height: 28)
          : null,
      padding: widget.compact ? EdgeInsets.zero : null,
      icon: Icon(
          _busy
              ? Icons.stop_circle_outlined
              : _retained == null || _retained!.acknowledged
                  ? Icons.refresh
                  : Icons.manage_search,
          size: widget.compact ? 16 : 18),
      onPressed: !_busy &&
              widget.feedback?.blocksWrite(widget.task) == true &&
              widget.feedback?.stage(widget.task) != RecoveryStage.queryRetry
          ? null
          : _run);
}

// Group retries share the row button's in-flight ledger. A lost reply can
// only be queried. Legacy tasks use the same original-ID action as the row.
Future<bool> retryDriveMember(Task task, TaskRecoveryFeedback feedback) async {
  final snapshot = api.activeApiSnapshot;
  final group = task.driveGroup;
  if (snapshot == null || group == null || task.status != Status.error)
    return false;
  final session = _applicationRetrySession;
  final previous = session._forTask(snapshot, task.id);
  final attempt = feedback.begin(task, queryRetry: previous != null);
  if (attempt == null) return false;
  var outcome = RecoveryStage.rejected;
  try {
    final identity = await HttpRecoveryApi.readIdentity(snapshot);
    if (!snapshot.isCurrent ||
        identity == null ||
        identity.datasetId != group.dataset) return false;
    if (previous != null && !previous.acknowledged) {
      outcome = RecoveryStage.queryRetry;
      if (!identical(previous.api.snapshot, snapshot) ||
          previous.api.identity.datasetId != identity.datasetId) return false;
      session._acknowledge(
          previous, await previous.api.query(action: previous.action));
      if (previous.acknowledged) outcome = RecoveryStage.submitted;
      return previous.acknowledged;
    }
    final client = HttpRecoveryApi(
        snapshot: snapshot, identity: identity, taskId: task.id);
    final state = (await client.query()).recovery;
    if (!snapshot.isCurrent || state == null || state.status != 'error')
      return false;
    if (previous != null &&
        (state.management != 'managed' ||
            state.episode == previous.action.expectedEpisode)) return false;
    if (state.management == 'legacy') {
      outcome = RecoveryStage.unknown;
      await api.continueTask(task.id, distinguishRejection: true);
      outcome = RecoveryStage.submitted;
      return true;
    }
    if (state.management != 'managed' ||
        !state.retryAllowed ||
        state.episode == null ||
        state.sourceRevision == null) return false;
    final random = Random.secure();
    final id = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    final candidate = _Attempt(client,
        HttpRetryAction('user-$id', state.episode!, state.sourceRevision!));
    if (!identical(session._retain(candidate, previous: previous), candidate))
      return false;
    outcome = RecoveryStage.queryRetry;
    final reply = await client.retry(candidate.action);
    if (!snapshot.isCurrent) return false;
    session._acknowledge(candidate, reply);
    if (candidate.acknowledged) outcome = RecoveryStage.submitted;
    return candidate.acknowledged;
  } finally {
    feedback.report(attempt, outcome);
  }
}
