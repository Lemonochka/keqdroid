import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/connections_service.dart';
import 'package:keqdroid/services/geo_base_downloader.dart';
import 'package:keqdroid/services/mihomo_groups_api.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/traffic_split_service.dart';
import 'package:keqdroid/services/tv_handoff.dart';
import 'package:keqdroid/services/update_service.dart';
import 'package:keqdroid/services/windows_zip_updater.dart';
import 'package:keqdroid/tunnel/mihomo_hot_reload.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mihomo_api_session.dart';

Uint8List _buildDnsHeader({
  required int flagsHi,
  required int flagsLo,
  List<int>? ipv4,
}) {
  final out = BytesBuilder()
    ..add([
      0x00,
      0x00,
      flagsHi,
      flagsLo,
      0x00,
      0x01,
      0x00,
      ipv4 == null ? 0x00 : 0x01,
      0x00,
      0x00,
      0x00,
      0x00,
    ])
    // QNAME: a.example (1 'a' 7 'example' 0), QTYPE=A, QCLASS=IN
    ..add([0x01, 0x61])
    ..add([0x07, ...'example'.codeUnits, 0x00])
    ..add([0x00, 0x01, 0x00, 0x01]);
  if (ipv4 != null) {
    out
      ..add([0xc0, 0x0c]) // pointer to QNAME
      ..add([0x00, 0x01, 0x00, 0x01]) // TYPE=A, CLASS=IN
      ..add([0x00, 0x00, 0x00, 0x3c]) // TTL=60
      ..add([0x00, 0x04, ...ipv4]);
  }
  return out.takeBytes();
}

void main() {
  group('N1: UpdateService SHA256SUMS exact filename & version binding', () {
    const geoHash =
        '1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d';
    const apkHash =
        '3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f';
    const arm32Hash =
        '4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a';

    test(
      'returns null instead of first-line hash when asset is absent from SHA256SUMS',
      () {
        const manifest =
            '$geoHash  geoip.dat\n'
            '$apkHash  keqdroid-0.40.3-android.apk\n';
        expect(
          UpdateService.extractSha256(manifest, 'keqdroid-0.40.4-android.apk'),
          isNull,
        );
      },
    );

    test(
      'does not match substring asset names inside longer manifest filenames',
      () {
        const manifest =
            '$arm32Hash  custom-geoip.dat\n'
            '$apkHash  keqdroid-0.40.3-android.apk.bak\n';
        expect(UpdateService.extractSha256(manifest, 'geoip.dat'), isNull);
        expect(
          UpdateService.extractSha256(manifest, 'keqdroid-0.40.3-android.apk'),
          isNull,
        );
      },
    );

    test(
      'buildUpdateInfo rejects replayed older asset version under newer release tag',
      () {
        final releases = [
          {
            'tag_name': 'v0.41.0',
            'published_at': '2026-12-01T00:00:00Z',
            'assets': [
              {
                'name': 'keqdroid-windows-x64-0.36.0.zip',
                'size': 100,
                'browser_download_url':
                    'https://example.invalid/keqdroid-windows-x64-0.36.0.zip',
              },
              {
                'name': 'keqdroid-0.36.0-android.apk',
                'size': 100,
                'browser_download_url':
                    'https://example.invalid/keqdroid-0.36.0-android.apk',
              },
              {
                'name': 'SHA256SUMS',
                'browser_download_url': 'https://example.invalid/SHA256SUMS',
              },
              {
                'name': 'SHA256SUMS.sig',
                'browser_download_url':
                    'https://example.invalid/SHA256SUMS.sig',
              },
            ],
          },
        ];
        expect(UpdateService.buildUpdateInfo(releases, '0.40.3'), isNull);
      },
    );
  });

  group('N2: SubscriptionService.isSafeUrl & DohLookup RFC 8484', () {
    test(
      'isSafeUrl blocks trailing FQDN dots, .localhost, IPv6 zone IDs and IPvFuture',
      () {
        expect(
          SubscriptionService.isSafeUrl('https://localhost./sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://api.localhost/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl(
            'https://metadata.google.internal./computeMetadata/v1/',
          ),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://127.0.0.1./sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[::1%25lo]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[fe80::1%25eth0]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[v1.fe80::1]/sub'),
          isFalse,
        );
      },
    );

    test(
      'DohLookup.decodeAddresses rejects query packets (QR=0) and truncated packets (TC=1)',
      () {
        // QR=0 (0x01 instead of 0x81)
        final echoedQuery = _buildDnsHeader(
          flagsHi: 0x01,
          flagsLo: 0x80,
          ipv4: [93, 184, 216, 34],
        );
        expect(DohLookup.decodeAddresses(echoedQuery), isEmpty);

        // QR=1, TC=1 (0x83)
        final truncated = _buildDnsHeader(
          flagsHi: 0x83,
          flagsLo: 0x80,
          ipv4: [93, 184, 216, 34],
        );
        expect(DohLookup.decodeAddresses(truncated), isEmpty);
      },
    );

    test(
      'DohLookup.hostResolvesToDisallowedViaProxy fails closed when proxy is unreachable',
      () async {
        final deadServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final deadPort = deadServer.port;
        await deadServer.close();

        final blocked = await DohLookup.hostResolvesToDisallowedViaProxy(
          'sub.example.com',
          proxyPort: deadPort,
          isDisallowed: SubscriptionService.isDisallowedAddress,
        );
        expect(blocked, isTrue);
      },
    );
  });

  group('N3 & L6: GeoBaseDownloader proxy support & loopback DIRECT guard', () {
    test(
      'GeoBaseDownloader.buildDio configures User-Agent and local proxy when active',
      () {
        final dio = GeoBaseDownloader.buildDio(
          viaLocalProxy: true,
          httpPort: 2088,
        );
        expect(dio.options.headers['User-Agent'], isNotEmpty);
        expect(dio.interceptors, isNotEmpty);
      },
    );

    test(
      'loopback Clash API clients bypass external HTTP_PROXY via DIRECT',
      () async {
        final poisonProxy = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        var proxyHits = 0;
        poisonProxy.listen((req) async {
          proxyHits++;
          req.response.statusCode = 502;
          await req.response.close();
        });

        final fakeCore = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        fakeCore.listen((req) async {
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/connections') {
            req.response.write(jsonEncode({'connections': <Object>[]}));
          } else if (req.uri.path == '/proxies') {
            req.response.write(jsonEncode({'proxies': <String, Object>{}}));
          } else {
            req.response.write('{}');
          }
          await req.response.close();
        });

        addTearDown(() async {
          ConnectionsService.debugClashPort = null;
          MihomoApiSession().clear();
          await poisonProxy.close(force: true);
          await fakeCore.close(force: true);
        });

        await HttpOverrides.runWithHttpOverrides(() async {
          ConnectionsService.debugClashPort = fakeCore.port;
          MihomoApiSession().restore(port: fakeCore.port, secret: 'top-secret');

          final snap = await TrafficSplitSource.fetch(
            port: fakeCore.port,
            secret: 'top-secret',
          );
          expect(snap, isNotNull);

          final groups = await MihomoGroupsApi.fetch();
          expect(groups, isNotNull);

          final reloaded = await putMihomoConfig(
            port: fakeCore.port,
            secret: 'top-secret',
            config: '{"mixed-port": 7890, "mode": "rule"}',
          );
          expect(reloaded, isTrue);

          expect(proxyHits, 0);
        }, _PoisonProxyOverrides(poisonProxy.port));
      },
    );
  });

  group('N7 & N10: WindowsZipUpdater quoting & TvHandoff malformed UTF-8', () {
    test(
      'WindowsZipUpdater elevated Start-Process quotes paths with spaces',
      () {
        final script = WindowsZipUpdater.updaterScriptForTesting();
        expect(script, contains('Quote-Arg'));
      },
    );

    test(
      'sendToTv converts non-UTF8 error body into TvSendException instead of FormatException',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          await req.drain<void>();
          req.response.statusCode = 500;
          req.response.add([0xff, 0xfe, 0x80, 0x81]);
          await req.response.close();
        });

        await expectLater(
          sendToTv(
            TvPairing(
              host: InternetAddress.loopbackIPv4.address,
              port: server.port,
              token: 'tok',
            ),
            const TvSubscriptionOffer(
              url: 'https://example.com/sub',
              name: 'Test',
              nameIsAuto: false,
            ),
          ),
          throwsA(isA<TvSendException>()),
        );
      },
    );
  });
}

class _PoisonProxyOverrides extends HttpOverrides {
  _PoisonProxyOverrides(this.proxyPort);
  final int proxyPort;

  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      'PROXY 127.0.0.1:$proxyPort';
}
