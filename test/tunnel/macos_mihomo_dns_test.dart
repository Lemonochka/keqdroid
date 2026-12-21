import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/tunnel/macos_mihomo_dns.dart';
import 'package:keqdroid/tunnel/mihomo_hot_reload.dart';

void main() {
  test(
    'DNS-only reload leaves connections open, switching servers closes them',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((request) async {
        requests.add(request.method);
        await request.drain<void>();
        request.response.statusCode = 204;
        await request.response.close();
      });
      const config =
          '{"mixed-port":7890,"mode":"rule","proxies":[],"rules":["MATCH,DIRECT"]}';
      expect(
        await putMihomoConfig(
          port: server.port,
          secret: 'test',
          config: config,
          closeConnections: false,
        ),
        isTrue,
      );
      expect(requests, ['PUT']);
      expect(
        await putMihomoConfig(
          port: server.port,
          secret: 'test',
          config: config,
        ),
        isTrue,
      );
      expect(requests, ['PUT', 'PUT', 'DELETE']);
    },
  );

  test(
    'Wi-Fi change retries failed DNS updates and ignores temporary outages',
    () async {
      var dns = ['192.168.1.1'];
      final attempts = <List<String>>[];
      final watch = MacosMihomoDnsWatch(
        initial: dns,
        detect: () async => dns,
        apply: (next) async {
          attempts.add(next);
          return attempts.length > 1;
        },
      );
      addTearDown(watch.close);
      await watch.refresh();
      dns = [];
      await watch.refresh();
      dns = ['10.0.0.2'];
      await watch.refresh();
      await watch.refresh();
      await watch.refresh();
      expect(attempts, [dns, dns]);
    },
  );

  test(
    'discards late results on stop and never overlaps network checks',
    () async {
      final pending = Completer<List<String>>();
      var seen = 0;
      var applied = false;
      final watch = MacosMihomoDnsWatch(
        initial: [],
        detect: () {
          seen++;
          return pending.future;
        },
        apply: (_) async {
          applied = true;
          return true;
        },
      );
      final first = watch.refresh();
      final second = watch.refresh();
      final closed = watch.close();
      pending.complete(['10.0.0.2']);
      await Future.wait([first, second, closed]);
      await watch.refresh();
      expect(seen, 1);
      expect(applied, isFalse);
    },
  );
  test('a server switch waits until an earlier DNS update finishes', () async {
    final started = Completer<void>();
    final sent = Completer<bool>();
    final watch = MacosMihomoDnsWatch(
      initial: [],
      detect: () async => ['192.168.1.1'],
      apply: (_) {
        started.complete();
        return sent.future;
      },
    );
    final refresh = watch.refresh();
    await started.future;
    var stopped = false;
    final close = watch.close().then((_) => stopped = true);
    await Future<void>.delayed(Duration.zero);
    expect(stopped, isFalse);
    sent.complete(true);
    await refresh;
    await close;
    expect(stopped, isTrue);
  });
}
