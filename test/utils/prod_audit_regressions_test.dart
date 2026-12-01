import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';

import '../helpers/test_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Prod audit regressions', () {
    test(
      'Xray resolvedServerIp host entry survives when user has custom dnsHosts',
      () {
        const settings = AppSettings(
          xrayCore: XrayCoreSettings(dnsHosts: 'ads.example.com 127.0.0.1'),
        );
        final raw = ConfigGeneratorV2.generateConfig(
          'vless://00000000-0000-4000-8000-000000000000@edge.example.com:443?security=tls&sni=edge.example.com#Edge',
          settings,
          resolvedServerIp: '203.0.113.77',
        );
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final hosts = (json['dns'] as Map)['hosts'] as Map;
        expect(hosts['edge.example.com'], '203.0.113.77');
        expect(hosts['ads.example.com'], '127.0.0.1');
      },
    );

    test(
      'Custom Xray JSON resolvedServerIp host entry survives when user has custom dnsHosts',
      () {
        const settings = AppSettings(
          ignoreProviderDns: true,
          xrayCore: XrayCoreSettings(dnsHosts: 'ads.example.com 127.0.0.1'),
        );
        final customJson = jsonEncode({
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': 'custom-edge.example.com',
                    'port': 443,
                    'users': [
                      {
                        'id': '00000000-0000-4000-8000-000000000000',
                        'encryption': 'none',
                      },
                    ],
                  },
                ],
              },
            },
          ],
        });
        final raw = ConfigGeneratorV2.generateConfig(
          customJson,
          settings,
          resolvedServerIp: '203.0.113.88',
        );
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final hosts = (json['dns'] as Map)['hosts'] as Map;
        expect(hosts['custom-edge.example.com'], '203.0.113.88');
        expect(hosts['ads.example.com'], '127.0.0.1');
      },
    );

    test(
      'Xray FakeDNS keeps secondary DoH fallback for excluded domains instead of stopping at first server',
      () {
        const settings = AppSettings(fakeIp: true);
        final raw = ConfigGeneratorV2.generateConfig(
          'vless://00000000-0000-4000-8000-000000000000@198.51.100.10:443?security=tls#Node',
          settings,
          nativeTunInbound: true,
        );
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final dns = json['dns'] as Map<String, dynamic>;
        final servers = (dns['servers'] as List).cast<Object?>();
        final fakeIdx = servers.indexWhere(
          (s) => s is Map && s['address'] == 'fakedns',
        );
        expect(fakeIdx, greaterThan(0));
        final beforeFake = servers
            .take(fakeIdx)
            .whereType<Map<String, dynamic>>()
            .toList();
        final filterEntries = beforeFake
            .where(
              (m) =>
                  (m['domains'] as List?)?.contains('domain:mtalk.google.com') ==
                  true,
            )
            .toList();
        expect(filterEntries.length, greaterThanOrEqualTo(2));
        expect(filterEntries.first['finalQuery'], isNot(true));
        expect(dns['disableFallbackIfMatch'], isTrue);
      },
    );

    test(
      'Subscription domain resolving to sing-box FakeIP fc00::/18 is allowed while literal [fc00::1] stays blocked',
      () async {
        expect(
          await SubscriptionService.hostResolvesToDisallowedIp('[fc00::1]'),
          isTrue,
        );
        expect(
          await SubscriptionService.hostResolvesToDisallowedIp('[fd00::1]'),
          isTrue,
        );
        SubscriptionService.debugLookupHost = (_) async => [
          InternetAddress('198.18.0.42'),
          InternetAddress('fc00::42'),
        ];
        addTearDown(() => SubscriptionService.debugLookupHost = null);

        expect(
          await SubscriptionService.hostResolvesToDisallowedIp(
            'sub.provider.example',
          ),
          isFalse,
        );

        SubscriptionService.debugLookupHost = (_) async => [
          InternetAddress('fd12:3456::1'),
        ];
        expect(
          await SubscriptionService.hostResolvesToDisallowedIp(
            'rebind.corp.example',
          ),
          isTrue,
        );
      },
    );

    test(
      'SubscriptionProfileHeaders.withBody requires separator after key and ignores # Announcement:',
      () {
        const body =
            '# Announcement: Scheduled maintenance\n'
            '# new-domains: mirror.example\n'
            '# announce: Real notice\n'
            'vless://00000000-0000-4000-8000-000000000000@198.51.100.1:443#Node';
        final headers = const SubscriptionProfileHeaders().withBody(body);
        expect(headers.announce, 'Real notice');
        expect(headers.newDomain, isNull);
      },
    );

    test('Mihomo Hysteria2 normalizes uppercase obfs=Gecko to lowercase', () {
      final raw = MihomoConfigGen.generate(
        'hy2://secret@198.51.100.10:443?obfs=Gecko&obfs-password=pw#Node',
        const AppSettings(),
        socksPort: 2080,
      );
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final proxy = (json['proxies'] as List).first as Map<String, dynamic>;
      expect(proxy['obfs'], 'gecko');
    });

    test(
      'SubscriptionService.updateSubscription returns UpdateResult(success: false) when cancelToken is cancelled',
      () async {
        final storage = await buildStorageService();
        final service = SubscriptionService(storage, dio: Dio());
        const sub = Subscription(
          id: 's1',
          name: 'Sub',
          url: 'https://sub.example.com/list',
        );
        final token = CancelToken()..cancel('user cancelled');
        final res = await service.updateSubscription(sub, cancelToken: token);
        expect(res.success, isFalse);
      },
    );

    test(
      'resolveFirstServerAddress prefers IPv4 over IPv6 when lookup returns [AAAA, A]',
      () async {
        final picked = await resolveFirstServerAddress(
          'dual.example.com',
          lookup: (_) async => [
            InternetAddress('2001:db8::10'),
            InternetAddress('203.0.113.55'),
          ],
        );
        expect(picked, '203.0.113.55');
      },
    );

    test(
      'Ping configs keep encrypted DoH strictly ahead of system DNS instead of querying ISP in parallel',
      () {
        final xrayRaw = ConfigGeneratorV2.generatePingConfig(
          'vless://00000000-0000-4000-8000-000000000000@edge.example.com:443?security=tls#Edge',
          const AppSettings(),
          socksPort: 28150,
        );
        final xrayDns =
            (jsonDecode(xrayRaw) as Map<String, dynamic>)['dns']
                as Map<String, dynamic>;
        expect(xrayDns.containsKey('enableParallelQuery'), isFalse);

        final mihomoRaw = MihomoConfigGen.generatePingConfig(
          'vless://00000000-0000-4000-8000-000000000000@edge.example.com:443?security=tls#Edge',
          const AppSettings(),
          socksPort: 28150,
        );
        final mihomoDns =
            (jsonDecode(mihomoRaw) as Map<String, dynamic>)['dns']
                as Map<String, dynamic>;
        expect(mihomoDns['nameserver'], isNot(contains('system')));
        expect(mihomoDns['fallback'], ['system']);
        expect(mihomoDns['fallback-lazy-query'], isTrue);
      },
    );

    test(
      'DohLookup resolves server domain via encrypted DoH without touching ISP DNS unless DoH is blocked',
      () async {
        addTearDown(() {
          DohLookup.debugDohQuery = null;
          DohLookup.resetCooldownForTesting();
        });

        // 1. Wireformat encode + CNAME + 0xC0 pointer compression decode
        final query = DohLookup.encodeAQuery('edge.vpn.example');
        expect(query, isNotNull);
        final response = BytesBuilder()
          // Header: ID=0, QR=1/RD=1/RA=1, QDCOUNT=1, ANCOUNT=2
          ..add(const [0, 0, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0])
          // Question echoed from query[12..]
          ..add(query!.sublist(12))
          // Answer 1: CNAME pointing to 0xc00c -> "cdn.net"
          ..add(const [0xc0, 0x0c, 0, 5, 0, 1, 0, 0, 0, 60, 0, 9])
          ..add(const [3, 99, 100, 110, 3, 110, 101, 116, 0])
          // Answer 2: A record on compressed name -> 95.216.10.20
          ..add(const [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4])
          ..add(const [95, 216, 10, 20]);
        expect(DohLookup.decodeAResponse(response.takeBytes()), '95.216.10.20');

        // 2. Normal network: DoH succeeds -> ISP DNS is NEVER called even if poisoned!
        var systemCalled = false;
        DohLookup.debugDohQuery = (_) async => '95.216.10.20';
        final cleanIp = await DohLookup.resolveServerAddress(
          'edge.vpn.example',
          systemLookup: (_) async {
            systemCalled = true;
            return [InternetAddress('188.186.154.88')];
          },
        );
        expect(cleanIp, '95.216.10.20');
        expect(systemCalled, isFalse);

        // 3. Carrier whitelist: DoH blocked -> falls back to system DNS!
        DohLookup.debugDohQuery = (_) async =>
            throw const SocketException('DoH blocked by carrier whitelist');
        final wlIp = await DohLookup.resolveServerAddress(
          'wl.vpn.example',
          systemLookup: (_) async {
            systemCalled = true;
            return [InternetAddress('203.0.113.99')];
          },
        );
        expect(wlIp, '203.0.113.99');
        expect(systemCalled, isTrue);
      },
    );
  });
}
