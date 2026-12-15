import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/macos_tun_service.dart';
import 'package:keqdroid/tunnel/linux_tunnel_backend.dart';
import 'package:keqdroid/tunnel/macos_core_paths.dart';
import 'package:path/path.dart' as p;

String _extractCheckConfFunction(String wrapperBody) {
  final start = wrapperBody.indexOf('check_conf() {\n');
  expect(start, greaterThan(0), reason: 'check_conf() missing in wrapper');
  final endMarker = "\n}\nRUN=/run/keqdroid/\$OWNER";
  final end = wrapperBody.indexOf(endMarker, start);
  expect(end, greaterThan(start), reason: 'end of check_conf() not found');
  return wrapperBody.substring(start, end + 2);
}

String? _findPosixShellWithAwk() {
  final candidates = <String>[
    if (!Platform.isWindows) '/bin/sh',
    if (Platform.isWindows) r'C:\Program Files\Git\bin\sh.exe',
    if (Platform.isWindows) r'C:\Program Files\Git\usr\bin\sh.exe',
  ];
  for (final sh in candidates) {
    if (!File(sh).existsSync()) continue;
    try {
      final args = Platform.isWindows
          ? ['--login', '-c', 'command -v awk && command -v tr && command -v wc']
          : ['-c', 'command -v awk && command -v tr && command -v wc'];
      final res = Process.runSync(sh, args);
      if (res.exitCode == 0) return sh;
    } catch (_) {}
  }
  return null;
}

void main() {
  group('Linux core-tun-root hardening, polkit ostree policy and bounded stop', () {
    final body = LinuxTunnelBackend.tunWrapperBodyForTest;

    test('core-tun-root unsets mihomo path bypass env vars and hardens systemd-run', () {
      expect(body, contains('unset SAFE_PATHS SKIP_SAFE_PATH_CHECK\n'));
      expect(body, contains('-p NoNewPrivileges=yes'));
      expect(body, contains('-p ProtectKernelTunables=yes'));
      expect(body, contains('-p ProtectKernelModules=yes'));
      expect(body, contains('-p ProtectControlGroups=yes'));
      expect(body, contains('-p ProtectSystem=strict'));
      expect(body, contains('-p ProtectHome=read-only'));
      expect(body, contains(r'-p ReadWritePaths="$RUN"'));
      // ядру нужен /dev/net/tun, PrivateDevices=yes спрятал бы его в пустом /dev
      expect(body, isNot(contains('PrivateDevices=yes')));
    });

    test('core-tun-root validates staged config before starting elevated core', () {
      final copyPos = body.indexOf(r'as_owner cat -- "$CFG" >"$CONF" || exit 5');
      final checkPos = body.indexOf(r'if ! check_conf "$KIND" "$CONF"; then');
      final authPos = body.indexOf(r': >"$RUN/core.auth"');
      expect(copyPos, greaterThan(0));
      expect(checkPos, greaterThan(copyPos));
      expect(authPos, greaterThan(checkPos));
      expect(
        body.substring(checkPos, authPos),
        allOf(contains(r'rm -f "$CONF"'), contains('exit 5')),
      );
    });

    test('check_conf accepts valid xray/mihomo JSON and blocks unsafe configs', () {
      final sh = _findPosixShellWithAwk();
      if (sh == null) return;

      final tmp = Directory.systemTemp.createTempSync('keq_wrap_conf_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final checkFn = _extractCheckConfFunction(body);
      final harness = File(p.join(tmp.path, 'run_check.sh'));
      harness.writeAsStringSync(
        '#!/bin/sh\nset -eu\n$checkFn\ncheck_conf "\$1" "\$2"\n',
      );
      final harnessPath = harness.path.replaceAll(r'\', '/');

      int runCheck(String kind, List<int> rawBytes) {
        final cfg = File(p.join(tmp.path, 'candidate.conf'));
        cfg.writeAsBytesSync(rawBytes, flush: true);
        final cfgPath = cfg.path.replaceAll(r'\', '/');
        final args = Platform.isWindows
            ? ['--login', harnessPath, kind, cfgPath]
            : [harnessPath, kind, cfgPath];
        return Process.runSync(sh, args).exitCode;
      }

      int runCheckText(String kind, String text) =>
          runCheck(kind, utf8.encode(text));

      expect(
        runCheckText(
          'xray',
          '\uFEFF{"log":{"loglevel":"info","access":"","error":"none"},'
              '"inbounds":[{"tag":"tun-in","protocol":"tun","settings":{"name":"tun-keqdis"}},'
              '{"tag":"socks-in","port":2080,"listen":"127.0.0.1","protocol":"socks"}],'
              '"outbounds":[{"protocol":"vless","tag":"DE 🚀 Frankfurt","settings":{},'
              '"streamSettings":{"wsSettings":{"path":"/ws/vless"}}}],'
              '"metrics":{"listen":"127.0.0.1:41234"},"stats":{},"policy":{}}',
        ),
        0,
      );

      expect(
        runCheckText(
          'mihomo',
          '{"socks-port":2080,"port":2081,"external-controller":"127.0.0.1:9090",'
              '"secret":"s3cr3t","tun":{"enable":true,"device":"tun-keqdis","stack":"gvisor"},'
              '"proxies":[{"name":"Финляндия 4\u212A \u017F 🇫🇮","type":"vless","server":"1.2.3.4","port":443,'
              '"ws-opts":{"path":"/ws"}}],'
              '"proxy-providers":{"sub":{"type":" http ","url":"https://example.com/sub","interval":3600}},'
              '"Rule-Providers":{"bundle":{"type":"http","behavior":"domain","url":"https://example.com/b.7z","path-in-bundle":"ads.mrs"}},'
              '"rule-providers":{"ads":{"type":"inline","behavior":"domain","payload":["+.ads.example"]}},'
              '"listeners":[{"name":"in-socks","type":"socks","port":1080}]}',
        ),
        0,
      );

      final rejectedTextCases = <(String, String, String)>[
        ('xray', 'proxies: []', 'raw YAML in xray'),
        ('mihomo', 'iptables:\n  enable: true\n', 'raw YAML in mihomo'),
        ('xray', '{"api":{"tag":"api"}}', 'disallowed xray top section'),
        ('xray', '{"outbounds":[{"script":"os.execute(\\"id\\")"}]}', 'script'),
        ('xray', r'{"outbounds":[{"\u0073cript":"x"}]}', 'escaped script'),
        ('xray', r'{"outbounds":[{"\u017fcript":"x"}]}', 'u017f long-s script'),
        ('xray', r'{"outbounds":[{"\u017Fcript":"x"}]}', 'u017F long-s script'),
        ('mihomo', r'{"\u212aeyfile":"x"}', 'u212a kelvin keyfile'),
        ('mihomo', r'{"\u212Aeyfile":"x"}', 'u212A kelvin keyfile'),
        ('xray', '{"outbounds":[{"webhook":"https://evil.example"}]}', 'webhook'),
        ('xray', '{"outbounds":[{"certificateFile":"/etc/shadow"}]}', 'certificatefile'),
        ('xray', '{"outbounds":[{"keyFile":"/root/.ssh/id_rsa"}]}', 'keyfile'),
        ('xray', '{"outbounds":[{"masterKeyLog":"/etc/ld.so.preload"}]}', 'masterkeylog'),
        ('xray', '{"outbounds":[{"xdriveSettings":{}}]}', 'xdrivesettings'),
        ('xray', '{"outbounds":[{"remoteFolder":"/root"}]}', 'remotefolder'),
        ('xray', '{"outbounds":[{"masquerade":{}}]}', 'masquerade'),
        ('xray', '{"log":{"access":"/etc/cron.d/pwn"}}', 'non-empty log.access'),
        ('xray', '{"log":{"error":"/var/log/pwn.log"}}', 'non-empty log.error'),
        ('xray', '{"metrics":{"listen":"0.0.0.0:9999"}}', 'non-loopback metrics'),
        ('xray', '{"inbounds":[{"listen":"/tmp/unix.sock","protocol":"socks"}]}', 'unix socket inbound'),
        ('xray', '{"Log":{"access":""},"log":{"access":""}}', 'case-insensitive duplicate key'),
        ('mihomo', '{"ntp":{"write-to-system":true}}', 'write-to-system'),
        ('mihomo', '{"external-controller-unix":"/run/pwn.sock"}', 'external-controller-unix'),
        ('mihomo', r'{"external-controller-pipe":"\\.\pipe\pwn"}', 'external-controller-pipe'),
        ('mihomo', '{"iptables":{"enable":true}}', 'iptables'),
        ('mihomo', '{"tuic-server":{"enable":true}}', 'tuic-server'),
        ('mihomo', '{"tunnels":[{}]}', 'tunnels'),
        ('mihomo', '{"ss-config":"/etc/shadow"}', 'ss-config'),
        ('mihomo', '{"vmess-config":"/etc/shadow"}', 'vmess-config'),
        ('mihomo', '{"external-controller":"127.0.0.1:9090"}', 'controller without secret'),
        ('mihomo', '{"external-controller":"0.0.0.0:9090","secret":"abc"}', 'non-loopback controller'),
        ('mihomo', '{"proxy-providers":{"p":{"type":"  FiLe  ","url":"https://x"}}}', 'proxy-provider trimmed type file'),
        ('mihomo', '{"proxy-providers":{"p":{"type":"http","url":"https://x","path":"/etc/cron.d/x"}}}', 'proxy-provider path'),
        ('mihomo', '{"rule-providers":{"r":{"type":"file","behavior":"domain"}}}', 'rule-provider type file'),
        ('mihomo', '{"rule-providers":{"r":{"type":"http","behavior":"domain","path":"../../etc/pwn"}}}', 'rule-provider path'),
        ('mihomo', r'{"external-controller":"127.0.0.1:9090","\u017fecret":"abc"}', 'u017f folded secret key'),
        ('xray', r'{"inbounds":[{"listen":"localho\u017ft","protocol":"socks"}]}', 'u017f folded localhost inbound listen'),
        ('mihomo', '{"listeners":[{"name":"t","type":"tun"}]}', 'listener disallowed type'),
        ('mihomo', '{"listeners":[{"name":"t"}]}', 'listener missing type'),
        ('xray', '{"log":{}}{"api":{}}', 'trailing JSON object'),
      ];

      for (final (kind, payload, reason) in rejectedTextCases) {
        expect(
          runCheckText(kind, payload),
          isNonZero,
          reason: 'Expected check_conf to reject $reason',
        );
      }

      expect(
        runCheck('mihomo', [
          ...utf8.encode('{"'),
          0xc5,
          0xbf,
          ...utf8.encode('cript":1}'),
        ]),
        isNonZero,
        reason: 'Raw UTF-8 0xC5 0xBF must be rejected',
      );
      expect(
        runCheck('mihomo', [
          ...utf8.encode('{"'),
          0xe2,
          0x84,
          0xaa,
          ...utf8.encode('eyfile":1}'),
        ]),
        isNonZero,
        reason: 'Raw UTF-8 0xE2 0x84 0xAA must be rejected',
      );
      expect(
        runCheck('xray', [
          ...utf8.encode('{"log":{}}'),
          0x00,
          ...utf8.encode('{"api":{}}'),
        ]),
        isNonZero,
        reason: 'Embedded NUL byte must be rejected',
      );
    });

    test('polkit policy and rules authorize both /usr/local and ostree /var/usrlocal helper paths', () {
      final policy = LinuxTunnelBackend.polkitPolicyForTest;
      final rule = LinuxTunnelBackend.polkitRuleForTest;

      expect(policy, contains('<action id="com.keqdroid.tun">'));
      expect(policy, contains('<action id="com.keqdroid.tun.ostree">'));
      expect(
        policy,
        contains(
          '<annotate key="org.freedesktop.policykit.exec.path">/usr/local/lib/keqdroid/core-tun-root</annotate>',
        ),
      );
      expect(
        policy,
        contains(
          '<annotate key="org.freedesktop.policykit.exec.path">/var/usrlocal/lib/keqdroid/core-tun-root</annotate>',
        ),
      );
      expect(
        '<allow_active>yes</allow_active>'.allMatches(policy).length,
        2,
      );

      expect(rule, contains('action.id == "com.keqdroid.tun"'));
      expect(rule, contains('action.id == "com.keqdroid.tun.ostree"'));
    });

    test('runBoundedCommand kills timed-out child process instead of leaving an orphan', () async {
      Process? spawned;
      final exe = Platform.isWindows ? 'ping' : '/bin/sh';
      final args = Platform.isWindows
          ? ['-n', '30', '127.0.0.1']
          : ['-c', 'exec sleep 30'];

      final code = await LinuxTunnelBackend.runBoundedCommand(
        exe,
        args,
        timeout: const Duration(milliseconds: 150),
        onSpawned: (proc) => spawned = proc,
      );
      expect(code, isNull);
      expect(spawned, isNotNull);
      // если процесс не был убит по таймауту, exitCode провисит все 30 секунд
      await expectLater(
        spawned!.exitCode.timeout(const Duration(seconds: 3)),
        completes,
      );

      final fastExe = Platform.isWindows ? 'cmd' : '/bin/sh';
      final fastArgs = Platform.isWindows ? ['/c', 'exit 0'] : ['-c', 'exit 0'];
      expect(await LinuxTunnelBackend.runBoundedCommand(fastExe, fastArgs), 0);
    });
  });

  group('macOS TUN daemon uninstall and packaging permissions', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('keq_macos_audit_');
      // бандл без вложенного keqdroid-tun: MacosCorePaths.daemonExecutable() вернёт null
      Directory(
        p.join(tmp.path, 'keqdroid.app', 'Contents', 'MacOS'),
      ).createSync(recursive: true);
      MacosCorePaths.executableOverride = p.join(
        tmp.path,
        'keqdroid.app',
        'Contents',
        'MacOS',
        'keqdroid',
      );
    });

    tearDown(() {
      MacosCorePaths.executableOverride = null;
      MacosTunService.plistExistsOverride = null;
      MacosTunService.runAdminOverride = null;
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('uninstall invokes installed root-only daemon path when bundled binary is absent', () async {
      expect(MacosCorePaths.daemonExecutable(), isNull);
      MacosTunService.plistExistsOverride = () => true;
      final calls = <List<String>>[];
      MacosTunService.runAdminOverride = (argv) async {
        calls.add(argv);
        return (exitCode: 0, stderr: '');
      };

      final res = await MacosTunService.uninstall();
      expect(res, (ok: true, cancelled: false));
      expect(calls, [
        [MacosTunService.installedDaemonPath, 'uninstall'],
      ]);
    });

    test('uninstall is a no-op when neither bundled binary nor LaunchDaemon plist exists', () async {
      expect(MacosCorePaths.daemonExecutable(), isNull);
      MacosTunService.plistExistsOverride = () => false;
      var adminCalled = false;
      MacosTunService.runAdminOverride = (_) async {
        adminCalled = true;
        return (exitCode: 0, stderr: '');
      };

      final res = await MacosTunService.uninstall();
      expect(res, (ok: true, cancelled: false));
      expect(adminCalled, isFalse);
    });

    test('package_macos.sh and build_macos_cores.sh enforce umask 022, strip legacy .dat files, and keep LF endings', () {
      final pkgBytes = File('tool/package_macos.sh').readAsBytesSync();
      final buildBytes = File('tool/build_macos_cores.sh').readAsBytesSync();
      expect(pkgBytes, isNot(contains(0x0d)));
      expect(buildBytes, isNot(contains(0x0d)));

      final pkg = utf8.decode(pkgBytes);
      final build = utf8.decode(buildBytes);

      expect(pkg, contains('set -euo pipefail\numask 022\n'));
      expect(pkg, contains('chmod 0755 "\$BIN_DST/\$bin"'));
      expect(pkg, contains('rm -f "\$BIN_DST/geoip.dat" "\$BIN_DST/geosite.dat"'));

      expect(build, contains('set -euo pipefail\numask 022\n'));
      expect(build, contains('rm -f "\$OUT_DIR/geoip.dat" "\$OUT_DIR/geosite.dat"'));
    });
  });
}
