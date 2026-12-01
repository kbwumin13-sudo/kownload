import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/netdisk.dart';
import 'package:gopeed/util/netdisk_browser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('browser discovery can skip all profile files', () async {
    final tool = NetdiskBrowserTool(
      home: '/real home',
      isMacOS: true,
      appExists: (_) async => true,
      readText: (_) async => throw StateError('profile read during discovery'),
    );
    final browsers = await tool.browsers(includeProfiles: false);
    expect(browsers.map((b) => b.name), ['Google Chrome', 'Microsoft Edge']);
    expect(browsers.every((b) => b.profiles.isEmpty && b.profileError == null),
        isTrue);
  });

  test('default reader uses native metadata and preserves native access errors',
      () async {
    const channel = MethodChannel('gopeed/browser_profiles');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var denied = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (denied) {
        throw PlatformException(
            code: 'profile_permission_denied',
            message: '主应用无法读取 /native/Local State（errno 1）');
      }
      return '{"profile":{"info_cache":{"Default":{"name":"原生授权资料"}}}}';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final tool = NetdiskBrowserTool();
    expect(
        (await tool.readProfiles('/native/Local State')).single.name, '原生授权资料');
    denied = true;
    await expectLater(
        tool.readProfiles('/native/Local State'),
        throwsA(isA<NetdiskException>()
            .having((e) => e.reasonCode, 'native reason',
                'profile_permission_denied')
            .having((e) => e.message, 'native detail', contains('errno 1'))));
    expect(calls.map((call) => call.method), ['read', 'read']);
    expect(
        calls.every((call) => call.arguments['path'] == '/native/Local State'),
        isTrue);
  }, skip: !Platform.isMacOS);

  test('discovery keeps each browser read failure without inventing profiles',
      () async {
    for (final reason in [
      'permission',
      'missing',
      'empty',
      'invalid',
      'read'
    ]) {
      final reads = <String>[];
      final tool = NetdiskBrowserTool(
          home: '/real home',
          isMacOS: true,
          appExists: (_) async => true,
          readText: (path) async {
            reads.add(path);
            if (path.contains('Google/Chrome')) {
              if (reason == 'empty') return '{}';
              if (reason == 'invalid') return 'not json';
              throw FileSystemException(
                  'read failed',
                  path,
                  OSError(
                      'system detail',
                      reason == 'permission'
                          ? 13
                          : reason == 'missing'
                              ? 2
                              : 5));
            }
            return '{"profile":{"info_cache":{"Default":{"name":"Edge"}}}}';
          });
      final browsers = await tool.browsers();
      final chrome = browsers.first;
      expect(chrome.profiles, isEmpty);
      expect(
          chrome.profileError?.reasonCode,
          {
            'permission': 'profile_permission_denied',
            'missing': 'profile_not_found',
            'empty': 'empty_profiles',
            'invalid': 'invalid_profile',
            'read': 'profile_read_failed',
          }[reason]);
      expect(chrome.profileError?.message, contains(chrome.localStatePath));
      expect(browsers.last.profiles.single.name, 'Edge');
      expect(browsers.last.profileError, isNull);
      expect(reads, hasLength(2));
      expect(reads.every((path) => path.endsWith('/Local State')), isTrue);
    }
  });

  test('only actual valid profile directories are selectable and launchable',
      () async {
    final profiles = NetdiskBrowserTool.parseProfiles(jsonEncode({
      'profile': {
        'info_cache': {
          'Default': {'name': 42},
          'Profile 12': {},
          'Profile x': {},
          'Profile 2/other': {},
          '../Default': {},
          r'Profile \d': {},
        }
      }
    }));
    expect(profiles.map((p) => p.directory), ['Default', 'Profile 12']);
    expect(profiles.map((p) => p.name), ['Default', 'Profile 12']);
    var launched = false;
    final tool = NetdiskBrowserTool(
        home: '/fake',
        isMacOS: true,
        run: (_, __) async {
          launched = true;
          return ProcessResult(0, 0, '', '');
        });
    await expectLater(
        tool.launch(
            const NetdiskBrowser(
                name: 'Chrome',
                application: '/Applications/Google Chrome.app',
                localStatePath: '/chosen/Local State',
                profiles: []),
            const NetdiskBrowserProfile('../Profile 2', 'bad'),
            const NetdiskSource(
                provider: 'quark', url: 'https://pan.quark.cn/s/a')),
        throwsA(isA<NetdiskException>()));
    expect(launched, isFalse);
  });

  test('permission failures include the attempted Local State path', () async {
    final tool = NetdiskBrowserTool(readText: (path) async {
      throw FileSystemException('Cannot open file', path,
          const OSError('Operation not permitted', 1));
    });
    await expectLater(
        tool.readProfiles('/real home/Local State'),
        throwsA(isA<NetdiskException>()
            .having((e) => e.reasonCode, 'reason', 'profile_permission_denied')
            .having(
                (e) => e.message, 'path', contains('/real home/Local State'))
            .having((e) => e.message, 'OS error', contains('1'))));
  });

  test('empty profiles and malformed profile metadata are explicit failures',
      () async {
    for (final state in ['{}', '{"profile":{"info_cache":{}}}']) {
      final tool = NetdiskBrowserTool(readText: (_) async => state);
      await expectLater(
          tool.readProfiles('/chosen/Local State'),
          throwsA(isA<NetdiskException>()
              .having((e) => e.reasonCode, 'reason', 'empty_profiles')));
    }
    for (final state in [
      '[]',
      '{"profile":[]}',
      '{"profile":{"info_cache":[]}}'
    ]) {
      final tool = NetdiskBrowserTool(readText: (_) async => state);
      await expectLater(
          tool.readProfiles('/chosen/Local State'),
          throwsA(isA<NetdiskException>()
              .having((e) => e.reasonCode, 'reason', 'invalid_profile')));
    }
  });

  test('missing HOME is diagnosed before any guessed filesystem reads',
      () async {
    final reads = <String>[];
    final tool = NetdiskBrowserTool(
        home: '',
        isMacOS: true,
        appExists: (_) async => true,
        readText: (path) async {
          reads.add(path);
          return '{}';
        });
    await expectLater(
        tool.browsers(),
        throwsA(isA<NetdiskException>()
            .having((e) => e.reasonCode, 'reason', 'invalid_home')));
    expect(reads, isEmpty);
  });

  test('discovers Chrome and Edge using only Local State profile display names',
      () async {
    final reads = <String>[];
    final launches = <(String, List<String>)>[];
    final tool = NetdiskBrowserTool(
        home: '/fake user',
        isMacOS: true,
        appExists: (path) async => path.startsWith('/Applications/'),
        readText: (path) async {
          reads.add(path);
          return jsonEncode({
            'profile': {
              'info_cache': {
                'Default': {
                  'name': '学习',
                  'user_name': 'must-not-use@example.test'
                },
                'Profile 2': {'name': '工作'},
                '../invalid': {'name': '错误'},
              }
            },
            'os_crypt': {'encrypted_key': 'must-not-use'}
          });
        },
        run: (executable, arguments) async {
          launches.add((executable, arguments));
          return ProcessResult(0, 0, '', '');
        });
    final browsers = await tool.browsers();
    expect(browsers.map((b) => b.name), ['Google Chrome', 'Microsoft Edge']);
    expect(browsers.first.profiles.map((p) => p.name), ['学习', '工作']);
    expect(reads, [
      '/fake user/Library/Application Support/Google/Chrome/Local State',
      '/fake user/Library/Application Support/Microsoft Edge/Local State',
    ]);
    for (final browser in browsers) {
      await tool.launch(
          browser,
          browser.profiles.last,
          const NetdiskSource(
              provider: 'quark', url: 'https://pan.quark.cn/s/a?pwd=abcd'));
      expect(launches.last.$1, '/usr/bin/open');
      expect(launches.last.$2, [
        '-n',
        '-a',
        browser.application,
        '--args',
        '--profile-directory=Profile 2',
        'https://pan.quark.cn/s/a?pwd=abcd',
      ]);
    }
  });

  test('manual profile file is session-only and credential files are rejected',
      () async {
    final reads = <String>[];
    final tool = NetdiskBrowserTool(readText: (path) async {
      reads.add(path);
      return '{"profile":{"info_cache":{"Default":{"name":"临时选择"}}}}';
    });
    expect(
        (await tool.readProfiles('/chosen/Local State')).single.name, '临时选择');
    await expectLater(
        tool.readProfiles('/chosen/Cookies'), throwsA(isA<NetdiskException>()));
    expect(reads, ['/chosen/Local State']);
  });

  test('a manually chosen profile root is used for this launch only', () async {
    final launches = <List<String>>[];
    final tool = NetdiskBrowserTool(
        home: '/fake',
        isMacOS: true,
        run: (executable, arguments) async {
          launches.add(arguments);
          return ProcessResult(0, 0, '', '');
        });
    await tool.launch(
        const NetdiskBrowser(
            name: 'Google Chrome',
            application: '/Applications/Google Chrome.app',
            localStatePath: '/chosen profile/Local State',
            profiles: []),
        const NetdiskBrowserProfile('Profile 2', '工作'),
        const NetdiskSource(
            provider: 'quark', url: 'https://pan.quark.cn/s/a'));
    expect(launches.single, contains('--profile-directory=Profile 2'));
    expect(launches.single, contains('--user-data-dir=/chosen profile'));
  });

  test(
      'system launch preserves the selected profile, custom root and claim URL',
      () async {
    final launches = <(String, List<String>)>[];
    final tool = NetdiskBrowserTool(
        home: '/fake',
        isMacOS: true,
        run: (executable, arguments) async {
          launches.add((executable, arguments));
          return ProcessResult(0, 0, '', '');
        });
    for (final name in ['Google Chrome', 'Microsoft Edge']) {
      await tool.launch(
          NetdiskBrowser(
              name: name,
              application: '/fake/Applications/$name.app',
              localStatePath: '/custom root/Local State',
              profiles: []),
          const NetdiskBrowserProfile('Default', '实际资料'),
          const NetdiskSource(
              provider: 'quark', url: 'https://pan.quark.cn/s/a?pwd=abcd#file'),
          requestId: 'request with space/&');
      expect(launches.last.$1, '/usr/bin/open');
      expect(launches.last.$2.take(6), [
        '-n',
        '-a',
        '/fake/Applications/$name.app',
        '--args',
        '--profile-directory=Default',
        '--user-data-dir=/custom root'
      ]);
      final url = Uri.parse(launches.last.$2.last);
      expect(url.host, 'pan.quark.cn');
      expect(url.queryParameters,
          {'pwd': 'abcd', 'gopeed_request': 'request with space/&'});
      expect(url.fragment, 'file');
    }
  });

  test('process startup exceptions and failed launch results are actionable',
      () async {
    for (final code in [2, 13, -1]) {
      final tool = NetdiskBrowserTool(
          isMacOS: true,
          run: (executable, arguments) async {
            if (code == -1) return ProcessResult(0, 1, '', 'failed');
            throw ProcessException(
                executable, arguments, 'Cannot start browser', code);
          });
      await expectLater(
          tool.launch(
              const NetdiskBrowser(
                  name: 'Google Chrome',
                  application: '/Applications/Google Chrome.app',
                  localStatePath: '/custom/Local State',
                  profiles: []),
              const NetdiskBrowserProfile('Default', '默认'),
              const NetdiskSource(
                  provider: 'quark', url: 'https://pan.quark.cn/s/a')),
          throwsA(isA<NetdiskException>()
              .having((e) => e.reasonCode, 'reason', 'browser_launch_failed')));
    }
  });

  test('default launcher returns while a newly started browser is still alive',
      () async {
    final root = await Directory.systemTemp.createTemp('netdisk-launch-');
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    Socket? socket;
    StreamIterator<String>? signals;
    int? processId;
    try {
      final app = '${root.path}/Google Chrome.app';
      final executable = File('$app/Contents/MacOS/Google Chrome');
      await executable.parent.create(recursive: true);
      await File('$app/Contents/Info.plist').writeAsString('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Google Chrome</string>
<key>CFBundleIdentifier</key><string>test.kownload.launch.${DateTime.now().microsecondsSinceEpoch}</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
''');
      // LaunchServices may accept a script bundle without executing it. A native
      // fixture exercises the real app-launch boundary and records the same argv.
      final source = File('${root.path}/browser_fixture.c');
      await source.writeAsString(r'''
#include <stdio.h>
#include <unistd.h>
#include <limits.h>
#include <sys/socket.h>
#include <netinet/in.h>
int main(int argc, char **argv) {
  int signal = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in address = {0};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(FIXTURE_PORT);
  if (signal < 0 || connect(signal, (struct sockaddr *)&address,
                            sizeof(address)) != 0) return 3;
  char pid[32];
  int length = snprintf(pid, sizeof(pid), "%d\n", getpid());
  if (send(signal, pid, length, 0) != length) return 4;
  // The test releases this gate only after launch() has returned.
  char command;
  if (recv(signal, &command, 1, 0) != 1 || command != 'W') return 5;
  char path[PATH_MAX];
  snprintf(path, sizeof(path), "%s.invocation", argv[0]);
  FILE *file = fopen(path, "w");
  if (!file) return 2;
  fprintf(file, "%d\n", getpid());
  for (int i = 1; i < argc; i++) fprintf(file, "%s\n", argv[i]);
  if (fclose(file) != 0) return 6;
  if (send(signal, "ready\n", 6, 0) != 6) return 7;
  // Stay alive until test cleanup, without depending on a timed sleep.
  recv(signal, &command, 1, 0);
  close(signal);
  return 0;
}
'''
          .replaceAll('FIXTURE_PORT', '${server.port}'));
      final compile = await Process.run(
          '/usr/bin/xcrun', ['clang', source.path, '-o', executable.path]);
      expect(compile.exitCode, 0,
          reason: '${compile.stdout}\n${compile.stderr}');
      final invocation = File('${executable.path}.invocation');
      final tool = NetdiskBrowserTool(home: root.path, isMacOS: true);
      try {
        await tool
            .launch(
                NetdiskBrowser(
                    name: 'Google Chrome',
                    application: app,
                    localStatePath: '${root.path}/Local State',
                    profiles: []),
                const NetdiskBrowserProfile('Default', '默认'),
                const NetdiskSource(
                    provider: 'quark', url: 'https://pan.quark.cn/s/a'),
                requestId: 'claim')
            .timeout(const Duration(seconds: 3));
        socket = await server.first;
        signals = StreamIterator(socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()));
        expect(await signals.moveNext(), isTrue);
        processId = int.parse(signals.current);
        // open(1) completion does not mean the app has written its argv yet.
        expect(await invocation.exists(), isFalse);
        socket.write('W');
        expect(await signals.moveNext(), isTrue);
        expect(signals.current, 'ready');
        final args = await invocation.readAsLines();
        expect(int.parse(args.first), processId);
        expect(args.skip(1), [
          '--profile-directory=Default',
          '--user-data-dir=${root.path}',
          'https://pan.quark.cn/s/a?gopeed_request=claim',
        ]);
        expect(
            (await Process.run('/bin/kill', ['-0', '$processId'])).exitCode, 0);
      } finally {
        if (processId == null && await invocation.exists()) {
          processId = int.tryParse((await invocation.readAsLines()).first);
        }
      }
    } finally {
      socket?.write('Q');
      await socket?.flush();
      if (processId != null) {
        Process.killPid(processId, ProcessSignal.sigterm);
      }
      await signals?.cancel();
      socket?.destroy();
      await server.close();
      await root.delete(recursive: true);
    }
  });

  test('default launcher reports an application missing at launch time',
      () async {
    final root = await Directory.systemTemp.createTemp('netdisk-invalid-app-');
    try {
      final app = '${root.path}/Google Chrome.app';
      // The app can disappear after discovery (e.g. during a browser update).
      final tool = NetdiskBrowserTool(home: root.path, isMacOS: true);
      await expectLater(
          tool.launch(
              NetdiskBrowser(
                  name: 'Google Chrome',
                  application: app,
                  localStatePath: '${root.path}/Local State',
                  profiles: []),
              const NetdiskBrowserProfile('Default', '默认'),
              const NetdiskSource(
                  provider: 'quark', url: 'https://pan.quark.cn/s/a')),
          throwsA(isA<NetdiskException>()
              .having((e) => e.reasonCode, 'reason', 'browser_launch_failed')));
    } finally {
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
