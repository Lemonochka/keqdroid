import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/tunnel/linux_tunnel_backend.dart';

// Беспарольный TUN держится на строках, которые живут в трёх местах: теле
// обёртки, правиле polkit и проверке, установлено ли. Разойдись они, и
// правило разрешало бы не тот файл, хелпер не узнавал бы сам себя, а старый
// хелпер, запускавший от root что угодно, не снимался бы.
void main() {
  final body = LinuxTunnelBackend.tunWrapperBodyForTest;
  const helper = LinuxTunnelBackend.polkitHelperPathForTest;
  const mark = LinuxTunnelBackend.helperVersionMarkForTest;

  test('the wrapper knows its own installed path', () {
    expect(body, contains('HELPER=$helper\n'));
  });

  test('the polkit rule allows both standard and ostree realpath helper locations', () {
    final rule = LinuxTunnelBackend.polkitRuleForTest;
    expect(rule, contains('action.lookup("program") == "$helper"'));
    expect(
      rule,
      contains(
        'action.lookup("program") == "/var/usrlocal/lib/keqdroid/core-tun-root"',
      ),
    );
  });

  test('an installed helper carries the mark the app looks for', () {
    expect(body, contains(mark));
    // и снимается любой хелпер без этой метки
    expect(body, contains("grep -q '\\$mark'"));
  });

  test('without a password only the trusted copy of the core runs', () {
    expect(body, contains('|| exit 4'));
    expect(body, contains(r'SB=$CORES/$NAME'));
  });

  // хелпер без пароля зовёт любая программа пользователя: v5 обнулял от root любой файл из аргумента
  group('what the caller names cannot steer root', () {
    test('root writes only into its own run directory', () {
      expect(body, contains(r'RUN=/run/keqdroid/$OWNER'));
      expect(body, contains(r'LOGF=$RUN/core.log'));
      expect(body, isNot(contains(r'LOGF="$4"')));
      expect(body, isNot(contains(r'AUTHF=')));
    });

    test('the log with server addresses is readable only by its owner', () {
      expect(body, contains(r'chown "$OWNER" "$LOGF" && chmod 0600 "$LOGF"'));
    });

    test('paths from the caller are read with the caller rights', () {
      expect(body, contains(r'setpriv --reuid="$OWNER"'));
      expect(body, contains(r'as_owner cat -- "$CFG" >"$CONF"'));
      expect(body, contains(r'as_owner cat -- "$SB" | sha256sum'));
      // без setpriv беспарольный путь отказывает, а не читает правами root
      expect(body, contains('elif [ "\$0" = "\$HELPER" ]; then\n  exit 5'));
    });

    test('core kind and app pid accept nothing else', () {
      expect(
        body,
        contains(
          r'case "$KIND" in xray) NAME=keqrnel; EXT=json ;; mihomo) NAME=mihomo; EXT=yaml ;; *) exit 5 ;; esac',
        ),
      );
      expect(
        body,
        contains(r'''case "$APPPID" in ''|*[!0-9]*) exit 5 ;; esac'''),
      );
    });

    test('under systemd the core cannot write outside its run directory', () {
      expect(body, contains('-p ProtectSystem=strict'));
      expect(body, contains(r'-p ReadWritePaths="$RUN"'));
    });
  });

  group('SELinux on Fedora lets systemd-run launch the TUN core', () {
    test('helper mark is bumped past v8 so broken installs get replaced', () {
      expect(mark, '[wrap v9');
    });

    test('systemd-run writes logs without passing append fds via dbus-broker', () {
      expect(body, isNot(contains('--pipe')));
      expect(body, contains(r'-p StandardOutput="append:$LOGF"'));
      expect(body, contains(r'-p StandardError="append:$LOGF"'));
    });

    test('trusted cores and polkit artifacts get SELinux labels after creation', () async {
      expect(body, contains('CORES=/usr/local/libexec/keqdroid/bin\n'));
      expect(body, isNot(contains('CORES=/usr/local/lib/keqdroid/cores')));
      expect(
        body,
        contains(
          r'[ -e /sys/fs/selinux/enforce ] && chcon -h -t bin_t "$SB"',
        ),
      );

      final script = await LinuxTunnelBackend.installScriptForTest(
        runAfter: false,
      );
      expect(script, contains("'/usr/local/libexec/keqdroid/bin'"));
      expect(script, contains("rm -rf '/usr/local/lib/keqdroid/keqrnel-tun-root' '/usr/local/lib/keqdroid/cores'"));
      expect(script, contains('command -v setpriv >/dev/null 2>&1 || exit 5'));
      expect(script, isNot(contains('[ ! -L ')));

      final helperPos = script.indexOf('KEQDROID_HELPER_EOF');
      final rulePos = script.indexOf('KEQDROID_RULE_EOF');
      final policyPos = script.indexOf('KEQDROID_POLICY_EOF');
      final restoreconPos = script.indexOf(
        "restorecon -RF /usr/local/libexec/keqdroid /usr/local/lib/keqdroid '/etc/polkit-1/rules.d/49-keqdroid-tun.rules'",
      );
      final chconPos = script.indexOf(
        "chcon -R -h -t bin_t '/usr/local/libexec/keqdroid/bin'",
      );
      expect(helperPos, greaterThan(0));
      expect(rulePos, greaterThan(helperPos));
      expect(policyPos, greaterThan(rulePos));
      expect(restoreconPos, greaterThan(policyPos));
      expect(chconPos, greaterThan(restoreconPos));
    });

    test('one-off password runs stage out of /tmp and fall back if /run is noexec', () {
      expect(body, contains(r'STAGE=/usr/local/libexec/keqdroid/run-$OWNER'));
      expect(
        body,
        contains(
          'else\n  as_owner cat -- "\$SB" >"\$RUN/\$NAME" && chmod 0755 "\$RUN/\$NAME" || exit 5\n  SB=\$RUN/\$NAME\n  if [ ! -x "\$SB" ]; then',
        ),
      );
      expect(body, contains(r'SB=$STAGE/$NAME'));
      expect(body, contains(r'rm -rf "$STAGE"'));
    });

    test('removing passwordless TUN cleans current, legacy and ephemeral core dirs', () {
      final remove = LinuxTunnelBackend.removeScriptForTest;
      expect(remove, contains("'/usr/local/libexec/keqdroid/bin'"));
      expect(remove, contains("'/usr/local/lib/keqdroid/cores'"));
      expect(remove, contains('/usr/local/libexec/keqdroid/run-*'));
    });
  });

  group('the first password sets up passwordless TUN', () {
    test('and runs the core through the new helper right away', () async {
      final script = await LinuxTunnelBackend.installScriptForTest(
        runAfter: true,
      );
      expect(script, contains("cat > '$helper'"));
      expect(script, contains('#!/bin/sh\n$body'));
      expect(script.trimRight(), endsWith("exec '$helper' \"\$@\""));
    });

    test('the switch in settings only installs', () async {
      final script = await LinuxTunnelBackend.installScriptForTest(
        runAfter: false,
      );
      expect(script, contains("cat > '$helper'"));
      expect(script, isNot(contains('exec ')));
    });
  });

  // pkexec оставляет root PATH без /run/current-system/sw/bin, поэтому каждый корневой скрипт начинается с одной и той же строки
  group('root scripts find their tools on NixOS', () {
    const pathLine = LinuxTunnelBackend.rootPathLineForTest;

    test('the wrapper body starts with the PATH line', () {
      expect(body, startsWith(pathLine));
    });

    test(
      'the installed helper is the shebang followed by the PATH line',
      () async {
        final script = await LinuxTunnelBackend.installScriptForTest(
          runAfter: true,
        );
        expect(script, contains('#!/bin/sh\n$pathLine'));
      },
    );

    test('the install script sets PATH before set -e', () async {
      for (final runAfter in [true, false]) {
        final script = await LinuxTunnelBackend.installScriptForTest(
          runAfter: runAfter,
        );
        expect(script, startsWith('$pathLine\nset -e'));
      }
    });

    test('the remove script starts with the PATH line', () {
      expect(LinuxTunnelBackend.removeScriptForTest, startsWith(pathLine));
    });
  });
}
