import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../../api/model/options.dart';
import '../../../../api/model/request.dart';
import '../../../../api/netdisk.dart';
import '../../../../macos/mac_widgets.dart';
import '../../../../macos/mac_glass.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../../../macos/mac_panel.dart';
import '../../../../util/browser_profile_access.dart';
import '../../../../util/netdisk_browser.dart';
import '../../../../util/netdisk_sync.dart';
import '../../../views/directory_selector.dart';
import 'create_path_intent.dart';

/// A foreground, cancellable confirmation. Nothing is saved to configuration
/// or ordinary URL history, and preparing a batch requires an explicit click.
class NetdiskView extends StatefulWidget {
  final NetdiskInput input;
  final Options options;
  final RequestProxy? proxy;
  final NetdiskApi? api;
  final NetdiskBrowserTool? browserTool;
  final Duration pollInterval;
  final PathIntent? pathIntent;
  final Future<void> Function()? beforePrepare;
  final Future<List<String>> Function(NetdiskPrepared, PathIntent)?
      submitPrepared;
  final Future<List<String>> Function(NetdiskPrepared)? submitBatch;
  final NetdiskPrepared? pendingPrepared;
  final NetdiskAccountConnection? reconnectAccount;

  /// After browser capture, continue the original task without preparing a
  /// batch or listing files against a source whose file may be transferred.
  final Future<void> Function()? onResume;
  final Future<void> Function(String sessionId)? onResumeCopy;
  const NetdiskView(
      {super.key,
      required this.input,
      required this.options,
      this.proxy,
      this.api,
      this.browserTool,
      this.onResume,
      this.onResumeCopy,
      this.pathIntent,
      this.beforePrepare,
      this.submitPrepared,
      this.submitBatch,
      this.pendingPrepared,
      this.reconnectAccount,
      this.pollInterval = const Duration(seconds: 2)});

  @override
  State<NetdiskView> createState() => _NetdiskViewState();
}

class _NetdiskViewState extends State<NetdiskView> {
  late final NetdiskApi _api = widget.api ?? NetdiskApi();
  late final NetdiskBrowserTool _browserTool =
      widget.browserTool ?? NetdiskBrowserTool();
  late final TextEditingController _path =
      TextEditingController(text: widget.options.path);
  late PathIntent _pathIntent = widget.pathIntent ??
      PathIntent(path: widget.options.path, origin: PathOrigin.unknown);
  int _pathRevision = 0;
  late NetdiskPrepared? _preparedBatch = widget.pendingPrepared;

  ValueChanged<String> _directoryPicked() {
    final generation = _generation, revision = _pathRevision;
    return (path) {
      if (!_active ||
          _locked ||
          generation != _generation ||
          revision != _pathRevision) {
        return;
      }
      setState(() {
        _path.text = path;
        _pathIntent = PathIntent(path: path, origin: PathOrigin.userSelected);
        ++_pathRevision;
      });
    };
  }

  void _pathEdited(String path) {
    if (!_active || _locked) return;
    setState(() {
      _pathIntent = PathIntent(path: path, origin: PathOrigin.userSelected);
      ++_pathRevision;
    });
  }

  late NetdiskSource _source = widget.input.source;
  late String _sessionId = _resumeOnly ? '' : widget.input.sessionId;
  late bool _showBrowserSetup = _resumeOnly ||
      _reconnectOnly ||
      (_sessionId.isEmpty && _source.shareId.isEmpty);
  late List<NetdiskFile> _files = List.of(widget.input.files);
  final _selected = <String, NetdiskFile>{};
  final _directories = <(NetdiskSource, String)>[];
  List<NetdiskBrowser> _browsers = [];
  NetdiskBrowser? _browser;
  NetdiskBrowserProfile? _profile;
  String _providerName = '';
  String _nextPage = '';
  String _title = '';
  String? _error;
  String? _notice;
  String? _browserDiscoveryError;
  bool _serviceLoading = false;
  bool _discovering = false;
  NetdiskSync? _sync;
  Timer? _pollTimer;
  int _pollFailures = 0;
  int _generation = 0;
  bool _loading = false;
  bool _submitting = false;
  bool _waiting = false;
  bool _guestListing = false;
  late bool _showProfileDetails = !_reconnectOnly && _source.shareId.isEmpty;
  bool _resumeUnconfirmed = false;
  bool _closed = false;
  final _pageCursors = <String>{};
  // Persistent account options and observed status for Baidu/Quark pilot.
  late bool _supportsPersistentAccount =
      const {'baidu', 'quark'}.contains(widget.input.source.provider);
  late bool _rememberAccount =
      const {'baidu', 'quark'}.contains(widget.input.source.provider);
  late bool _supportsTemporaryTransfer =
      const {'baidu', 'quark'}.contains(widget.input.source.provider);
  bool _allowTemporaryTransfer = false;
  bool? _transferDefault;
  bool _ownedShare = false;
  bool _savingChoice = false;
  bool _choiceEdited = false;
  NetdiskAccountConnection? _repairAccount;
  String? _unavailableDefault;
  String? _replacementId;

  Future<void> _useForNewDownloads() async {
    final id = _replacementId;
    if (_locked || id == null || id != _accountConnectionId) return;
    final generation = _generation;
    setState(() {
      _savingChoice = true;
      _error = null;
    });
    try {
      final saved = await _api.setDefaultAccount(id);
      if (!_active || generation != _generation || id != _accountConnectionId) return;
      if (saved.provider != _source.provider || saved.id != id || !saved.isDefault) {
        throw const NetdiskException('默认账号未确认', 'account_changed');
      }
      setState(() {
        _unavailableDefault = null;
        _replacementId = null;
        _notice = '已设为新下载的默认账号，原任务仍使用原账号。';
      });
    } catch (_) {
      if (_active && generation == _generation) {
        setState(() => _error = '无法确认默认账号，请在设置中核对。本次仍可继续下载。');
      }
    } finally {
      if (_active) setState(() => _savingChoice = false);
    }
  }

  bool get _showTransferChoice =>
      !_resumeOnly && !_reconnectOnly && !_ownedShare &&
      _source.shareId.isNotEmpty && _sessionId.isNotEmpty &&
      _selected.isNotEmpty && _supportsTemporaryTransfer;

  late String _accountConnectionId = widget.input.accountConnectionId;
  String? get _reconnectId =>
      (widget.reconnectAccount ?? _repairAccount)?.id ??
      (_resumeOnly && _source.provider == 'baidu' &&
          widget.input.accountConnectionId.isNotEmpty
          ? widget.input.accountConnectionId : null);
  String _accountDisplayName = '';
  String _accountStatus = '';
  bool _accountRemembered = false;
  bool _needsPasscodeInput = false;
  bool _loginExpired = false;
  final _passcodeController = TextEditingController();
  String? _prepareOperationId;
  String _prepareSignature = '';

  bool get _active => mounted && !_closed;
  bool get _resumeOnly => widget.onResume != null;
  bool get _reconnectOnly => widget.reconnectAccount != null;
  bool get _locked =>
      _loading ||
      _savingChoice ||
      _waiting ||
      _submitting ||
      _preparedBatch != null ||
      _resumeUnconfirmed;

  @override
  void initState() {
    super.initState();
    for (final file in _files) {
      _selected[file.key] = file;
    }
    _providerName = netdiskProviders[_source.provider] ?? '网盘';
    _loadServiceInfo();
    if (_showBrowserSetup) _loadBrowsers();
    if (!_resumeOnly && !_reconnectOnly && _preparedBatch == null &&
        _files.isEmpty &&
        (_sessionId.isNotEmpty || _source.shareId.isNotEmpty)) {
      _load();
    }
  }

  void _openBrowserSetup() {
    if (!_active || _showBrowserSetup) return;
    setState(() => _showBrowserSetup = true);
    if (_browsers.isEmpty) _loadBrowsers();
  }

  bool _needsBrowserSync(Object error) =>
      error is NetdiskException &&
      const {
        'login_required',
        'expired',
        'password_required',
        'keychain_locked',
        'account_changed',
        'verification_required'
      }.contains(error.reasonCode);

  Future<void> _loadServiceInfo() async {
    // Independent metadata failures must not hide a captured selection.
    if (!_active || _serviceLoading) return;
    setState(() => _serviceLoading = true);
    try {
      final providers = await _api.providers();
      if (!_active) return;
      setState(() {
        _notice = '当前下载服务不支持$_providerName，请检查服务版本。';
        for (final info in providers) {
          if (info.id == _source.provider) {
            _providerName = info.name;
            if (info.capabilities != null) {
              _supportsPersistentAccount = info.capabilities!.persistentAccount;
              _supportsTemporaryTransfer = info.capabilities!.autoTransfer;
            }
            _notice = null;
          }
        }
      });
    } catch (e) {
      if (_active) setState(() => _notice = _message(e));
    } finally {
      if (_active) setState(() => _serviceLoading = false);
    }
  }

  Future<void> _loadBrowsers() async {
    if (!_active || _discovering) return;
    setState(() => _discovering = true);
    try {
      final includeProfiles = _showProfileDetails;
      final browsers =
          await _browserTool.browsers(includeProfiles: includeProfiles);
      if (!_active) return;
      setState(() {
        final previousApplication = _browser?.application;
        final previousDirectory = _profile?.directory;
        _browsers = browsers;
        _browser = null;
        _profile = null;
        _browserDiscoveryError = null;
        for (final browser in browsers) {
          if (browser.application == previousApplication) _browser = browser;
        }
        if (includeProfiles) {
          _browser ??= browsers.where((b) => b.profiles.isNotEmpty).firstOrNull;
        }
        final preferred = (_repairAccount ?? widget.reconnectAccount)
            ?.preferredBrowser.toLowerCase();
        if (_browser == null && preferred != null && preferred.isNotEmpty) {
          _browser = browsers.where((b) =>
              b.name.toLowerCase().contains(preferred)).firstOrNull;
        }
        _browser ??= browsers.firstOrNull;
        if (includeProfiles) {
          for (final profile
              in _browser?.profiles ?? <NetdiskBrowserProfile>[]) {
            if (profile.directory == previousDirectory) _profile = profile;
          }
          _profile ??= _browser?.profiles.firstOrNull;
        }
      });
    } catch (e) {
      if (_active) setState(() => _browserDiscoveryError = _message(e));
    } finally {
      if (_active) setState(() => _discovering = false);
    }
  }

  void _openProfileDetails() {
    if (!_active || _locked || _discovering) return;
    setState(() => _showProfileDetails = true);
    _loadBrowsers();
  }

  String _message(Object error) {
    if (_resumeOnly) return 'taskRecoveryDriveSyncFailed'.tr;
    if (error is NetdiskException) {
      if (['login_required', 'expired', 'invalid_context']
          .contains(error.reasonCode)) {
        return '${error.message}。请在原网盘页面登录同一账号，再点“重新同步登录”。';
      }
      if (['helper_missing', 'unsupported_browser']
          .contains(error.reasonCode)) {
        return '请在所选浏览器个人资料中启用 kownload 网页助手，再回到原网盘页面同步。';
      }
      return error.message;
    }
    return '网盘请求失败，请重试或重新同步原页面。';
  }

  Future<void> _showTransfers() async {
    try {
      final records = await _api.transfers();
      if (!mounted || _closed) return;
      await showDialog<void>(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    backgroundColor: MacColors.of(context).cardGlass,
                    title: const Text('临时转存记录',style:TextStyle(fontSize:14)),
                    content: SizedBox(
                        width: 390,
                        height: records.isEmpty ? 56 : math.min(300.0, 84.0*records.length),
                        child: records.isEmpty
                            ? const Center(child: Text('暂无临时转存'))
                            : ListView(
                                children: records.map((record) {
                                final state = record['state'] as String? ?? '';
                                final remaining =
                                    (record['remaining'] as List? ?? []).length;
                                final files =
                                    (record['files'] as List? ?? []).length;
                                final message =
                                    record['message'] as String? ?? '';
                                final pendingTasks =
                                    record['pendingTasks'] is Map
                                        ? (record['pendingTasks'] as Map)
                                        : const {};
                                return ListTile(
                                    title: Text(
                                        '${netdiskProviders[record['provider']] ?? '网盘'} · $files 个文件'),
                                    subtitle: Text(state == 'cleaned'
                                        ? '下载完成，副本已清理'
                                        : state == 'transfer_failed' &&
                                                pendingTasks.isNotEmpty
                                            ? '转存结果待核对（${pendingTasks.length} 项进行中）'
                                            : state == 'transfer_failed' && files == 0
                                                ? '尚未确认生成副本，已保留转存记录'
                                                : remaining > 0
                                                    ? '还有 $remaining 项未完成，副本继续保留'
                                                    : message.isNotEmpty
                                                        ? message
                                                        : '下载完成，可清理副本'),
                                    trailing: state == 'cleaned'
                                        ? const Icon(CupertinoIcons.check_mark,
                                            color: Colors.green)
                                        : state == 'transfer_failed' &&
                                                pendingTasks.isNotEmpty
                                            ? TextButton(
                                                onPressed: () async {
                                                  try {
                                                    final updated = await _api
                                                        .reconcileTransfer(
                                                            record['batchId']
                                                                as String);
                                                    if (dialogContext.mounted) {
                                                      update(() {
                                                        record.addAll(updated);
                                                      });
                                                    }
                                                  } catch (e) {
                                                    if (dialogContext.mounted) {
                                                      update(() {
                                                        record['message'] =
                                                            _message(e);
                                                      });
                                                    }
                                                  }
                                                },
                                                child: const Text('核对转存'))
                                            : remaining > 0 || state == 'transfer_failed'
                                                ? null
                                                : TextButton(
                                                    onPressed: () async {
                                                      try {
                                                        await _api.cleanup(
                                                            record['batchId']
                                                                as String);
                                                        if (dialogContext
                                                            .mounted) {
                                                          update(() {
                                                            record['state'] =
                                                                'cleaned';
                                                            record['message'] =
                                                                '';
                                                          });
                                                        }
                                                      } catch (e) {
                                                        if (dialogContext
                                                            .mounted) {
                                                          update(() {
                                                            record['message'] =
                                                                _message(e);
                                                          });
                                                        }
                                                      }
                                                    },
                                                    child: const Text('重试清理')));
                              }).toList())),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: const Text('关闭'))
                    ],
                  )));
    } catch (e) {
      if (_active) setState(() => _error = _message(e));
    }
  }

  Future<void> _saveTransferChoice(bool allow) async {
    if (_locked || _transferDefault == null || _accountConnectionId.isEmpty) return;
    final id = _accountConnectionId;
    setState(() {
      _savingChoice = true;
      _error = null;
    });
    try {
      final saved = await _api.setAccountTransferPolicy(id, allow);
      if (!_active || id != _accountConnectionId) return;
      if (saved.id != id || saved.provider != _source.provider ||
          saved.transferDefault != allow) {
        throw const NetdiskException('未确认账号偏好，请刷新列表。', 'account_changed');
      }
      setState(() => _transferDefault = allow);
    } catch (e) {
      if (_active) setState(() => _error = '未能确认默认设置，请刷新列表后重试。');
    } finally {
      if (_active) setState(() => _savingChoice = false);
    }
  }

  // Only retry a read and only on the exact saved connection. A prepared
  // operation is never replayed here.
  Future<NetdiskListing> _readListing(NetdiskSource source, String cursor) async {
    final id = _accountConnectionId;
    final session = _sessionId;
    Future<NetdiskListing> read(String sessionId) => _api.list(
        source, sessionId, cursor: cursor,
        accountConnectionId: id.isEmpty ? null : id, proxy: widget.proxy);
    try {
      return await read(session);
    } on NetdiskException catch (e) {
      if (!_active || session.isEmpty || id.isEmpty || !_accountRemembered ||
          !const {'expired', 'login_required'}.contains(e.reasonCode)) {
        rethrow;
      }
      final fresh = await read('');
      if (fresh.accountConnectionId != id || fresh.sessionId.isEmpty) {
        throw const NetdiskException('未能恢复原账号，请重新连接。', 'account_changed');
      }
      return fresh;
    }
  }

  Future<void> _offerLoginRepair(Object error, int generation) async {
    if (!_active || generation != _generation) return;
    NetdiskAccountConnection? account;
    String? unavailable;
    if (_supportsPersistentAccount && error is NetdiskException &&
        const {'keychain_locked', 'expired', 'login_required', 'account_changed'}
            .contains(error.reasonCode)) {
      try {
        final accounts = (await _api.accounts())
            .where((a) => a.provider == _source.provider).toList();
        final matches = accounts.where((a) => _accountConnectionId.isNotEmpty
            ? a.id == _accountConnectionId
            : a.isDefault || accounts.length == 1).toList();
        if (matches.length == 1 && matches.single.identityVerified) {
          account = matches.single;
        } else if (!_resumeOnly && !_reconnectOnly && matches.length == 1 &&
            matches.single.isDefault && !matches.single.identityVerified) {
          unavailable = matches.single.id;
        }
      } catch (_) {
        // Browser sign-in remains available on older services.
      }
    }
    if (!_active || generation != _generation) return;
    setState(() {
      _repairAccount = account;
      _unavailableDefault = unavailable;
      _replacementId = null;
      if (unavailable != null) {
        _error = '无法核实旧默认账号。请同步浏览器登录，新连接不会接管旧任务。';
      }
      if (account != null) {
        final name = account.displayName.isEmpty ? '原账号' : account.displayName;
        _error = '请重新连接「$name」。已选文件和保存位置会保留。';
      }
    });
    _openBrowserSetup();
  }

  Future<void> _load(
      {String cursor = '',
      NetdiskSource? directory,
      String? directoryName,
      bool back = false, int? ancestor}) async {
    if (_resumeOnly || !_active || _loading || _submitting || _waiting) return;
    final source = directory ?? _source;
    final tryReuse = _sessionId.isEmpty;
    final generation = _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final listing = await _readListing(source, cursor);
      if (!_active || generation != _generation) return;
      if (listing.source.provider != source.provider ||
          (source.shareId.isNotEmpty &&
              listing.source.shareId != source.shareId)) {
        throw const NetdiskException(
            '网盘返回的列表与当前分享不一致。', 'invalid_source');
      }
      setState(() {
        _loginExpired = false;
        if (directory != null) {
          if (back) {
            _directories.removeRange(ancestor ?? _directories.length-1, _directories.length);
          } else {
            _directories.add((_source, _title));
          }
        }
        final sameLogin = _accountConnectionId.isNotEmpty
            ? _accountConnectionId == listing.accountConnectionId
            : _sessionId.isNotEmpty && _sessionId == listing.sessionId;
        if (!sameLogin) _choiceEdited = false;
        _ownedShare = listing.ownedShare;
        _transferDefault = listing.accountRemembered &&
                listing.accountStatus == 'active' &&
                listing.accountConnectionId.isNotEmpty
            ? listing.transferDefault
            : null;
        if (!_choiceEdited || _ownedShare) {
          _allowTemporaryTransfer = !_ownedShare && _transferDefault == true;
        }
        _source = listing.source;
        if (listing.sessionId.isNotEmpty) _sessionId = listing.sessionId;
        if (listing.accountConnectionId.isNotEmpty) {
          _accountConnectionId = listing.accountConnectionId;
          _accountDisplayName = listing.accountDisplayName;
          _accountStatus = listing.accountStatus;
          _accountRemembered = listing.accountRemembered;
        }
        _needsPasscodeInput = false;
        _guestListing = _sessionId.isEmpty;
        _title =
            listing.title.isNotEmpty ? listing.title : directoryName ?? _title;
        if (cursor.isEmpty) {
          _files = listing.files;
          _pageCursors.clear();
          // Auto-select a single item at share root so remembered accounts can
          // finish everyday downloads in one confirmation.
          if (_directories.isEmpty &&
              _source.shareId.isNotEmpty &&
              _selected.isEmpty &&
              _files.length == 1) {
            _selected[_files.single.key] = _files.single;
          }
        } else {
          final keys = _files.map((f) => f.key).toSet();
          _files.addAll(listing.files.where((f) => keys.add(f.key)));
          _pageCursors.add(cursor);
        }
        _nextPage = listing.nextPage;
        if (_pageCursors.contains(_nextPage) && _nextPage.isNotEmpty) {
          _nextPage = '';
          _error = '网盘返回了重复分页，请刷新列表。';
        }
        // A refresh reconciles the current page without losing other folders.
        for (final file in _files) {
          if (_selected.containsKey(file.key)) _selected[file.key] = file;
        }
      });
    } catch (e) {
      if (_active && generation == _generation) {
        final isPasscode =
            e is NetdiskException && e.reasonCode == 'password_required';
        final needsSync = !isPasscode && _needsBrowserSync(e);
        setState(() {
          if (needsSync) {
            _loginExpired = e is NetdiskException && (e.reasonCode == 'expired' ||
                e.reasonCode == 'login_required' && _sessionId.isNotEmpty);
            _sessionId = '';
            _allowTemporaryTransfer = false;
          }
          _needsPasscodeInput = isPasscode;
          if (isPasscode && _passcodeController.text.isEmpty) {
            _passcodeController.text = _source.password;
          }
          _error = tryReuse &&
                  e is NetdiskException &&
                  e.reasonCode == 'login_required'
              ? null
              : _message(e);
        });
        if (needsSync) await _offerLoginRepair(e, generation);
      }
    } finally {
      if (_active && generation == _generation) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _chooseLocalState() async {
    final browser = _browser;
    if (browser == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final path = await MacPanel.transient(() => BrowserProfileAccess.choose(
          title: '允许 kownload 读取 ${browser.name} 的个人资料名称',
          path: browser.localStatePath));
      if (!_active || path == null) return;
      final profiles = await _browserTool.readProfiles(path);
      if (!_active) return;
      if (profiles.isEmpty) {
        throw const NetdiskException('该文件没有可用的浏览器个人资料', 'invalid_profile');
      }
      final updated = NetdiskBrowser(
          name: browser.name,
          application: browser.application,
          localStatePath: path,
          profiles: profiles);
      setState(() {
        _browsers[_browsers.indexOf(browser)] = updated;
        _browser = updated;
        _profile = profiles.first;
      });
    } catch (e) {
      if (_active) {
        setState(() {
          _error = _message(e);
        });
      }
    } finally {
      if (_active) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _syncBrowser() async {
    final browser = _browser;
    final profile = _profile;
    if (browser == null || _locked) return;
    final generation = ++_generation;
    _pollFailures = 0;
    setState(() {
      _waiting = true;
      if (_resumeOnly) _sessionId = '';
      _error = null;
    });
    try {
      // Do not invent an instance ID from the profile name: the helper claims
      // this source on its original page and binds its own instance/context.
      final remember = !_resumeOnly &&
          !_reconnectOnly &&
          _repairAccount == null &&
          _supportsPersistentAccount &&
          _rememberAccount;
      final sync = _sync = NetdiskSync.join(
          api: _api,
          transport: widget.api,
          source: _source,
          browser: browser,
          profile: profile,
          tool: _browserTool,
          remember: remember,
          account: _accountConnectionId,
          reconnect: _reconnectId,
          revision: (widget.reconnectAccount ?? _repairAccount)?.authRevision);
      await sync.opened;
      if (_active && generation == _generation) _schedulePoll(generation);
    } catch (e) {
      if (_active && generation == _generation) {
        setState(() {
          _error = _message(e);
        });
        _stopWaiting();
      }
    }
  }

  void _schedulePoll(int generation) {
    _pollTimer = Timer(widget.pollInterval, () => _poll(generation));
  }

  Future<void> _poll(int generation) async {
    if (!_active ||
        !_waiting ||
        generation != _generation ||
        _sync == null) {
      return;
    }
    // A covered dialog (e.g. file picker route) does not issue status requests.
    if (ModalRoute.of(context)?.isCurrent == false) {
      _schedulePoll(generation);
      return;
    }
    try {
      final request = await _sync!.poll();
      if (!_active || generation != _generation) return;
      _pollFailures = 0;
      if (request.state == 'ready' && request.sessionId.isNotEmpty) {
        if (!_reconnectOnly && _reconnectId != null &&
            request.accountConnectionId != _reconnectId) {
          _stopWaiting();
          setState(() => _error = '浏览器未连接原账号，请切换账号后重试。');
          return;
        }
        if (widget.reconnectAccount case final account?) {
          if (request.accountConnectionId == account.id) {
            _close(true);
          } else {
            _stopWaiting();
            setState(() => _error = '未确认原账号连接，请在浏览器登录原账号后重试。');
          }
          return;
        }
        setState(() {
          _repairAccount = null;
          _choiceEdited = false;
          _transferDefault = null;
          _ownedShare = false;
          // Consent belongs to the current selection and login only.
          _allowTemporaryTransfer = false;
          _accountConnectionId = '';
          _accountDisplayName = '';
          _accountRemembered = false;
          _accountStatus = '';
          _loginExpired = false;
          _sessionId = request.sessionId;
          _replacementId = null;
          if (request.accountConnectionId.isNotEmpty) {
            if (_unavailableDefault != null &&
                request.accountConnectionId != _unavailableDefault) {
              _replacementId = request.accountConnectionId;
            }
            _accountConnectionId = request.accountConnectionId;
            _accountRemembered = true;
            _accountStatus = 'active';
          }
          if (!_resumeOnly) _showBrowserSetup = false;
        });
        _stopWaiting();
        if (!_resumeOnly) await _load();
        return;
      }
      if (['expired', 'cancelled', 'error', 'failed'].contains(request.state)) {
        setState(() {
          _error = _resumeOnly
              ? 'taskRecoveryDriveSyncFailed'.tr
              : request.message.isNotEmpty
                  ? '${request.message}。请确认所选个人资料已启用网页助手，并在原网盘页面登录后重试。'
                  : '页面同步已结束，请启用网页助手并在原网盘页面登录后重试。';
        });
        _stopWaiting();
        return;
      }
      _schedulePoll(generation);
    } catch (e) {
      if (_active && generation == _generation) {
        if (e is NetdiskException &&
            const {'connection_error', 'receive_timeout', 'send_timeout'}
                .contains(e.reasonCode) &&
            ++_pollFailures <= 2) {
          _schedulePoll(generation);
          return;
        }
        setState(() {
          _error = _message(e);
        });
        _stopWaiting();
      }
    }
  }

  void _cancelRequest() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _sync?.release();
    _sync = null;
  }

  void _stopWaiting() {
    ++_generation;
    _cancelRequest();
    if (_active) {
      setState(() {
        _waiting = false;
      });
    }
  }

  void _close([bool? result]) {
    if (_submitting) return;
    _closed = true;
    ++_generation;
    _cancelRequest();
    Navigator.of(context).pop(result);
  }

  Future<void> _confirm() async {
    if (_preparedBatch != null) {
      await _queryPrepared();
      return;
    }
    if (_resumeOnly || _reconnectOnly || _locked || _selected.isEmpty) return;
    if (_sessionId.isEmpty) {
      _openBrowserSetup();
      return;
    }
    if (_path.text.trim().isEmpty) {
      setState(() {
        _error = '请选择保存目录';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final opts = Options.fromJson(widget.options.toJson())
        ..path = widget.submitPrepared == null
            ? renderPathPlaceholders(_path.text.trim())
            : _pathIntent.path;
      final selectedFiles = _selected.values.toList();
      final allowTransfer = _showTransferChoice && _allowTemporaryTransfer;
      final signature = jsonEncode([
        _source.toJson(), _sessionId, _accountConnectionId,
        opts.toJson(), selectedFiles.map((f) => f.toJson()).toList(),
        allowTransfer,
      ]);
      if (_prepareOperationId == null || _prepareSignature != signature) {
        final random = math.Random.secure();
        _prepareOperationId =
            'nd-${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
        _prepareSignature = signature;
      }
      await widget.beforePrepare?.call();
      if (!_active) return;
      final prepared = await _api.prepare(
          _source, _sessionId, selectedFiles, opts,
          operationId: _prepareOperationId,
          accountConnectionId: _accountConnectionId,
          allowTemporaryTransfer: allowTransfer,
          proxy: widget.proxy);
      if (prepared.operationId != _prepareOperationId) {
        throw const NetdiskException(
            '下载服务未确认当前网盘操作，请稍后重试。', 'invalid_operation_id');
      }
      if (prepared.reqs.isEmpty) {
        throw const NetdiskException('所选目录没有可下载文件', 'empty_selection');
      }
      _preparedBatch = prepared;
      await _submitPreparedBatch(prepared);
      if (!_active) return;
      setState(() {
        _submitting = false;
      });
      _close(true);
    } catch (e) {
      if (!_active) return;
      setState(() {
        _submitting = false;
        if (e is NetdiskException && e.reasonCode == 'batch_not_sent') {
          _preparedBatch = null;
        }
        final detail =
            e is NetdiskException && e.data is Map ? e.data as Map : null;
        final created = detail?['taskIds'] ?? detail?['createdTaskIds'];
        final batchMessage = created is List && created.isNotEmpty
            ? '已创建 ${created.length} 个任务，其余任务未完成创建。'
            : '批次未全部确认，部分任务可能已创建。';
        _error = _preparedBatch != null
            ? '${_message(e)}\n$batchMessage请查询原批次。'
            : _message(e);
      });
      if (_preparedBatch == null && _needsBrowserSync(e)) {
        setState(() {
          _loginExpired = e is NetdiskException && (e.reasonCode == 'expired' ||
              e.reasonCode == 'login_required' && _sessionId.isNotEmpty);
          _sessionId = '';
          _allowTemporaryTransfer = false;
          _choiceEdited = false;
        });
        await _offerLoginRepair(e, _generation);
      }
    }
  }

  Future<List<String>> _submitPreparedBatch(NetdiskPrepared prepared) {
    if (widget.submitPrepared case final submit?) {
      return submit(prepared, _pathIntent);
    }
    if (widget.submitBatch case final submit?) return submit(prepared);
    throw const NetdiskException('当前下载服务无法确认批次归属。', 'batch_not_sent');
  }

  Future<void> _queryPrepared() async {
    final prepared = _preparedBatch;
    if (_submitting || prepared == null) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await _submitPreparedBatch(prepared);
      if (!_active) return;
      setState(() => _submitting = false);
      _close(true);
    } catch (error) {
      if (_active) {
        setState(() {
          _submitting = false;
          _error = '${_message(error)}\n${'queryOriginalBatch'.tr}';
        });
      }
    }
  }

  Future<void> _resume({bool viaCopy = false}) async {
    if (!_active || _locked || _sessionId.isEmpty) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      if (viaCopy) {
        await widget.onResumeCopy!(_sessionId);
      } else {
        await widget.onResume!();
      }
      if (!_active) return;
      setState(() => _submitting = false);
      _close(true);
    } catch (e) {
      if (_active) {
        setState(() {
          _submitting = false;
          final rejected = e is NetdiskException &&
              const {
                'request_failed',
                'login_required',
                'invalid_context',
                'expired',
                'recovery_rejected',
                'invalid_batch',
                'transfer_failed'
              }.contains(e.reasonCode);
          _resumeUnconfirmed = !rejected;
          _error =
              (rejected ? 'taskRecoveryRejected' : 'taskRecoveryUnknown').tr;
          if (rejected) _sessionId = '';
        });
      }
    }
  }

  Future<void> _submitPasscode() async {
    final code = _passcodeController.text.trim();
    if (code.isEmpty || _locked) return;
    setState(() {
      _source = NetdiskSource(
        provider: _source.provider,
        url: _source.url,
        shareId: _source.shareId,
        password: code,
        parentId: _source.parentId,
      );
      _needsPasscodeInput = false;
      _error = null;
    });
    await _load();
  }

  String _accountStatusLabel() {
    final name = _accountDisplayName.isNotEmpty ? _accountDisplayName : '默认账号';
    return switch (_accountStatus) {
      'pending_save' => '已记住账号 · $name（凭据待保存）',
      'keychain_locked' => '已记住账号 · $name（钥匙串已锁定）',
      'needs_verification' => '已记住账号 · $name（待验证）',
      'revoked' => '已记住账号 · $name（需要重新连接）',
      _ => '已记住账号 · $name',
    };
  }

  @override
  void dispose() {
    _closed = true;
    ++_generation;
    _cancelRequest();
    _path.dispose();
    _passcodeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    final size = MediaQuery.sizeOf(context);
    final directoryFiles = _files;
    final known = _selected.values.where((f)=>!f.isDir && f.size>0);
    final bytes = known.fold<int>(0,(sum,f)=>sum+f.size);
    final summary = _selected.isEmpty ? '已选 0 项' : [
      '已选 ${_selected.length} 项',
      if (bytes>0) '${known.length<_selected.length ? "已知 " : ""}${_fileSize(bytes)}',
      if (_selected.values.any((f)=>f.isDir)) '文件夹包含全部内容'
      else if(known.length<_selected.length) '部分大小未知'
    ].join(' · ');
    final connected = _sessionId.isNotEmpty && !_needsPasscodeInput && !_loginExpired;
    final badge = _needsPasscodeInput ? '需要提取码' : _loginExpired ? '登录过期 · 同步浏览器' :
      connected && _accountRemembered ? _accountStatusLabel() :
      connected ? '已连接' : _loading ? '读取中' : _guestListing ? '访客浏览' : '同步浏览器';
    final tint = connected && (!_accountRemembered || _accountStatus=='active') ? c.success : c.warning;
    final sourceUrl = Uri.tryParse(widget.input.source.url);
    final shareId = widget.input.source.shareId;
    final accountName = widget.reconnectAccount?.displayName ?? '';
    final actionTitle = _reconnectOnly
        ? '重新连接账号'
        : _resumeOnly
            ? '恢复下载'
            : '确认下载';
    void confirmWithKeyboard() {
      if (_reconnectOnly || _resumeOnly || _needsPasscodeInput) return;
      if (_preparedBatch != null ||
          (!_locked && _selected.isNotEmpty && _sessionId.isNotEmpty)) {
        _confirm();
      }
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter,
            includeRepeats: false): confirmWithKeyboard,
        const SingleActivator(LogicalKeyboardKey.numpadEnter,
            includeRepeats: false): confirmWithKeyboard,
      },
      child: Focus(autofocus: true, child: PopScope(
        canPop: !_submitting,
        child: Dialog(
        elevation: 0,
        insetPadding: const EdgeInsets.all(18),
        backgroundColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: math.min(580, size.width - 36),
          height: math.min(_reconnectOnly ? 400 : 640, size.height - 48),
          child: LiquidGlassBox(radius:24, elevated:true,fill:c.cardGlass,
            child:Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            MacToolbar(
                title: '$_providerName · $actionTitle',
                actions: [
                  Tooltip(message:badge,child:Container(
                    constraints:BoxConstraints(maxWidth:math.max(68,math.min(195,size.width*.31))),
                    padding:const EdgeInsets.symmetric(horizontal:10,vertical:4),
                    decoration:BoxDecoration(color:tint.withValues(alpha:.12),borderRadius:BorderRadius.circular(999)),
                    child:Text(badge,key:const ValueKey('netdisk-account-badge'),
                      overflow:TextOverflow.ellipsis,maxLines:1,style:TextStyle(fontSize:11.5,color:tint,fontWeight:FontWeight.w500)))),
                  if (!_reconnectOnly)
                    IconButton(
                        tooltip: '临时转存记录',
                        onPressed: _submitting ? null : _showTransfers,
                        icon: const Icon(CupertinoIcons.clock, size: 16)),
                  IconButton(
                      tooltip: '关闭',
                      onPressed: _submitting ? null : _close,
                      icon: const Icon(CupertinoIcons.xmark, size: 16)),
                ]),
            ConstrainedBox(constraints:BoxConstraints(maxHeight: math.max(84,
                math.min(_reconnectOnly ? 400 : 640, size.height - 48) - (_reconnectOnly ? 108 : _resumeOnly ? 228 : _showTransferChoice ? 312 : 270))),
              child: SingleChildScrollView(child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_reconnectOnly)
                        Text('请在浏览器登录 ${accountName.isEmpty ? '原账号' : accountName}。'),
                      if (shareId.isNotEmpty && sourceUrl != null && !_resumeOnly)
                        Text(
                          '${sourceUrl.host}${sourceUrl.path}${sourceUrl.pathSegments.contains(shareId) ? '' : ' · $shareId'}',
                          key: const ValueKey('netdisk-share-source'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: c.secondary),
                        ),
                      if (!_showBrowserSetup)
                        Wrap(
                            spacing: 10,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (_replacementId == _accountConnectionId &&
                                  _accountRemembered && _sessionId.isNotEmpty &&
                                  _accountStatus == 'active')
                                TextButton(
                                    onPressed: _locked ? null : _useForNewDownloads,
                                    child: const Text('新下载默认用此账号')),
                              TextButton(
                                  onPressed: _locked ? null : _openBrowserSetup,
                                  child: const Text('浏览器登录设置')),
                            ]),
                      if (_showBrowserSetup &&
                          !_resumeOnly &&
                          !_reconnectOnly &&
                          _repairAccount == null &&
                          _supportsPersistentAccount)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(children: [
                            CupertinoCheckbox(
                                key: const ValueKey('netdisk-remember-account'),
                                value: _rememberAccount,
                                activeColor: c.accent,
                                onChanged: _locked
                                    ? null
                                    : (v) => setState(() {
                                          _rememberAccount = v == true;
                                        })),
                            const Text('在这台 Mac 记住此账号',
                                style: TextStyle(fontSize: 12)),
                          ]),
                        ),
                      if (_needsPasscodeInput && !_resumeOnly)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(children: [
                            SizedBox(
                              width: 160,
                              child: TextField(
                                key: const ValueKey('netdisk-passcode-input'),
                                controller: _passcodeController,
                                enabled: !_locked,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  hintText: '输入分享提取码',
                                ),
                                onSubmitted: (_) => _submitPasscode(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            MacButton(
                                onPressed: _locked ? null : _submitPasscode,
                                child: const Text('验证提取码')),
                          ]),
                        ),
                      if (_showBrowserSetup)
                        Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              SizedBox(
                                  width: 175,
                                  child: MacPopupField<NetdiskBrowser>(
                                    value: _browser,
                                    hint: '选择浏览器',
                                    items: _browsers
                                        .map((b) => DropdownMenuItem(
                                            value: b, child: Text(b.name)))
                                        .toList(),
                                    onChanged: _locked || _discovering
                                        ? null
                                        : (b) => setState(() {
                                              _browser = b;
                                              _profile = _showProfileDetails &&
                                                      b?.profiles.isNotEmpty ==
                                                          true
                                                  ? b!.profiles.first
                                                  : null;
                                            }),
                                  )),
                              if (_showProfileDetails)
                                SizedBox(
                                    width: 155,
                                    child: MacPopupField<NetdiskBrowserProfile>(
                                      value: _profile,
                                      hint: '选择个人资料',
                                      items: (_browser?.profiles ?? [])
                                          .map((p) => DropdownMenuItem(
                                              value: p,
                                              child: Text(p.name,
                                                  overflow:
                                                      TextOverflow.ellipsis)))
                                          .toList(),
                                      onChanged: _locked || _discovering
                                          ? null
                                          : (p) => setState(() {
                                                _profile = p;
                                              }),
                                    )),
                              MacButton(
                                  onPressed: _locked ||
                                          _discovering ||
                                          _browser == null
                                      ? null
                                      : _syncBrowser,
                                  child: Text(
                                      _repairAccount != null
                                          ? '重新连接并加载'
                                          : _profile == null && _browser != null
                                          ? '用当前浏览器同步'
                                          : _resumeOnly ||
                                                  _sessionId.isNotEmpty ||
                                                  _files.isNotEmpty
                                              ? (_resumeOnly
                                                  ? 'taskRecoverySyncDrive'.tr
                                                  : '重新同步登录')
                                              : '打开页面并同步')),
                              if (!_showProfileDetails && _browser != null)
                                TextButton(
                                    onPressed: _locked || _discovering
                                        ? null
                                        : _openProfileDetails,
                                    child: const Text('选择其他个人资料')),
                              if (_showProfileDetails)
                                TextButton(
                                    onPressed: _locked ||
                                            _discovering ||
                                            _browser == null
                                        ? null
                                        : _chooseLocalState,
                                    child: const Text('选择资料文件')),
                            ]),
                      if (_waiting) ...[
                        const SizedBox(height: 6),
                        Row(children: [
                          const CupertinoActivityIndicator(radius: 7),
                          const SizedBox(width: 8),
                          const Expanded(
                              child: Text('等待原网盘页面的助手同步登录…',
                                  style: TextStyle(fontSize: 12))),
                          TextButton(
                              onPressed: _stopWaiting,
                              child: const Text('取消同步')),
                        ]),
                      ],
                      if (_resumeOnly)
                        Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                                (_sessionId.isEmpty
                                        ? 'taskRecoverySyncDriveHint'
                                        : 'taskRecoveryDriveSynced')
                                    .tr,
                                style: const TextStyle(fontSize: 12))),
                      if (_showBrowserSetup && (_sessionId.isEmpty || _waiting))
                        const Padding(
                            padding: EdgeInsets.only(top: 6),
                            child: Text(
                                '请在所选个人资料中启用 kownload 网页助手，登录原网盘页面。同步超时可取消后重试。',
                                style: TextStyle(fontSize: 12))),
                      if (_showBrowserSetup &&
                          _browsers.isEmpty &&
                          !_discovering &&
                          _browserDiscoveryError == null &&
                          (_resumeOnly || _sessionId.isEmpty))
                        const Text('未找到 Chrome 或 Edge。请安装浏览器并启用网页助手后再打开此窗口。',
                            style: TextStyle(fontSize: 12)),
                      if (_showBrowserSetup &&
                          (_browserDiscoveryError != null ||
                              (_showProfileDetails &&
                                  _browser != null &&
                                  _browser!.profiles.isEmpty))) ...[
                        Text(
                            _browserDiscoveryError ??
                                _browser!.profileError?.message ??
                                '该浏览器没有可用的个人资料：${_browser!.localStatePath}。请选择实际使用的 Local State 文件。',
                            key: const ValueKey('netdisk-profile-error'),
                            style: const TextStyle(fontSize: 12)),
                      ],
                      if (_showBrowserSetup && !_discovering)
                        TextButton(
                            onPressed: _locked ? null : _loadBrowsers,
                            child: Text(
                                _showProfileDetails ? '重新读取资料' : '重新查找浏览器')),
                      if (_notice != null)
                        Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(_notice!,
                                  style: const TextStyle(fontSize: 12)),
                              TextButton(
                                  onPressed: _serviceLoading || _locked
                                      ? null
                                      : _loadServiceInfo,
                                  child: const Text('重试服务信息')),
                            ]),
                      if (_error != null)
                        Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(_error!,
                                key: const ValueKey('netdisk-error'),
                                style: TextStyle(
                                    fontSize: 12,
                                    color:
                                        Theme.of(context).colorScheme.error))),
                    ])))),
            if (_reconnectOnly)
              const Spacer()
            else ...[
            const Divider(height: 1),
            if (_resumeOnly)
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Text('原任务文件'))
            else
              Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: Row(children: [
                    IconButton(
                        tooltip: '上级目录',
                        icon: const Icon(CupertinoIcons.chevron_left, size: 16),
                        onPressed: _locked || _directories.isEmpty
                            ? null
                            : () => _load(
                                directory: _directories.last.$1,
                                directoryName: _directories.last.$2,
                                back: true)),
                    Expanded(child:SingleChildScrollView(scrollDirection:Axis.horizontal,reverse:_directories.isNotEmpty,
                      child:Row(children:[
                        for(int i=0;i<_directories.length;i++) ...[
                          TextButton(onPressed:_locked?null:()=>_load(directory:_directories[i].$1,
                            directoryName:_directories[i].$2,back:true,ancestor:i),
                            child:Text(_directories[i].$2.isEmpty?'文件列表':_directories[i].$2)),
                          Icon(CupertinoIcons.chevron_right,size:10,color:c.secondary),
                        ],
                        Text(_title.isEmpty?'文件列表':_title,style:TextStyle(color:c.text,fontSize:12)),
                      ]))),
                    TextButton(
                        onPressed: _locked || _files.isEmpty
                            ? null
                            : () => setState(() {
                                  final all = _files.every(
                                      (f) => _selected.containsKey(f.key));
                                  for (final f in _files) {
                                    if (all) {
                                      _selected.remove(f.key);
                                    } else {
                                      _selected[f.key] = f;
                                    }
                                  }
                                }),
                        child: const Text('全选 / 取消全选')),
                    IconButton(
                        tooltip: '刷新列表',
                        onPressed: _locked ||
                                (_sessionId.isEmpty &&
                                    !_guestListing &&
                                    (_source.shareId.isEmpty ||
                                        _showBrowserSetup))
                            ? null
                            : () => _load(),
                        icon: const Icon(CupertinoIcons.refresh, size: 16)),
                  ])),
            Expanded(
                child: ClipRect(child:AppleDirectionalSwitcher(index:_directories.length, slideFactor:.075,
                  child: KeyedSubtree(key:ValueKey((_source.parentId,_directories.length)),
                    child: _loading && _files.isEmpty
                    ? const Center(child: CupertinoActivityIndicator())
                    : _files.isEmpty
                        ? _error != null
                            ? const SizedBox.shrink()
                            : Center(
                                child: Text(_preparedBatch != null
                                    ? '已提交此批次，继续查询原结果。'
                                    : _sessionId.isEmpty && !_guestListing
                                    ? '同步登录后查看文件'
                                    : '此目录没有文件'))
                        : ListView.builder(
                            itemCount:
                                directoryFiles.length + (_nextPage.isNotEmpty ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index == directoryFiles.length) {
                                return Center(
                                    child: TextButton(
                                        onPressed: _locked
                                            ? null
                                            : () => _load(cursor: _nextPage),
                                        child:
                                            Text(_loading ? '正在加载…' : '加载更多')));
                              }
                              final file = directoryFiles[index];
                              return SizedBox(
                                  height: 48,
                                  child: Row(children: [
                                    const SizedBox(width: 20),
                                    if (!_resumeOnly)
                                      CupertinoCheckbox(
                                          key: ValueKey('netdisk-select-${file.key}'),
                                          value:
                                              _selected.containsKey(file.key),
                                          activeColor: c.accent,
                                          onChanged: _locked
                                              ? null
                                              : (selected) => setState(() {
                                                    if (selected == true) {
                                                      _selected[file.key] =
                                                          file;
                                                    } else {
                                                      _selected
                                                          .remove(file.key);
                                                    }
                                                  })),
                                    MacFileIcon(name:file.name, isFolder:file.isDir,size:24),
                                    const SizedBox(width: 8),
                                    Expanded(
                                        child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: _resumeOnly || _locked
                                                ? null
                                                : file.isDir ? (_sessionId.isEmpty && !_guestListing ? null :
                                                    () => _load(directory:_source.inDirectory(file.id),directoryName:file.name))
                                                : () => setState(() {
                                                      if (_selected.containsKey(
                                                          file.key)) {
                                                        _selected
                                                            .remove(file.key);
                                                      } else {
                                                        _selected[file.key] =
                                                            file;
                                                      }
                                                    }),
                                            child: Text(file.name,
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis))),
                                    if (file.isDir && !_resumeOnly)
                                      IconButton(
                                          tooltip: '打开 ${file.name}',
                                          onPressed: _locked ||
                                                  (_sessionId.isEmpty &&
                                                      !_guestListing)
                                              ? null
                                              : () => _load(
                                                  directory: _source
                                                      .inDirectory(file.id),
                                                  directoryName: file.name),
                                          icon: const Icon(
                                              CupertinoIcons.chevron_right,
                                              size: 14))
                                    else
                                      Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16),
                                          child: Text(_fileSize(file.size),
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: c.secondary))),
                                  ]));
                            }))))),
            if (_loading && _files.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            const Divider(height: 1),
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('保存目录', style: TextStyle(fontSize: 12)),
                      const SizedBox(height: 5),
                      if (_resumeOnly)
                        Text(_path.text,
                            maxLines: 2, overflow: TextOverflow.ellipsis)
                      else
                        IgnorePointer(
                            ignoring: _submitting || _preparedBatch != null,
                            child: DirectorySelector(
                                controller: _path,
                                onDirectoryPicked: widget.submitPrepared == null
                                    ? null
                                    : _directoryPicked(),
                                onPathEdited: widget.submitPrepared == null
                                    ? null
                                    : _pathEdited,
                                allowEdit:
                                    widget.submitPrepared == null || !_locked,
                                showLabel: false,
                                inlineActions: true,
                                showPlaceholderButton: false,
                                showRenderedPlaceholders: false)),
                      const SizedBox(height: 8),
                      if (_showTransferChoice)
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          children: [
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              CupertinoCheckbox(
                                key: const ValueKey('netdisk-download-allow-transfer'),
                                value: _allowTemporaryTransfer,
                                activeColor: c.accent,
                                onChanged: _locked ? null : (value) => setState(() {
                                  _choiceEdited = true;
                                  _allowTemporaryTransfer = value == true;
                                }),
                              ),
                              const Text('需要时临时转存，校验后自动清理副本',
                                  style: TextStyle(fontSize: 12)),
                            ]),
                            if (_transferDefault != null)
                              AnimatedSize(duration:AppleMotion.duration(context,AppleMotion.fast),
                                curve:AppleMotion.easeOut,child: !_allowTemporaryTransfer && !_transferDefault! ?
                                  const SizedBox.shrink() : Row(mainAxisSize: MainAxisSize.min, children: [
                                CupertinoCheckbox(
                                  key: const ValueKey('netdisk-remember-transfer'),
                                  value: _transferDefault,
                                  activeColor: c.accent,
                                  onChanged: _locked ? null :
                                      (value) => _saveTransferChoice(value == true),
                                ),
                                const Text('此账号以后默认勾选',
                                    style: TextStyle(fontSize: 12)),
                              ])),
                          ],
                        ),
                      if (_ownedShare && !_resumeOnly)
                        Text('来自你的百度网盘，将直接下载原文件。',
                            style: TextStyle(fontSize: 12, color: c.secondary)),
                      Text(
                          _resumeOnly
                              ? '继续原任务的下载进度，保留原保存位置和临时转存副本。'
                              : summary,
                          style: TextStyle(fontSize: 12, color: c.secondary)),
                      const SizedBox(height: 10),
                      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                        if (_submitting)
                          const Padding(
                              padding: EdgeInsets.only(right: 12),
                              child: CupertinoActivityIndicator(radius: 8)),
                        MacButton(
                            onPressed: _submitting ? null : _close,
                            child: const Text('取消')),
                        if (_resumeOnly) ...[
                          if (widget.onResumeCopy != null)
                            TextButton(
                                onPressed: _locked || _sessionId.isEmpty
                                    ? null
                                    : () => _resume(viaCopy: true),
                                child: const Text('转存到我的网盘并继续')),
                          const SizedBox(width: 10),
                          MacButton(
                              primary: true,
                              onPressed: _locked || _sessionId.isEmpty
                                  ? null
                                  : _resume,
                              child: Text((_submitting
                                      ? 'taskRecoveryChecking'
                                      : 'taskRecoveryContinueOriginal')
                                  .tr)),
                        ],
                        if (!_resumeOnly) ...[
                          const SizedBox(width: 10),
                          if (_preparedBatch != null)
                            MacButton(
                                key: const ValueKey('netdisk-query-original'),
                                onPressed: _submitting ? null : _queryPrepared,
                                child: Text('queryOriginalBatch'.tr))
                          else
                            MacButton(
                                primary: true,
                                onPressed: _locked ||
                                        _selected.isEmpty ||
                                        (_sessionId.isEmpty &&
                                            _showBrowserSetup)
                                    ? null
                                    : _confirm,
                                child: Text(_submitting
                                    ? '正在创建任务…'
                                    : _sessionId.isEmpty && _files.isNotEmpty
                                        ? '登录后下载'
                                        : '确认下载')),
                        ],
                      ]),
                    ])),
            ],
          ]),
        ),
      ),
    ))),
    );
  }

  String _fileSize(int size) {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KiB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MiB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
  }
}
