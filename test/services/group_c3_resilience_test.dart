import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/services/connections_service.dart';
import 'package:keqdroid/services/ephemeral_xray_ping.dart';
import 'package:keqdroid/services/mihomo_groups_api.dart';
import 'package:keqdroid/services/traffic_split_service.dart';
import 'package:keqdroid/utils/core_config_guard.dart';

const _selfSignedP12Base64 =
    'MIIEPAIBAzCCA/IGCSqGSIb3DQEHAaCCA+MEggPfMIID2zCCAooGCSqGSIb3DQEHBqCCAnswggJ3AgEAMIICcAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBB+CE+bUGDShFuxjdIkLzDxAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQeOFL1lb3qJ4uCRx0jdWRdoCCAgCIamFNBja8j1PjIdIWscGOiNUNwHfcUCqWevgqzqHqBZLoqS4P/n+pBHjA/Y7zvLPO4IJ+wvOtzheioWYRj7j+HHxH9O2lJUQNn85WcJjiaYbJMG4t4wtsoc4YIOok94Flk/OBbJw8QMvhQAONXefnah/dU/WBl4aKLwkTtCPlDn9CnMTeyNpsyV410kHu9G98XEFDue6gP2tOJ8p4Tc7tVw4QrdDSMh7+iXXKw4prRTSZ2Antst2UxWTE0oVgyAHQu2wn3EBuLclayTOmv74Pd65HJc6JgyGbQ7vv8Y5sj5fBwZmJVWvBUQNJd6V287i4K8aotc3Mx3xfZYQLBregAeE2dx6HQu86pGBXfynyFmPwlmJmN0yAFtRQpL0OzexJ3OiVjzuUdb74xfCSZuapUlwVNPJNaN63NHoCLxk8o7/SbqNKyVUW4stnZm7DEY85Cf4BTm2vkl8Sq8cYEmvu9ct8GO3WjT+kz5SZSautik9e1TI5g1MDMlSgrHwBdUYFFmmfETcZ6H/Jp7IFShT7wpZ/CJJvoAbdaShO3ohveAJv2VIrFVFWa5SCm40/QOAV/q3edQ424159bfeCqMKfxI6Z9URtbI/RH3tXT6HhlJZOEaguVUjXhwcDAOKdK2SJYxdkypl+5/SrCUs9giTjI2HxUROpNMWWUQbQFhHaNzCCAUkGCSqGSIb3DQEHAaCCAToEggE2MIIBMjCCAS4GCyqGSIb3DQEMCgECoIH3MIH0MF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBC3GhQvfKdcxnPVy7GnSDVHAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQfy0mgqZZRTgZfenuYISmjwSBkI92yce+XGjfj3kwEdl2LESNqcL3+lgKyfD1ravWnzb2CzoVoervcG6MyG/QUN38Ueq/BIjOdgLmkTyx50jN9uiVbiUNGLYip1JpXInVGEehGD2qx+XQY+aK+PcI+tHxGUz3cPN+b54yNeyI41hDhqvHK9pU4DmaFXEhVAXLf7yrovo1iWvadcalJ7s0aleSQDElMCMGCSqGSIb3DQEJFTEWBBThwKTfJrAVJByVHNUwmLpLA7kiljBBMDEwDQYJYIZIAWUDBAIBBQAEIOBDF442JRElaP8kwY9daHQ9vm8eAxMr5JHEbXlUiUM+BAhKY1hx+/uULwICCAA=';

void main() {
  group('EphemeralXrayPing keep-alive resilience', () {
    setUpAll(() {
      final p12 = base64.decode(_selfSignedP12Base64);
      try {
        SecurityContext.defaultContext.setTrustedCertificatesBytes(
          p12,
          password: 'keqdroid',
        );
      } on TlsException {
        // уже добавлен в defaultContext
      }
    });

    test(
      'keeps first 204 measurement when upstream drops socket before second keep-alive probe',
      () async {
        final p12 = base64.decode(_selfSignedP12Base64);
        final serverCtx = SecurityContext()
          ..useCertificateChainBytes(p12, password: 'keqdroid')
          ..usePrivateKeyBytes(p12, password: 'keqdroid');
        final site = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          serverCtx,
        );
        var requestsSeen = 0;
        site.listen((client) {
          var buf = '';
          client.listen((chunk) async {
            buf += latin1.decode(chunk);
            if (!buf.contains('\r\n\r\n')) return;
            buf = '';
            requestsSeen++;
            if (requestsSeen == 1) {
              client.write(
                'HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n',
              );
              await client.flush();
              client.destroy();
            } else {
              client.destroy();
            }
          }, onError: (Object _) {});
        }, onError: (Object _) {});

        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        proxy.listen((client) async {
          final upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            site.port,
          );
          var head = '';
          var tunnelled = false;
          upstream.listen(
            client.add,
            onDone: client.destroy,
            onError: (Object _) {},
          );
          client.listen(
            (data) {
              if (tunnelled) {
                upstream.add(data);
                return;
              }
              head += latin1.decode(data);
              if (head.contains('\r\n\r\n')) {
                tunnelled = true;
                client.write('HTTP/1.1 200 Connection established\r\n\r\n');
              }
            },
            onDone: upstream.destroy,
            onError: (Object _) {},
          );
        });
        addTearDown(() async {
          await proxy.close();
          await site.close();
        });

        final result = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/generate_204',
          socksPort: proxy.port,
          timeoutMs: 3000,
          keepAlive: true,
        );

        expect(result.success, isTrue, reason: 'error=${result.error}');
        expect(result.httpStatus, 204);
        expect(result.latencyMs, isNotNull);
      },
    );

    test(
      'recovers on a fresh connection when the first proxy attempt hits a transient 502 or reset',
      () async {
        final p12 = base64.decode(_selfSignedP12Base64);
        final serverCtx = SecurityContext()
          ..useCertificateChainBytes(p12, password: 'keqdroid')
          ..usePrivateKeyBytes(p12, password: 'keqdroid');
        final site = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          serverCtx,
        );
        site.listen((client) {
          var buf = '';
          client.listen((chunk) async {
            buf += latin1.decode(chunk);
            if (!buf.contains('\r\n\r\n')) return;
            buf = '';
            client.write(
              'HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n',
            );
            await client.flush();
          }, onError: (Object _) {});
        }, onError: (Object _) {});

        var proxyConns = 0;
        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        proxy.listen((client) async {
          final n = ++proxyConns;
          var head = '';
          var tunnelled = false;
          Socket? upstream;
          client.listen(
            (data) async {
              if (tunnelled) {
                upstream?.add(data);
                return;
              }
              head += latin1.decode(data);
              if (!head.contains('\r\n\r\n')) return;
              // первый дозвон через ядро сорвался с 502, второй проходит штатно
              if (n == 1) {
                client.write(
                  'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n',
                );
                await client.flush();
                client.destroy();
                return;
              }
              tunnelled = true;
              upstream = await Socket.connect(
                InternetAddress.loopbackIPv4,
                site.port,
              );
              upstream!.listen(
                client.add,
                onDone: client.destroy,
                onError: (Object _) {},
              );
              client.write('HTTP/1.1 200 Connection established\r\n\r\n');
            },
            onDone: () => upstream?.destroy(),
            onError: (Object _) => upstream?.destroy(),
          );
        });
        addTearDown(() async {
          await proxy.close();
          await site.close();
        });

        final result = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/generate_204',
          socksPort: proxy.port,
          timeoutMs: 3000,
          keepAlive: true,
        );

        expect(result.success, isTrue, reason: 'error=${result.error}');
        expect(result.httpStatus, 204);
        expect(proxyConns, 2);
      },
    );

    test(
      'rejects captive-portal 200 and 302 on generate_204 without retrying, while keeping 302 on custom URLs',
      () async {
        final p12 = base64.decode(_selfSignedP12Base64);
        final serverCtx = SecurityContext()
          ..useCertificateChainBytes(p12, password: 'keqdroid')
          ..usePrivateKeyBytes(p12, password: 'keqdroid');
        var nextStatusLine =
            'HTTP/1.1 302 Found\r\nLocation: http://portal/\r\nContent-Length: 0\r\n\r\n';
        var hits = 0;
        final site = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          serverCtx,
        );
        site.listen((client) {
          var buf = '';
          client.listen((chunk) async {
            buf += latin1.decode(chunk);
            if (!buf.contains('\r\n\r\n')) return;
            buf = '';
            hits++;
            client.write(nextStatusLine);
            await client.flush();
          }, onError: (Object _) {});
        }, onError: (Object _) {});

        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        proxy.listen((client) async {
          final upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            site.port,
          );
          var head = '';
          var tunnelled = false;
          upstream.listen(
            client.add,
            onDone: client.destroy,
            onError: (Object _) {},
          );
          client.listen(
            (data) {
              if (tunnelled) {
                upstream.add(data);
                return;
              }
              head += latin1.decode(data);
              if (head.contains('\r\n\r\n')) {
                tunnelled = true;
                client.write('HTTP/1.1 200 Connection established\r\n\r\n');
              }
            },
            onDone: upstream.destroy,
            onError: (Object _) {},
          );
        });
        addTearDown(() async {
          await proxy.close();
          await site.close();
        });

        final redirOn204 = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/generate_204',
          socksPort: proxy.port,
          timeoutMs: 3000,
        );
        expect(redirOn204.success, isFalse);
        expect(redirOn204.httpStatus, 302);
        expect(hits, 1);

        nextStatusLine =
            'HTTP/1.1 200 OK\r\nContent-Length: 12\r\n\r\nlogin portal';
        final htmlOn204 = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/generate_204',
          socksPort: proxy.port,
          timeoutMs: 3000,
        );
        expect(htmlOn204.success, isFalse);
        expect(htmlOn204.httpStatus, 200);
        expect(hits, 2);

        nextStatusLine =
            'HTTP/1.1 302 Found\r\nLocation: https://www.example.com/\r\nContent-Length: 0\r\n\r\n';
        final customUrl = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/custom-check',
          socksPort: proxy.port,
          timeoutMs: 3000,
        );
        expect(customUrl.success, isTrue);
        expect(customUrl.httpStatus, 302);
      },
    );

    test('ограничивает одновременные повторы к молчащему прокси', () async {
      const count = 12;
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <Socket>[];
      proxy.listen(sockets.add);
      addTearDown(() async {
        for (final socket in sockets) {
          socket.destroy();
        }
        await proxy.close();
      });

      final results = await Future.wait([
        for (var i = 0; i < count; i++)
          EphemeralXrayPing.httpProbeViaSocks(
            testUrl: 'https://example.com/generate_204',
            socksPort: proxy.port,
            timeoutMs: 2600,
          ),
      ]);

      expect(results.map((result) => result.success), everyElement(isFalse));
      expect(sockets.length, inInclusiveRange(count + 1, count + 3));
    });

    test(
      'blackholed proxy stays within the outer timeout budget across both attempts',
      () async {
        var blackholeConns = 0;
        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final sockets = <Socket>[];
        proxy.listen((client) {
          blackholeConns++;
          sockets.add(client);
        });
        addTearDown(() async {
          for (final s in sockets) {
            s.destroy();
          }
          await proxy.close();
        });

        final sw = Stopwatch()..start();
        final result = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://connectivitycheck.gstatic.com/generate_204',
          socksPort: proxy.port,
          timeoutMs: 2500,
        );
        sw.stop();

        expect(result.success, isFalse);
        expect(blackholeConns, 2);
        expect(sw.elapsedMilliseconds, lessThan(3300));
      },
    );

    test(
      'hedged retry keeps a slow 2.2s cold handshake alive inside a 3s budget instead of cutting it off early',
      () async {
        final p12 = base64.decode(_selfSignedP12Base64);
        final serverCtx = SecurityContext()
          ..useCertificateChainBytes(p12, password: 'keqdroid')
          ..usePrivateKeyBytes(p12, password: 'keqdroid');
        final site = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          serverCtx,
        );
        site.listen((client) {
          var buf = '';
          client.listen((chunk) async {
            buf += latin1.decode(chunk);
            if (!buf.contains('\r\n\r\n')) return;
            buf = '';
            client.write(
              'HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n',
            );
            await client.flush();
          }, onError: (Object _) {});
        }, onError: (Object _) {});

        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        proxy.listen((client) async {
          var head = '';
          var tunnelled = false;
          Socket? upstream;
          client.listen(
            (data) async {
              if (tunnelled) {
                upstream?.add(data);
                return;
              }
              head += latin1.decode(data);
              if (!head.contains('\r\n\r\n')) return;
              // длинная цепочка отвечает на CONNECT 2.2 с: больше порога 1.8 с, но внутри бюджета 3.0 с
              await Future<void>.delayed(const Duration(milliseconds: 2200));
              tunnelled = true;
              try {
                upstream = await Socket.connect(
                  InternetAddress.loopbackIPv4,
                  site.port,
                );
                upstream!.listen(
                  client.add,
                  onDone: client.destroy,
                  onError: (Object _) {},
                );
                client.write('HTTP/1.1 200 Connection established\r\n\r\n');
              } catch (_) {
                client.destroy();
              }
            },
            onDone: () => upstream?.destroy(),
            onError: (Object _) => upstream?.destroy(),
          );
        });
        addTearDown(() async {
          await proxy.close();
          await site.close();
        });

        final result = await EphemeralXrayPing.httpProbeViaSocks(
          testUrl: 'https://localhost:${site.port}/generate_204',
          socksPort: proxy.port,
          timeoutMs: 3000,
          keepAlive: false,
        );

        expect(result.success, isTrue, reason: 'error=${result.error}');
        expect(result.httpStatus, 204);
      },
    );
  });

  group('MihomoGroupsApi selective connection closing', () {
    tearDown(() {
      ConnectionsService.debugClashPort = null;
    });

    test(
      'closes only connections chained through the switched group and leaves DIRECT alone',
      () async {
        final deleted = <String>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        ConnectionsService.debugClashPort = server.port;

        server.listen((req) async {
          if (req.method == 'GET' && req.uri.path == '/connections') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'connections': [
                    {
                      'id': 'conn-proxy-1',
                      'chains': ['NodeA', 'Telegram', 'Proxy'],
                    },
                    {
                      'id': 'conn-direct-1',
                      'chains': ['DIRECT'],
                    },
                    {
                      'id': 'conn-other-group',
                      'chains': ['NodeB', 'YouTube'],
                    },
                  ],
                }),
              );
            await req.response.close();
            return;
          }
          if (req.method == 'DELETE' &&
              req.uri.path.startsWith('/connections/')) {
            deleted.add(
              Uri.decodeComponent(
                req.uri.path.substring('/connections/'.length),
              ),
            );
            req.response.statusCode = 204;
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final closed = await MihomoGroupsApi.closeConnectionsThrough(
          'Telegram',
        );
        expect(closed, 1);
        expect(deleted, ['conn-proxy-1']);
      },
    );
  });

  group('TrafficSplitTracker background gap handling', () {
    test(
      'markGap counts bytes accrued while hidden into totals without a fake speed spike',
      () {
        final tracker = TrafficSplitTracker();
        tracker.add([
          const ConnectionTraffic(
            id: 'c1',
            chains: ['Proxy'],
            download: 1000,
            upload: 200,
          ),
        ], session: 's1');

        final tick1 = tracker.add([
          const ConnectionTraffic(
            id: 'c1',
            chains: ['Proxy'],
            download: 2000,
            upload: 400,
          ),
        ], session: 's1');
        expect(tick1.vpn.downloadSpeed, 1000);
        expect(tick1.vpn.totalDownload, 1000);

        tracker.markGap();
        final afterResume = tracker.add([
          const ConnectionTraffic(
            id: 'c1',
            chains: ['Proxy'],
            download: 52000,
            upload: 5400,
          ),
        ], session: 's1');
        expect(afterResume.vpn.totalDownload, 51000);
        expect(afterResume.vpn.totalUpload, 5200);
        expect(afterResume.vpn.downloadSpeed, 0);
        expect(afterResume.vpn.uploadSpeed, 0);
      },
    );
  });

  group('CoreConfigGuard elevated config sanitization', () {
    test(
      'sanitizeXrayForElevated strips dangerous keys and file logs before root launch',
      () {
        final unsafe = jsonEncode({
          'remarks': 'user note',
          'log': {'loglevel': 'warning', 'access': '/etc/shadow'},
          'inbounds': <Object>[],
          'outbounds': [
            {
              'protocol': 'freedom',
              'tag': 'direct',
              'streamSettings': {
                'tlsSettings': {'certificateFile': '/root/.ssh/id_rsa'},
              },
            },
          ],
        });
        expect(CoreConfigGuard.xrayConfigIsSafe(unsafe), isFalse);
        final sanitized = CoreConfigGuard.sanitizeXrayForElevated(unsafe);
        expect(CoreConfigGuard.xrayConfigIsSafe(sanitized), isTrue);
      },
    );

    test(
      'assertSafeMihomoForElevated rejects write-to-system and unix socket',
      () {
        final unsafe = jsonEncode({
          'external-controller-unix': '/root/clash.sock',
          'proxies': <Object>[],
        });
        expect(
          () => CoreConfigGuard.assertSafeMihomoForElevated(unsafe),
          throwsA(isA<VpnStartException>()),
        );
      },
    );
  });
}
