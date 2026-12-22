import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/api.dart' as api;
import 'package:gopeed/api/netdisk.dart';
import 'package:gopeed/util/netdisk_browser.dart';
import 'package:gopeed/util/netdisk_sync.dart';

import 'netdisk_test_support.dart';

void main() {
  late MockNetdiskTransport transport;
  late MockBrowserTool tool;
  late NetdiskBrowser browser;
  setUp(() async {
    transport = MockNetdiskTransport();
    tool = MockBrowserTool();
    browser = (await tool.browsers()).single;
  });
  NetdiskSync join(
          {int profile = 0,
          String account = 'one',
          int revision = 1,
          bool remember = false,
          NetdiskSource source = mockSource}) =>
      NetdiskSync.join(
          api: transport.api,
          transport: transport.api,
          source: source,
          browser: browser,
          profile: browser.profiles[profile],
          tool: tool,
          remember: remember,
          reconnect: account,
          account: account,
          revision: revision);
  int count(String method) =>
      transport.calls.where((c) => c.$2 == method).length;
  test(
      'shared login opens and polls once, closing one dialog retains the other',
      () async {
    final first = join(), other = join();
    await Future.wait([first.opened, other.opened]);
    expect(tool.launches, hasLength(1));
    expect(count('POST'), 1);
    expect(transport.calls.first.$3['allowAutoTransfer'], isFalse);
    final result = await Future.wait([first.poll(), other.poll()]);
    expect(count('GET'), 1);
    expect(result.first.id, result.last.id);
    first.release();
    first.release();
    expect(count('DELETE'), 0);
    await other.poll();
    other.release();
    expect(count('DELETE'), 1);
    final later = join();
    await later.opened;
    later.release();
    expect(count('POST'), 2);
  });
  test(
      'profile, identity, grant, selection and revision isolate browser sessions',
      () async {
    final sessions = [
      join(),
      join(profile: 1),
      join(account: 'two'),
      join(revision: 2),
      join(remember: true),
      join(source: mockSource.inDirectory('other'))
    ];
    await Future.wait(sessions.map((s) => s.opened));
    expect(tool.launches, hasLength(sessions.length));
    for (final s in sessions) {
      s.release();
    }
  });
  test('last cancellation before request returns does not launch a new page',
      () async {
    final barrier = Completer<void>();
    transport.handler = (path, method, data) async {
      if (method == 'POST') await barrier.future;
      return null;
    };
    final login = join();
    login.release();
    barrier.complete();
    await login.opened;
    expect(tool.launches, isEmpty);
    expect(count('DELETE'), 1);
  });
  test('changing downloader rejects old replies and never deletes on new route',
      () async {
    final login = join();
    await login.opened;
    final status = login.poll();
    api.init('tcp', '127.0.0.1:1', 'fixture');
    await expectLater(status, throwsA(isA<NetdiskException>()));
    login.release();
    expect(count('DELETE'), 0);
  });
}
