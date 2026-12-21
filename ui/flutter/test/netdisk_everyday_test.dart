import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/netdisk.dart';
import 'netdisk_test_support.dart';

const share = NetdiskSource(
    provider: 'quark', url: 'https://pan.quark.cn/s/share', shareId: 'share');
const account = {
  'id': 'bound',
  'identityVerified': true,
  'provider': 'quark',
  'displayName': '我的网盘',
  'preferredBrowser': 'chrome',
  'isDefault': true,
};
Map<String, dynamic> listing({bool permission = false}) => {
      'source': share.toJson(),
      'sessionId': 'current',
      'accountConnectionId': 'bound',
      'accountRemembered': true,
      'accountStatus': 'active',
      'transferDefault': permission,
      'files': [mockFile.toJson()],
    };

void main() {
  final consent = find.byKey(const ValueKey('netdisk-download-allow-transfer'));
  final remember = find.byKey(const ValueKey('netdisk-remember-transfer'));

  testWidgets(
      'account opt-in preselects future downloads with a visible override',
      (tester) async {
    final api = MockNetdiskTransport();
    bool saved = false;
    api.handler = (path, method, data) async {
      if (path.endsWith('/list')) {
        return api.envelope(listing(permission: saved));
      }
      if (path.endsWith('/bound/transfer-policy')) {
        expect(method, 'PUT');
        saved = data['allowAutoTransfer'] == true;
        return api.envelope({...account, 'transferDefault': saved});
      }
      return null;
    };
    await mountNetdisk(tester, api, input: const NetdiskInput(share));
    await tester.tap(consent);
    await tester.pumpAndSettle();
    await tester.tap(remember);
    await tester.pumpAndSettle();
    expect(saved, isTrue);
    expect(api.at('/prepare'), isEmpty);
    await tester.tap(find.text('确认下载'));
    await tester.pumpAndSettle();
    expect(api.at('/prepare').single.$3['allowTemporaryTransfer'], isTrue);
    await mountNetdisk(tester, api, input: const NetdiskInput(share));
    expect(tester.widget<CupertinoCheckbox>(consent).value, isTrue);
    await tester.tap(consent);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新列表'));
    await tester.pumpAndSettle();
    expect(tester.widget<CupertinoCheckbox>(consent).value, isFalse);
    await tester.tap(find.text('确认下载'));
    await tester.pumpAndSettle();
    expect(api.at('/prepare').last.$3['allowTemporaryTransfer'], isFalse);
    expect(saved, isTrue);
  });

  testWidgets(
      'keychain failure offers one-step repair for the original account',
      (tester) async {
    final api = MockNetdiskTransport();
    api.handler = (path, method, data) async {
      if (path.endsWith('/list')) {
        if (data['sessionId'] == 'current') return api.envelope(listing());
        return api
            .envelope({'reasonCode': 'keychain_locked'}, code: 1, msg: '不可读');
      }
      if (path.endsWith('/accounts')) return api.envelope([account]);
      if (method == 'GET' && path.endsWith('/browser/requests/request')) {
        return api.envelope({
          'id': 'request',
          'source': share.toJson(),
          'state': 'ready',
          'sessionId': 'current',
          'accountConnectionId': 'bound'
        });
      }
      return null;
    };
    await mountNetdisk(tester, api, input: const NetdiskInput(share));
    expect(api.at('/browser/request'), isEmpty);
    await tester.tap(find.text('重新连接并加载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(api.at('/browser/request').single.$3['reconnectAccountId'], 'bound');
    expect(find.textContaining('已选 1 项'), findsOneWidget);
    expect(api.at('/prepare'), isEmpty);
  });

  testWidgets(
    'unverified broken default can be replaced explicitly for new shares',
    (tester) async {
      final api = MockNetdiskTransport();
      var chosen = false;
      Map<String, dynamic> fresh() => {
            ...account,
            'id': 'fresh',
            'isDefault': chosen,
            'identityVerified': false,
            'status': 'active',
            'authMode': 'persistent',
          };
      api.handler = (path, method, data) async {
        if (path.endsWith('/list')) {
          if (data['sessionId'] == 'current' || chosen) {
            return api.envelope({
              ...listing(),
              'source': data['source'],
              'accountConnectionId': 'fresh',
            });
          }
          return api.envelope(
            {'reasonCode': 'keychain_locked'},
            code: 1,
            msg: '不可读',
          );
        }
        if (path.endsWith('/accounts')) {
          return api.envelope([
            {
              ...account,
              'identityVerified': false,
              'isDefault': !chosen,
              'status': 'keychain_locked',
            },
            fresh(),
          ]);
        }
        if (method == 'GET' && path.endsWith('/browser/requests/request')) {
          return api.envelope({
            'id': 'request',
            'source': share.toJson(),
            'state': 'ready',
            'sessionId': 'current',
            'accountConnectionId': 'fresh',
          });
        }
        if (path.endsWith('/fresh/default')) {
          expect(method, 'PUT');
          chosen = true;
          return api.envelope(fresh());
        }
        return null;
      };
      await mountNetdisk(tester, api, input: const NetdiskInput(share));
      await tester.tap(find.text('用当前浏览器同步'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(chosen, isFalse);
      expect(
        api.at('/browser/request').single.$3['reconnectAccountId'],
        isNull,
      );
      await tester.tap(find.text('新下载默认用此账号'));
      await tester.pumpAndSettle();
      expect(chosen, isTrue);
      expect(api.at('/prepare'), isEmpty);
      expect(api.at('/fresh/transfer-policy'), isEmpty);
      await tester.tap(find.text('确认下载'));
      await tester.pumpAndSettle();
      expect(
        api.at('/prepare').single.$3['allowTemporaryTransfer'],
        isNot(true),
      );
      await mountNetdisk(
        tester,
        api,
        input: const NetdiskInput(
          NetdiskSource(
            provider: 'quark',
            url: 'https://pan.quark.cn/s/next',
            shareId: 'next',
          ),
        ),
      );
      expect(find.textContaining('已选 1 项'), findsOneWidget);
      expect(api.at('/browser/request'), hasLength(1));
    },
  );

  testWidgets('stale directory session silently reopens only the bound account',
      (tester) async {
    final api = MockNetdiskTransport();
    int calls = 0;
    api.handler = (path, method, data) async {
      if (!path.endsWith('/list')) return null;
      if (++calls == 2) {
        return api.envelope({'reasonCode': 'expired'}, code: 1, msg: '已过期');
      }
      if (calls == 3) {
        expect(data['sessionId'], '');
        expect(data['accountConnectionId'], 'bound');
      }
      return api.envelope(
          {...listing(), 'sessionId': calls == 1 ? 'first' : 'fresh'});
    };
    await mountNetdisk(tester, api, input: const NetdiskInput(share));
    await tester.tap(find.byTooltip('刷新列表'));
    await tester.pumpAndSettle();
    expect(calls, 3);
    await tester.tap(find.text('确认下载'));
    await tester.pumpAndSettle();
    expect(api.at('/prepare').single.$3['sessionId'], 'fresh');
    expect(api.at('/browser/request'), isEmpty);
  });

  testWidgets('own share never applies a hidden write default', (tester) async {
    final api = MockNetdiskTransport();
    api.handler = (path, method, data) async => path.endsWith('/list')
        ? api.envelope({...listing(permission: true), 'ownedShare': true})
        : null;
    await mountNetdisk(tester, api, input: const NetdiskInput(share));
    expect(consent, findsNothing);
    await tester.tap(find.text('确认下载'));
    await tester.pumpAndSettle();
    expect(api.at('/prepare').single.$3['allowTemporaryTransfer'], isFalse);
  });

  for (final matches in [true, false]) {
    testWidgets(
        'lost prepare response queries only the accepted operation ($matches)',
        (tester) async {
      final api = MockNetdiskTransport();
      String? operation;
      api.handler = (path, method, data) async {
        if (path.endsWith('/list')) return api.envelope(listing());
        if (path.endsWith('/prepare')) {
          operation = data['operationId'];
          throw const NetdiskException('响应丢失', 'receive_timeout');
        }
        if (path.endsWith('/operations/$operation')) {
          expect(method, 'GET');
          return api.envelope({
            'operation': {
              'version': 1,
              'state': 'accepted',
              'provider': 'quark',
              'source': share.toJson(),
              'batchId': 'batch',
              'accountConnectionId': matches ? 'bound' : 'someone-else',
              'operationId': operation,
            },
            'prepared': {
              'batchId': 'batch',
              'operationId': operation,
              'reqs': [
                {
                  'req': {'url': share.url}
                }
              ]
            }
          });
        }
        return null;
      };
      await mountNetdisk(tester, api, input: const NetdiskInput(share));
      await tester.tap(find.text('确认下载'));
      await tester.pumpAndSettle();
      expect(api.at('/prepare'), hasLength(1));
      expect(api.at('/operations/$operation'), hasLength(1));
      expect(api.submissions, hasLength(matches ? 1 : 0));
    });
  }
}
