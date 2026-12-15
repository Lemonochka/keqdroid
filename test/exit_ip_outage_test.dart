import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/exit_ip_service.dart';

void main() {
  test('header and partial body share one total probe deadline', () async {
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final reached = Completer<void>();
    final sentLast = Completer<void>();
    proxy.listen((request) async {
      reached.complete();
      final response = request.response;
      response.bufferOutput = false;
      try {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        response.write('ip=192.0.2.1\n');
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 220));
        response.write('loc=US\n');
        await response.close();
      } catch (_) {
        // The probe closed its socket on deadline.
      } finally {
        sentLast.complete();
      }
    });
    try {
      final result = await ExitIpService.lookup(
        proxyPort: proxy.port,
        timeout: const Duration(milliseconds: 350),
        traceUrl: Uri.parse('http://exit-ip.test/cdn-cgi/trace'),
      );
      expect(reached.isCompleted, true);
      expect(sentLast.isCompleted, false);
      expect(result, isNull);
    } finally {
      await proxy.close(force: true);
    }
  });

  test('a complete short trace still returns the proxied address', () async {
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxy.listen((request) async {
      request.response.write('ip=2001:db8::1\nloc=de\n');
      await request.response.close();
    });
    try {
      final result = await ExitIpService.lookup(
        proxyPort: proxy.port,
        traceUrl: Uri.parse('http://exit-ip.test/cdn-cgi/trace'),
      );
      expect(result?.ip, '2001:db8::1');
      expect(result?.countryCode, 'DE');
    } finally {
      await proxy.close(force: true);
    }
  });

  test(
    'proxy trace is bounded even when the response arrives quickly',
    () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxy.listen((request) async {
        try {
          request.response.write('ip=192.0.2.1\n');
          request.response.write('x' * (80 * 1024));
          await request.response.close();
        } catch (_) {
          // Oversized response was discarded.
        }
      });
      try {
        expect(
          await ExitIpService.lookup(
            proxyPort: proxy.port,
            traceUrl: Uri.parse('http://exit-ip.test/cdn-cgi/trace'),
          ),
          isNull,
        );
      } finally {
        await proxy.close(force: true);
      }
    },
  );
}
