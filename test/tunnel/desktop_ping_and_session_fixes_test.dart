import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/core_dial_failures.dart';
import 'package:keqdroid/services/ephemeral_xray_ping.dart';
import 'package:keqdroid/utils/xray_session_log.dart';

void main() {
  group('Эфемерный пинг и сессионные логи десктопа', () {
    test(
      'EphemeralXrayPing сохраняет query-параметры в HTTP-запросе пользовательского testUrl',
      () {
        final uri = Uri.parse(
          'https://cp.cloudflare.com/generate_204?probe=1&region=ru',
        );
        expect(
          EphemeralXrayPing.requestTargetOf(uri),
          '/generate_204?probe=1&region=ru',
        );
        expect(
          EphemeralXrayPing.requestTargetOf(
            Uri.parse('https://example.com?x=1'),
          ),
          '/?x=1',
        );
      },
    );

    test(
      'XraySessionLog поднимает log-level у mihomo до info ради счётчика отказов и готовности TUN, но режет лишние строки из буфера',
      () {
        final input = jsonEncode({
          'mode': 'rule',
          'log-level': 'silent',
          'proxies': const <Object>[],
        });
        final raised = XraySessionLog.raiseMihomo(input);
        final decoded = jsonDecode(raised.config) as Map<String, dynamic>;
        expect(decoded['log-level'], 'info');
        expect(raised.threshold, 4);

        const dialLine =
            'time="2026-12-01T18:00:00Z" level=warning msg="[TCP] dial Proxy (1.2.3.4:443) edge.example.com:443 error: dial tcp 1.2.3.4:443: i/o timeout"';
        const errorLine =
            'time="2026-12-01T18:00:01Z" level=error msg="Start Mixed server error: address already in use"';

        final before = CoreDialFailures.count;
        CoreDialFailures.observe(dialLine);
        expect(CoreDialFailures.count, before + 1);

        // при silent в пользовательский буфер не идут ни info, ни warning, ни error
        expect(
          XraySessionLog.keep(dialLine, raised.threshold, mihomo: true),
          isFalse,
        );
        expect(
          XraySessionLog.keep(errorLine, raised.threshold, mihomo: true),
          isFalse,
        );

        final errorRaised = XraySessionLog.raiseMihomo(
          jsonEncode({'mode': 'rule', 'log-level': 'error'}),
        );
        expect(
          XraySessionLog.keep(dialLine, errorRaised.threshold, mihomo: true),
          isFalse,
        );
        expect(
          XraySessionLog.keep(errorLine, errorRaised.threshold, mihomo: true),
          isTrue,
        );
      },
    );

    test(
      'исходный код C++ раннера Windows не содержит ни одного неконтролируемого std::get<...>',
      () {
        final cpp = File(
          'windows/runner/tunnel_channel_handler.cpp',
        ).readAsStringSync();
        expect(cpp, isNot(contains('std::get<')));
      },
    );

    test(
      'LinuxTunnelBackend запускает чтение root-лога для mihomo в TUN и хранит lastSessionLogs, а MacosTunnelBackend использует coreOutputDone и не ждёт 5 с закрытия stdin у mihomo',
      () {
        final linuxSrc = File(
          'lib/tunnel/linux_tunnel_backend.dart',
        ).readAsStringSync();
        final mihomoBlock = linuxSrc.substring(
          linuxSrc.indexOf('Future<void> _startMihomoSession'),
          linuxSrc.indexOf('Future<void> _runXrayAsRoot'),
        );
        expect(mihomoBlock, contains('_startRootLogTail()'));
        expect(linuxSrc, contains('static String lastSessionLogs'));

        final macSrc = File(
          'lib/tunnel/macos_tunnel_backend.dart',
        ).readAsStringSync();
        expect(macSrc, contains('coreOutputDone('));
        expect(
          macSrc,
          isNot(contains('stopCoreProcess(_mihomoProcess, graceful: true)')),
        );
      },
    );
  });
}
