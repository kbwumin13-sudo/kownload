import 'dart:async';

import '../api/api.dart' show activeApiSnapshot;
import '../api/netdisk.dart';
import 'netdisk_browser.dart';

/// Each dialog owns its selection, destination and consent. Only an identical
/// browser login in the current downloader session can be shared.
class NetdiskSync {
  static final _pending = <Record, _BrowserLogin>{};
  final _BrowserLogin _login;
  bool _released = false;

  NetdiskSync._(this._login);

  static NetdiskSync join({
    required NetdiskApi api,
    required NetdiskSource source,
    required NetdiskBrowser browser,
    required NetdiskBrowserProfile? profile,
    required NetdiskBrowserTool tool,
    required bool remember,
    required String? reconnect,
    required String account,
    required int? revision,
    Object? transport,
  }) {
    final route = activeApiSnapshot;
    final key = (
      route,
      transport,
      source.provider,
      source.url,
      source.shareId,
      source.password,
      source.parentId,
      browser.application,
      browser.localStatePath,
      profile?.directory,
      remember,
      reconnect,
      account,
      revision
    );
    final shared = _pending.putIfAbsent(
        key,
        () => _BrowserLogin(
            api,
            key,
            () => identical(route, activeApiSnapshot),
            () => api.requestBrowser(source,
                rememberAccount: remember, reconnectAccountId: reconnect),
            (id) => profile == null
                ? tool.launchCurrent(browser, source, requestId: id)
                : tool.launch(browser, profile, source, requestId: id)));
    shared.users++;
    return NetdiskSync._(shared);
  }

  Future<void> get opened => _login.opened;

  Future<NetdiskBrowserRequest> poll() => _login.poll();

  void release() {
    if (_released) return;
    _released = true;
    if (--_login.users == 0) {
      _pending.remove(_login.key);
      _login.cancel();
    }
  }
}

class _BrowserLogin {
  final NetdiskApi api;
  final Record key;
  final bool Function() current;
  int users = 0;
  String? id;
  late final Future<void> opened;
  Future<NetdiskBrowserRequest>? polling;

  _BrowserLogin(
      this.api,
      this.key,
      this.current,
      Future<NetdiskBrowserRequest> Function() request,
      Future<void> Function(String) launch) {
    opened = _open(request, launch);
  }

  void _checkRoute() {
    if (!current()) {
      throw const NetdiskException('下载服务已切换，请重新同步。', 'route_changed');
    }
  }

  Future<void> _open(Future<NetdiskBrowserRequest> Function() request,
      Future<void> Function(String) launch) async {
    final value = await request();
    _checkRoute();
    id = value.id;
    if (users == 0) {
      cancel();
      return;
    }
    await launch(value.id);
    _checkRoute();
  }

  Future<NetdiskBrowserRequest> poll() async {
    _checkRoute();
    final status = await (polling ??=
        api.browserStatus(id!).whenComplete(() => polling = null));
    _checkRoute();
    return status;
  }

  void cancel() {
    final request = id;
    id = null;
    if (request != null && current()) {
      unawaited(api.cancelBrowser(request).catchError((Object _) {}));
    }
  }
}
