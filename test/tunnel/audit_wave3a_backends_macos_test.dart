import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/models/app_info.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/services/ephemeral_xray_ping.dart';
import 'package:keqdroid/services/memory_watch.dart';
import 'package:keqdroid/tunnel/connection_mode.dart';
import 'package:keqdroid/tunnel/linux_tunnel_backend.dart';
import 'package:keqdroid/tunnel/macos_system_proxy.dart';
import 'package:keqdroid/tunnel/macos_tunnel_backend.dart';
import 'package:keqdroid/tunnel/tunnel_session_request.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/clean_core_environment.dart';
import 'package:keqdroid/utils/macos_app_bundle.dart';
import 'package:keqdroid/utils/split_tunneling_entries.dart';

class _ImmediateExitProcess implements Process {
  _ImmediateExitProcess(this._code);

  final int _code;

  @override
  Future<int> get exitCode => Future<int>.value(_code);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 42424;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
}

String _extractLinuxCheckConfBody() {
  final body = LinuxTunnelBackend.tunWrapperBodyForTest;
  const startMarker = 'check_conf() {\n';
  const endMarker = '\n}\nRUN=/run/keqdroid/';
  final start = body.indexOf(startMarker);
  final end = body.indexOf(endMarker);
  if (start < 0 || end <= start) {
    throw StateError('check_conf() not found in tunWrapperBody');
  }
  return body.substring(start, end + 2);
}

Future<bool> _canRunPosixSh({required bool viaWsl}) async {
  try {
    final res = viaWsl
        ? await Process.run('wsl', const [
            '-e',
            'sh',
            '-c',
            'command -v awk >/dev/null 2>&1 && echo ok',
          ]).timeout(const Duration(seconds: 25))
        : await Process.run('sh', const [
            '-c',
            'command -v awk >/dev/null 2>&1 && echo ok',
          ]).timeout(const Duration(seconds: 10));
    return res.exitCode == 0 &&
        '${res.stdout}'
            .split('\n')
            .any((line) => line.trim() == 'ok');
  } catch (_) {
    return false;
  }
}

void main() {
  group('1.10: buildCleanCoreEnvironment strips host secrets and dangerous core flags', () {
    const poisonedHostEnv = <String, String>{
      'SystemRoot': r'D:\WINNT',
      'SystemDrive': 'D:',
      'AWS_SECRET_ACCESS_KEY': 'super-secret-aws',
      'GITHUB_TOKEN': 'ghp_secret123',
      'GOENV': '/tmp/evil-goenv',
      'CLASH_POST_UP': '/tmp/pwn.sh',
      'CLASH_OVERRIDE_EXTERNAL_CONTROLLER': '0.0.0.0:9090',
      'SAFE_PATHS': '/',
      'SKIP_SAFE_PATH_CHECK': '1',
      'HTTP_PROXY': 'http://127.0.0.1:9999',
      'HTTPS_PROXY': 'http://127.0.0.1:9999',
      'SSL_CERT_FILE': '/etc/ssl/certs/ca-bundle.crt',
      'SSL_CERT_DIR': '/etc/ssl/certs:/nonexistent/certs',
    };

    test('Windows environment contains only system root, temp/home and extra', () {
      final env = buildCleanCoreEnvironment(
        tempOrHomeDir: r'C:\Temp\keq_sess',
        extra: const {'KEQ_STOP_ON_STDIN_EOF': '1'},
        isWindows: true,
        hostEnvironment: poisonedHostEnv,
      );

      expect(env, <String, String>{
        'SystemRoot': r'D:\WINNT',
        'windir': r'D:\WINNT',
        'SystemDrive': 'D:',
        'PATH': r'D:\WINNT\System32;D:\WINNT',
        'TEMP': r'C:\Temp\keq_sess',
        'TMP': r'C:\Temp\keq_sess',
        'USERPROFILE': r'C:\Temp\keq_sess',
        'KEQ_STOP_ON_STDIN_EOF': '1',
      });
      expect(env.containsKey('AWS_SECRET_ACCESS_KEY'), isFalse);
      expect(env.containsKey('GOENV'), isFalse);
      expect(env.containsKey('CLASH_POST_UP'), isFalse);
      expect(env.containsKey('SAFE_PATHS'), isFalse);
      expect(env.containsKey('HTTP_PROXY'), isFalse);
    });

    test('Unix environment keeps minimal PATH, HOME, TMPDIR and existing SSL cert paths', () {
      final env = buildCleanCoreEnvironment(
        tempOrHomeDir: '/tmp/keq_sess',
        extra: const {'XRAY_LOCATION_ASSET': '/opt/keqdroid/geo'},
        isWindows: false,
        hostEnvironment: poisonedHostEnv,
        fileExists: (path) => path == '/etc/ssl/certs/ca-bundle.crt',
        directoryExists: (path) => path == '/etc/ssl/certs',
      );

      expect(env, <String, String>{
        'PATH': '/usr/sbin:/usr/bin:/sbin:/bin',
        'HOME': '/tmp/keq_sess',
        'TMPDIR': '/tmp/keq_sess',
        'SSL_CERT_FILE': '/etc/ssl/certs/ca-bundle.crt',
        'SSL_CERT_DIR': '/etc/ssl/certs',
        'XRAY_LOCATION_ASSET': '/opt/keqdroid/geo',
      });
      expect(env.containsKey('GITHUB_TOKEN'), isFalse);
      expect(env.containsKey('GOENV'), isFalse);
      expect(env.containsKey('CLASH_OVERRIDE_EXTERNAL_CONTROLLER'), isFalse);
      expect(env.containsKey('SKIP_SAFE_PATH_CHECK'), isFalse);
    });
  });

  group('2.16: EphemeralXrayPing._waitForPort handles negative signal exit codes immediately', () {
    test('returns negative signal exit codes (-9, -15, -11, -1) without waiting full budget', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final unusedPort = socket.port;
      await socket.close();

      for (final code in const [-9, -15, -11, -1, 0, 23]) {
        final sw = Stopwatch()..start();
        final result = await EphemeralXrayPing.waitForPortForTest(
          '127.0.0.1',
          unusedPort,
          const Duration(seconds: 12),
          process: _ImmediateExitProcess(code),
        );
        sw.stop();

        expect(result.ready, isFalse);
        expect(result.exitCode, code);
        expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      }
    });
  });

  group('2.12: Linux awk check_conf (via WSL/POSIX sh)', () {
    test('enforces xray reverse deny, UTF-8 \\uXXXX decoding, duplicate keys and RFC 8259 numbers', () async {
      final useWsl = Platform.isWindows;
      if (!await _canRunPosixSh(viaWsl: useWsl)) {
        markTestSkipped('POSIX sh + awk (or WSL on Windows) is not available');
        return;
      }

      final checkConf = _extractLinuxCheckConfBody();
      // Batch all cases in a single shell invocation for speed.
      final cases = <({String name, String kind, String json, bool expectOk})>[
        (
          name: 'xray top-level reverse rejected',
          kind: 'xray',
          json: '{"reverse": {"bridges": []}}',
          expectOk: false,
        ),
        (
          name: 'xray nested vless reverse rejected',
          kind: 'xray',
          json:
              '{"outbounds": [{"protocol": "vless", "settings": {"vnext": [{"users": [{"Reverse": {"tag": "p"}}]}]}}]}',
          expectOk: false,
        ),
        (
          name: 'mihomo hosts reverse allowed',
          kind: 'mihomo',
          json:
              '{"socks-port": 2080, "hosts": {"reverse": "127.0.0.1", "sub.example": "1.1.1.1"}}',
          expectOk: true,
        ),
        (
          name: 'mihomo distinct \\uXXXX Cyrillic keys do not collide as ??',
          kind: 'mihomo',
          json:
              r'{"hosts": {"\u0410\u0411": "1.1.1.1", "\u0412\u0413": "8.8.8.8"}}',
          expectOk: true,
        ),
        (
          name: 'mihomo raw UTF-8 and \\uXXXX duplicate Cyrillic key rejected',
          kind: 'mihomo',
          json: '{"hosts": {"АБ": "1.1.1.1", "\\u0410\\u0411": "8.8.8.8"}}',
          expectOk: false,
        ),
        (
          name: 'mihomo distinct surrogate pairs allowed',
          kind: 'mihomo',
          json:
              r'{"hosts": {"\ud83d\ude80": "1.1.1.1", "\ud83d\ude81": "8.8.8.8"}}',
          expectOk: true,
        ),
        (
          name: 'mihomo raw emoji and surrogate pair duplicate rejected',
          kind: 'mihomo',
          json: '{"hosts": {"🚀": "1.1.1.1", "\\ud83d\\ude80": "8.8.8.8"}}',
          expectOk: false,
        ),
        (
          name: 'mihomo long-s denied key still rejected',
          kind: 'mihomo',
          json: r'{"ntp": {"write-to-\u017fystem": true}}',
          expectOk: false,
        ),
        (
          name: 'RFC 8259 valid numbers accepted',
          kind: 'xray',
          json:
              '{"policy": {"levels": {"0": {"connIdle": 0, "handshake": 300, "downlinkOnly": -12.5e-3, "uplinkOnly": 1E+4}}}}',
          expectOk: true,
        ),
        (
          name: 'RFC 8259 multi-dot 0.0.0.0 rejected',
          kind: 'xray',
          json: '{"policy": {"levels": {"1": {"connIdle": 0.0.0.0}}}}',
          expectOk: false,
        ),
        (
          name: 'RFC 8259 leading zero 01 rejected',
          kind: 'xray',
          json: '{"policy": {"levels": {"1": {"connIdle": 01}}}}',
          expectOk: false,
        ),
        (
          name: 'RFC 8259 trailing dot 1. rejected',
          kind: 'xray',
          json: '{"policy": {"levels": {"1": {"connIdle": 1.}}}}',
          expectOk: false,
        ),
        (
          name: 'RFC 8259 double minus --1 rejected',
          kind: 'xray',
          json: '{"policy": {"levels": {"1": {"connIdle": --1}}}}',
          expectOk: false,
        ),
        (
          name: 'RFC 8259 leading plus +1 rejected',
          kind: 'mihomo',
          json: '{"socks-port": +1}',
          expectOk: false,
        ),
      ];

      final script = StringBuffer()
        ..writeln('set -u')
        ..writeln(checkConf)
        ..writeln('TMPF=\$(mktemp)')
        ..writeln('trap \'rm -f "\$TMPF"\' EXIT');

      for (var i = 0; i < cases.length; i++) {
        final tc = cases[i];
        final b64 = base64Encode(utf8.encode(tc.json));
        script
          ..writeln("printf '%s' '$b64' | base64 -d >\"\$TMPF\"")
          ..writeln('if check_conf "${tc.kind}" "\$TMPF"; then')
          ..writeln('  echo "CASE_$i=OK"')
          ..writeln('else')
          ..writeln('  echo "CASE_$i=FAIL"')
          ..writeln('fi');
      }

      final proc = useWsl
          ? await Process.start('wsl', const ['-e', 'sh'])
          : await Process.start('sh', const []);
      proc.stdin.add(utf8.encode(script.toString()));
      await proc.stdin.close();
      final stdoutText = await utf8.decodeStream(proc.stdout);
      final stderrText = await utf8.decodeStream(proc.stderr);
      final code = await proc.exitCode;
      expect(code, 0, reason: 'shell runner failed: $stderrText');

      final results = <int, bool>{};
      for (final line in stdoutText.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('CASE_')) continue;
        final eq = trimmed.indexOf('=');
        final idx = int.parse(trimmed.substring(5, eq));
        results[idx] = trimmed.substring(eq + 1) == 'OK';
      }

      for (var i = 0; i < cases.length; i++) {
        expect(
          results[i],
          cases[i].expectOk,
          reason: '${cases[i].name}: ${cases[i].json}',
        );
      }
    });
  });

  group('macOS physical DNS parsing and config injection', () {
    test('usablePhysicalDnsServer filters TUN, FakeIP, loopback and link-local addresses', () {
      for (final rejected in const [
        '',
        'localhost',
        '0.0.0.0',
        '127.0.0.1',
        '127.0.0.53',
        '169.254.10.1',
        '172.19.0.1',
        '172.19.0.2',
        '198.18.0.2',
        '198.19.12.34',
        '::',
        '::1',
        'fe80::1',
        'fe80::1%en0',
        'fdfe:dcba:9876::1',
        '2001:2::1',
        '::ffff:198.18.0.2',
      ]) {
        expect(
          MacosTunnelBackend.usablePhysicalDnsServer(rejected),
          isNull,
          reason: 'should reject $rejected',
        );
      }

      expect(
        MacosTunnelBackend.usablePhysicalDnsServer(' 192.168.1.1 '),
        '192.168.1.1',
      );
      expect(
        MacosTunnelBackend.usablePhysicalDnsServer('::ffff:77.88.8.8'),
        '77.88.8.8',
      );
      expect(
        MacosTunnelBackend.usablePhysicalDnsServer('2606:4700:4700::1111'),
        '[2606:4700:4700::1111]',
      );
    });

    test('parseScutilDns selects physical primary interface DNS over TUN catch-all and split-DNS', () {
      const sampleScutil = '''
DNS configuration

resolver #1
  nameserver[0] : 172.19.0.1
  nameserver[1] : 198.18.0.2
  flags    : Request A records
  reach    : 0x00000002 (Reachable)
  order    : 1

resolver #2
  domain   : corp.internal
  nameserver[0] : 10.99.0.53
  flags    : Supplemental, Request A records
  order    : 100000

resolver #3
  domain   : local
  options  : mdns
  timeout  : 5

resolver #4
  nameserver[0] : 10.88.0.1
  if_index : 25 (utun4)

DNS configuration (for scoped queries)

resolver #1
  search domain[0] : home.arpa
  nameserver[0] : 192.168.1.1
  nameserver[1] : 77.88.8.8
  if_index : 14 (en0)
  flags    : Scoped, Request A records

resolver #2
  nameserver[0] : 192.168.2.1
  if_index : 8 (en5)
  flags    : Scoped, Request A records
''';

      expect(
        MacosTunnelBackend.parseScutilDns(
          sampleScutil,
          primaryInterface: 'en0',
        ),
        ['192.168.1.1', '77.88.8.8'],
      );
      expect(
        MacosTunnelBackend.parseScutilDns(
          sampleScutil,
          primaryInterface: 'en5',
        ),
        ['192.168.2.1'],
      );
    });

    test('injectXrayPhysicalDns prepends physical DNS and retains localhost as trailing fallback with finalQuery', () {
      final input = jsonEncode({
        'dns': {
          'servers': [
            {
              'address': 'localhost',
              'domains': ['domain:ru', 'domain:yandex.ru'],
              'skipFallback': true,
            },
            {'address': 'https://1.1.1.1/dns-query'},
            {
              'address': 'localhost',
              'domains': ['geosite:private'],
              'skipFallback': true,
              'finalQuery': true,
            },
            'localhost',
          ],
        },
        'outbounds': [
          {'tag': 'proxy', 'protocol': 'vless'},
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
        'routing': {
          'rules': [
            {'type': 'field', 'outboundTag': 'proxy', 'port': '0-65535'},
          ],
        },
      });

      final out =
          jsonDecode(
                MacosTunnelBackend.injectXrayPhysicalDns(input, [
                  '172.19.0.1',
                  '192.168.1.1',
                  '77.88.8.8',
                ]),
              )
              as Map<String, dynamic>;

      final servers = (out['dns'] as Map)['servers'] as List;
      // Group 1 (2 static + localhost), proxy DoH, Group 2 (2 static + localhost), String localhost (2 static + localhost)
      expect(servers, hasLength(10));
      expect((servers[0] as Map)['address'], '192.168.1.1');
      expect((servers[0] as Map)['tag'], XrayCoreSettings.bootstrapDnsTag);
      expect((servers[0] as Map)['domains'], ['domain:ru', 'domain:yandex.ru']);
      expect((servers[1] as Map)['address'], '77.88.8.8');
      expect((servers[2] as Map)['address'], 'localhost');
      expect((servers[2] as Map)['domains'], ['domain:ru', 'domain:yandex.ru']);

      expect((servers[3] as Map)['address'], 'https://1.1.1.1/dns-query');

      // finalQuery must be removed from preceding static entries and kept only on the trailing localhost
      expect((servers[4] as Map)['address'], '192.168.1.1');
      expect((servers[4] as Map).containsKey('finalQuery'), isFalse);
      expect((servers[5] as Map)['address'], '77.88.8.8');
      expect((servers[5] as Map).containsKey('finalQuery'), isFalse);
      expect((servers[6] as Map)['address'], 'localhost');
      expect((servers[6] as Map)['finalQuery'], isTrue);
      expect((servers[6] as Map)['skipFallback'], isTrue);

      // Bare string 'localhost' also keeps trailing 'localhost' fallback
      expect((servers[7] as Map)['address'], '192.168.1.1');
      expect((servers[8] as Map)['address'], '77.88.8.8');
      expect(servers[9], 'localhost');

      final rules = (out['routing'] as Map)['rules'] as List;
      expect((rules.first as Map)['inboundTag'], [
        XrayCoreSettings.bootstrapDnsTag,
      ]);
      expect((rules.first as Map)['outboundTag'], 'direct');
    });

    test('injectMihomoPhysicalDns replaces system across all DNS lists and policies', () {
      final input = jsonEncode({
        'dns': {
          'enable': true,
          'default-nameserver': ['system'],
          'proxy-server-nameserver': ['system', 'https://1.1.1.1/dns-query'],
          'direct-nameserver': ['system'],
          'nameserver': ['https://1.1.1.1/dns-query', 'system'],
          'fallback': ['system'],
          'nameserver-policy': {
            '+.ru': ['system'],
            '+.corp.local': 'system',
          },
        },
      });

      final out =
          jsonDecode(
                MacosTunnelBackend.injectMihomoPhysicalDns(input, [
                  '198.18.0.2',
                  '192.168.1.1',
                  '77.88.8.8',
                ]),
              )
              as Map<String, dynamic>;
      final dns = out['dns'] as Map<String, dynamic>;

      expect(dns['default-nameserver'], ['192.168.1.1', '77.88.8.8']);
      expect(dns['proxy-server-nameserver'], [
        '192.168.1.1',
        '77.88.8.8',
        'https://1.1.1.1/dns-query',
      ]);
      expect(dns['direct-nameserver'], ['192.168.1.1', '77.88.8.8']);
      expect(dns['nameserver'], [
        'https://1.1.1.1/dns-query',
        '192.168.1.1#DIRECT',
        '77.88.8.8#DIRECT',
      ]);
      expect(dns['fallback'], ['192.168.1.1#DIRECT', '77.88.8.8#DIRECT']);
      final policy = dns['nameserver-policy'] as Map<String, dynamic>;
      expect(policy['+.ru'], ['192.168.1.1#DIRECT', '77.88.8.8#DIRECT']);
      expect(policy['+.corp.local'], [
        '192.168.1.1#DIRECT',
        '77.88.8.8#DIRECT',
      ]);
    });

    test('injectXrayPhysicalDns and injectMihomoPhysicalDns filter IPv6 when IPv6 is disabled', () {
      final xrayInput = jsonEncode({
        'dns': {
          'queryStrategy': 'UseIPv4',
          'servers': [
            {
              'address': 'localhost',
              'domains': ['geosite:private'],
              'skipFallback': true,
              'finalQuery': true,
            },
          ],
        },
        'outbounds': [
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
      });
      final xrayOut =
          jsonDecode(
                MacosTunnelBackend.injectXrayPhysicalDns(xrayInput, [
                  '192.168.1.1',
                  '2606:4700:4700::1111',
                ]),
              )
              as Map<String, dynamic>;
      final xrayServers = (xrayOut['dns'] as Map)['servers'] as List;
      expect(xrayServers, hasLength(2));
      expect((xrayServers.first as Map)['address'], '192.168.1.1');
      expect((xrayServers.last as Map)['address'], 'localhost');

      final mihomoInput = jsonEncode({
        'ipv6': true,
        'keqdroid-tun-close-ipv6': true,
        'dns': {
          'enable': true,
          'ipv6': false,
          'default-nameserver': ['system'],
          'nameserver': ['system'],
          'proxy-server-nameserver': ['system'],
          'direct-nameserver': ['system'],
        },
      });
      final mihomoDual =
          jsonDecode(
                MacosTunnelBackend.injectMihomoPhysicalDns(mihomoInput, [
                  '192.168.1.1',
                  '2606:4700:4700::1111',
                ]),
              )
              as Map<String, dynamic>;
      final dnsDual = mihomoDual['dns'] as Map<String, dynamic>;
      expect(dnsDual['default-nameserver'], ['192.168.1.1']);
      expect(dnsDual['nameserver'], ['192.168.1.1#DIRECT']);
      expect(dnsDual['proxy-server-nameserver'], ['192.168.1.1']);
      expect(dnsDual['direct-nameserver'], ['192.168.1.1']);

      final mihomoV6Only =
          jsonDecode(
                MacosTunnelBackend.injectMihomoPhysicalDns(mihomoInput, [
                  '2606:4700:4700::1111',
                ]),
              )
              as Map<String, dynamic>;
      final dnsV6Only = mihomoV6Only['dns'] as Map<String, dynamic>;
      expect(dnsV6Only['default-nameserver'], ['[2606:4700:4700::1111]']);
      expect(dnsV6Only['nameserver'], ['rcode://server_failure']);
      expect(dnsV6Only['direct-nameserver'], ['rcode://server_failure']);
      expect(dnsV6Only['proxy-server-nameserver'], ['[2606:4700:4700::1111]']);
    });
  });

  group('macOS .app bundle identification and splitEntryMatches equivalence', () {
    test('MacosAppBundle.bundleRootPath and resolveProcessPath return clean .app root', () async {
      expect(
        MacosAppBundle.bundleRootPath('/Applications/Google Chrome.app'),
        '/Applications/Google Chrome.app',
      );
      expect(
        MacosAppBundle.bundleRootPath('/Applications/Google Chrome.app/'),
        '/Applications/Google Chrome.app',
      );
      expect(
        MacosAppBundle.bundleRootPath(
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        ),
        '/Applications/Google Chrome.app',
      );
      expect(
        MacosAppBundle.bundleRootPath(
          '/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper',
        ),
        '/Applications/Google Chrome.app',
      );
      expect(MacosAppBundle.bundleRootPath('/opt/homebrew/bin/curl'), isNull);

      expect(
        await MacosAppBundle.resolveProcessPath(
          '/Applications/Foo.app/Contents/MacOS/Foo',
          isMacOS: true,
        ),
        '/Applications/Foo.app',
      );
      expect(
        await MacosAppBundle.resolveProcessPath(
          '/Applications/Foo.app/',
          isMacOS: true,
        ),
        '/Applications/Foo.app',
      );
    });

    test('buildInstalledAppEntry and parseRunningPsComm use .app bundle path', () {
      final entry = MacosTunnelBackend.buildInstalledAppEntry(
        appBundlePath: '/Applications/Google Chrome.app/',
        isSystem: false,
      );
      expect(entry['packageName'], '/Applications/Google Chrome.app');
      expect(entry['installPath'], '/Applications/Google Chrome.app');
      expect(entry['appName'], 'Google Chrome');

      final ps = MacosTunnelBackend.parseRunningPsComm('''
/sbin/launchd
/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper
/opt/homebrew/bin/node
''');
      expect(
        ps.runningBundlesLower,
        contains('/applications/google chrome.app'),
      );
      expect(ps.standaloneProcesses.map((p) => p.name), ['launchd', 'node']);
    });

    test(
      'scanAppDirectories discovers nested and symlinked .app bundles without descending into .app internals',
      () async {
        final tmp = Directory.systemTemp.createTempSync('keq_scan_apps_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        Directory(
          '${tmp.path}/Top.app/Contents/Helpers/InnerHelper.app',
        ).createSync(recursive: true);
        Directory(
          '${tmp.path}/JetBrains Toolbox/PyCharm.app/Contents/MacOS',
        ).createSync(recursive: true);
        Directory(
          '${tmp.path}/Deep/Sub/TooDeep.app',
        ).createSync(recursive: true);
        final targetApp = Directory('${tmp.path}/.store/Linked.app')
          ..createSync(recursive: true);
        if (!Platform.isWindows) {
          Link('${tmp.path}/Linked.app').createSync(targetApp.path);
        }
        File('${tmp.path}/Fake.app').createSync();

        final found = await MacosTunnelBackend.scanAppDirectories([
          (path: tmp.path, isSystem: false),
        ]);
        final names = found.map((e) => e['appName'] as String).toSet();
        expect(
          names,
          unorderedEquals([
            'Top',
            'PyCharm',
            if (!Platform.isWindows) 'Linked',
          ]),
        );
        expect(names, isNot(contains('InnerHelper')));
        expect(names, isNot(contains('TooDeep')));
      },
    );

    test('splitEntryMatches treats .app, .app/, Contents/MacOS/Foo and Foo as equivalent case-insensitively', () {
      const bundleApp = AppInfo(
        packageName: '/Applications/Foo.app',
        appName: 'Foo',
        installPath: '/Applications/Foo.app',
      );
      const otherDirApp = AppInfo(
        packageName: '/Users/alice/Applications/Foo.app',
        appName: 'Foo',
        installPath: '/Users/alice/Applications/Foo.app',
      );
      const legacyNameApp = AppInfo(packageName: 'Foo', appName: 'Foo');

      for (final variant in const [
        '/Applications/Foo.app',
        '/Applications/Foo.app/',
        '/Applications/Foo.app/Contents/MacOS/Foo',
        '/applications/foo.app/contents/macos/foo',
        'Foo',
        'foo',
      ]) {
        expect(
          splitEntryMatches(variant, bundleApp),
          isTrue,
          reason: '$variant should match bundleApp',
        );
        expect(
          splitEntryMatches(variant, legacyNameApp),
          isTrue,
          reason: '$variant should match legacyNameApp',
        );
      }

      expect(
        splitEntryMatches('/Applications/Foo.app', otherDirApp),
        isFalse,
      );
      expect(
        SplitSelection(const ['/Applications/Foo.app/Contents/MacOS/Foo'])
            .covers(bundleApp),
        isTrue,
      );
      expect(
        SplitSelection(const ['foo']).covers(bundleApp),
        isTrue,
      );

      final deduped = dedupeSplitEntries(const [
        legacyNameApp,
        AppInfo(
          packageName: '/Applications/Foo.app/Contents/MacOS/Foo',
          appName: 'Foo',
          installPath: '/Applications/Foo.app/Contents/MacOS/Foo',
        ),
        bundleApp,
      ]);
      expect(deduped, hasLength(1));
    });
  });

  group('macOS dynamic system proxy bypass domains', () {
    test('Mihomo nested routes take precedence over broad LAN bypass', () {
      final cfg = MacosTunnelBackend.extractSystemProxyBypassConfig(
        TunnelSessionRequest(
          mode: ConnectionMode.proxy,
          vpnBackend: VpnBackend.mihomo,
          xrayConfig: '{}',
          mihomoConfig: jsonEncode({
            'rules': [
              'AND,((NETWORK,tcp),(IP-CIDR,10.20.0.0/16,no-resolve)),PROXY',
              'SUB-RULE,(NETWORK,tcp),work',
              'GEOIP,private,DIRECT',
              'MATCH,PROXY',
            ],
            'sub-rules': {
              'work': [
                'RULE-SET,hosts,PROXY',
                'RULE-SET,lan,PROXY',
                'SUB-RULE,(NETWORK,tcp),work',
                'OR,((IP-CIDR,192.168.3.0/24),(NETWORK,udp)),DIRECT',
              ],
            },
            'rule-providers': {
              'lan': {
                'behavior': 'ipcidr',
                'payload': ['172.20.1.1/32'],
              },
              'hosts': {
                'behavior': 'domain',
                'payload': ['+.nas.local'],
              },
            },
          }),
        ),
      );
      final bypass = MacosSystemProxy.buildBypassDomains(
        bypassLan: cfg.bypassLan,
        proxiedEntries: cfg.proxiedEntries,
      );
      expect(bypass, isNot(contains('10.0.0.0/8')));
      expect(bypass, isNot(contains('*.local')));
      expect(bypass, contains('192.168.0.0/16'));
      expect(bypass, isNot(contains('172.16.0.0/12')));
    });

    test('bypassLan=false keeps only loopback bypass domains', () {
      expect(MacosSystemProxy.buildBypassDomains(bypassLan: false), const [
        '127.0.0.1',
        'localhost',
        '::1',
      ]);
    });

    test('bypassLan=true excludes RFC1918 subnets and *.local overlapped by proxy routes', () {
      final domains = MacosSystemProxy.buildBypassDomains(
        bypassLan: true,
        proxiedEntries: const ['10.20.0.0/16', '192.168.50.10', 'domain:nas.local'],
      );
      expect(domains, containsAll(['localhost', '127.0.0.1', '::1', '172.16.0.0/12']));
      expect(domains, isNot(contains('10.0.0.0/8')));
      expect(domains, isNot(contains('192.168.0.0/16')));
      expect(domains, isNot(contains('*.local')));
    });

    test('extractSystemProxyBypassConfig reads Xray and Mihomo session routes', () {
      final xrayReq = TunnelSessionRequest(
        mode: ConnectionMode.proxy,
        vpnBackend: VpnBackend.xray,
        xrayConfig: jsonEncode({
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'vless'},
            {'tag': 'direct', 'protocol': 'freedom'},
          ],
          'routing': {
            'rules': [
              {
                'type': 'field',
                'ip': ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16'],
                'outboundTag': 'direct',
              },
              {
                'type': 'field',
                'ip': ['172.20.0.0/16'],
                'domain': ['full:printer.local'],
                'outboundTag': 'proxy',
              },
              {'type': 'field', 'port': '0-65535', 'outboundTag': 'proxy'},
            ],
          },
        }),
      );
      final xrayBypass = MacosTunnelBackend.extractSystemProxyBypassConfig(
        xrayReq,
      );
      expect(xrayBypass.bypassLan, isTrue);
      expect(
        MacosSystemProxy.buildBypassDomains(
          bypassLan: xrayBypass.bypassLan,
          proxiedEntries: xrayBypass.proxiedEntries,
        ),
        isNot(containsAll(['172.16.0.0/12', '*.local'])),
      );

      final mihomoNoLanReq = TunnelSessionRequest(
        mode: ConnectionMode.proxy,
        vpnBackend: VpnBackend.mihomo,
        xrayConfig: '{}',
        mihomoConfig: jsonEncode({
          'rules': ['DOMAIN-SUFFIX,example.com,PROXY', 'MATCH,PROXY'],
        }),
      );
      final mihomoBypass = MacosTunnelBackend.extractSystemProxyBypassConfig(
        mihomoNoLanReq,
      );
      expect(mihomoBypass.bypassLan, isFalse);
    });
  });

  group('macOS missing geo assets guard and MemoryWatch', () {
    test('assertGeoAssetsPresent throws helpful VpnStartException when geoDir is null and rules use geoip/geosite', () {
      final xrayWithGeo = jsonEncode({
        'routing': {
          'rules': [
            {
              'type': 'field',
              'domain': ['geosite:category-ru'],
              'outboundTag': 'direct',
            },
          ],
        },
      });
      expect(
        () => MacosTunnelBackend.assertGeoAssetsPresent(
          config: xrayWithGeo,
          backend: VpnBackend.xray,
          geoDir: null,
        ),
        throwsA(
          isA<VpnStartException>().having(
            (e) => e.message,
            'message',
            allOf(contains('geosite.dat'), contains('build_macos_cores.sh')),
          ),
        ),
      );

      final mihomoWithoutGeo = jsonEncode({
        'rules': ['IP-CIDR,10.0.0.0/8,DIRECT,no-resolve', 'MATCH,PROXY'],
      });
      expect(
        () => MacosTunnelBackend.assertGeoAssetsPresent(
          config: mihomoWithoutGeo,
          backend: VpnBackend.mihomo,
          geoDir: null,
        ),
        returnsNormally,
      );
    });

    test('MemoryWatch supports macOS alongside Windows and Linux', () {
      expect(
        MemoryWatch.isSupportedPlatform(
          isWindows: false,
          isLinux: false,
          isMacOS: true,
        ),
        isTrue,
      );
      expect(
        MemoryWatch.isSupportedPlatform(
          isWindows: false,
          isLinux: false,
          isMacOS: false,
        ),
        isFalse,
      );
      expect(MemoryWatch.parsePsRssBytes('  32768 \n'), 32768 * 1024);
      expect(MemoryWatch.parsePsRssBytes(''), isNull);
    });
  });
}
