import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/tunnel/linux_core_paths.dart';
import 'package:keqdroid/tunnel/linux_system_proxy.dart';
import 'package:keqdroid/tunnel/linux_tunnel_backend.dart';

void main() {
  group('L1 & L4: Linux polkit 0.105 policy, systemd-run env and sentinel hardening', () {
    test('helper version mark bumped to v12 and polkit XML policy matches helper path', () async {
      expect(LinuxTunnelBackend.helperVersionMarkForTest, '[wrap v12');
      const helper = LinuxTunnelBackend.polkitHelperPathForTest;
      final policy = LinuxTunnelBackend.polkitPolicyForTest;
      expect(policy, contains('<action id="com.keqdroid.tun">'));
      expect(policy, contains('<allow_active>yes</allow_active>'));
      expect(
        policy,
        contains(
          '<annotate key="org.freedesktop.policykit.exec.path">$helper</annotate>',
        ),
      );

      final rule = LinuxTunnelBackend.polkitRuleForTest;
      expect(rule, contains('com.keqdroid.tun'));
      expect(rule, contains('action.lookup("program") == "$helper"'));

      final install = await LinuxTunnelBackend.installScriptForTest(
        runAfter: false,
      );
      expect(
        install,
        contains('/usr/share/polkit-1/actions/com.keqdroid.tun.policy'),
      );
      expect(
        LinuxTunnelBackend.removeScriptForTest,
        contains('/usr/share/polkit-1/actions/com.keqdroid.tun.policy'),
      );
    });

    test('tun wrapper isolates HOME/TMPDIR, checks sentinel as owner and traps signals', () {
      final body = LinuxTunnelBackend.tunWrapperBodyForTest;
      expect(body, contains(r'--setenv=HOME="$RUN/home"'));
      expect(body, contains(r'--setenv=TMPDIR="$RUN/home"'));
      expect(body, contains(r'as_owner test -e "$SENT"'));
      expect(body, contains('trap '));
    });
  });

  group('L2: LinuxSystemProxy KDE dbus-send empty string, --notify and session names', () {
    test('sends true empty string to KIO, passes --notify to kwriteconfig6 and matches plasma', () async {
      final tmp = Directory.systemTemp.createTempSync('keq_kde_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final calls = <List<String>>[];

      Future<ProcessResult?> fakeRun(String exe, List<String> args) async {
        calls.add([exe, ...args]);
        if (exe == 'gsettings') return null;
        if (exe == 'kreadconfig6') return ProcessResult(0, 0, '\n', '');
        if (exe == 'kwriteconfig6' || exe == 'dbus-send') {
          return ProcessResult(0, 0, '', '');
        }
        return null;
      }

      final proxy = LinuxSystemProxy(
        run: fakeRun,
        backupFile: File('${tmp.path}/backup.json'),
        desktop: 'plasma',
      );
      expect(await proxy.enable(httpPort: 2081, socksPort: 2080), isTrue);

      final kwriteCalls = calls.where((c) => c.first == 'kwriteconfig6').toList();
      expect(kwriteCalls, isNotEmpty);
      expect(kwriteCalls.first, contains('--notify'));

      final dbusCall = calls.singleWhere((c) => c.first == 'dbus-send');
      expect(dbusCall.last, 'string:');
      expect(dbusCall.last, isNot("string:''"));
    });
  });

  group('L5: LinuxCorePaths.stageExecutable same-size binary update', () {
    test('re-stages core binary when byte size is identical but mtime is newer', () async {
      final tmp = Directory.systemTemp.createTempSync('keq_stage_test_');
      addTearDown(() {
        LinuxCorePaths.cacheRootOverride = null;
        tmp.deleteSync(recursive: true);
      });
      LinuxCorePaths.cacheRootOverride = tmp.path;

      final src = File('${tmp.path}/src-mihomo');
      await src.writeAsString('OLD_CORE_16BYTES');
      await src.setLastModified(DateTime.utc(2026, 1, 1));

      final staged1 = await LinuxCorePaths.stageExecutable(src.path, 'mihomo');
      expect(File(staged1).readAsStringSync(), 'OLD_CORE_16BYTES');
      await File(staged1).setLastModified(DateTime.utc(2026, 1, 1));

      // Same 16-byte size, newer modification timestamp:
      await src.writeAsString('NEW_CORE_16BYTES');
      await src.setLastModified(DateTime.utc(2026, 6, 1));

      final staged2 = await LinuxCorePaths.stageExecutable(src.path, 'mihomo');
      expect(File(staged2).readAsStringSync(), 'NEW_CORE_16BYTES');
    });
  });
}
