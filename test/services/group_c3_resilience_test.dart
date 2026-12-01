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
    test(
      'keeps first 204 measurement when upstream drops socket before second keep-alive probe',
      () async {
        final p12 = base64.decode(_selfSignedP12Base64);
        SecurityContext.defaultContext.setTrustedCertificatesBytes(
          p12,
          password: 'keqdroid',
        );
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
              // Server answers 204 WITHOUT Connection: close, then drops TCP immediately.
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

    test('assertSafeMihomoForElevated rejects write-to-system and unix socket', () {
      final unsafe = jsonEncode({
        'external-controller-unix': '/root/clash.sock',
        'proxies': <Object>[],
      });
      expect(
        () => CoreConfigGuard.assertSafeMihomoForElevated(unsafe),
        throwsA(isA<VpnStartException>()),
      );
    });
  });
}
