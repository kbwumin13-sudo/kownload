import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:contentsize_tabbarview/contentsize_tabbarview.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:get/get.dart';
import 'package:path/path.dart' as path;
import 'package:rounded_loading_button_plus/rounded_loading_button.dart';

import '../../../../api/api.dart';
import 'public_qb_dialog.dart';
import '../../../../api/model/create_task.dart';
import '../../../../api/model/create_task_batch.dart';
import '../../../../api/model/downloader_config.dart';
import '../../../../api/model/media_inspection.dart';
import '../../../../api/model/options.dart';
import '../../../../api/model/request.dart';
import '../../../../api/model/resolve_result.dart';
import '../../../../api/model/resolve_task.dart';
import '../../../../api/model/task.dart';
import '../../task/views/http_task_retry_button.dart';
import '../../../../api/netdisk.dart';
import '../../../../api/task_batch_api.dart';
import '../../../../api/http_path_api.dart';
import '../../../../api/model/http_path_create.dart';
import '../../../../api/model/task_batch_operation.dart';
import '../../../../api/model/task_batch_scope.dart';
import '../../../../database/task_batch_journal.dart';
import '../../../../database/task_batch_journal_store.dart';
import '../../../../database/database.dart';
import '../../../../util/input_formatter.dart';
import '../../../../util/message.dart';
import '../../../../util/util.dart';
import '../../../../util/netdisk_browser.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../macos/mac_glass.dart';
import '../../../../macos/mac_appearance.dart';
import '../../../../macos/mac_panel.dart';
import '../../../../macos/pixel_beacon.dart';
import '../../../../macos/mac_onboarding.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../task/controllers/task_controller.dart';
import '../../task/controllers/task_recovery_feedback.dart';
import '../../task/views/task_batch_groups.dart';
import '../../task/views/http_completion_status.dart';
import '../../task/views/mac_task_progress.dart';
import '../../task/views/task_view.dart' show TaskEnhance;
import '../../../routes/app_pages.dart';
import '../../../services/batch_preview.dart';
import '../../../views/compact_checkbox.dart';
import '../../../views/directory_selector.dart';
import '../../../views/mac_task_failure.dart';
import '../../../views/file_tree_view.dart';
import '../../app/controllers/app_controller.dart';
import '../../history/views/history_view.dart';
import '../controllers/create_controller.dart';
import 'netdisk_view.dart';
import 'batch_preview_dialog.dart';
import 'create_path_intent.dart';
import 'browser_media_view.dart';
import 'web_media_preview.dart';
import 'http_checksum_input.dart';
import '../../../../../api/verified_http_api.dart';

class CreateView extends StatefulWidget {
  final TaskBatchJournalStore? batchJournal;
  final Duration batchAcknowledgementTimeout;
  final NetdiskApi? netdiskApi;
  final NetdiskBrowserTool? netdiskBrowserTool;
  final Future<String> Function(CreateTask)? taskCreator;
  final Future<ResolveResult> Function(ResolveTask)? taskResolver;
  final Future<ResolveResult> Function(ResolveTask, ActiveApiSnapshot, CancelToken)? magnetWaiter;
  final Future<MediaInspection> Function(ResolveTask, CancelToken)?
      webMediaInspector;
  final Future<void> Function(String)? resolvedTaskDiscarder;
  const CreateView(
      {super.key,
      this.batchJournal,
      this.batchAcknowledgementTimeout = const Duration(seconds: 5),
      this.netdiskApi,
      this.netdiskBrowserTool,
      this.taskCreator,
      this.taskResolver,
      this.magnetWaiter,
      this.webMediaInspector,
      this.resolvedTaskDiscarder});
  Protocol? parseProtocol(String url) => _parseProtocol(url);
  @override
  State<CreateView> createState() => CreateViewState();
}

String torrentInput(Iterable<String> paths) {
  return paths.map((file) => file.toLowerCase().endsWith('.torrent')
      ? Uri.file(file).toString()
      : file).join('\n');
}

Protocol? _parseProtocol(String url) {
  if (netdiskProviderForUrl(url.trim()) != null) return Protocol.netdisk;
  final value = url.toUpperCase();
  if (value.startsWith('HTTP:') || value.startsWith('HTTPS:'))
    return Protocol.http;
  if (value.startsWith('MAGNET:') || value.endsWith('.TORRENT'))
    return Protocol.bt;
  if (value.startsWith('ED2K:')) return Protocol.ed2k;
  return null;
}

class _ManualBatchAttempt {
  final ScopedTaskBatchApi api;
  final TaskBatchJournalScope scope;
  final TaskBatchOperationRef operation;
  final CreateTaskBatch batch;
  final String input, signature;
  final String? expectedSha256;
  final HttpPathIntent? pathIntent;
  final bool protocolDialog;
  final NetdiskPrepared? netdiskPrepared;
  final bool? previewFromBrowser;
  final String? webMediaDraft;
  final int pathDraftEpoch, pathRevision;
  final List<int> selection;
  final CreateTask? captureRequest;
  ScopedTaskBatchReply? lastReply;
  bool sent = false;
  // A later GET proves only this operation's old history, never acceptance of
  // the draft that already received a conflicting-intent response.
  bool conflicted = false;
  _ManualBatchAttempt(this.api, this.scope, this.operation, this.batch,
      this.input, this.signature,
      {this.expectedSha256,
      this.pathIntent,
      this.protocolDialog = false,
      this.netdiskPrepared,
      this.previewFromBrowser,
      this.webMediaDraft,
      this.pathDraftEpoch = 0,
      this.pathRevision = 0,
      this.selection = const [],
      this.captureRequest});
}

class CreateViewState extends State<CreateView> {
  PathIntent _pathIntent =
      const PathIntent(path: '', origin: PathOrigin.defaultPath);
  int _pathDraftEpoch = 0, _pathRevision = 0;
  bool _pathPolicyOptIn = false;
  final _pathPreviewBusy = false.obs;
  final _pathPreviewNotice = RxnString();
  int _pathPreviewEpoch = 0;
  CancelToken? _pathPreviewCancel;

  // A timed-out manual magnet can remain a preview. No task exists until
  // the user returns to the picker and explicitly approves a selection.
  final _magnetNotice = RxnString();
  ResolveTask? _magnetDraft;
  ActiveApiSnapshot? _magnetOwner;
  CancelToken? _magnetWait;
  ResolveResult? _magnetResult;
  String? _magnetSignature;

  void _clearMagnetPreview() {
    final old = _magnetResult;
    final owner = _magnetOwner;
    _magnetWait?.cancel('preview_closed');
    _magnetWait = null;
    _magnetResult = null;
    _magnetOwner = null;
    _magnetDraft = null;
    _magnetSignature = null;
    _magnetNotice.value = null;
    if (old != null && old.id.isNotEmpty)
      unawaited(_discardResolve(old.id, owner));
  }

  Future<void> _continueMagnetPreview() async {
    final owner = _magnetOwner, draft = _magnetDraft;
    if (owner == null || draft == null || _magnetWait != null) return;
    if (!owner.isCurrent || _magnetSignature != _pathPreviewFingerprint()) {
      _clearMagnetPreview();
      _panelError.value = '链接、选项或连接已变化，请重新解析。';
      return;
    }
    final cancel = CancelToken();
    _magnetWait = cancel;
    _magnetNotice.value = '正在后台搜源，获取信息后可选择文件';
    try {
      final result = await (widget.magnetWaiter ?? waitForMagnetMetadata)(
          draft, owner, cancel);
      if (!mounted ||
          !identical(cancel, _magnetWait) ||
          !owner.isCurrent ||
          _magnetSignature != _pathPreviewFingerprint()) {
        if (result.id.isNotEmpty) await _discardResolve(result.id, owner);
        if (identical(cancel, _magnetWait)) _clearMagnetPreview();
        return;
      }
      if (result.id.isEmpty || result.res.files.isEmpty) {
        if (result.id.isNotEmpty) await _discardResolve(result.id, owner);
        throw StateError('empty metadata');
      }
      _magnetResult = result;
      _magnetWait = null;
      _magnetNotice.value = '已找到 ${result.res.files.length} 个文件，等待选择';
    } catch (_) {
      if (mounted && identical(cancel, _magnetWait)) {
        _magnetWait = null;
        _magnetNotice.value = '搜源中断，尚未创建任务';
      }
    }
  }

  void _invalidatePathPreview() {
    _clearMagnetPreview();
    ++_pathPreviewEpoch;
    _pathPreviewCancel?.cancel('path_draft_changed');
    _pathPreviewCancel = null;
    _pathPreviewBusy.value = false;
    _pathPreviewNotice.value = null;
  }

  void _pathOptInChanged(bool value) {
    final wasWaiting = _manualBusy;
    setState(() {
      _pathPolicyOptIn = value;
      _invalidatePathPreview();
    });
    if (wasWaiting) _stopManualWait();
  }

  bool _pathInputBlocked() {
    if (!_pathPolicyOptIn) return false;
    if (_panelRequest?.browserHandoff != null) {
      final url = _urlController.text.trim();
      if (_panelRequest?.req?.url == url && parseProtocol(url) == Protocol.http)
        return false;
      _manualNotice.value = 'httpPathInvalidRequest'.tr;
      return true;
    }
    if (_manualBatch != null) return false;
    if (Get.find<AppController>().pendingUpdateTask.value != null) return false;
    final urls = Util.textToLines(_urlController.text.trim());
    final variant = _draftPathVariant();
    if (urls.length == 1 &&
        const {PathCreateVariant.bt, PathCreateVariant.ed2k}
            .contains(variant) &&
        _panelRequest == null &&
        _originalRequest == null) return false;
    if (urls.length == 1 &&
        _panelRequest?.browserOperationId != null &&
        _panelRequest?.browserHandoff == null &&
        variant != null) return false;
    if (urls.length == 1 &&
        parseProtocol(urls.single) == Protocol.netdisk &&
        _panelRequest?.browserHandoff == null) return false;
    if (urls.length == 1 &&
        parseProtocol(urls.single) == Protocol.http &&
        const {'http', 'https'}.contains(Uri.tryParse(urls.single)?.scheme) &&
        (Uri.tryParse(urls.single)?.host.isNotEmpty ?? false) &&
        _panelRequest == null &&
        _originalRequest == null &&
        _netdiskRequest.value == null &&
        Get.find<AppController>().pendingUpdateTask.value == null) return false;
    _manualNotice.value = 'httpPathInvalidRequest'.tr;
    return true;
  }

  PathCreateVariant? _draftPathVariant() {
    if (_originalRequest?.protocol == 'media' ||
        _panelRequest?.req?.protocol == 'media') {
      return PathCreateVariant.media;
    }
    final urls = Util.textToLines(_urlController.text.trim());
    if (urls.length != 1) return null;
    return switch (parseProtocol(urls.single)) {
      Protocol.http => PathCreateVariant.http,
      Protocol.bt => PathCreateVariant.bt,
      Protocol.ed2k => PathCreateVariant.ed2k,
      Protocol.netdisk => PathCreateVariant.netdisk,
      _ => null,
    };
  }

  String _pathPreviewFingerprint() => jsonEncode({
        'url': _urlController.text.trim(),
        'intent': {'path': _pathIntent.path, 'origin': _pathIntent.wireOrigin},
        'opts': Options(
                name: _renameController.text,
                path: _pathController.text,
                selectFiles: [],
                extra: parseReqOptsExtra())
            .toJson(),
        'sha256': _expectedSha256Controller.text,
        'optIn': _pathPolicyOptIn,
      });

  Future<void> _previewPath() async {
    if (_pathPreviewBusy.value ||
        !_pathPolicyOptIn ||
        _manualBatch != null ||
        _pathInputBlocked() ||
        _checksumInputBlocked()) return;
    final snapshot = activeApiSnapshot;
    if (snapshot?.taskBatchRoute?.supported != true) {
      _pathPreviewNotice.value = 'httpPathUnavailable'.tr;
      return;
    }
    final epoch = ++_pathPreviewEpoch;
    final fingerprint = _pathPreviewFingerprint();
    final cancel = CancelToken();
    _pathPreviewCancel = cancel;
    setState(() => _pathPreviewBusy.value = true);
    bool current() =>
        mounted &&
        epoch == _pathPreviewEpoch &&
        snapshot!.isCurrent &&
        fingerprint == _pathPreviewFingerprint();
    try {
      final batch = _manualPayload(
          Util.textToLines(_urlController.text.trim()),
          Options(
              name: _renameController.text,
              path: _pathController.text,
              selectFiles: [],
              extra: parseReqOptsExtra()));
      final expected = normalizedExpectedSha256(_expectedSha256Controller.text);
      if (expected != null) VerifiedHttpApi.validateRequest(batch);
      final request = HttpPathCreateRequest(batch,
          pathIntent: HttpPathIntent(
              path: _pathIntent.path, origin: _pathIntent.wireOrigin),
          expectedSHA256: expected,
          variant: _draftPathVariant() ?? PathCreateVariant.http);
      final identity = await ScopedTaskBatchApi.readIdentity(snapshot!);
      if (!current()) return;
      final bound =
          HttpPathApi(snapshot: snapshot, identity: identity, request: request);
      if (!await bound.supported(cancelToken: cancel)) {
        if (current()) _pathPreviewNotice.value = 'httpPathUnavailable'.tr;
        return;
      }
      if (!current()) return;
      final op = TaskBatchOperationRef(
          namespace: TaskBatchOperationRef.namespaceV1,
          operationId:
              'preview-${List.generate(16, (_) => math.Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}');
      final preview = await bound.preview(op, cancelToken: cancel);
      if (current())
        _pathPreviewNotice.value = 'httpPathPreviewResult'
            .trParams({'root': preview.root, 'name': preview.name});
    } catch (_) {
      if (current()) _pathPreviewNotice.value = 'httpPathPreviewFailed'.tr;
    } finally {
      if (mounted && identical(_pathPreviewCancel, cancel))
        setState(() {
          _pathPreviewBusy.value = false;
          _pathPreviewCancel = null;
        });
    }
  }

  Widget _pathPolicyControls() =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CheckboxListTile(
            key: const ValueKey('http-path-opt-in'),
            title: Text('httpPathOptIn'.tr),
            subtitle: Text('httpPathOptInHint'.tr),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _pathPolicyOptIn,
            onChanged: (value) => _pathOptInChanged(value == true)),
        if (_pathPolicyOptIn) ...[
          Obx(() => OutlinedButton(
              key: const ValueKey('http-path-preview'),
              onPressed: _draftPathVariant() == PathCreateVariant.netdisk ||
                      _pathPreviewBusy.value ||
                      _manualBusy ||
                      _manualBatch != null
                  ? null
                  : _previewPath,
              child: Text('httpPathPreview'.tr))),
          Text('httpPathPreviewHint'.tr),
          Obx(() => _pathPreviewNotice.value == null
              ? const SizedBox.shrink()
              : Text(_pathPreviewNotice.value!)),
        ],
      ]);

  /// Current RAM-only provenance; never serialized into legacy create options.
  PathIntent get pathIntent => _pathIntent;

  void _setDraftPath(String path, PathOrigin origin) {
    _invalidatePathPreview();
    _pathIntent = PathIntent(path: path, origin: origin);
    ++_pathRevision;
    _pathController.text = path;
  }

  void _setIncomingPath(String path) {
    // An empty options path supplies no directory; preserve default fallback.
    _setDraftPath(
        path, path.isEmpty ? PathOrigin.defaultPath : PathOrigin.unknown);
  }

  ValueChanged<String> _directoryPicked() {
    final epoch = _pathDraftEpoch, revision = _pathRevision;
    return (path) {
      if (!mounted || epoch != _pathDraftEpoch || revision != _pathRevision) {
        return;
      }
      setState(() => _setDraftPath(path, PathOrigin.userSelected));
    };
  }

  _ManualBatchAttempt? _manualBatch;
  int _manualEpoch = 0;
  int _confirmationEpoch = 0;
  int? _manualConfirmationEpoch;
  Completer<void>? _manualConfirmationStop;
  String _manualObservedText = '';
  bool _manualBusy = false;
  bool _batchPreviewOpen = false;
  bool _webMediaOpen = false;
  bool _openingPastedShare = false;
  Future<bool> Function(BatchPreviewDraft)? _browserBatchPreview;
  final _manualNotice = RxnString();

  void _manualInputChanged() {
    final text = _urlController.text;
    if (text == _manualObservedText) return;
    final previous = _manualObservedText;
    _invalidatePathPreview();
    _manualObservedText = text;
    final wasWaiting = _manualBusy;
    ++_manualEpoch;
    _manualBusy = false;
    if (_manualBatch != null &&
        (_manualBatch!.previewFromBrowser != null || _manualBatch!.input == text.trim())) {
      _manualNotice.value = '输入已变化，原批次只可查询。';
    } else {
      _manualBatch = null;
      _manualNotice.value = null;
    }
    if (wasWaiting) _endManualConfirmationWait();
    // A multi-character edit can be a paste or clipboard prefill. Avoid
    // opening the dialog while the user is typing a share address.
    if (text.isNotEmpty &&
        !previous.startsWith(text) &&
        !(text.startsWith(previous) && text.length == previous.length + 1)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && text == _urlController.text) {
          unawaited(_openPastedShare(text));
        }
      });
    }
  }

  CreateTaskBatch _manualPayload(List<String> urls, Options opts) =>
      CreateTaskBatch(
          reqs: urls
              .map((url) =>
                  CreateTaskBatchItem(req: _requestForUrl(url), opts: opts))
              .toList());
  bool _manualReferenceCurrent(_ManualBatchAttempt attempt, int epoch) =>
      mounted &&
      epoch == _manualEpoch &&
      identical(_manualBatch, attempt) &&
      attempt.api.snapshot.isCurrent;
  bool _manualDraftCurrent(_ManualBatchAttempt attempt, int epoch) {
    if (!_manualReferenceCurrent(attempt, epoch)) return false;
    if (attempt.captureRequest != null &&
        !identical(attempt.captureRequest, _panelRequest)) return false;
    if (attempt.webMediaDraft case final draft?) {
      return _pathPolicyOptIn &&
          _expectedSha256Controller.text.trim().isEmpty &&
          attempt.pathDraftEpoch == _pathDraftEpoch &&
          attempt.pathRevision == _pathRevision &&
          draft == _webMediaDraft(_urlController.text.trim());
    }
    if (attempt.previewFromBrowser != null) {
      if (attempt.input != _urlController.text.trim() ||
          attempt.pathDraftEpoch != _pathDraftEpoch ||
          attempt.pathRevision != _pathRevision ||
          _pathPolicyOptIn != (attempt.pathIntent != null)) {
        return false;
      }
      if (attempt.previewFromBrowser == true) return true;
      if (!_checksumDraftMatches(attempt)) return false;
      final items = attempt.batch.reqs!;
      return attempt.signature ==
          jsonEncode(_manualPayload(
              items.map((item) => item.req!.url).toList(),
              Options(
                  path: items.first.opts!.path,
                  extra: parseReqOptsExtra())).toJson());
    }
    if (attempt.protocolDialog)
      return _netdiskOpen.value &&
          _pathPolicyOptIn == (attempt.pathIntent != null) &&
          attempt.pathDraftEpoch == _pathDraftEpoch &&
          attempt.input == _urlController.text.trim();
    return _checksumDraftMatches(attempt) &&
        (attempt.pathIntent == null
            ? !_pathPolicyOptIn
            : _pathPolicyOptIn &&
                attempt.pathIntent!.path == _pathIntent.path &&
                attempt.pathIntent!.origin == _pathIntent.wireOrigin) &&
        attempt.input == _urlController.text.trim() &&
        attempt.signature ==
            jsonEncode(_manualPayload(
                    Util.textToLines(attempt.input),
                    Options(
                        name: attempt.expectedSha256 == null &&
                                attempt.pathIntent == null
                            ? ''
                            : _renameController.text,
                        path: _pathController.text,
                        selectFiles: attempt.selection,
                        extra: parseReqOptsExtra()))
                .toJson());
  }

  bool _checksumDraftMatches(_ManualBatchAttempt attempt) {
    try {
      return normalizedExpectedSha256(_expectedSha256Controller.text) ==
              attempt.expectedSha256 &&
          (attempt.expectedSha256 == null ||
              _expectedSha256Url == attempt.input);
    } on FormatException {
      return false;
    }
  }

  void _checksumChanged() {
    _invalidatePathPreview();
    _expectedSha256Url = _urlController.text.trim();
    if (_manualBusy) {
      ++_manualEpoch;
      _manualBusy = false;
      _endManualConfirmationWait();
      _manualNotice.value = '摘要已变化，原引用只可查询，当前草稿已保留。';
    }
  }

  void _releaseConfirmation() {
    _confirmController.reset();
    _confirmingCapture = null;
    _captureCompletedDuringConfirm = false;
    controller.isConfirming.value = false;
    _drainQueuedInputs();
  }

  void _endManualConfirmationWait() {
    final stop = _manualConfirmationStop;
    if (stop != null && _manualConfirmationEpoch == _confirmationEpoch) {
      ++_confirmationEpoch;
      _manualConfirmationStop = null;
      _manualConfirmationEpoch = null;
      // Release only this UI wait. The real journal write keeps its Box fence,
      // and the attempt keeps its consumed first-send permission.
      _releaseConfirmation();
      stop.complete();
    }
  }

  void _stopManualWait() {
    ++_manualEpoch;
    _endManualConfirmationWait();
    _manualBusy = false;
    _manualNotice.value =
        _manualBatch == null ? '已停止本次提交，未发送创建请求。' : '已停止等待。本批次引用已保留，请在原连接查询结果。';
    if (mounted) setState(() {});
  }

  Widget _manualBatchStatus() {
    final notice = _manualBatch?.api.snapshot.isCurrent == false
        ? '连接已变化，原批次引用已保留。'
        : _manualNotice.value;
    if (_manualBatch == null && notice == null) return const SizedBox.shrink();
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(children: [
          Expanded(
              child: Text(notice ?? '正在确认批次…',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12))),
          if (_manualBatch != null)
            TextButton(
                key: const ValueKey('manual-batch-query'),
                onPressed: _manualBusy || controller.isConfirming.value
                    ? null
                    : _queryManualBatch,
                child: const Text('查询原批次')),
          if (_manualBusy)
            TextButton(
                key: const ValueKey('manual-batch-stop'),
                onPressed: _stopManualWait,
                child: const Text('停止等待'))
        ]));
  }

  Future<void> _acceptManualReply(_ManualBatchAttempt attempt, int epoch,
      ScopedTaskBatchReply reply) async {
    if (!_manualReferenceCurrent(attempt, epoch)) {
      return;
    }
    final receipt = reply.receipt;
    attempt.lastReply = reply;
    if (reply.envelope.message == 'dataset_mismatch') {
      _manualNotice.value = '数据域已变化，原批次引用已隔离保留。';
      TaskBatchGroups.referencesChanged();
      return;
    }
    if (reply.envelope.statusCode == 409 ||
        (reply.envelope.message == 'operation_conflict' &&
            reply.envelope.code != null &&
            reply.envelope.code != 0)) {
      attempt.conflicted = true;
    }
    if (attempt.conflicted) {
      _manualNotice.value = '这次内容与原批次冲突；请查询原批次，不会再次创建。';
      TaskBatchGroups.referencesChanged();
      return;
    }
    _manualNotice.value = receipt == null || receipt.state == 'unknown'
        ? '批次结果尚未确认，请查询原批次。'
        : '已创建 ${receipt.createdCount} 项，失败 ${receipt.failedCount} 项，待创建 ${receipt.pendingCount} 项。';
    TaskBatchGroups.referencesChanged();
    if (attempt.protocolDialog) return;
    final count = attempt.batch.reqs!.length;
    if (!reply.requiresQuery &&
        receipt?.createdCount == count &&
        receipt?.failedCount == 0) {
      if (!_manualDraftCurrent(attempt, epoch)) {
        _manualNotice.value = '原批次已确认，当前修改后的草稿已保留。';
        return;
      }
      _createdIds.addAll(reply.createdTaskIds);
      _manualBatch = null;
      _manualBusy = false;
      _manualNotice.value = null;
      if (attempt.previewFromBrowser == true) {
        final ids = _createdIds.toList();
        _createdIds.clear();
        await MacPanel.showTaskResult(ids, null);
        if (Get.isRegistered<MacTaskListController>()) {
          unawaited(Get.find<MacTaskListController>().getTasksState());
        }
      } else {
        await _completeCreate();
      }
    } else if (reply.createdTaskIds.isNotEmpty) {
      await MacPanel.showTaskResult(reply.createdTaskIds, '批次尚未全部确认，请查询原批次。');
      if (Get.isRegistered<MacTaskListController>()) {
        unawaited(Get.find<MacTaskListController>().getTasksState());
      }
    }
  }

  Future<void> _queryManualBatch() async {
    final attempt = _manualBatch;
    if (attempt == null || _manualBusy) {
      return;
    }
    final epoch = ++_manualEpoch;
    setState(() => _manualBusy = true);
    try {
      if (!_manualReferenceCurrent(attempt, epoch)) return;
      final sameDataset = await attempt.api.stillSameDataset();
      if (!_manualReferenceCurrent(attempt, epoch)) return;
      if (!sameDataset) {
        _manualNotice.value = '数据域已变化，原批次引用继续保留。';
        return;
      }
      final reply = await attempt.api.query(attempt.operation);
      await _acceptManualReply(attempt, epoch, reply);
    } catch (_) {
      if (_manualReferenceCurrent(attempt, epoch)) {
        _manualNotice.value = '暂时无法查询原批次，请保留引用并稍后查询。';
      }
    } finally {
      if (mounted && epoch == _manualEpoch) setState(() => _manualBusy = false);
    }
  }

  Future<void> _submitManualBatch(List<String> urls, Options opts,
      {String? expectedSha256,
      HttpPathCreateRequest? preparedRequest,
      CreateTaskBatch? previewBatch,
      bool? previewFromBrowser,
      bool protocolDialog = false,
      NetdiskPrepared? netdiskPrepared,
      ScopedTaskBatchApi? preparationScope,
      String? webMediaDraft,
      String? operationId}) async {
    if (_manualBatch != null) {
      await _queryManualBatch();
      return;
    }
    final snapshot = preparationScope?.snapshot ?? activeApiSnapshot;
    if (snapshot == null || snapshot.taskBatchRoute?.supported != true) {
      _manualNotice.value = '当前连接尚不能确认批次归属，未提交任务。';
      return;
    }
    final input = _urlController.text.trim();
    final capture = previewFromBrowser == null &&
            _pathPolicyOptIn &&
            _panelRequest?.browserHandoff == null &&
            _panelRequest?.browserOperationId != null
        ? _panelRequest
        : null;
    final epoch = ++_manualEpoch;
    final raw = jsonEncode((preparedRequest?.batch ??
            previewBatch ??
            _manualPayload(urls, opts))
        .toJson());
    final frozen = CreateTaskBatch.fromJson(jsonDecode(raw));
    HttpPathCreateRequest? pathRequest = preparedRequest;
    if (_pathPolicyOptIn && pathRequest == null) {
      try {
        pathRequest = HttpPathCreateRequest(frozen,
            pathIntent: HttpPathIntent(
                path: _pathIntent.path, origin: _pathIntent.wireOrigin),
            expectedSHA256: expectedSha256,
            variant: _draftPathVariant() ?? PathCreateVariant.http);
      } on ArgumentError catch (error) {
        _manualNotice.value = error.message == 'unsupported_option'
            ? 'SHA-256 校验不支持自动加种或自动解压（unsupported_option），请关闭相应选项后重试。'
            : 'httpPathInvalidRequest'.tr;
        return;
      }
    }
    // Existing attempts returned through query above. A purely local rejection
    // of a new draft must not create a journal reference or consume permission.
    if (expectedSha256 != null) {
      try {
        VerifiedHttpApi.validateRequest(frozen);
      } on ArgumentError catch (error) {
        _manualNotice.value = error.message == 'unsupported_option'
            ? 'SHA-256 校验不支持自动加种或自动解压（unsupported_option），请关闭相应选项后重试。'
            : 'SHA-256 校验仅支持单个直接 HTTP(S) 成品，未提交任务。';
        return;
      }
    }
    setState(() => _manualBusy = true);
    _manualNotice.value = '正在检查批次能力…';
    try {
      final identity = preparationScope?.identity ??
          await ScopedTaskBatchApi.readIdentity(snapshot);
      if (!mounted || epoch != _manualEpoch || !snapshot.isCurrent) {
        return;
      }
      final ScopedTaskBatchApi bound = pathRequest != null
          ? HttpPathApi(
              snapshot: snapshot, identity: identity, request: pathRequest)
          : expectedSha256 == null
              ? preparationScope ??
                  ScopedTaskBatchApi(snapshot: snapshot, identity: identity)
              : VerifiedHttpApi(
                  snapshot: snapshot,
                  identity: identity,
                  expectedSHA256: expectedSha256);
      if (bound is HttpPathApi && !await bound.supported()) {
        if (mounted && epoch == _manualEpoch && snapshot.isCurrent) {
          _manualNotice.value = 'httpPathUnavailable'.tr;
        }
        return;
      }
      if (bound is VerifiedHttpApi && !await bound.supported()) {
        if (mounted && epoch == _manualEpoch && snapshot.isCurrent) {
          _manualNotice.value = '当前下载服务未确认 SHA-256 校验能力，未提交任务。';
        }
        return;
      }
      if (!mounted || epoch != _manualEpoch || !snapshot.isCurrent) return;
      final id = operationId ??
          capture?.browserOperationId ??
          'manual-${List.generate(16, (_) => math.Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
      final operation = TaskBatchOperationRef(
          namespace: TaskBatchOperationRef.namespaceV1, operationId: id);
      final attempt = _ManualBatchAttempt(
          bound,
          TaskBatchJournalScope(
              route: snapshot.taskBatchRoute!, dataset: identity),
          operation,
          frozen,
          input,
          raw,
          expectedSha256: expectedSha256,
          pathIntent: pathRequest?.pathIntent,
          protocolDialog: protocolDialog,
          netdiskPrepared: netdiskPrepared,
          previewFromBrowser: previewFromBrowser,
          webMediaDraft: webMediaDraft,
          pathDraftEpoch: _pathDraftEpoch,
          pathRevision: _pathRevision,
          selection: List.unmodifiable(opts.selectFiles),
          captureRequest: capture);
      // Preflight is a pure capability/domain query, never a recovered submit permit.
      final preflight = await bound.query(operation);
      if (!mounted ||
          epoch != _manualEpoch ||
          !snapshot.isCurrent ||
          input != _urlController.text.trim()) {
        return;
      }
      if (!preflight.hasMatchingSnapshot ||
          preflight.envelope.statusCode != 200 ||
          preflight.envelope.code != 0) {
        _manualNotice.value = '当前下载服务不支持受保护的批次提交，未创建任务。';
        return;
      }
      _manualBatch = attempt;
      if (!_manualDraftCurrent(attempt, epoch)) {
        return;
      }
      _manualNotice.value = '正在记录批次引用…';
      final journal = widget.batchJournal ??
          TaskBatchJournalStore(box: Database.instance.box, capacity: 10000);
      final recorded = await journal.recordForQuery(attempt.scope, operation,
          acknowledgementTimeout: widget.batchAcknowledgementTimeout);
      TaskBatchGroups.referencesChanged();
      if (!_manualDraftCurrent(attempt, epoch)) {
        return;
      }
      if (!recorded.confirmed || preflight.receipt?.state != 'unknown') {
        _manualNotice.value = '批次引用需要查询确认，未再次发送创建请求。';
        return;
      }
      final sameDataset = await bound.stillSameDataset();
      if (!_manualReferenceCurrent(attempt, epoch)) return;
      if (!sameDataset || !_manualDraftCurrent(attempt, epoch)) {
        _manualNotice.value = '连接或数据域已变化，未发送创建请求，原引用已保留。';
        return;
      }
      if (capture != null) {
        await Get.find<AppController>().authorizeBrowserPathSubmission(capture);
        if (!_manualDraftCurrent(attempt, epoch)) return;
      }
      // Synchronous, one-shot consumption before the only POST. Never restored
      // by finally, query, cancellation, duplicate record or a reopened journal.
      if (attempt.sent) {
        return;
      }
      attempt.sent = true;
      _manualNotice.value = '正在提交批次…';
      final reply = netdiskPrepared != null && pathRequest == null
          ? await bound.createPreparedNetdisk(operation, netdiskPrepared.reqs)
          : await bound.create(operation, frozen);
      await _acceptManualReply(attempt, epoch, reply);
    } catch (_) {
      if (mounted && epoch == _manualEpoch) {
        _manualNotice.value = _manualBatch == null
            ? '无法确认批次能力或数据域，未发送创建请求。'
            : '批次结果尚未确认，请只查询原批次。';
      }
    } finally {
      if (mounted && epoch == _manualEpoch) setState(() => _manualBusy = false);
    }
  }

  final _createdIds = <String>[];
  Future<String> _createTask(CreateTask task) async {
    _checkCaptureCompletion();
    final operation = _panelRequest?.browserOperationId;
    final matches =
        _panelRequest?.req?.url.trim() == _urlController.text.trim();
    if (operation != null && matches && _panelRequest?.browserCapture == true) {
      await Get.find<AppController>().authorizeBrowserConfirmation(operation);
    }
    final id = await (widget.taskCreator != null
        ? widget.taskCreator!(task)
        : createTask(task, operationId: matches ? operation : null));
    if (Util.isMacos()) {
      _createdIds.add(id);
      if (operation != null && matches) {
        Get.find<AppController>()
            .completeBrowserConfirmation(operation, taskIds: [id]);
      }
    }
    return id;
  }

  Future<List<String>> _createBatch(CreateTaskBatch batch) async {
    _checkCaptureCompletion();
    final operation =
        _panelRequest?.req?.url.trim() == _urlController.text.trim()
            ? _panelRequest?.browserOperationId
            : null;
    if (operation != null && _panelRequest?.browserCapture == true) {
      await Get.find<AppController>().authorizeBrowserConfirmation(operation);
    }
    final ids = await createTaskBatch(batch, operationId: operation);
    if (Util.isMacos()) {
      _createdIds.addAll(ids);
      if (operation != null) {
        Get.find<AppController>()
            .completeBrowserConfirmation(operation, taskIds: ids);
      }
    }
    return ids;
  }

  CreateController get controller => Get.find<CreateController>();
  NetdiskApi? get netdiskApi => widget.netdiskApi;
  NetdiskBrowserTool? get netdiskBrowserTool => widget.netdiskBrowserTool;
  final _inputFocus = FocusNode();
  int _inputFocusGeneration = 0;
  final _panelError = RxnString();
  final _panelShowCompleted = false.obs;
  final _panelDragActive = false.obs;
  final _queuedInputs = <CreateTask>[];
  CreateTask? _panelRequest;
  String? _confirmingCapture;
  Route<dynamic>? _captureResolveRoute;
  bool _captureCompletedDuringConfirm = false;
  Request? _originalRequest;
  Uri? _credentialOrigin;
  bool _clipboardChecked = false;
  Future<bool>? _onboarding;
  String? _lastDefaultDownloadPath;
  Worker? _pendingWorker, _captureWorker, _captureEndWorker;
  @override
  void initState() {
    super.initState();
    _urlController.addListener(_manualInputChanged);
    activeApiSnapshotChanges.addListener(_clearMagnetPreview);
    _btTrackerController.addListener(_clearMagnetPreview);
    _renameController.addListener(_invalidatePathPreview);
    _connectionsController.addListener(_invalidatePathPreview);
    if (Util.isMacos()) {
      _browserBatchPreview = _openBrowserBatchPreview;
      Get.find<AppController>().batchPreviewInbox.open = _browserBatchPreview;
      MacPanel.focusRequests.addListener(_focusInput);
      MacPanel.draggingLink.addListener(_dragLink);
      MacPanel.droppedLink.addListener(_dropLink);
      MacPanel.incoming.addListener(_receiveInput);
      MacPanel.finderEvents.addListener(_takeFinderSelection);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _takeFinderSelection();
      });
      MacPanel.taskResult.addListener(_receiveTaskResult);
      Get.find<AppController>()
          .browserIntegration
          .media
          .addListener(_receiveMedia);
      Get.find<AppController>().browserIntegration.addListener(_receiveMedia);
      _captureWorker =
          ever(Get.find<AppController>().browserCaptureRequests, (_) {
        if (!mounted ||
            controller.isConfirming.value ||
            _panelRequest?.browserOperationId != null ||
            _netdiskOpen.value) return;
        _clearBrowserDraft();
        setState(() {});
      });
      _captureEndWorker =
          ever(Get.find<AppController>().completedBrowserOperation, (id) {
        if (id != null)
          _finishBrowserCapture(
              id, Get.find<AppController>().browserCaptureCompletionMessage);
      });
      _panelRequest = MacPanel.incoming.value;
      _pendingWorker = ever(Get.find<AppController>().pendingUpdateTask, (_) {
        if (mounted) setState(() => _initialNetdiskHandled = false);
      });
    }
  }

  void _receiveMedia() {
    if (mounted) setState(() {});
  }

  void _receiveTaskResult() {
    final result = MacPanel.taskResult.value;
    if (!mounted) return;
    setState(() {
      if (result != null) {
        final tasks = Get.isRegistered<MacTaskListController>()
            ? Get.find<MacTaskListController>().tasks
            : const <Task>[];
        _panelShowCompleted.value = result.taskIds.isNotEmpty &&
            result.taskIds.every((id) =>
                tasks.any((task) => task.id == id && task.status == Status.done));
        _panelError.value = result.error;
        controller.showAdvanced.value = false;
      }
    });
  }

  void _dragLink() {
    _panelDragActive.value = MacPanel.draggingLink.value && !controller.isConfirming.value && !_netdiskOpen.value;
  }
  void _dropLink() {
    final link = MacPanel.droppedLink.value;
    if (link == null) return;
    MacPanel.droppedLink.value = null;
    if (!mounted || ModalRoute.of(context)?.isCurrent == false || controller.isConfirming.value ||
        _manualBatch != null || _netdiskOpen.value || _panelRequest != null) {
      return;
    }
    MacPanel.cancelAutoHide();
    _clearCapturedHeadersFor(link);
    _originalRequest = null;
    _netdiskRequest.value = null;
    controller.clearFileDataUri();
    _urlController.text = link;
    _inputFocus.requestFocus();
  }

  void _focusInput() {
    final generation = ++_inputFocusGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          generation == _inputFocusGeneration &&
          MacPanel.visible.value &&
          MacPanel.presentation.value == 'panel' &&
          !_batchPreviewOpen &&
          !_webMediaOpen &&
          !_netdiskOpen.value &&
          _onboarding == null) {
        _inputFocus.requestFocus();
      }
    });
  }

  void _takeFinderSelection() {
    unawaited(MacPanel.takeTorrentFiles());
  }

  void _receiveInput() {
    final task = MacPanel.incoming.value;
    if (task == null) return;
    if (controller.isConfirming.value ||
        _netdiskOpen.value ||
        _onboarding != null ||
        _panelRequest?.browserOperationId != null) {
      _queuedInputs.add(task);
      return;
    }
    if (task is FinderSelection && _panelRequest is FinderSelection) {
      final previous = _panelRequest!.req!.url;
      if (!controller.pendingCreateHandled || _urlController.text == previous) {
        // Consecutive open events may arrive before Flutter's next frame.
        task.req!.url = '$previous\n${task.req!.url}';
      } else if (_urlController.text.isNotEmpty) {
        _queuedInputs.add(task);
        return;
      }
    }
    _resetTaskParameters();
    setState(() {
      _panelRequest = task;
      controller.pendingCreateHandled = false;
      _initialNetdiskHandled = false;
      _panelError.value = null;
      MacPanel.notice.value = null;
    });
  }

  @override
  void dispose() {
    _invalidatePathPreview();
    _renameController.removeListener(_invalidatePathPreview);
    _connectionsController.removeListener(_invalidatePathPreview);
    ++_pathDraftEpoch;
    ++_manualEpoch;
    _urlController.removeListener(_manualInputChanged);
    activeApiSnapshotChanges.removeListener(_clearMagnetPreview);
    _btTrackerController.removeListener(_clearMagnetPreview);
    if (Util.isMacos()) MacPanel.cancelAutoHide();
    _pendingWorker?.dispose();
    _captureWorker?.dispose();
    _captureEndWorker?.dispose();
    MacPanel.focusRequests.removeListener(_focusInput);
    MacPanel.draggingLink.removeListener(_dragLink);
    MacPanel.droppedLink.removeListener(_dropLink);
    MacPanel.incoming.removeListener(_receiveInput);
    MacPanel.finderEvents.removeListener(_takeFinderSelection);
    MacPanel.taskResult.removeListener(_receiveTaskResult);
    if (Get.isRegistered<AppController>()) {
      final inbox = Get.find<AppController>().batchPreviewInbox;
      if (identical(inbox.open, _browserBatchPreview)) inbox.open = null;
      Get.find<AppController>()
          .browserIntegration
          .media
          .removeListener(_receiveMedia);
      Get.find<AppController>()
          .browserIntegration
          .removeListener(_receiveMedia);
    }
    _inputFocus.dispose();
    for (final field in [
      _urlController,
      _renameController,
      _connectionsController,
      _expectedSha256Controller,
      _pathController,
      _proxyIpController,
      _proxyPortController,
      _proxyUsrController,
      _proxyPwdController,
      _btTrackerController,
      _archivePasswordController,
      ..._httpHeaderControllers.expand((e) => [e.name, e.value])
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  final _netdiskRequest = Rxn<Request>();
  final _netdiskOpen = false.obs;
  bool _initialNetdiskHandled = false;
  final _confirmFormKey = GlobalKey<FormState>();

  final _urlController = TextEditingController();
  final _renameController = TextEditingController();
  final _connectionsController = TextEditingController();
  final _expectedSha256Controller = TextEditingController();
  String? _expectedSha256Url;
  final _pathController = TextEditingController();
  final _confirmController = RoundedLoadingButtonController();
  final _proxyIpController = TextEditingController();
  final _proxyPortController = TextEditingController();
  final _proxyUsrController = TextEditingController();
  final _proxyPwdController = TextEditingController();
  final _httpHeaderControllers = [
    (
      name: TextEditingController(text: "User-Agent"),
      value: TextEditingController()
    ),
    (
      name: TextEditingController(text: "Cookie"),
      value: TextEditingController()
    ),
    (
      name: TextEditingController(text: "Referer"),
      value: TextEditingController()
    ),
  ];
  final _btTrackerController = TextEditingController();
  final _archivePasswordController = TextEditingController();

  final _availableSchemes = ["http:", "https:", "magnet:", "ed2k:"];

  final _skipVerifyCertController = false.obs;
  final _autoTorrentController = Rxn<bool>();
  final _deleteTorrentAfterDownloadController = Rxn<bool>();
  final _autoExtractController = Rxn<bool>();
  final _deleteAfterExtractController = Rxn<bool>();

  Widget _macLabeledField(String label, Widget field) {
    if (!Util.isMacos()) return field;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
      const SizedBox(height: 5),
      field is TextField ? SizedBox(height: 36, child: field) : field,
    ]);
  }

  double _macUrlHeight(BuildContext context, String text, double width) {
    final painter = TextPainter(
      text: TextSpan(
          text: text.isEmpty ? ' ' : text,
          style: Theme.of(context).textTheme.bodyMedium),
      textDirection: Directionality.of(context),
      maxLines: 5,
    )..layout(maxWidth: width > 149 ? width - 148 : 1);
    final lines = painter.computeLineMetrics().length.clamp(1, 5);
    painter.dispose();
    return 36.0 + 20.0 * (lines - 1);
  }

  Future<void> _cancelCreate() async {
    _clearMagnetPreview();
    if (_manualBusy) {
      _stopManualWait();
      return;
    }
    if (Util.isMacos()) {
      if (controller.isConfirming.value) return;
      if (controller.showAdvanced.value) {
        controller.showAdvanced.value = false;
      } else {
        final operation = _panelRequest?.browserOperationId;
        if (operation != null) {
          if (_panelRequest?.browserHandoff != null) {
            final ctx = _panelRequest!.browserHandoff!;
            try {
              await Get.find<AppController>().browserHandoff.command({
                'action': 'handoffAbort',
                'operationId': operation,
                'clientId': ctx.clientId,
                'browser': ctx.browser,
                'reason': 'user_cancelled'
              });
              if (_panelRequest == null) await MacPanel.hide();
            } catch (_) {
              MacPanel.notice.value = '交接结果未知，请检查原下载和已有任务';
            }
            // The synchronous terminal callback may already have opened the next queued input.
            return;
          } else {
            Get.find<AppController>()
                .completeBrowserConfirmation(operation, cancelled: true);
          }
          if (identical(MacPanel.incoming.value, _panelRequest))
            MacPanel.incoming.value = null;
          _panelRequest = null;
          _urlController.clear();
          _resetTaskParameters();
          if (_queuedInputs.isNotEmpty) {
            _drainQueuedInputs();
            return;
          }
        }
        await MacPanel.hide();
      }
      return;
    }
    if (controller.isConfirming.value) return;
    if (Util.isMacos() && Get.rootDelegate.history.length > 1) {
      await Get.rootDelegate.popRoute(popMode: PopMode.History);
    } else {
      await _completeCreate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final appController = Get.find<AppController>();
    final mediaSession = appController.browserIntegration.media.active;
    if (Util.isMacos() && mediaSession != null) {
      final preferences = appController.browserIntegration.clients
          .where((c) => c.id == mediaSession.clientId)
          .firstOrNull
          ?.preferences;
      return BrowserMediaView(
        key: ValueKey(mediaSession.id),
        media: appController.browserIntegration.media,
        session: mediaSession,
        showSmallImages: preferences?.showAll ?? false,
        defaultDirectory: appController.downloaderConfig.value.downloadDir,
        disableSite: () =>
            appController.browserIntegration.update(mediaSession.clientId, {
          'sniffing': {
            'disabledSites': {mediaSession.site: true}
          },
        }),
      );
    }

    if (_connectionsController.text.isEmpty) {
      _connectionsController.text = appController
          .downloaderConfig.value.protocolConfig.http.connections
          .toString();
    }
    if (Util.isMacos()) {
      _syncDefaultDownloadPath();
    } else if (_pathIntent.origin == PathOrigin.defaultPath &&
        _pathController.text.isEmpty) {
      // Render placeholders when initializing the path
      final downloadDir = appController.downloaderConfig.value.downloadDir;
      _setDraftPath(
          renderPathPlaceholders(downloadDir), PathOrigin.defaultPath);
    }

    // Handle pending create task from deep link
    final args = Get.rootDelegate.arguments();
    final CreateTask? routerParams = Util.isMacos()
        ? _panelRequest ?? (args is CreateTask ? args : null)
        : (args is CreateTask ? args : null);
    if (((routerParams?.req?.url.isNotEmpty ?? false) ||
            routerParams?.req?.protocol == 'netdisk') &&
        !controller.pendingCreateHandled) {
      controller.pendingCreateHandled = true;
      // get url from route arguments
      _originalRequest = routerParams!.req;
      _credentialOrigin = Uri.tryParse(routerParams.req!.url);
      _skipVerifyCertController.value = routerParams.req!.skipVerifyCert;
      controller.proxyConfig.value = routerParams.req!.proxy;
      final requestProxy = routerParams.req!.proxy;
      if (requestProxy?.mode == RequestProxyMode.custom) {
        final address =
            Uri.tryParse('${requestProxy!.scheme}://${requestProxy.host}');
        _proxyIpController.text = address?.host ?? '';
        _proxyPortController.text =
            address?.hasPort == true ? address!.port.toString() : '';
        _proxyUsrController.text = requestProxy.usr;
        _proxyPwdController.text = requestProxy.pwd;
      }
      final url = routerParams.req!.url;
      _urlController.text = url;
      _urlController.selection = TextSelection.fromPosition(
          TextPosition(offset: _urlController.text.length));
      final protocol = parseProtocol(url);
      if (routerParams.req!.protocol == 'netdisk') {
        _netdiskRequest.value = routerParams.req;
        if (routerParams.opts?.path.isNotEmpty ?? false) {
          _setIncomingPath(routerParams.opts!.path);
        }
      } else if (protocol != null) {
        final extraHandlers = {
          Protocol.http: () {
            final reqExtra = ReqExtraHttp.fromJson(
                jsonDecode(jsonEncode(routerParams.req!.extra)));
            _httpHeaderControllers.clear();
            reqExtra.header.forEach((key, value) {
              _httpHeaderControllers.add(
                (
                  name: TextEditingController(text: key),
                  value: TextEditingController(text: value),
                ),
              );
            });
            _skipVerifyCertController.value = routerParams.req!.skipVerifyCert;
          },
          Protocol.bt: () {
            final reqExtra = ReqExtraBt.fromJson(
                jsonDecode(jsonEncode(routerParams.req!.extra)));
            _btTrackerController.text = reqExtra.trackers.join("\n");
          },
          Protocol.ed2k: null,
        };
        if (routerParams.req?.extra != null) {
          extraHandlers[protocol]?.call();
        }

        // handle options
        if (routerParams.opts != null) {
          _renameController.text = routerParams.opts!.name;
          _setIncomingPath(routerParams.opts!.path);

          final optionsHandlers = {
            Protocol.http: () {
              final opt = routerParams.opts!;
              _renameController.text = opt.name;
              _setIncomingPath(opt.path);
              if (opt.extra != null) {
                final optsExtraHttp =
                    OptsExtraHttp.fromJson(jsonDecode(jsonEncode(opt.extra)));
                _connectionsController.text =
                    optsExtraHttp.connections.toString();
              }
            },
            Protocol.bt: null,
            Protocol.ed2k: null,
          };
          if (routerParams.opts?.extra != null) {
            optionsHandlers[protocol]?.call();
          }
        }
      }
    } else if (!Util.isIsolatedPreview &&
        _urlController.text.isEmpty &&
        !_clipboardChecked) {
      _clipboardChecked = true;
      // read clipboard
      Clipboard.getData('text/plain').then((value) {
        if (!mounted || _urlController.text.isNotEmpty) return;
        final clipboardText = value?.text ?? '';
        if (clipboardText.isNotEmpty) {
          if (parseNetdiskInputs(clipboardText).isNotEmpty ||
              _availableSchemes
                  .where((e) =>
                      clipboardText.startsWith(e) ||
                      clipboardText.startsWith(e.toUpperCase()))
                  .isNotEmpty) {
            _urlController.text = clipboardText;
            _urlController.selection = TextSelection.fromPosition(
                TextPosition(offset: _urlController.text.length));
            return;
          }

          recognizeMagnetUri(clipboardText);
        }
      });
    }

    if ((!Util.isMacos() || MacPanel.presentation.value == 'panel') &&
        !_initialNetdiskHandled &&
        (appController.pendingUpdateTask.value != null ||
            _netdiskRequest.value != null)) {
      _initialNetdiskHandled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!context.mounted) return;
        try {
          if (!await _ensureMacOnboarding() || !mounted) return;
          if (await _showPendingNetdiskTask()) return;
          final request = _netdiskRequest.value;
          if (request != null &&
              await _showNetdisk(NetdiskInput.fromRequest(request),
                  options: routerParams?.opts)) {
            _netdiskRequest.value = null;
            _completeCreate();
          }
        } catch (e) {
          _panelError.value = e.toString();
        } finally {
          _drainQueuedInputs();
        }
      });
    }

    final torrentButton = IconButton(
      constraints: Util.isMacos()
          ? const BoxConstraints.tightFor(width: 32, height: 32)
          : null,
      padding: Util.isMacos() ? EdgeInsets.zero : null,
      icon: Icon(Util.isMacos() ? CupertinoIcons.folder : Icons.folder_open),
      onPressed: () async {
        if (Util.isMacos()) {
          final paths =
              await MacPanel.chooseFiles(extensions: const ['torrent'], multiple: true);
          if (paths != null && paths.isNotEmpty) {
            _urlController.text = torrentInput(paths);
          }
          return;
        }
        var pr = await FilePicker.platform
            .pickFiles(type: FileType.custom, allowedExtensions: ["torrent"]);
        if (pr != null) {
          if (!Util.isWeb()) {
            _urlController.text = pr.files[0].path ?? "";
            return;
          }
          _urlController.text = pr.files[0].name;
          controller.setFileDataUri(pr.files[0].bytes!);
        }
      },
    );
    final historyButton = IconButton(
      constraints: Util.isMacos()
          ? const BoxConstraints.tightFor(width: 32, height: 32)
          : null,
      padding: Util.isMacos() ? EdgeInsets.zero : null,
      icon: Icon(Util.isMacos() ? CupertinoIcons.clock : Icons.history_rounded),
      onPressed: () async {
        List<String> resultOfHistories =
            Database.instance.getCreateHistory() ?? [];
        // show dialog box to list history
        if (context.mounted) {
          showGeneralDialog(
            barrierColor: Colors.black.withOpacity(0.5),
            transitionBuilder: (context, a1, a2, widget) {
              return Transform.scale(
                scale: a1.value,
                child: Opacity(
                  opacity: a1.value,
                  child: HistoryView(
                    isHistoryListEmpty: resultOfHistories.isEmpty,
                    historyList: ListView.builder(
                      itemCount: resultOfHistories.length,
                      itemBuilder: (context, index) {
                        return GestureDetector(
                          onTap: () {
                            _urlController.text = resultOfHistories[index];
                            Navigator.pop(context);
                          },
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8.0,
                                vertical: 8.0,
                              ),
                              margin: const EdgeInsets.symmetric(
                                horizontal: 10.0,
                                vertical: 8.0,
                              ),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius: BorderRadius.circular(10.0),
                              ),
                              child: Text(
                                resultOfHistories[index],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              );
            },
            transitionDuration: const Duration(milliseconds: 250),
            barrierDismissible: true,
            barrierLabel: '',
            context: context,
            pageBuilder: (context, animation1, animation2) {
              return const Text('PAGE BUILDER');
            },
          );
        }
      },
    );
    final clearUrlButton = IconButton(
      constraints: Util.isMacos()
          ? const BoxConstraints.tightFor(width: 32, height: 32)
          : null,
      padding: Util.isMacos() ? EdgeInsets.zero : null,
      onPressed: () {
        _urlController.clear();
        controller.clearFileDataUri();
      },
      icon:
          Icon(Util.isMacos() ? CupertinoIcons.xmark_circle_fill : Icons.clear),
    );

    final palette = LiquidPalette.of(context);
    final content = Scaffold(
      backgroundColor: Util.isMacos() ? null : Colors.transparent,
      appBar: AppBar(
        leading: IconButton(
            icon: Icon(Util.isMacos()
                ? CupertinoIcons.xmark
                : CupertinoIcons.chevron_left),
            tooltip: 'cancel'.tr,
            onPressed: _cancelCreate),
        // actions: [],
        title: Text('create'.tr),
        bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
                height: 1,
                thickness: .5,
                color: Util.isMacos()
                    ? MacColors.of(context).border
                    : palette.hairline)),
      ),
      bottomNavigationBar: Util.isMacos()
          ? DecoratedBox(
              decoration: BoxDecoration(
                  border: Border(
                      top: BorderSide(color: MacColors.of(context).border))),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                child: Obx(() => Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                              width: double.infinity,
                              height: 32,
                              child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () =>
                                      controller.directDownload.toggle(),
                                  child: Row(children: [
                                    SizedBox(
                                        key: const ValueKey(
                                            'mac-create-direct-checkbox'),
                                        width: 18,
                                        height: 18,
                                        child: CupertinoCheckbox(
                                            value:
                                                controller.directDownload.value,
                                            activeColor:
                                                MacColors.of(context).accent,
                                            onChanged: (value) => controller
                                                .directDownload
                                                .value = value ?? false)),
                                    const SizedBox(width: 8),
                                    Text('directDownload'.tr),
                                  ]))),
                          TextButton(
                              onPressed: () => controller.showAdvanced.toggle(),
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                        controller.showAdvanced.value
                                            ? CupertinoIcons.chevron_up
                                            : CupertinoIcons.chevron_down,
                                        size: 12),
                                    const SizedBox(width: 6),
                                    Text('advancedOptions'.tr),
                                  ])),
                          MacButton(
                              onPressed: controller.isConfirming.value
                                  ? null
                                  : _cancelCreate,
                              child: Text('cancel'.tr)),
                          MacButton(
                              primary: true,
                              onPressed: controller.isConfirming.value
                                  ? null
                                  : _doConfirm,
                              child: controller.isConfirming.value
                                  ? SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: MacColors.of(context)
                                              .primaryText))
                                  : Text('confirm'.tr)),
                        ])),
              ))
          : null,
      body: DropTarget(
        onDragDone: (details) async {
          if (!Util.isWeb()) {
            if (details.files.isEmpty) return;
            _urlController.text = Util.isMacos()
                ? torrentInput(details.files.map((file) => file.path))
                : details.files.first.path;
            return;
          }
          _urlController.text = details.files[0].name;
          final bytes = await details.files[0].readAsBytes();
          controller.setFileDataUri(bytes);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            FocusScope.of(context).requestFocus(FocusNode());
          },
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: Util.isMacos() ? double.infinity : 620),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      vertical: 16.0, horizontal: 24.0),
                  child: Form(
                    key: _confirmFormKey,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    child: Column(
                      children: [
                        if (MacPanel.presentation.value != 'panel')
                          Obx(_manualBatchStatus),
                        _macLabeledField(
                            'downloadLink'.tr,
                            Row(children: [
                              Expanded(
                                child: ValueListenableBuilder<TextEditingValue>(
                                  valueListenable: _urlController,
                                  builder: (context, value, _) => LayoutBuilder(
                                    builder: (context, constraints) =>
                                        ConstrainedBox(
                                      constraints: BoxConstraints(
                                          minHeight: Util.isMacos()
                                              ? _macUrlHeight(
                                                  context,
                                                  value.text,
                                                  constraints.maxWidth)
                                              : 0,
                                          maxHeight: Util.isMacos()
                                              ? 120
                                              : double.infinity),
                                      child: TextFormField(
                                        autofocus: !Util.isMobile(),
                                        controller: _urlController,
                                        minLines: 1,
                                        maxLines: Util.isMacos() ? null : 5,
                                        decoration: InputDecoration(
                                          isDense: true,
                                          hintText: _hitText(),
                                          hintStyle:
                                              const TextStyle(fontSize: 12),
                                          labelText: Util.isMacos()
                                              ? null
                                              : 'downloadLink'.tr,
                                          contentPadding: Util.isMacos()
                                              ? const EdgeInsets.symmetric(
                                                  horizontal: 10, vertical: 8)
                                              : const EdgeInsets.symmetric(
                                                  horizontal: 12, vertical: 10),
                                          prefixIconConstraints:
                                              const BoxConstraints.tightFor(
                                                  width: 34, height: 34),
                                          suffixIconConstraints: Util.isMacos()
                                              ? const BoxConstraints.tightFor(
                                                  height: 32)
                                              : null,
                                          prefixIcon: const Icon(
                                              CupertinoIcons.link,
                                              size: 16),
                                          suffixIcon: Util.isMacos()
                                              ? Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                      clearUrlButton,
                                                      torrentButton,
                                                      historyButton
                                                    ])
                                              : clearUrlButton,
                                        ),
                                        validator: (v) {
                                          return v!.trim().isNotEmpty
                                              ? null
                                              : 'downloadLinkValid'.tr;
                                        },
                                        onChanged: (v) async {
                                          _clearCapturedHeadersFor(v);
                                          _netdiskRequest.value = null;
                                          controller.clearFileDataUri();
                                          if (controller.oldUrl.value.isEmpty) {
                                            recognizeMagnetUri(v);
                                          }
                                          controller.oldUrl.value = v;
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (!Util.isMacos()) torrentButton,
                              if (!Util.isMacos()) historyButton,
                            ])),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: _webMediaPreviewAction(),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(children: [
                            _macLabeledField(
                                'rename'.tr,
                                TextField(
                                  controller: _renameController,
                                  textAlignVertical: TextAlignVertical.center,
                                  decoration: InputDecoration(
                                      isDense: true,
                                      labelText:
                                          Util.isMacos() ? null : 'rename'.tr,
                                      constraints: Util.isMacos()
                                          ? const BoxConstraints.tightFor(
                                              height: 36)
                                          : null,
                                      contentPadding: Util.isMacos()
                                          ? const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 8)
                                          : null),
                                )),
                            const SizedBox(height: 12),
                            _macLabeledField(
                                'connections'.tr,
                                TextField(
                                  controller: _connectionsController,
                                  textAlignVertical: TextAlignVertical.center,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: Util.isMacos()
                                        ? null
                                        : 'connections'.tr,
                                    constraints: Util.isMacos()
                                        ? const BoxConstraints.tightFor(
                                            height: 36)
                                        : null,
                                    contentPadding: Util.isMacos()
                                        ? const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 8)
                                        : null,
                                  ),
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    NumericalRangeFormatter(min: 1, max: 256),
                                  ],
                                )),
                            const SizedBox(height: 12),
                            if (Util.isMacos()) ...[
                              HttpChecksumInput(
                                controller: _expectedSha256Controller,
                                onChanged: (_) => _checksumChanged(),
                                helperText: _pathPolicyOptIn &&
                                        _panelRequest?.browserOperationId !=
                                            null
                                    ? 'httpPathCapturedHashHint'.tr
                                    : null,
                              ),
                              _pathPolicyControls(),
                              const SizedBox(height: 12),
                            ],
                            _macLabeledField(
                                'downloadDir'.tr,
                                DirectorySelector(
                                  controller: _pathController,
                                  onDirectoryPicked: _directoryPicked(),
                                  inlineActions: Util.isMacos(),
                                )),
                            // Category selector
                            _buildCategorySelector(appController),
                            Obx(
                              () => AppleAnimatedCollapse(
                                expanded: controller.showAdvanced.value,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              CupertinoIcons.globe,
                                              size: 16,
                                              color: palette.secondary,
                                            ),
                                            const SizedBox(width: 10),
                                            SizedBox(
                                                width: 160,
                                              child: DropdownButton<
                                                  RequestProxyMode>(
                                                hint: Text('proxy'.tr),
                                                isExpanded: true,
                                                value: controller
                                                    .proxyConfig.value?.mode,
                                                onChanged: (value) async {
                                                  if (value != null) {
                                                    controller.proxyConfig
                                                        .value = RequestProxy()
                                                      ..mode = value;
                                                  }
                                                },
                                                items: [
                                                  DropdownMenuItem<
                                                      RequestProxyMode>(
                                                    value:
                                                        RequestProxyMode.follow,
                                                    child: Text(
                                                        'followSettings'.tr),
                                                  ),
                                                  DropdownMenuItem<
                                                      RequestProxyMode>(
                                                    value:
                                                        RequestProxyMode.none,
                                                    child: Text('noProxy'.tr),
                                                  ),
                                                  DropdownMenuItem<
                                                      RequestProxyMode>(
                                                    value:
                                                        RequestProxyMode.custom,
                                                    child:
                                                        Text('customProxy'.tr),
                                                  ),
                                                ],
                                              )),
                                          ],
                                        ),
                                    if (controller.proxyConfig.value?.mode ==
                                            RequestProxyMode.custom) ...[
                                            SizedBox(
                                              width: 150,
                                              child: DropdownButtonFormField<
                                                  String>(
                                                value: controller
                                                    .proxyConfig.value?.scheme,
                                                onChanged: (value) async {
                                                  if (value != null) {}
                                                },
                                                items: const [
                                                  DropdownMenuItem<String>(
                                                    value: 'http',
                                                    child: Text('HTTP'),
                                                  ),
                                                  DropdownMenuItem<String>(
                                                    value: 'https',
                                                    child: Text('HTTPS'),
                                                  ),
                                                  DropdownMenuItem<String>(
                                                    value: 'socks5',
                                                    child: Text('SOCKS5'),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Row(children: [
                                              Flexible(
                                                child: TextFormField(
                                                  controller:
                                                      _proxyIpController,
                                                  decoration: InputDecoration(
                                                    labelText: 'server'.tr,
                                                    contentPadding:
                                                        const EdgeInsets.all(
                                                            0.0),
                                                  ),
                                                ),
                                              ),
                                              const Padding(
                                                  padding: EdgeInsets.only(
                                                      left: 10)),
                                              Flexible(
                                                child: TextFormField(
                                                  controller:
                                                      _proxyPortController,
                                                  decoration: InputDecoration(
                                                    labelText: 'port'.tr,
                                                    contentPadding:
                                                        const EdgeInsets.all(
                                                            0.0),
                                                  ),
                                                  keyboardType:
                                                      TextInputType.number,
                                                  inputFormatters: [
                                                    FilteringTextInputFormatter
                                                        .digitsOnly,
                                                    NumericalRangeFormatter(
                                                        min: 0, max: 65535),
                                                  ],
                                                ),
                                              ),
                                            ]),
                                            Row(children: [
                                              Flexible(
                                                child: TextFormField(
                                                  controller:
                                                      _proxyUsrController,
                                                  decoration: InputDecoration(
                                                    labelText: 'username'.tr,
                                                    contentPadding:
                                                        const EdgeInsets.all(
                                                            0.0),
                                                  ),
                                                ),
                                              ),
                                              const Padding(
                                                  padding: EdgeInsets.only(
                                                      left: 10)),
                                              Flexible(
                                                child: TextFormField(
                                                  controller:
                                                      _proxyPwdController,
                                                  decoration: InputDecoration(
                                                    labelText: 'password'.tr,
                                                    contentPadding:
                                                        const EdgeInsets.all(
                                                            0.0),
                                                  ),
                                                ),
                                              ),
                                            ])
                                    ],
                                  ],
                                ),
                                const Divider(),
                                TabBar(
                                  controller: controller.advancedTabController,
                                  tabs: const [
                                    Tab(
                                      text: 'HTTP',
                                    ),
                                    Tab(
                                      text: 'BitTorrent',
                                    ),
                                  ],
                                ),
                                DefaultTabController(
                                  length: 2,
                                  child: ContentSizeTabBarView(
                                    controller:
                                        controller.advancedTabController,
                                    children: [
                                      Column(
                                        children: [
                                          ..._httpHeaderControllers.map((e) {
                                            return Row(
                                              children: [
                                                Flexible(
                                                  child: TextFormField(
                                                    controller: e.name,
                                                    decoration: InputDecoration(
                                                      hintText:
                                                          'httpHeaderName'.tr,
                                                    ),
                                                  ),
                                                ),
                                                const Padding(
                                                    padding: EdgeInsets.only(
                                                        left: 10)),
                                                Flexible(
                                                  child: TextFormField(
                                                    controller: e.value,
                                                    decoration: InputDecoration(
                                                      hintText:
                                                          'httpHeaderValue'.tr,
                                                    ),
                                                  ),
                                                ),
                                                const Padding(
                                                    padding: EdgeInsets.only(
                                                        left: 10)),
                                                IconButton(
                                                  icon: const Icon(Icons.add),
                                                  onPressed: () {
                                                    _httpHeaderControllers.add(
                                                      (
                                                        name:
                                                            TextEditingController(),
                                                        value:
                                                            TextEditingController(),
                                                      ),
                                                    );
                                                    controller.showAdvanced
                                                        .update((val) => val);
                                                  },
                                                ),
                                                IconButton(
                                                  icon:
                                                      const Icon(Icons.remove),
                                                  onPressed: () {
                                                    if (_httpHeaderControllers
                                                            .length <=
                                                        1) {
                                                      return;
                                                    }
                                                    _httpHeaderControllers
                                                        .remove(e);
                                                    controller.showAdvanced
                                                        .update((val) => val);
                                                  },
                                                ),
                                              ],
                                            );
                                          }),
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 10),
                                            child: CompactCheckbox(
                                              label: 'skipVerifyCert'.tr,
                                              value: _skipVerifyCertController
                                                  .value,
                                              onChanged: (bool? value) {
                                                _skipVerifyCertController
                                                    .value = value ?? false;
                                              },
                                              textStyle: const TextStyle(
                                                color: Colors.grey,
                                              ),
                                            ),
                                          ),
                                          // AutoTorrent options
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 10),
                                            child: CompactCheckbox(
                                              label: 'autoTorrentEnable'.tr,
                                              value: _autoTorrentController
                                                      .value ??
                                                  false,
                                              onChanged: (bool? value) {
                                                _autoTorrentController.value =
                                                    value ?? false;
                                              },
                                              textStyle: const TextStyle(
                                                color: Colors.grey,
                                              ),
                                            ),
                                          ),
                                          Obx(
                                            () => Visibility(
                                              visible: _autoTorrentController
                                                      .value ??
                                                  false,
                                              child: Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 10, left: 20),
                                                child: CompactCheckbox(
                                                  label:
                                                      'autoTorrentDeleteAfterDownload'
                                                          .tr,
                                                  value:
                                                      _deleteTorrentAfterDownloadController
                                                              .value ??
                                                          false,
                                                  onChanged: (bool? value) {
                                                    _deleteTorrentAfterDownloadController
                                                        .value = value ?? false;
                                                  },
                                                  textStyle: const TextStyle(
                                                    color: Colors.grey,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          // AutoExtract options
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 10),
                                            child: CompactCheckbox(
                                              label: 'autoExtract'.tr,
                                              value: _autoExtractController
                                                      .value ??
                                                  false,
                                              onChanged: (bool? value) {
                                                _autoExtractController.value =
                                                    value ?? false;
                                              },
                                              textStyle: const TextStyle(
                                                color: Colors.grey,
                                              ),
                                            ),
                                          ),
                                          Obx(
                                            () => Visibility(
                                              visible: _autoExtractController
                                                      .value ??
                                                  false,
                                              child: Column(
                                                children: [
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            top: 10, left: 20),
                                                    child: TextFormField(
                                                      controller:
                                                          _archivePasswordController,
                                                      obscureText: true,
                                                      decoration:
                                                          InputDecoration(
                                                        labelText:
                                                            'archivePassword'
                                                                .tr,
                                                        hintText:
                                                            'archivePasswordHint'
                                                                .tr,
                                                      ),
                                                    ),
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            top: 10, left: 20),
                                                    child: CompactCheckbox(
                                                      label:
                                                          'deleteAfterExtract'
                                                              .tr,
                                                      value:
                                                          _deleteAfterExtractController
                                                                  .value ??
                                                              false,
                                                      onChanged: (bool? value) {
                                                        _deleteAfterExtractController
                                                                .value =
                                                            value ?? false;
                                                      },
                                                      textStyle:
                                                          const TextStyle(
                                                        color: Colors.grey,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      Column(
                                        children: [
                                          TextFormField(
                                              controller: _btTrackerController,
                                              maxLines: 5,
                                              decoration: InputDecoration(
                                                labelText: 'Trackers',
                                                hintText: 'addTrackerHit'.tr,
                                              )),
                                        ],
                                      ),
                                    ],
                                  ),
                                )
                              ],
                            ).paddingOnly(top: 16),
                          ),
                        ),
                      ]),
                    ),
                    if (!Util.isMacos())
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 15),
                          child: Column(
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CompactCheckbox(
                                      label: 'directDownload'.tr,
                                      value: controller.directDownload.value,
                                      onChanged: (bool? value) {
                                        controller.directDownload.value =
                                            value ?? false;
                                      }),
                                  TextButton(
                                    onPressed: () {
                                      controller.showAdvanced.value =
                                          !controller.showAdvanced.value;
                                    },
                                    child: Row(children: [
                                      Obx(() => Checkbox(
                                            value:
                                                controller.showAdvanced.value,
                                            onChanged: (bool? value) {
                                              controller.showAdvanced.value =
                                                  value ?? false;
                                            },
                                          )),
                                      Text('advancedOptions'.tr),
                                    ]),
                                  ),
                                ],
                              ),
                              SizedBox(
                                width: 150,
                                child: Util.isMacos()
                                    ? Obx(() => MacButton(
                                        primary: true,
                                        onPressed: controller.isConfirming.value
                                            ? null
                                            : _doConfirm,
                                        child: controller.isConfirming.value
                                            ? const CupertinoActivityIndicator(
                                                radius: 7)
                                            : Text('confirm'.tr)))
                                    : RoundedLoadingButton(
                                        color: palette.accent,
                                        height: 38,
                                        borderRadius: 999,
                                        elevation: 0,
                                        onPressed: _doConfirm,
                                        controller: _confirmController,
                                        child: Text('confirm'.tr),
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ),
            ),
          ),
        ),
      ),
    );
    if (!Util.isMacos()) return LiquidCanvasBackdrop(child: content);
    return _buildMacPanel(context, content);
  }

  Request _requestForUrl(String url) {
    _clearCapturedHeadersFor(url);
    final original = _originalRequest;
    if (original != null && original.url == url) {
      final request = Request.fromJson(original.toJson());
      request.proxy = parseProxy();
      request.skipVerifyCert = _skipVerifyCertController.value;
      if (original.protocol == null || original.protocol == 'http') {
        final edited = parseReqExtra(url);
        final preserved = jsonDecode(jsonEncode(original.extra));
        if (preserved is Map) {
          request.extra = {
            ...preserved,
            'header':
                edited is ReqExtraHttp ? edited.header : <String, String>{}
          };
        } else {
          request.extra = edited;
        }
      } else if (original.protocol == 'bt') {
        request.extra = parseReqExtra(url);
      }
      return request;
    }
    return Request(
        url: url,
        extra: parseReqExtra(url),
        proxy: parseProxy(),
        skipVerifyCert: _skipVerifyCertController.value);
  }

  Future<void> _completeCreate() async {
    if (!mounted) return;
    if (!Util.isMacos()) {
      await Get.rootDelegate.offNamed(Routes.TASK);
      return;
    }
    final ids = _createdIds.toList();
    _createdIds.clear();
    _urlController.clear();
    _originalRequest = null;
    _credentialOrigin = null;
    if (identical(MacPanel.incoming.value, _panelRequest))
      MacPanel.incoming.value = null;
    _panelRequest = null;
    _netdiskRequest.value = null;
    controller.clearFileDataUri();
    controller.showAdvanced.value = false;
    _resetTaskParameters();
    if (ids.isNotEmpty) {
      await MacPanel.showTaskResult(ids, null);
    } else {
      MacPanel.submitted();
    }
    if (Get.isRegistered<MacTaskListController>()) {
      Get.find<MacTaskListController>().getTasksState();
    }
  }

  void _finishBrowserCapture(String id, String message) {
    if (!mounted) return;
    if (_confirmingCapture == id) {
      _captureCompletedDuringConfirm = true;
      final route = _captureResolveRoute;
      _captureResolveRoute = null;
      if (route?.isActive == true) route!.navigator?.removeRoute(route);
    }
    _queuedInputs.removeWhere(
        (task) => task.browserCapture && task.browserOperationId == id);
    if (_panelRequest?.browserCapture != true ||
        _panelRequest?.browserOperationId != id) return;
    _clearBrowserDraft();
    _panelError.value = message;
    _drainQueuedInputs();
    setState(() {});
  }

  void _checkCaptureCompletion() {
    if (_captureCompletedDuringConfirm) {
      throw BrowserCaptureEnded(
          Get.find<AppController>().browserCaptureCompletionMessage);
    }
  }

  void _clearBrowserDraft() {
    // Close EditableText's connection before controller changes can send an
    // editing state to a native field that is being dismissed. Unfocus alone
    // defers its listeners to a microtask; apply them before clearing the draft.
    _inputFocusGeneration++;
    final focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.findAncestorStateOfType<CreateViewState>() == this) {
      focus!.unfocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
    }
    if (identical(MacPanel.incoming.value, _panelRequest)) {
      MacPanel.incoming.value = null;
    }
    _panelRequest = null;
    _urlController.clear();
    controller.clearFileDataUri();
    controller.pendingCreateHandled = false;
    controller.showAdvanced.value = false;
    _initialNetdiskHandled = false;
    _resetTaskParameters();
  }

  void _resetTaskParameters() {
    ++_pathDraftEpoch;
    _pathPolicyOptIn = false;
    _invalidatePathPreview();
    _netdiskRequest.value = null;
    _credentialOrigin = null;
    for (final row in _httpHeaderControllers) {
      row.name.dispose();
      row.value.dispose();
    }
    _httpHeaderControllers.clear();
    for (final name in ['User-Agent', 'Cookie', 'Referer']) {
      _httpHeaderControllers.add((
        name: TextEditingController(text: name),
        value: TextEditingController()
      ));
    }
    _originalRequest = null;
    _renameController.clear();
    _expectedSha256Controller.clear();
    _expectedSha256Url = null;
    _btTrackerController.clear();
    _archivePasswordController.clear();
    _proxyIpController.clear();
    _proxyPortController.clear();
    _proxyUsrController.clear();
    _proxyPwdController.clear();
    controller.proxyConfig.value = null;
    _skipVerifyCertController.value = false;
    _autoTorrentController.value = null;
    _deleteTorrentAfterDownloadController.value = null;
    _autoExtractController.value = null;
    _deleteAfterExtractController.value = null;
    final config = Get.find<AppController>().downloaderConfig.value;
    _connectionsController.text =
        config.protocolConfig.http.connections.toString();
    _lastDefaultDownloadPath = renderPathPlaceholders(config.downloadDir);
    _setDraftPath(_lastDefaultDownloadPath!, PathOrigin.defaultPath);
    controller.directDownload.value = config.extra.defaultDirectDownload;
  }

  void _drainQueuedInputs() {
    if (!mounted ||
        controller.isConfirming.value ||
        _openingPastedShare ||
        _netdiskOpen.value ||
        _onboarding != null ||
        _panelRequest?.browserOperationId != null ||
        _queuedInputs.isEmpty) return;
    final next = _queuedInputs.removeAt(0);
    MacPanel.cancelAutoHide();
    _resetTaskParameters();
    setState(() {
      _panelRequest = next;
      controller.pendingCreateHandled = false;
      _initialNetdiskHandled = false;
      _panelError.value = null;
      MacPanel.notice.value = null;
    });
    _focusInput();
  }

  void _clearCapturedHeadersFor(String value) {
    final origin = _credentialOrigin;
    if (origin == null) return;
    final next = Uri.tryParse(value.trim());
    if (next?.scheme == origin.scheme &&
        next?.host == origin.host &&
        next?.port == origin.port) return;
    for (final field in _httpHeaderControllers) {
      field.value.clear();
    }
    _credentialOrigin = null;
    _originalRequest = null;
  }

  Widget _buildMacPanel(BuildContext context, Widget fullForm) {
    final c = MacColors.of(context);
    return ValueListenableBuilder<MacAppearanceState>(
        valueListenable: MacAppearance.state,
        builder: (_, appearance, __) => ValueListenableBuilder<
                TextEditingValue>(
            valueListenable: _urlController,
            builder: (context, input, _) => Obx(() {
                  final expanded = controller.showAdvanced.value;
                  final taskList = Get.isRegistered<MacTaskListController>()
                      ? Get.find<MacTaskListController>()
                      : null;
                  final allTasks = taskList?.tasks.toList() ?? <Task>[];
                  final completed =
                      allTasks.where((t) => t.status == Status.done).length;
                  final active =
                      allTasks.where((t) => t.status != Status.done).length;
                  final runningCount = allTasks
                      .where((t) =>
                          t.status == Status.running &&
                          t.handoff?.blocked != true)
                      .length;
                  final showCompleted = _panelShowCompleted.value;
                  final recent =
                      MacPanel.taskResult.value?.taskIds ?? const <String>[];
                  final tasks = <Task>[
                    for (final id in recent)
                      ...allTasks.where((t) =>
                          t.id == id && (t.status == Status.done) == showCompleted),
                    ...allTasks.where((t) =>
                        !recent.contains(t.id) &&
                        (t.status == Status.done) == showCompleted),
                  ].take(3).toList();
                  final error = _panelError.value;
                  final magnetMessage = _magnetNotice.value;
                  final manualVisible =
                      _manualBatch != null || _manualNotice.value != null;
                  final hasInput = input.text.trim().isNotEmpty ||
                      controller.fileDataUri.isNotEmpty ||
                      _netdiskRequest.value != null ||
                      Get.find<AppController>().pendingUpdateTask.value != null;
                  final totalSpeed = allTasks.where((t)=>t.status==Status.running && t.handoff?.blocked!=true)
                      .fold<int>(0,(sum,t)=>sum+t.progress.speed);
                  final draft = input.text.trim();
                  final shares = parseNetdiskInputs(draft);
                  final mode = detectBeacon(draft, running:runningCount>0,
                    torrent: controller.fileDataUri.isNotEmpty,
                    netdisk: shares.isNotEmpty || _netdiskRequest.value!=null,
                    media: _originalRequest?.protocol == 'media');
                  final recognized = hasInput && !expanded && !_isManualTextBatch(draft) &&
                      mode!=BeaconMode.idle && mode!=BeaconMode.live;
                  final painter = TextPainter(
                      text: TextSpan(
                          text: input.text.isEmpty ? ' ' : input.text,
                          style: const TextStyle(
                              fontFamily: '.AppleSystemUIFont',
                              fontSize: 20,
                              height: 1.2)),
                      textDirection: Directionality.of(context),
                      maxLines: 3)
                    ..layout(maxWidth: input.text.isEmpty ? 430 : 402);
                  final inputHeight = 58.0 +
                      (painter.computeLineMetrics().length.clamp(1, 3) - 1) *
                          24;
                  painter.dispose();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted &&
                        !_batchPreviewOpen &&
                        !_webMediaOpen &&
                        !_netdiskOpen.value &&
                        _onboarding == null &&
                        Get.isDialogOpen != true) {
                      MacPanel.resize(expanded
                          ? 700
                          : inputHeight +
                              108 + (recognized ? 74 : 0) +
                              math.max(112, tasks.length * 64) +
                              (error == null ? 0 : 48) +
                              (magnetMessage == null ? 0 : 46) +
                              (manualVisible ? 72 : 0));
                    }
                  });
                  final dragActive = _panelDragActive.value;
                  return CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.comma,
                          meta: true): () => MacPanel.showSettings(),
                      const SingleActivator(LogicalKeyboardKey.escape): () {
                        if (!_urlController.value.composing.isValid ||
                            _urlController.value.composing.isCollapsed) {
                          _cancelCreate();
                        }
                      },
                    },
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: appearance.reduceTransparency
                            ? c.background
                            : c.panelTint,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: dragActive
                              ? c.accent.withValues(alpha: .72)
                              : c.specular,
                          width: dragActive ? 1.5 : 0.5,
                        ),
                      ),
                      child: Material(
                          color: Colors.transparent,
                          child: Stack(children: [Column(children: [
                            if (expanded)
                              Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 10, 14, 4),
                                  child: Row(children: [
                                    Text('下载选项',
                                        style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: -0.1,
                                            color: c.text)),
                                    const Spacer(),
                                    _panelIcon(c, CupertinoIcons.gear, '设置',
                                        () => MacPanel.showSettings()),
                                  ]))
                            else
                              AnimatedContainer(
                                  duration: AppleMotion.duration(
                                      context, AppleMotion.fast),
                                  curve: AppleMotion.snappy,
                                  height: inputHeight,
                                  decoration: BoxDecoration(
                                    color: dragActive
                                        ? c.accent.withValues(
                                            alpha: c.dark ? .14 : .08)
                                        : Colors.transparent,
                                    borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(24)),
                                  ),
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20),
                                      child: Row(children: [
                                        ListenableBuilder(listenable: Listenable.merge([MacPanel.onScreen,MacPanel.presentation,MacPanel.accepted]),
                                          builder: (_,__)=>PixelBeacon(
                                            visible: MacPanel.onScreen.value && MacPanel.presentation.value=='panel' && !_netdiskOpen.value,
                                            speedFactor: .75 + math.min(1.1, totalSpeed/(26*1024*1024)),
                                            mode: MacPanel.accepted.value && !hasInput ? BeaconMode.done : mode,
                                          )),
                                        const SizedBox(width: 12),
                                        Expanded(
                                            child: DropTarget(
                                                onDragEntered: (_) {
                                                  _panelDragActive.value = true;
                                                  MacPanel.haptic('alignment');
                                                },
                                                onDragExited: (_) {
                                                  _panelDragActive.value =
                                                      false;
                                                },
                                                onDragDone: (details) {
                                                  _panelDragActive.value =
                                                      false;
                                                  if (details
                                                      .files.isNotEmpty) {
                                                    MacPanel.haptic('generic');
                                                    _urlController.text = torrentInput(
                                                        details.files.map((file) => file.path));
                                                    _originalRequest = null;
                                                    MacPanel.cancelAutoHide();
                                                  }
                                                },
                                                child: Form(
                                                    key: _confirmFormKey,
                                                    child: TextFormField(
                                                      key: const ValueKey(
                                                          'panel-download-input'),
                                                      controller:
                                                          _urlController,
                                                      focusNode: _inputFocus,
                                                      autofocus: true,
                                                      minLines: 1,
                                                      maxLines: 3,
                                                      textInputAction:
                                                          TextInputAction.done,
                                                      style: TextStyle(
                                                          fontFamily:
                                                              '.AppleSystemUIFont',
                                                          fontSize: 19,
                                                          height: 1.2,
                                                          letterSpacing: -0.35,
                                                          fontWeight:
                                                              FontWeight.w400,
                                                          color: c.text),
                                                      cursorColor: c.accent,
                                                      decoration:
                                                          InputDecoration(
                                                        hintText: dragActive
                                                            ? '松开以添加种子或文件…'
                                                            : '粘贴链接、磁力，或拖入种子…',
                                                        hintStyle: TextStyle(
                                                            fontFamily:
                                                                '.AppleSystemUIFont',
                                                            fontSize: 19,
                                                            letterSpacing:
                                                                -0.35,
                                                            color: dragActive
                                                                ? c.accent
                                                                : c.secondary),
                                                        filled: false,
                                                        isDense: true,
                                                        contentPadding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                                vertical: 6),
                                                        border:
                                                            InputBorder.none,
                                                        enabledBorder:
                                                            InputBorder.none,
                                                        focusedBorder:
                                                            InputBorder.none,
                                                        errorBorder:
                                                            InputBorder.none,
                                                        focusedErrorBorder:
                                                            InputBorder.none,
                                                      ),
                                                      validator: (v) =>
                                                          v?.trim().isNotEmpty ==
                                                                  true
                                                              ? null
                                                              : '请填写下载链接或选择种子',
                                                      onFieldSubmitted: (_) =>
                                                          _doConfirm(),
                                                      onChanged: (value) {
                                                        MacPanel
                                                            .cancelAutoHide();
                                                        _clearCapturedHeadersFor(
                                                            value);
                                                        _originalRequest = null;
                                                        _netdiskRequest.value =
                                                            null;
                                                        _panelError.value =
                                                            null;
                                                        controller
                                                            .clearFileDataUri();
                                                        recognizeMagnetUri(
                                                            value);
                                                      },
                                                    )))),
                                        if(recognized)
                                          Container(padding:const EdgeInsets.symmetric(horizontal:8,vertical:4),
                                            decoration:BoxDecoration(borderRadius:BorderRadius.circular(6),
                                              color:(mode==BeaconMode.netdisk?c.success:c.accent).withValues(alpha:.12)),
                                            child: Text(switch(mode){
                                              BeaconMode.bt=>'BT',BeaconMode.media=>'媒体',BeaconMode.netdisk=>'网盘',_=>'HTTP'},
                                              style:TextStyle(color:mode==BeaconMode.netdisk?c.success:c.accent,
                                                fontSize:11,fontWeight:FontWeight.w600))),
                                        if (input.text.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          _panelIcon(
                                              c,
                                              CupertinoIcons.xmark_circle_fill,
                                              '清空', () {
                                            _urlController.clear();
                                            controller.clearFileDataUri();
                                            _inputFocus.requestFocus();
                                          }),
                                        ],
                                        const SizedBox(width: 6),
                                        if (!hasInput)
                                          _panelTextAction(c, '粘贴',
                                              tooltip: '粘贴',
                                              onPressed: () async {
                                            final value =
                                                await Clipboard.getData(
                                                    'text/plain');
                                            if (!mounted) return;
                                            _urlController.text =
                                                value?.text ?? '';
                                            _originalRequest = null;
                                            MacPanel.cancelAutoHide();
                                            _inputFocus.requestFocus();
                                          }),
                                        const SizedBox(width: 2),
                                        if(!hasInput) _panelIcon(c,CupertinoIcons.folder,'选择种子文件',_choosePanelTorrents),
                                        _panelIcon(c,CupertinoIcons.macwindow,'设置与全部下载',()=>MacPanel.showSettings(section:'tasks')),
                                        _panelOverflowMenu(c),
                                      ]))),
                            if (!expanded) ...[
                              AppleAnimatedCollapse(expanded:recognized, child: Container(
                                height:70,margin:const EdgeInsets.fromLTRB(16,0,16,4),
                                padding:const EdgeInsets.symmetric(horizontal:12),
                                decoration:BoxDecoration(color:c.surfaceGlass,borderRadius:BorderRadius.circular(14),
                                  border:Border.all(color:c.hairline,width:.5)),
                                child: Column(mainAxisAlignment:MainAxisAlignment.center,children:[Row(children:[
                                  Expanded(child:Text(switch(mode){
                                    BeaconMode.bt => 'BitTorrent · 解析后选择文件',
                                    BeaconMode.media => '媒体 · 解析可用清晰度',
                                    BeaconMode.netdisk => shares.isNotEmpty ? '${netdiskProviders[shares.first.source.provider] ?? "网盘"} · 确认账号与文件' : '网盘 · 确认账号与文件',
                                    _ => Uri.tryParse(draft)?.host ?? 'HTTP',
                                  },style: TextStyle(fontSize:12,color:c.text), maxLines:1,overflow:TextOverflow.ellipsis)),
                                  if(mode==BeaconMode.media || mode==BeaconMode.http) _webMediaPreviewAction(colors:c),
                                  if (mode == BeaconMode.bt && _canUseQB(draft))
                                    _panelTextAction(c, '用 qBittorrent…',
                                        onPressed: controller.isConfirming.value ? null : _confirmQB),
                                  if(magnetMessage==null && (mode==BeaconMode.bt || mode==BeaconMode.netdisk))
                                    _panelTextAction(c,'选择文件',onPressed:controller.isConfirming.value?null:()=>_doConfirm()),
                                ]),
                                Row(children:[
                                  Text('保存到',style:TextStyle(fontSize:11,color:c.secondary)),
                                  const SizedBox(width:10),
                                  Expanded(child: ValueListenableBuilder<TextEditingValue>(valueListenable:_pathController,
                                    builder:(_,path,__)=>Text(path.text,maxLines:1,overflow:TextOverflow.ellipsis,
                                      style:TextStyle(fontSize:12,color:c.text)))),
                                  _panelTextAction(c,'更改',onPressed:controller.isConfirming.value || _manualBatch != null ? null : () async {
                                    final apply=_directoryPicked();
                                    final pick=await MacPanel.chooseDirectory(title:'保存到',initialDirectory:_pathController.text);
                                    if(pick!=null) apply(pick);
                                  })
                                ])]))),
                              Divider(
                                  color: c.hairline,
                                  height: 1,
                                  thickness: .5,
                                  indent: 20,
                                  endIndent: 20),
                              SizedBox(
                                  height: 48,
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20),
                                      child: Row(children: [
                                        AppleSegmentedControl<bool>(
                                          height: 26,
                                          compact: true,
                                          radius: 999,
                                          itemPadding:
                                              const EdgeInsets.symmetric(
                                                  horizontal: 10),
                                          selectedValue: showCompleted,
                                          selectedForeground: c.text,
                                          unselectedForeground: c.secondary,
                                          onChanged: (next) {
                                            if (next == showCompleted) return;
                                            MacPanel.haptic('alignment');
                                            _panelShowCompleted.value = next;
                                          },
                                          items: [
                                            AppleSegmentItem<bool>(
                                              value: false,
                                              child: _panelFilterLabel(
                                                  c, '进行中', active,
                                                  selected: !showCompleted),
                                            ),
                                            AppleSegmentItem<bool>(
                                              value: true,
                                              child: _panelFilterLabel(
                                                  c, '已完成', completed,
                                                  selected: showCompleted),
                                            ),
                                          ],
                                        ),
                                        const Spacer(),
                                        if(!recognized) _webMediaPreviewAction(colors: c),
                                        _panelTextAction(
                                          c,
                                          '更多选项',
                                          onPressed: () => controller
                                              .showAdvanced.value = true,
                                        ),
                                      ]))),
                            ],
                            _manualBatchStatus(),
                            if (magnetMessage != null)
                              Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20, vertical: 4),
                                  child: Row(children: [
                                    Expanded(
                                        child: Text(magnetMessage,
                                            style: TextStyle(
                                                fontSize: 12,
                                                color: c.secondary),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis)),
                                    if (_magnetWait == null)
                                      _panelTextAction(
                                          c,
                                          _magnetResult == null
                                              ? '继续后台搜源'
                                              : '选择文件',
                                          onPressed: _magnetResult == null
                                              ? _continueMagnetPreview
                                              : () => _doConfirm()),
                                    _panelTextAction(c, '取消',
                                        onPressed: _clearMagnetPreview)
                                  ])),
                            AppleAnimatedCollapse(
                              expanded: error != null,
                              child: error == null
                                  ? const SizedBox.shrink()
                                  : Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 4, 20, 4),
                                      child: Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 7),
                                        decoration: BoxDecoration(
                                          color: c.danger.withValues(
                                              alpha: c.dark ? .16 : .08),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                              color: c.danger
                                                  .withValues(alpha: .28),
                                              width: .6),
                                        ),
                                        child: Text(error,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                fontSize: 12, color: c.danger)),
                                      ),
                                    ),
                            ),
                            if (expanded)
                              Expanded(child: fullForm)
                            else ...[
                              Expanded(
                                  child: tasks.isEmpty
                                      ? Center(
                                          child: Text(
                                              showCompleted
                                                  ? '暂无已完成的下载'
                                                  : '暂无未完成的下载',
                                              style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: c.secondary)))
                                      : ListView(
                                          physics:
                                              const BouncingScrollPhysics(),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 2),
                                          children: [
                                              for (final task in tasks)
                                                _compactTask(
                                                    c, task, taskList!)
                                            ])),
                              Divider(
                                  color: c.hairline,
                                  height: 1,
                                  thickness: .5,
                                  indent: 20,
                                  endIndent: 20),
                              SizedBox(
                                  height: 52,
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20),
                                      child: Row(children: [
                                        Expanded(
                                            child: ValueListenableBuilder<
                                                    String?>(
                                                valueListenable:
                                                    MacPanel.notice,
                                                builder: (_, message, __) {
                                                  final statusText = message ??
                                                      (runningCount > 0
                                                          ? '$runningCount 项下载中 · ${Util.fmtByte(totalSpeed)}/s'
                                                          : active > 0
                                                              ? '当前无运行任务'
                                                              : '准备下载');
                                                  return AppleStatusSwitcher(
                                                    child: Align(
                                                      key: ValueKey(statusText),
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: Text(statusText,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                              fontSize: 11,
                                                              fontWeight:
                                                                  message != null
                                                                      ? FontWeight
                                                                          .w500
                                                                      : FontWeight
                                                                          .w400,
                                                              color: message ==
                                                                          null
                                                                      ? c.secondary
                                                                      : c.accent)),
                                                    ),
                                                  );
                                                })),
                                        _panelTextAction(
                                          c,
                                          '全部下载',
                                          onPressed: () =>
                                              MacPanel.showSettings(
                                                  section: 'tasks'),
                                        ),
                                        const SizedBox(width:8),
                                        Tooltip(message:'开始下载',child: MacButton(
                                          primary:true,pill:true,height:30,
                                          onPressed: !hasInput || controller.isConfirming.value ? null : () {
                                            MacPanel.haptic('generic');_doConfirm();
                                          },
                                          child: controller.isConfirming.value ? const CupertinoActivityIndicator(radius:7)
                                          : Row(mainAxisSize:MainAxisSize.min, children:[
                                            Text(_isManualTextBatch(input.text)?'预览':'下载',style:const TextStyle(fontSize:12)),
                                            const SizedBox(width:6),const Icon(CupertinoIcons.return_icon,size:12),
                                          ]))),

                                      ]))),
                            ],
                          ]),
                            if(dragActive) Positioned.fill(child:IgnorePointer(child:Container(
                              margin:const EdgeInsets.all(6),decoration:BoxDecoration(
                                color:c.background.withValues(alpha:.9),borderRadius:BorderRadius.circular(18),
                                border:Border.all(color:c.accent)),alignment:Alignment.center,
                              child: Text('松开以添加下载',style:TextStyle(color:c.accent,fontSize:16,fontWeight:FontWeight.w600))))),
                          ])),
                    ),
                  );
                })));
  }

  Widget _panelIcon(
          MacColors c, IconData icon, String label, VoidCallback? action) =>
      Tooltip(
          message: label,
          child: ApplePressable(
              radius: 999,
              padding: const EdgeInsets.all(6),
              hoverColor: c.hoverFill,
              onPressed: action,
              child: AppleSymbolMorph(
                child: icon == CupertinoIcons.gear
                    ? MacSymbol('gearshape',
                        key: const ValueKey('gearshape'),
                        fallback: icon,
                        size: 15,
                        weight: 'medium',
                        color: action == null
                            ? c.secondary.withValues(alpha: .42)
                            : c.secondary)
                    : Icon(icon,
                        key: ValueKey(icon.codePoint),
                        size: 15,
                        color: action == null
                            ? c.secondary.withValues(alpha: .42)
                            : c.secondary),
              )));

  Widget _panelFilterLabel(MacColors c, String label, int count,
          {required bool selected}) =>
      Text.rich(
          TextSpan(children: [
            TextSpan(
                text: label,
                style: TextStyle(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? c.text : c.secondary)),
            TextSpan(
                text: ' $count',
                style: TextStyle(
                    fontWeight: FontWeight.w500,
                    color: selected ? c.text : c.secondary,
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
          style: const TextStyle(fontSize: 11.5));

  Future<void> _choosePanelTorrents() async {
    final paths = await MacPanel.chooseFiles(extensions: const ['torrent'], multiple: true);
    if (!mounted || paths == null || paths.isEmpty) return;
    _urlController.text = torrentInput(paths);
    _originalRequest = null;
    MacPanel.cancelAutoHide();
    _inputFocus.requestFocus();
  }

  Widget _panelOverflowMenu(MacColors c) => PopupMenuButton<String>(
        tooltip: '更多操作',
        style: IconButton.styleFrom(
            focusColor: c.accent.withValues(alpha: .24)),
        padding: EdgeInsets.zero,
        splashRadius: 14,
        offset: const Offset(0, 32),
        color: c.surface,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: c.border, width: .6),
        ),
        icon: MacSymbol(
          'ellipsis',
          fallback: CupertinoIcons.ellipsis,
          size: 15,
          weight: 'medium',
          color: c.secondary,
        ),
        onSelected: (value) async {
          if (value == 'paste') {
            final data = await Clipboard.getData('text/plain');
            if (!mounted) return;
            _urlController.text = data?.text ?? '';
            _originalRequest = null;
            MacPanel.cancelAutoHide();
            _inputFocus.requestFocus();
          } else if (value == 'torrent') {
            await _choosePanelTorrents();
          } else if (value == 'settings') {
            MacPanel.showSettings();
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            value: 'paste',
            height: 32,
            child: Text('粘贴链接', style: TextStyle(fontSize: 12.5, color: c.text)),
          ),
          PopupMenuItem(
            value: 'torrent',
            height: 32,
            child:
                Text('选择种子文件…', style: TextStyle(fontSize: 12.5, color: c.text)),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem(
            value: 'settings',
            height: 32,
            child: Text('设置…', style: TextStyle(fontSize: 12.5, color: c.text)),
          ),
        ],
      );

  Widget _panelTextAction(
    MacColors c,
    String label, {
    String? tooltip,
    required VoidCallback? onPressed,
  }) {
    final child = ApplePressable(
      radius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      hoverColor: c.hoverFill,
      onPressed: onPressed,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w400,
          color: c.secondary,
        ),
      ),
    );
    if (tooltip == null) return child;
    return Tooltip(message: tooltip, child: child);
  }

  Widget _compactTask(MacColors c, Task task, MacTaskListController list) {
    final running = task.status == Status.running;
    final failed = task.status == Status.error;
    final done = task.status == Status.done;
    final completion = HttpCompletionView.forTask(task);
    final transfer = MacTaskTransfer(task,
        completion: completion, stats: running ? list.stats[task.id] : null);
    final diskImageLabel = task.diskImageStatusKey?.tr;
    final total = task.meta.res?.size ?? 0;
    final speed = transfer.speed;
    final etaMinutes = speed != null && total > task.progress.downloaded
        ? ((total - task.progress.downloaded) / task.progress.speed / 60).ceil()
        : null;
    final metaLine = [
      if (list.recovery.stage(task) case final stage?) stage.label,
      diskImageLabel ??
          (task.handoff?.blocked == true
              ? task.handoff!.label
              : completion != null
                  ? completion.labelFor(task.status)
                  : failed
                      ? '下载失败 · 查看详情'
                      : done
                          ? '已完成 · ${Util.fmtByte(task.progress.downloaded)}'
                          : task.fetchingTorrentInfo
                              ? '正在获取种子信息'
                              : running
                                  ? (total > 0
                                      ? '${Util.fmtByte(task.progress.downloaded)} / ${Util.fmtByte(total)}'
                                      : Util.fmtByte(task.progress.downloaded))
                                  : task.status == Status.pause
                                      ? (total > 0
                                          ? '已暂停 · ${Util.fmtByte(task.progress.downloaded)} / ${Util.fmtByte(total)}'
                                          : '已暂停')
                                      : '等待下载'),
      if (speed != null) speed,
      if (etaMinutes != null) '约 $etaMinutes 分钟',
    ].join(' · ');

    return AppleHoverSurface(
      key: ValueKey(task.id),
      builder: (context, hovered) => AnimatedContainer(
        duration: AppleMotion.duration(context, AppleMotion.fast),
        curve: AppleMotion.snappy,
        height: 58,
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: hovered ? c.hoverFill : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(children: [
          MacFileIcon(
            name: task.name,
            isFolder: task.meta.res?.name.isNotEmpty ?? false,
            size: 32,
            fallbackColor: failed ? c.danger : c.secondary,
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Row(children:[Expanded(child:Text(task.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        letterSpacing: -0.1,
                        fontWeight: FontWeight.w500,
                        color: c.text))),
                  if (transfer.percent case final percent?) Text(percent,style:TextStyle(
                    color:c.secondary,fontSize:11.5,fontFeatures:const [FontFeature.tabularFigures()])),
                ]),
                if (transfer.fraction != null) ...[
                  const SizedBox(height: 5),
                  MacTaskProgressBar(transfer: transfer, height: 3),
                ],
                const SizedBox(height: 4),
                if (failed && completion == null && diskImageLabel == null)
                  MacTaskFailure(
                      key: ValueKey('failure-${task.id}'),
                      task: task,
                      stage: list.recovery.stage(task),
                      afterLinkUpdate: list.recovery.isLinkUpdate(task),
                      style: TextStyle(fontSize: 11, color: c.danger))
                else
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      letterSpacing: 0.02,
                      color: failed
                          ? c.danger
                          : c.secondary.withValues(alpha: .82),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ])),
          const SizedBox(width: 10),
          SizedBox(
              width: failed && canSyncTaskLogin(task) ? 86 : failed ? 58 : 32,
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                if (failed)
                  _panelIcon(
                      c, CupertinoIcons.info_circle, 'taskRecoveryDetails'.tr,
                      () async {
                    MacPanel.resize(430);
                    await showTaskRecovery(context, task, list.recovery,
                        refresh: list.getTasksState,
                        currentTask: () => list.tasks.firstWhereOrNull(
                            (current) => current.id == task.id));
                    if (mounted) setState(() {});
                  }),
                if (failed && canSyncTaskLogin(task))
                  _panelIcon(
                    c,
                    CupertinoIcons.person_crop_circle,
                    'taskRecoverySyncDrive'.tr,
                    list.recovery.blocksWrite(task) || hasUnconfirmedHttpRetry(task)
                        ? null
                        : () => openTaskLogin(task),
                  ),
                if (task.handoff?.blocked == true)
                  _panelIcon(c, CupertinoIcons.arrow_clockwise, '检查交接',
                      () async {
                    try {
                      final result = await Get.find<AppController>()
                          .checkBrowserHandoff(task);
                      MacPanel.notice.value = result.message;
                      await list.getTasksState();
                    } catch (e) {
                      _panelError.value = e.toString();
                    }
                  })
                else if (done && (completion == null || completion.isConfirmedDoneFor(task.status)))
                  _panelIcon(c,CupertinoIcons.folder,'在访达中显示',task.explorer)
                else if (done)
                  Icon(CupertinoIcons.question_circle,size:17,color:c.secondary)
                else if (failed && (task.protocol == Protocol.http ||
                    task.protocol == Protocol.netdisk))
                  HttpTaskRetryButton(
                      key: ValueKey('retry-${task.id}'),
                      task: task,
                      compact: true,
                      feedback: list.recovery,
                      color: c.secondary,
                      legacyContinue: () =>
                          continueTask(task.id, distinguishRejection: true),
                      refresh: () async {
                        await list.getTasksState();
                      },
                      notice: (message) => MacPanel.notice.value = message)
                else if (failed && task.protocol == Protocol.media)
                  _panelIcon(
                    c,
                    CupertinoIcons.arrow_clockwise,
                    'httpRetry'.tr,
                    list.recovery.blocksWrite(task)
                        ? null
                        : () => continueFailedTask(
                            task, list.recovery, list.getTasksState),
                  )
                else
                  _panelIcon(
                      c,
                      running
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill,
                      running ? 'pause'.tr : 'continue'.tr,
                      !running &&
                              (list.recovery.blocksWrite(task) ||
                                  hasUnconfirmedHttpRetry(task))
                          ? null
                          : () async {
                              MacPanel.haptic('alignment');
                              try {
                                running
                                    ? await pauseTask(task.id)
                                    : await continueTask(task.id);
                                await list.getTasksState();
                              } catch (e) {
                                _panelError.value = e.toString();
                              }
                            }),
              ])),
        ]),
      ),
    );
  }

  // parse protocol from url
  parseProtocol(String url) {
    if (netdiskProviderForUrl(url.trim()) != null) return Protocol.netdisk;
    final uppercaseUrl = url.toUpperCase();
    Protocol? protocol;
    if (uppercaseUrl.startsWith("HTTP:") || uppercaseUrl.startsWith("HTTPS:")) {
      protocol = Protocol.http;
    }
    if (uppercaseUrl.startsWith("MAGNET:") ||
        uppercaseUrl.endsWith(".TORRENT")) {
      protocol = Protocol.bt;
    }
    if (uppercaseUrl.startsWith("ED2K:")) {
      protocol = Protocol.ed2k;
    }
    return protocol;
  }

  // recognize magnet uri, if length == 40, auto add magnet prefix
  recognizeMagnetUri(String text) {
    if (text.length != 40) {
      return;
    }
    final exp = RegExp(r"^[0-9a-fA-F]{40}$");
    if (exp.hasMatch(text)) {
      final uri = "magnet:?xt=urn:btih:$text";
      _urlController.text = uri;
      _urlController.selection = TextSelection.fromPosition(
          TextPosition(offset: _urlController.text.length));
    }
  }

  void _syncDefaultDownloadPath() {
    final nextDefault = renderPathPlaceholders(
        Get.find<AppController>().downloaderConfig.value.downloadDir);
    // Equality with a default path is not evidence of a user's intent.
    if (_pathIntent.origin == PathOrigin.defaultPath &&
        _pathController.text != nextDefault) {
      _setDraftPath(nextDefault, PathOrigin.defaultPath);
    }
    _lastDefaultDownloadPath = nextDefault;
  }

  Future<bool> _ensureMacOnboarding() async {
    if (!Util.isMacos()) return true;
    final pending = _onboarding;
    if (pending != null) return pending;
    _syncDefaultDownloadPath();
    final epoch = _pathDraftEpoch;
    final operation = MacOnboarding.show(context);
    _onboarding = operation;
    try {
      return await operation;
    } finally {
      if (mounted && epoch == _pathDraftEpoch) _syncDefaultDownloadPath();
      _onboarding = null;
    }
  }

  bool _checksumInputBlocked() {
    String? expected;
    try {
      expected = normalizedExpectedSha256(_expectedSha256Controller.text);
    } on FormatException catch (error) {
      _manualNotice.value = error.message;
      return true;
    }
    if (expected == null) return false;
    final input = _urlController.text.trim();
    final urls = Util.textToLines(input);
    if (urls.length != 1 ||
        parseProtocol(urls.single) != Protocol.http ||
        !const {'http', 'https'}.contains(Uri.tryParse(urls.single)?.scheme) ||
        (Uri.tryParse(urls.single)?.host.isEmpty ?? true) ||
        ((_panelRequest != null || _originalRequest != null) &&
            !(_pathPolicyOptIn && _panelRequest?.browserOperationId != null)) ||
        _netdiskRequest.value != null ||
        Get.find<AppController>().pendingUpdateTask.value != null) {
      _manualNotice.value = 'SHA-256 校验目前仅支持手动单链接 HTTP(S)，未提交任务。';
    } else if (_expectedSha256Url != input) {
      _manualNotice.value = '链接已变化，请重新填写当前链接的 SHA-256，未提交任务。';
    } else {
      return false;
    }
    return true;
  }

  bool _isManualTextBatch(String text) {
    if (_panelRequest != null ||
        _originalRequest != null ||
        _netdiskRequest.value != null ||
        Get.find<AppController>().pendingUpdateTask.value != null ||
        controller.fileDataUri.isNotEmpty ||
        !text.contains(RegExp(r'[\r\n]'))) {
      return false;
    }
    final lines = const LineSplitter()
        .convert(text)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    return lines.length > 1 &&
        parseNetdiskInputs(text).isEmpty &&
        lines.every((line) => !const {
              Protocol.netdisk,
              Protocol.bt,
              Protocol.ed2k,
            }.contains(parseProtocol(line)));
  }

  Future<bool> _openBrowserBatchPreview(BatchPreviewDraft draft) async {
    final app = Get.find<AppController>();
    if (!mounted ||
        controller.isConfirming.value ||
        _manualBusy ||
        _manualBatch != null ||
        _onboarding != null ||
        _netdiskOpen.value ||
        _netdiskRequest.value != null ||
        _panelRequest != null ||
        _originalRequest != null ||
        app.pendingUpdateTask.value != null ||
        app.browserIntegration.media.active != null) {
      return false;
    }
    controller.isConfirming.value = true;
    _batchPreviewOpen = true;
    final confirmation = ++_confirmationEpoch;
    try {
      if (!MacPanel.visible.value || MacPanel.presentation.value != 'panel') {
        await MacPanel.showPanel();
      }
      if (!mounted) return false;
      unawaited(_runBrowserBatchPreview(draft, confirmation));
      return true;
    } catch (_) {
      _batchPreviewOpen = false;
      if (mounted && confirmation == _confirmationEpoch) {
        _releaseConfirmation();
      }
      return false;
    }
  }

  Future<void> _runBrowserBatchPreview(
      BatchPreviewDraft draft, int confirmation) async {
    try {
      await _confirmBatchPreview(draft, confirmation);
    } catch (_) {
      if (mounted) _manualNotice.value = '无法打开或提交批量预览。';
    } finally {
      if (mounted && confirmation == _confirmationEpoch) {
        _releaseConfirmation();
      }
    }
  }

  Future<void> _confirmBatchPreview(
      BatchPreviewDraft draft, int confirmation) async {
    _batchPreviewOpen = true;
    final PathIntent initialPath;
    final BatchPreviewSelection? selected;
    final protectPath = _pathPolicyOptIn;
    final manualHeaders = !draft.fromBrowser &&
        _httpHeaderControllers.any((row) =>
            row.name.text.trim().isNotEmpty && row.value.text.trim().isNotEmpty);
    final input = _urlController.text;
    final pathEpoch = _pathDraftEpoch;
    final previousHeight = MacPanel.height;
    try {
      _syncDefaultDownloadPath();
      initialPath = _pathIntent;
      MacPanel.cancelAutoHide();
      await MacPanel.resize(600);
      if (!mounted || confirmation != _confirmationEpoch) return;
      selected = await MacPanel.transient(
          () => showDialog<BatchPreviewSelection>(
              context: context,
              builder: (_) => BatchPreviewDialog(
                  draft: draft,
                  initialPath: initialPath,
                  singleItemOnly: protectPath || manualHeaders,
                  singleItemHint: protectPath
                      ? '已启用路径冻结，请只选一项。'
                      : '已填写自定义请求头，请只选一项。')));
    } finally {
      _batchPreviewOpen = false;
      await MacPanel.resize(previousHeight);
    }
    if (selected == null || !mounted || confirmation != _confirmationEpoch) {
      return;
    }
    if (!await _ensureMacOnboarding() ||
        !mounted ||
        confirmation != _confirmationEpoch ||
        pathEpoch != _pathDraftEpoch ||
        input != _urlController.text ||
        protectPath != _pathPolicyOptIn ||
        Get.find<AppController>().pendingUpdateTask.value != null) {
      return;
    }
    if (selected.path.origin == PathOrigin.defaultPath &&
        selected.path.path != _pathIntent.path) {
      _manualNotice.value = '默认目录已变化，请重新确认批量预览。';
      return;
    }
    _createdIds.clear();
    final opts = Options(
        path: selected.path.path,
        extra: draft.fromBrowser ? null : parseReqOptsExtra());
    final batch = CreateTaskBatch(reqs: [
      for (final row in selected.rows)
        CreateTaskBatchItem(
            req: draft.fromBrowser
                ? Request(
                    url: row.url,
                    protocol: 'http',
                    extra: row.headers.isEmpty
                        ? null
                        : ReqExtraHttp(header: row.headers).toJson())
                : _requestForUrl(row.url),
            opts: opts),
    ]);
    final typed = protectPath
        ? HttpPathCreateRequest(batch,
            pathIntent: HttpPathIntent(
                path: selected.path.path, origin: selected.path.wireOrigin))
        : null;
    final stop = Completer<void>();
    _manualConfirmationEpoch = confirmation;
    _manualConfirmationStop = stop;
    try {
      await Future.any<void>([
        _submitManualBatch(const [], opts,
            preparedRequest: typed,
            previewBatch: batch,
            previewFromBrowser: draft.fromBrowser),
        stop.future,
      ]);
    } finally {
      if (_manualConfirmationEpoch == confirmation) {
        _manualConfirmationEpoch = null;
        _manualConfirmationStop = null;
      }
    }
  }

  bool _canPreviewWebMedia(String input) {
    final uri = Uri.tryParse(input);
    return uri != null &&
        const {'http', 'https'}.contains(uri.scheme) &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !input.contains(RegExp(r'\s')) &&
        parseProtocol(input) == Protocol.http &&
        _panelRequest == null &&
        _originalRequest == null &&
        _netdiskRequest.value == null &&
        _manualBatch == null &&
        controller.fileDataUri.isEmpty &&
        Get.find<AppController>().pendingUpdateTask.value == null &&
        _expectedSha256Controller.text.trim().isEmpty;
  }

  Widget _webMediaPreviewAction({MacColors? colors}) => ListenableBuilder(
        listenable:
            Listenable.merge([_urlController, _expectedSha256Controller]),
        builder: (context, _) => Obx(() {
          final busy = controller.isConfirming.value;
          if (!_canPreviewWebMedia(_urlController.text.trim())) {
            return const SizedBox.shrink();
          }
          const key = ValueKey('preview-web-media');
          final action = busy ? null : () => _doConfirm(previewWebMedia: true);
          final label = 'webMediaPreview'.tr;
          if (colors == null) {
            return TextButton(key: key, onPressed: action, child: Text(label));
          }
          return CupertinoButton(
              key: key,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              minimumSize: const Size(0, 28),
              onPressed: action,
              child: Text(label,
                  style: TextStyle(fontFamily: '.AppleSystemUIFont',fontSize: 11, color: colors.secondary)));
        }),
      );

  String _webMediaDraft(String url) => jsonEncode([
        _pathPreviewFingerprint(),
        _requestForUrl(url).toJson(),
      ]);

  Request _webMediaRequest(Request source,
          {String? candidateId,
          String? expectedMediaId,
          MediaFormatChoice? format}) =>
      Request(
        url: source.url,
        protocol: 'media',
        proxy: source.proxy,
        skipVerifyCert: source.skipVerifyCert,
        extra: {
          'sourceType': 'pasted-page',
          'sourcePage': source.url,
          if (source.extra case ReqExtraHttp(:final header)) 'header': header,
          if (candidateId != null) 'pageCandidateId': candidateId,
          if (expectedMediaId?.isNotEmpty == true)
            'expectedMediaId': expectedMediaId,
          if (format != null) ...{
            'format': format.id,
            'container': format.container,
            'mediaKind': format.mediaKind,
          },
        },
      );

  Future<void> _discardResolve(String id, ActiveApiSnapshot? snapshot) async {
    try {
      if (widget.resolvedTaskDiscarder case final discard?) {
        await discard(id);
      } else if (snapshot != null) {
        await discardResolvedTask(id, snapshot: snapshot);
      }
    } catch (_) {
      // The service may have already released the response or disconnected.
    }
  }

  Future<void> _previewWebMedia(Request source, Options opts, String draft,
      bool Function() current, ActiveApiSnapshot? snapshot,
      {ResolveResult? page}) async {
    var usedPage = false;
    try {
      if (!current()) return;
      final mac = Util.isMacos();
      final previousHeight = MacPanel.height;
      WebMediaSelection? selected;
      _webMediaOpen = true;
      try {
        if (mac) await MacPanel.resize(470);
        if (!current()) return;
        Future<WebMediaSelection?> show() => showDialog<WebMediaSelection>(
              context: context,
              builder: (_) => WebMediaPreview(
                canSavePage: page != null,
                inspect: (candidateId, cancel) {
                  final task = ResolveTask(
                      req: _webMediaRequest(source, candidateId: candidateId));
                  return widget.webMediaInspector?.call(task, cancel) ??
                      inspectWebMedia(task, cancel, snapshot: snapshot);
                },
              ),
            );
        selected = await (mac ? MacPanel.transient(show) : show());
      } finally {
        _webMediaOpen = false;
        if (mac && mounted) await MacPanel.resize(previousHeight);
      }
      if (selected == null || !current()) return;
      final format = selected.format;
      if (format == null) {
        if (page == null) return;
        usedPage = true;
        await _createTask(CreateTask(rid: page.id, opts: opts));
        await _completeCreate();
        return;
      }
      final req = _webMediaRequest(source,
          candidateId: selected.candidateId,
          expectedMediaId: selected.expectedMediaId,
          format: format);
      final mediaOpts = Options(name: opts.name, path: opts.path);
      if (_pathPolicyOptIn) {
        final prepared = HttpPathCreateRequest(
            CreateTaskBatch(
                reqs: [CreateTaskBatchItem(req: req, opts: mediaOpts)]),
            pathIntent: HttpPathIntent(
                path: _pathIntent.path, origin: _pathIntent.wireOrigin),
            variant: PathCreateVariant.media);
        await _submitManualBatch(const [], mediaOpts,
            preparedRequest: prepared, webMediaDraft: draft);
      } else {
        await _createTask(CreateTask(req: req, opts: mediaOpts));
        await _completeCreate();
      }
    } finally {
      if (page != null && !usedPage) {
        unawaited(_discardResolve(page.id, snapshot));
      }
    }
  }

  bool _canUseQB(String draft) =>
      isPublicQBInput(draft) &&
      activeLocalSnapshot != null &&
      _panelRequest == null &&
      _originalRequest == null &&
      _manualBatch == null &&
      _magnetWait == null &&
      _magnetResult == null &&
      !_pathPolicyOptIn &&
      !_netdiskOpen.value &&
      _netdiskRequest.value == null &&
      _renameController.text.isEmpty &&
      _btTrackerController.text.isEmpty &&
      controller.proxyConfig.value == null &&
      Get.find<AppController>().pendingUpdateTask.value == null;

  Future<void> _confirmQB() async {
    final scope = activeLocalSnapshot;
    final draft = _urlController.text.trim();
    final folder = _pathController.text;
    if (scope == null || !_canUseQB(draft) || controller.isConfirming.value) {
      return;
    }
    final epoch = ++_confirmationEpoch;
    controller.isConfirming.value = true;
    _panelError.value = null;
    try {
      final confirmed = await confirmPublicQB(context);
      if (confirmed != true || !mounted || epoch != _confirmationEpoch) return;
      if (!_canUseQB(draft) || !scope.isCurrent ||
          _urlController.text.trim() != draft || _pathController.text != folder) {
        _panelError.value = '下载内容或连接已变化，请重新确认。';
        return;
      }
      final id = await createPublicQB(scope, draft, folder);
      if (!mounted || epoch != _confirmationEpoch || !scope.isCurrent) return;
      if (_urlController.text.trim() != draft || _pathController.text != folder) {
        _panelError.value = '原磁力已提交，当前草稿已保留。';
        return;
      }
      _createdIds..clear()..add(id);
      await _completeCreate();
    } catch (e) {
      if (mounted && epoch == _confirmationEpoch) _panelError.value = e.toString();
    } finally {
      if (mounted && epoch == _confirmationEpoch) _releaseConfirmation();
    }
  }

  Future<void> _doConfirm({bool previewWebMedia = false}) async {
    if (controller.isConfirming.value ||
        _openingPastedShare ||
        _netdiskOpen.value) {
      return;
    }
    if (_magnetWait != null) return;
    final initialInput = _urlController.text.trim();
    if (_magnetResult != null &&
        (controller.directDownload.value ||
            _magnetSignature != _pathPreviewFingerprint() ||
            _magnetOwner?.isCurrent != true)) {
      _clearMagnetPreview();
      _panelError.value = '下载方式或草稿已变化，请再次确认。';
      return;
    }
    if (previewWebMedia && !_canPreviewWebMedia(initialInput)) return;
    final textBatch = Util.isMacos() && _isManualTextBatch(_urlController.text);
    final pendingPreview = _manualBatch;
    final queryPreview = pendingPreview?.previewFromBrowser != null &&
        _panelRequest == null &&
        Get.find<AppController>().pendingUpdateTask.value == null &&
        (textBatch || pendingPreview!.input == _urlController.text.trim());
    if (!queryPreview &&
        (_checksumInputBlocked() || (!textBatch && _pathInputBlocked()))) return;
    final confirmation = ++_confirmationEpoch;
    controller.isConfirming.value = true;
    _confirmingCapture = _panelRequest?.browserCapture == true
        ? _panelRequest?.browserOperationId
        : null;
    _captureCompletedDuringConfirm = false;
    _createdIds.clear();
    _panelError.value = null;
    MacPanel.cancelAutoHide();
    try {
      if (queryPreview) {
        await _queryManualBatch();
        return;
      }
      if (textBatch) {
        await _confirmBatchPreview(
            BatchPreviewDraft.text(_urlController.text), confirmation);
        return;
      }
      if (Util.isMacos()) _syncDefaultDownloadPath();
      _confirmController.start();
      if (_manualBatch?.protocolDialog == true &&
          _manualBatch?.netdiskPrepared == null) {
        await _queryManualBatch();
        return;
      }
      final hasInput = _urlController.text.trim().isNotEmpty ||
          controller.fileDataUri.isNotEmpty ||
          _netdiskRequest.value != null ||
          Get.find<AppController>().pendingUpdateTask.value != null;
      if (hasInput && (!await _ensureMacOnboarding() || !mounted)) return;
      if (previewWebMedia) {
        if (_urlController.text.trim() != initialInput ||
            !_canPreviewWebMedia(initialInput)) {
          return;
        }
        final request = _requestForUrl(initialInput);
        final opt =
            Options(name: _renameController.text, path: _pathController.text);
        final snapshot = activeApiSnapshot;
        final epoch = _manualEpoch;
        final draft = _webMediaDraft(initialInput);
        Database.instance.saveCreateHistory(initialInput);
        await _previewWebMedia(
            request,
            opt,
            draft,
            () => mounted &&
                epoch == _manualEpoch &&
                activeApiSnapshot == snapshot &&
                _canPreviewWebMedia(_urlController.text.trim()) &&
                _webMediaDraft(initialInput) == draft,
            snapshot);
        return;
      }
      _checkCaptureCompletion();
      final handoffRequest = _panelRequest;
      if (handoffRequest?.browserHandoff != null &&
          handoffRequest?.req?.url.trim() == _urlController.text.trim()) {
        final fingerprint = _pathPreviewFingerprint();
        final task = CreateTask(
            req: _requestForUrl(_urlController.text.trim()),
            opts: Options(
                name: _renameController.text,
                path: _pathController.text,
                selectFiles: [],
                extra: parseReqOptsExtra()))
          ..browserHandoff = handoffRequest!.browserHandoff
          ..browserOperationId = handoffRequest.browserOperationId
          ..browserCapture = true;
        final typed = _pathPolicyOptIn
            ? HttpPathCreateRequest(
                CreateTaskBatch(reqs: [
                  CreateTaskBatchItem(req: task.req, opts: task.opts)
                ]),
                pathIntent: HttpPathIntent(
                    path: _pathIntent.path, origin: _pathIntent.wireOrigin),
                expectedSHA256:
                    normalizedExpectedSha256(_expectedSha256Controller.text))
            : null;
        final prepared = await Get.find<AppController>()
            .prepareBrowserHandoff(task, pathCreate: typed);
        _checkCaptureCompletion();
        if (typed != null &&
            (!identical(handoffRequest, _panelRequest) ||
                fingerprint != _pathPreviewFingerprint())) {
          _manualNotice.value = '原交接已有结果，当前修改后的草稿已保留；请查询原操作。';
          return;
        }
        if (prepared.state == 'prepared' || prepared.committed) {
          _clearBrowserDraft();
          await MacPanel.showTaskResult(prepared.taskIds, null);
          MacPanel.notice.value = prepared.message;
          if (Get.isRegistered<MacTaskListController>())
            await Get.find<MacTaskListController>().getTasksState();
        } else if (prepared.state == 'aborted') {
          _finishBrowserCapture(
              handoffRequest.browserOperationId!, prepared.message);
        } else {
          throw StateError(prepared.message);
        }
        return;
      }
      // An existing netdisk task owns its file/source, including transferred
      // copies. Browser/native input must never turn recovery into a new batch.
      if (await _showPendingNetdiskTask()) return;
      if (_confirmFormKey.currentState!.validate()) {
        final isWebFileChosen =
            Util.isWeb() && controller.fileDataUri.isNotEmpty;
        var submitUrl = isWebFileChosen
            ? controller.fileDataUri.value
            : _urlController.text.trim();

        // Intercept before history, extension resolve, pending HTTP updates,
        // direct download, and the multiline shortcut.
        if (_netdiskRequest.value != null) {
          if (await _showNetdisk(
              NetdiskInput.fromRequest(_netdiskRequest.value!))) {
            _netdiskRequest.value = null;
            _completeCreate();
          }
          return;
        }
        final netdiskInputs = parseNetdiskInputs(submitUrl);
        if (netdiskInputs.isNotEmpty) {
          final ordinary = ordinaryNetdiskCompanionLinks(submitUrl);
          for (var i = 0; i < netdiskInputs.length; i++) {
            if (!await _showNetdisk(netdiskInputs[i])) return;
            // Keep only pending inputs so a later cancel cannot duplicate a
            // batch already created earlier in this mixed submission.
            _urlController.text = [
              for (final input in netdiskInputs.skip(i + 1))
                '${input.source.url}${input.source.password.isEmpty ? '' : ' 提取码：${input.source.password}'}',
              ...ordinary,
            ].join('\n');
          }
          if (ordinary.isEmpty) {
            _completeCreate();
            return;
          }
          submitUrl = ordinary.join('\n');
        }

        final urls = Util.textToLines(submitUrl);

        // Check if there is a pending update task (only for single URL)
        if (urls.length == 1) {
          final appController = Get.find<AppController>();
          final pendingTask = appController.pendingUpdateTask.value;
          if (pendingTask != null) {
            final shouldUpdate = await _showPendingUpdateDialog(
                pendingTask.id, pendingTask.name);
            if (shouldUpdate == true) {
              // Update the pending task instead of creating a new one
              await _updatePendingTask(pendingTask.id, urls.first);
              return;
            } else if (shouldUpdate == null) {
              // User cancelled, don't create task either
              return;
            }
            // shouldUpdate == false, continue to create new task
          }
        }

        // Add url to the history
        if (!isWebFileChosen) {
          for (final url in urls) {
            Database.instance.saveCreateHistory(url);
          }
        }

        /*
        Check if is direct download, there has two ways to direct download
        1. Direct download option is checked
        2. Muli line urls
        */
        final expectedSha256 =
            normalizedExpectedSha256(_expectedSha256Controller.text);
        final isMultiLine = urls.length > 1;
        final isDirect = controller.directDownload.value || isMultiLine;
        final opt = Options(
          name: isMultiLine ? "" : _renameController.text,
          path: _pathController.text,
          selectFiles: [],
          extra: parseReqOptsExtra(),
        );
        if (Util.isMacos() &&
            netdiskInputs.isEmpty &&
            (isMultiLine ||
                expectedSha256 != null ||
                _pathPolicyOptIn ||
                (_manualBatch != null &&
                    _manualBatch!.previewFromBrowser == null)) &&
            (_panelRequest == null ||
                (_pathPolicyOptIn && _panelRequest?.browserHandoff == null)) &&
            (_originalRequest == null || _pathPolicyOptIn) &&
            _netdiskRequest.value == null &&
            Get.find<AppController>().pendingUpdateTask.value == null &&
            (urls.every((url) => parseProtocol(url) == Protocol.http) ||
                (_pathPolicyOptIn &&
                    const {
                      PathCreateVariant.bt,
                      PathCreateVariant.ed2k,
                      PathCreateVariant.media
                    }.contains(_draftPathVariant())))) {
          final stop = Completer<void>();
          _manualConfirmationEpoch = confirmation;
          _manualConfirmationStop = stop;
          Future<void> submit() async {
            if (_pathPolicyOptIn &&
                _draftPathVariant() == PathCreateVariant.bt &&
                !controller.directDownload.value &&
                _manualBatch == null) {
              final selected = await _selectPathMembers(urls, opt);
              if (selected == null) return;
              opt.selectFiles = selected;
            }
            await _submitManualBatch(urls, opt, expectedSha256: expectedSha256);
          }

          await Future.any<void>([submit(), stop.future]);
          return;
        }
        if (Util.isMacos() && isMultiLine && !_pathPolicyOptIn &&
            _panelRequest?.browserOperationId == null &&
            urls.every((url) => Uri.tryParse(url)?.scheme == 'file' &&
                parseProtocol(url) == Protocol.bt)) {
          await _submitTorrentFiles(urls, opt);
          return;
        }
        if (isDirect) {
          await Future.wait(urls.map((url) {
            return _createTask(CreateTask(
              req: _requestForUrl(url),
              opts: opt,
            ));
          }));
          _completeCreate();
        } else {
          final request = _requestForUrl(submitUrl);
          final eligible = netdiskInputs.isEmpty &&
              !_pathPolicyOptIn && _canPreviewWebMedia(submitUrl);
          final snapshot = activeApiSnapshot;
          final epoch = _manualEpoch;
          final draft = eligible ? _webMediaDraft(submitUrl) : null;
          final task = ResolveTask(req: request, opts: opt);
          final magnet = Util.isMacos() &&
              submitUrl.toLowerCase().startsWith('magnet:?') &&
              _panelRequest?.browserOperationId == null &&
              !_pathPolicyOptIn;
          final signature = magnet ? _pathPreviewFingerprint() : null;
          final pending = _magnetResult;
          _magnetResult = null;
          _clearMagnetPreview();
          final ResolveResult rr;
          try {
            rr = pending ?? await (widget.taskResolver ?? resolve)(task);
          } catch (error) {
            if (magnet &&
                mounted &&
                snapshot != null &&
                snapshot.isCurrent &&
                epoch == _manualEpoch &&
                signature == _pathPreviewFingerprint() &&
                error.toString().contains('获取种子信息超时')) {
              _magnetOwner = snapshot;
              _magnetDraft = task;
              _magnetSignature = signature;
              _magnetNotice.value = '获取种子信息超时，请检查网络或稍后重试';
              return;
            }
            rethrow;
          }
          try {
            if (magnet &&
                (!mounted ||
                    epoch != _manualEpoch ||
                    snapshot != activeApiSnapshot ||
                    signature != _pathPreviewFingerprint())) return;
            _checkCaptureCompletion();
            if (draft != null && rr.httpInlineHtml && rr.id.isNotEmpty) {
              await _previewWebMedia(
                  request,
                  opt,
                  draft,
                  () => mounted &&
                      epoch == _manualEpoch &&
                      activeApiSnapshot == snapshot &&
                      _canPreviewWebMedia(_urlController.text.trim()) &&
                      _webMediaDraft(submitUrl) == draft,
                  snapshot,
                  page: rr);
              return;
            }
            await _showResolveDialog(rr);
          } finally {
            if (rr.id.isNotEmpty && parseProtocol(submitUrl) == Protocol.bt) {
              unawaited(_discardResolve(rr.id, snapshot));
            }
          }
        }
      }
    } catch (e) {
      final error = _captureCompletedDuringConfirm
          ? BrowserCaptureEnded(
              Get.find<AppController>().browserCaptureCompletionMessage)
          : e;
      if (error is BrowserCaptureEnded &&
          _panelRequest?.browserCapture == true) {
        _finishBrowserCapture(
            _panelRequest!.browserOperationId!, error.message);
      }
      _panelError.value = error.toString();
      if (!Util.isMacos()) showErrorMessage(error);
    } finally {
      if (_manualConfirmationEpoch == confirmation) {
        _manualConfirmationEpoch = null;
        _manualConfirmationStop = null;
      }
      if (confirmation == _confirmationEpoch) _releaseConfirmation();
    }
  }

  Future<void> _openPastedShare(String draft) async {
    final app = Get.find<AppController>();
    bool current() => mounted &&
        ModalRoute.of(context)?.isCurrent != false &&
        draft == _urlController.text &&
        !controller.isConfirming.value &&
        !controller.showAdvanced.value &&
        !_netdiskOpen.value &&
        _manualBatch == null &&
        _netdiskRequest.value == null &&
        _panelRequest == null &&
        _originalRequest == null &&
        app.pendingUpdateTask.value == null;
    if (_openingPastedShare || !current()) return;
    final shares = parseNetdiskInputs(draft);
    if (shares.length != 1 ||
        shares.single.source.shareId.isEmpty ||
        ordinaryNetdiskCompanionLinks(draft).isNotEmpty ||
        _expectedSha256Controller.text.trim().isNotEmpty) return;
    _openingPastedShare = true;
    _createdIds.clear();
    _panelError.value = null;
    MacPanel.cancelAutoHide();
    try {
      if (!await _ensureMacOnboarding() || !current()) return;
      if (await _showNetdisk(shares.single) &&
          mounted && draft == _urlController.text) {
        await _completeCreate();
      }
    } catch (error) {
      if (mounted) _panelError.value = error.toString();
    } finally {
      _openingPastedShare = false;
      if (mounted) _drainQueuedInputs();
    }
  }

  /// Returns true when this is a netdisk recovery, including cancellation.
  Future<bool> _showPendingNetdiskTask() async {
    final appController = Get.find<AppController>();
    final pending = appController.pendingUpdateTask.value;
    if (pending == null) return false;
    final api = netdiskApi ?? NetdiskApi();
    final snapshot = activeApiSnapshot;
    final task = await api.getTask(pending.id);
    if (task.meta.req.protocol != 'netdisk') return false;
    if (task.id != pending.id) return true;
    final list = Get.isRegistered<MacTaskListController>()
        ? Get.find<MacTaskListController>()
        : null;
    if (_netdiskOpen.value) return true;
    try {
      if (!canSyncTaskLogin(task) ||
          list?.recovery.blocksWrite(task) == true ||
          !identical(appController.pendingUpdateTask.value, pending)) {
        MacPanel.notice.value =
            (list?.recovery.stage(task) ?? RecoveryStage.rejected).label;
        return true;
      }
      final input = NetdiskInput.fromRequest(task.meta.req);
      final extra = task.meta.req.extra;
      final canCopy = Util.isMacos() &&
          input.source.provider == 'baidu' &&
          input.source.shareId.isNotEmpty &&
          extra is Map &&
          extra['deferred'] == true;
      Future<void> resumeOriginal([String? copySession]) async {
        if (snapshot?.isCurrent == false) {
          throw NetdiskException(
              'taskRecoveryRejected'.tr, 'recovery_rejected');
        }
        final current = await api.getTask(task.id);
        if (snapshot?.isCurrent == false ||
            !identical(appController.pendingUpdateTask.value, pending) ||
            current.id != task.id ||
            current.createdAt != task.createdAt ||
            !canSyncTaskLogin(current)) {
          throw NetdiskException(
              'taskRecoveryRejected'.tr, 'recovery_rejected');
        }
        if (copySession != null) {
          await api.authorizeBaiduCopy(copySession, [current.id]);
          if (snapshot?.isCurrent == false) {
            throw NetdiskException(
                'taskRecoveryRejected'.tr, 'recovery_rejected');
          }
        }
        if (list == null) {
          await api.continueTask(current.id);
          return;
        }
        final stage = await continueFailedTask(
            current, list.recovery, list.getTasksState,
            send: () => api.continueTask(current.id));
        if (stage != RecoveryStage.submitted) {
          throw NetdiskException(
              stage.label,
              stage == RecoveryStage.rejected
                  ? 'recovery_rejected'
                  : 'recovery_unconfirmed');
        }
      }

      final resumed = await _showNetdisk(input,
          options: Options.fromJson(task.meta.opts.toJson()),
          proxy: task.meta.req.proxy,
          onResume: () => resumeOriginal(),
          onResumeCopy: canCopy ? (session) => resumeOriginal(session) : null);
      if (resumed && mounted) {
        if (identical(appController.pendingUpdateTask.value, pending)) {
          appController.pendingUpdateTask.value = null;
        }
        if (Util.isMacos()) {
          if (_netdiskRequest.value != null) {
            _netdiskRequest.value = null;
            _urlController.clear();
            _originalRequest = null;
            _credentialOrigin = null;
            if (identical(MacPanel.incoming.value, _panelRequest)) {
              MacPanel.incoming.value = null;
            }
            _panelRequest = null;
          }
          MacPanel.notice.value = RecoveryStage.submitted.label;
        } else {
          await Get.rootDelegate.offNamed(Routes.TASK);
        }
      }
    } on NetdiskException {
      MacPanel.notice.value = 'taskRecoveryRejected'.tr;
    }
    return true;
  }

  Future<bool> _showNetdisk(NetdiskInput input,
      {Options? options,
      RequestProxy? proxy,
      Future<void> Function()? onResume,
      Future<void> Function(String sessionId)? onResumeCopy}) async {
    if (_netdiskOpen.value) return false;
    _netdiskOpen.value = true;
    if (Util.isMacos()) MacPanel.resize(700);
    try {
      final opts = options ?? Options(extra: parseReqOptsExtra());
      if (opts.path.isEmpty) opts.path = _pathController.text;
      final protected = _pathPolicyOptIn && onResume == null;
      if (protected && !await _requirePathCapability(PathCreateVariant.netdisk))
        return false;
      if (!mounted) return false;
      final pending = _manualBatch;
      final pendingPrepared = onResume == null &&
              pending?.input == _urlController.text.trim() &&
              (pending?.pathIntent != null) == protected
          ? pending?.netdiskPrepared
          : null;
      final snapshot = activeApiSnapshot;
      final legacyBatch = !Util.isMacos() && !protected && onResume == null &&
              snapshot?.taskBatchRoute?.supported != true
          ? LegacyNetdiskSubmission()
          : null;
      ScopedTaskBatchApi? preparationScope;
      Future<void> bindPreparation() async {
        if (snapshot == null ||
            !snapshot.isCurrent ||
            snapshot.taskBatchRoute?.supported != true) {
          throw const NetdiskException('当前连接无法确认网盘批次归属。', 'batch_not_sent');
        }
        try {
          final identity = await ScopedTaskBatchApi.readIdentity(snapshot);
          preparationScope = ScopedTaskBatchApi(snapshot: snapshot, identity: identity);
        } catch (_) {
          throw const NetdiskException('暂时无法确认网盘批次归属，请稍后重试。', 'batch_not_sent');
        }
      }
      return await showDialog<bool>(
            context: context,
            barrierColor: Colors.black.withValues(alpha: MacColors.of(context).dark ? .44 : .24),
            barrierDismissible: false,
            builder: (_) => NetdiskView(
                input: input,
                options: opts,
                proxy: onResume != null
                    ? proxy
                    : _netdiskRequest.value?.proxy ?? parseProxy(),
                api: netdiskApi,
                browserTool: netdiskBrowserTool,
                pathIntent: protected ? _pathIntent : null,
                beforePrepare: onResume == null && legacyBatch == null
                    ? bindPreparation
                    : null,
                submitPrepared: protected
                    ? (prepared, intent) => _submitNetdiskPrepared(prepared,
                        preparationScope: preparationScope,
                        pathRequest: HttpPathCreateRequest.netdisk(
                            reqs: prepared.reqs,
                            batchId: prepared.batchId,
                            pathIntent: HttpPathIntent(
                                path: intent.path, origin: intent.wireOrigin)))
                    : null,
                submitBatch: protected || onResume != null
                    ? null
                    : legacyBatch?.submitOrQuery ??
                        (prepared) => _submitNetdiskPrepared(prepared,
                            preparationScope: preparationScope),
                pendingPrepared: pendingPrepared,
                onResume: onResume,
                onResumeCopy: onResumeCopy),
          ) ==
          true;
    } finally {
      _netdiskOpen.value = false;
      if (mounted) setState(() {});
    }
  }

  // Every Finder member has its own preview and selection. A failed parse
  // must not cause a successful sibling to be submitted again.
  Future<void> _submitTorrentFiles(List<String> urls, Options opts) async {
    final snapshot = activeApiSnapshot;
    final signature = _pathPreviewFingerprint();
    final direct = controller.directDownload.value;
    bool current() =>
        mounted &&
        activeApiSnapshot == snapshot &&
        signature == _pathPreviewFingerprint();
    final remaining = <String>[], issues = <String>[];
    for (final (index, url) in urls.indexed) {
      if (!current()) return;
      final number = index + 1;
      String? preview;
      var submitted = false;
      try {
        final task = ResolveTask(
            req: _requestForUrl(url), opts: Options.fromJson(opts.toJson()));
        final rr = await (widget.taskResolver ?? resolve)(task);
        preview = rr.id;
        if (!current()) return;
        if (preview.isEmpty || rr.res.files.isEmpty) {
          throw const FormatException();
        }
        if (!direct) {
          final members = [
            for (final (i, file) in rr.res.files.indexed)
              (index: i, relativePath: path.join(file.path, file.name))
          ];
          final selected = await _chooseMembers(
              members, members.map((m) => m.index).toSet(),
              sizes: [for(final file in rr.res.files) file.size],
              title: '选择文件 · $number/${urls.length}  ${rr.res.name}');
          if (!current()) return;
          if (selected == null || selected.isEmpty) {
            remaining.add(url);
            issues.add('第 $number 项已跳过');
            continue;
          }
          task.opts!.selectFiles = selected;
        }
        submitted = true;
        await _createTask(CreateTask(rid: preview, opts: task.opts));
      } catch (_) {
        if (!submitted) remaining.add(url);
        issues.add(submitted
            ? '第 $number 项提交结果待核对，请查看任务列表'
            : '第 $number 项无法解析，请核对种子文件');
      } finally {
        if (preview != null && preview.isNotEmpty) {
          unawaited(_discardResolve(preview, snapshot));
        }
      }
    }
    if (!current()) return;
    if (issues.isEmpty) {
      await _completeCreate();
      return;
    }
    final count = _createdIds.length;
    _createdIds.clear();
    _originalRequest = null;
    if (identical(MacPanel.incoming.value, _panelRequest)) {
      MacPanel.incoming.value = null;
    }
    _panelRequest = null;
    _urlController.text = remaining.join('\n');
    _panelError.value = '已创建 $count/${urls.length} 项。\n${issues.join('；')}';
    if (Get.isRegistered<MacTaskListController>()) {
      Get.find<MacTaskListController>().getTasksState();
    }
  }

  Future<List<int>?> _chooseMembers(
          List<({int index, String relativePath})> members, Set<int> selected,
          {String? title, List<int>? sizes}) =>
      MacPanel.transient(() => showDialog<List<int>>(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    key: const ValueKey('path-native-file-selection'),
                    backgroundColor: MacColors.of(context).cardGlass,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                    title: Column(crossAxisAlignment: CrossAxisAlignment.start, children:[
                      Text(title ?? 'selectFile'.tr,maxLines:1,overflow:TextOverflow.ellipsis),
                      const SizedBox(height:6),
                      Text(['已选 ${selected.length} / ${members.length}',
                        if(sizes!=null && selected.isNotEmpty)
                          selected.any((index)=>sizes[index]<=0) ? '部分大小未知' :
                            Util.fmtByte(selected.fold<int>(0,(sum,index)=>sum+sizes[index])),
                      ].join(' · '),style:TextStyle(fontSize:12,color:MacColors.of(context).secondary,
                        fontFeatures:const [FontFeature.tabularFigures()])),
                    ]),
                    content: SizedBox(
                        width: 500,
                        height: 360,
                        child: ListView.builder(
                            itemCount: members.length,
                            itemBuilder: (context, index) {
                              final member = members[index];
                              return CheckboxListTile(
                                  key: ValueKey('path-member-${member.index}'),
                                  secondary: MacFileIcon(name:member.relativePath,size:24),
                                  title: Text(member.relativePath,maxLines:1,overflow:TextOverflow.ellipsis),
                                  subtitle: sizes==null || sizes[member.index]<=0 ? null : Text(Util.fmtByte(sizes[member.index])) ,
                                  value: selected.contains(member.index),
                                  onChanged: (value) => update(() {
                                        if (value == true) {
                                          selected.add(member.index);
                                        } else {
                                          selected.remove(member.index);
                                        }
                                      }));
                            })),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: Text('cancel'.tr)),
                      TextButton(
                          onPressed: selected.isEmpty
                              ? null
                              : () => Navigator.pop(
                                  dialogContext, selected.toList()..sort()),
                          child: Text('confirm'.tr)),
                    ],
                  ))));

  Future<List<int>?> _selectPathMembers(List<String> urls, Options opts) async {
    final snapshot = activeApiSnapshot;
    if (snapshot?.taskBatchRoute?.supported != true || urls.length != 1) {
      _manualNotice.value = 'httpPathUnavailable'.tr;
      return null;
    }
    final epoch = _manualEpoch, draft = _pathDraftEpoch;
    final fingerprint = _pathPreviewFingerprint();
    bool current() =>
        mounted &&
        epoch == _manualEpoch &&
        draft == _pathDraftEpoch &&
        snapshot!.isCurrent &&
        fingerprint == _pathPreviewFingerprint();
    setState(() => _manualBusy = true);
    _manualNotice.value = 'pathLoadingMembers'.tr;
    try {
      final request = HttpPathCreateRequest(_manualPayload(urls, opts),
          pathIntent: HttpPathIntent(
              path: _pathIntent.path, origin: _pathIntent.wireOrigin),
          variant: PathCreateVariant.bt);
      final identity = await ScopedTaskBatchApi.readIdentity(snapshot!);
      if (!current()) return null;
      final bound =
          HttpPathApi(snapshot: snapshot, identity: identity, request: request);
      if (!await bound.supported()) {
        if (current()) _manualNotice.value = 'httpPathUnavailable'.tr;
        return null;
      }
      if (!current()) return null;
      final operation = TaskBatchOperationRef(
          namespace: TaskBatchOperationRef.namespaceV1,
          operationId:
              'preview-${List.generate(16, (_) => math.Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}');
      final preview = await bound.preview(operation);
      if (!current()) return null;
      final selected =
          preview.members.where((m) => m.selected).map((m) => m.index).toSet();
      final indices = await _chooseMembers([
        for (final m in preview.members)
          (index: m.index, relativePath: m.relativePath)
      ], selected);
      if (!current()) return null;
      if (indices == null) {
        _manualNotice.value = null;
        return null;
      }
      final same = await bound.stillSameDataset();
      if (!current()) return null;
      if (!same) {
        _manualNotice.value = 'httpPathUnavailable'.tr;
        return null;
      }
      _manualNotice.value = null;
      return indices;
    } catch (_) {
      if (current()) _manualNotice.value = 'httpPathPreviewFailed'.tr;
      return null;
    } finally {
      if (mounted && epoch == _manualEpoch) setState(() => _manualBusy = false);
    }
  }

  Future<bool> _requirePathCapability(PathCreateVariant variant) async {
    final snapshot = activeApiSnapshot;
    if (snapshot?.taskBatchRoute?.supported != true) {
      _manualNotice.value = 'httpPathUnavailable'.tr;
      return false;
    }
    final epoch = _pathDraftEpoch;
    try {
      final identity = await ScopedTaskBatchApi.readIdentity(snapshot!);
      final supported = await HttpPathApi.supportedFor(
          snapshot: snapshot, identity: identity, variant: variant);
      if (!mounted || epoch != _pathDraftEpoch || !snapshot.isCurrent)
        return false;
      if (supported) return true;
    } catch (_) {}
    _manualNotice.value = 'httpPathUnavailable'.tr;
    return false;
  }

  Future<List<String>> _submitNetdiskPrepared(NetdiskPrepared prepared,
      {HttpPathCreateRequest? pathRequest,
      ScopedTaskBatchApi? preparationScope}) async {
    final existing = _manualBatch;
    if (existing != null &&
        (existing.netdiskPrepared?.batchId != prepared.batchId ||
            existing.operation.operationId != prepared.operationId ||
            (existing.api is HttpPathApi) != (pathRequest != null))) {
      throw const NetdiskException(
          '请先查询原批次。', 'query_required');
    }
    _manualNotice.value = null;
    await _submitManualBatch(const [], Options(),
        preparedRequest: pathRequest,
        previewBatch: CreateTaskBatch.fromJson({'reqs': prepared.reqs}),
        operationId: prepared.operationId,
        netdiskPrepared: prepared,
        preparationScope: preparationScope,
        protocolDialog: true);
    if (existing == null &&
        _manualBatch?.sent == true &&
        _manualBatch?.conflicted == false &&
        (_manualBatch?.lastReply?.requiresQuery ?? true)) {
      await _queryManualBatch();
    }
    final attempt = _manualBatch;
    final reply = attempt?.lastReply;
    if (attempt?.netdiskPrepared?.batchId == prepared.batchId &&
        attempt!.conflicted == false &&
        attempt.api.snapshot.isCurrent &&
        attempt.pathDraftEpoch == _pathDraftEpoch &&
        reply != null &&
        !reply.requiresQuery &&
        reply.createdTaskIds.length == prepared.reqs.length &&
        reply.receipt?.failedCount == 0) {
      final ids = reply.createdTaskIds;
      _createdIds.addAll(ids);
      _manualBatch = null;
      _manualNotice.value = null;
      return ids;
    }
    throw NetdiskException(_manualNotice.value ?? 'queryOriginalBatch'.tr,
        attempt?.netdiskPrepared == null ? 'batch_not_sent' : 'query_required',
        {'taskIds': reply?.createdTaskIds ?? const []});
  }

  /// Shows a dialog to ask if user wants to update pending task or create new
  /// Returns true to update, false to create new, null if cancelled
  Future<bool?> _showPendingUpdateDialog(String taskId, String taskName) async {
    return showDialog<bool>(
      context: Get.context!,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('pendingUpdateFound'.tr),
        content: Text('pendingUpdateConfirm'.trParams({'name': taskName})),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(null),
            child: Text('cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('pendingUpdateNo'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('pendingUpdateYes'.tr),
          ),
        ],
      ),
    );
  }

  /// Updates the pending task with new URL and headers
  Future<void> _updatePendingTask(String taskId, String newUrl) async {
    try {
      // Build headers from current form
      final headers = <String, String>{};
      for (final c in _httpHeaderControllers) {
        final key = c.name.text.trim();
        final value = c.value.text.trim();
        if (key.isNotEmpty) {
          headers[key] = value;
        }
      }

      // Build ReqExtraHttp
      final reqExtra = ReqExtraHttp(header: headers);

      // Create patch request
      final patchData = ResolveTask(
        req: Request(
          url: newUrl,
          extra: reqExtra.toJson(),
          proxy: parseProxy(),
          skipVerifyCert: _skipVerifyCertController.value,
        ),
      );

      await patchTask(taskId, patchData);
      await continueTask(taskId);

      // Clear pending update state
      final appController = Get.find<AppController>();
      appController.pendingUpdateTask.value = null;

      _completeCreate();
    } catch (e) {
      showErrorMessage(e);
    }
  }

  RequestProxy? parseProxy() {
    if (controller.proxyConfig.value?.mode == RequestProxyMode.custom) {
      return RequestProxy()
        ..mode = RequestProxyMode.custom
        ..scheme = controller.proxyConfig.value?.scheme ?? 'http'
        ..host = "${_proxyIpController.text}:${_proxyPortController.text}"
        ..usr = _proxyUsrController.text
        ..pwd = _proxyPwdController.text;
    }
    return controller.proxyConfig.value;
  }

  Object? parseReqExtra(String url) {
    Object? reqExtra;
    final protocol = parseProtocol(url);
    switch (protocol) {
      case Protocol.http:
        final header = Map<String, String>.fromEntries(_httpHeaderControllers
            .map((e) => MapEntry(e.name.text, e.value.text)));
        header.removeWhere(
            (key, value) => key.trim().isEmpty || value.trim().isEmpty);
        if (header.isNotEmpty) {
          reqExtra = ReqExtraHttp()..header = header;
        }
        break;
      case Protocol.bt:
        if (_btTrackerController.text.trim().isNotEmpty) {
          reqExtra = ReqExtraBt()
            ..trackers = Util.textToLines(_btTrackerController.text);
        }
        break;
      case Protocol.ed2k:
      case Protocol.netdisk:
      case Protocol.media:
      case null:
        break;
    }
    return reqExtra;
  }

  Object? parseReqOptsExtra() {
    return OptsExtraHttp()
      ..connections = int.tryParse(_connectionsController.text) ?? 0
      ..autoTorrent = _autoTorrentController.value
      ..deleteTorrentAfterDownload = _deleteTorrentAfterDownloadController.value
      ..autoExtract = _autoExtractController.value
      ..archivePassword = _archivePasswordController.text
      ..deleteAfterExtract = _deleteAfterExtractController.value ?? false;
  }

  String _hitText() {
    return 'downloadLinkHit'.trParams({
      'append':
          Util.isDesktop() || Util.isWeb() ? 'downloadLinkHitDesktop'.tr : '',
    });
  }

  Future<void> _showResolveDialog(ResolveResult rr) async {
    if (Util.isMacos() &&
        rr.res.files.length == 1 &&
        parseProtocol(_urlController.text.trim()) == Protocol.http) {
      final file = rr.res.files.single;
      if (rr.id.isNotEmpty) {
        await _createTask(CreateTask(
            rid: rr.id,
            opts: Options(
                name: _renameController.text,
                path: _pathController.text,
                selectFiles: [0],
                extra: parseReqOptsExtra())));
      } else if (file.req != null) {
        await _createTask(CreateTask(
            req: file.req,
            opts: Options(
                name: file.name,
                path: path.join(_pathController.text, rr.res.name, file.path),
                selectFiles: [],
                extra: parseReqOptsExtra())));
      } else {
        throw StateError('解析结果缺少下载来源');
      }
      await _completeCreate();
      return;
    }
    if (Util.isMacos()) MacPanel.resize(700);
    final createFormKey = GlobalKey<FormState>();
    final downloadController = RoundedLoadingButtonController();
    return showDialog<void>(
        context: Get.context!,
        barrierDismissible: false,
        builder: (dialogContext) {
          if (_confirmingCapture != null) {
            _captureResolveRoute = ModalRoute.of(dialogContext);
          }
          return AlertDialog(
            title: rr.res.name.isEmpty ? null : Text(rr.res.name),
            content: Builder(
              builder: (context) {
                // Get available height and width of the build area of this widget. Make a choice depending on the size.
                var height = MediaQuery.of(context).size.height;
                var width = MediaQuery.of(context).size.width;

                return SizedBox(
                  height: height * 0.75,
                  width: width,
                  child: Form(
                      key: createFormKey,
                      autovalidateMode: AutovalidateMode.always,
                      child: FileTreeView(
                        files: rr.res.files,
                        initialValues: rr.res.files.asMap().keys.toList(),
                        onSelectionChanged: (List<int> values) {
                          controller.selectedIndexes.value = values;
                        },
                      )),
                );
              },
            ),
            actions: [
              ConstrainedBox(
                constraints: BoxConstraints.tightFor(
                  width: Get.theme.buttonTheme.minWidth,
                  height: Get.theme.buttonTheme.height,
                ),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(shape: const StadiumBorder())
                      .copyWith(
                          backgroundColor: MaterialStateProperty.all(
                              Get.theme.colorScheme.background)),
                  onPressed: () {
                    Get.back();
                  },
                  child: Text('cancel'.tr),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints.tightFor(
                  width: Get.theme.buttonTheme.minWidth,
                  height: Get.theme.buttonTheme.height,
                ),
                child: RoundedLoadingButton(
                    color: Get.theme.colorScheme.secondary,
                    onPressed: () async {
                      try {
                        downloadController.start();
                        if (controller.selectedIndexes.isEmpty) {
                          showMessage('tip'.tr, 'noFileSelected'.tr);
                          return;
                        }
                        final optExtra = parseReqOptsExtra();
                        if (createFormKey.currentState!.validate()) {
                          if (rr.id.isEmpty) {
                            // from extension resolve result
                            final reqs =
                                controller.selectedIndexes.map((index) {
                              final file = rr.res.files[index];
                              return CreateTaskBatchItem(
                                  req: file.req!..proxy = parseProxy(),
                                  opts: Options(
                                      name: file.name,
                                      path: path.join(_pathController.text,
                                          rr.res.name, file.path),
                                      selectFiles: [],
                                      extra: optExtra));
                            }).toList();
                            await _createBatch(CreateTaskBatch(reqs: reqs));
                          } else {
                            await _createTask(CreateTask(
                                rid: rr.id,
                                opts: Options(
                                    name: _renameController.text,
                                    path: _pathController.text,
                                    selectFiles: controller.selectedIndexes,
                                    extra: optExtra)));
                          }
                          Get.back();
                          _completeCreate();
                        }
                      } catch (e) {
                        showErrorMessage(e);
                      } finally {
                        downloadController.reset();
                      }
                    },
                    controller: downloadController,
                    child: Text(
                      'download'.tr,
                      // style: controller.selectedIndexes.isEmpty
                      //     ? Get.textTheme.disabled
                      //     : Get.textTheme.titleSmall
                    )),
              ),
            ],
          );
        }).whenComplete(() => _captureResolveRoute = null);
  }

  Widget _buildCategorySelector(AppController appController) {
    final categories =
        appController.downloaderConfig.value.extra.downloadCategories
            .where((c) => !c.isDeleted) // Filter out deleted categories
            .toList();
    if (categories.isEmpty) {
      return const SizedBox.shrink();
    }

    // Helper to get display name
    String getCategoryDisplayName(DownloadCategory category) {
      if (category.nameKey != null && category.nameKey!.isNotEmpty) {
        return category.nameKey!.tr;
      }
      return category.name;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Text(
            'selectCategory'.tr,
            style: TextStyle(
              color: Get.theme.hintColor,
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: categories.map((category) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() => _setDraftPath(
                            renderPathPlaceholders(category.path),
                            PathOrigin.manualCategory));
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                      ),
                      child: Text(
                        getCategoryDisplayName(category),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
