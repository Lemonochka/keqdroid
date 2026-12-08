import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/subscription_card_theme.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/backup_crypto.dart';
import 'package:keqdroid/services/backup_transfer.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/settings_backup_service.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/import_payload.dart';
import 'package:keqdroid/utils/same_server_key.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';
import 'package:keqdroid/utils/subscription_diff.dart';
import 'package:keqdroid/utils/subscription_url.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_storage.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _RouteAdapter implements HttpClientAdapter {
  _RouteAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

class _FakeVpnStateNotifier extends VpnStateNotifier {
  _FakeVpnStateNotifier(this._initial);

  final VpnState _initial;

  @override
  Future<VpnState> build() async => _initial;

  void emit(VpnState next) {
    state = AsyncData(next);
  }
}

class _FakePingEngine extends Fake implements VpnEngine {
  int urlTestCalls = 0;

  @override
  Future<UrlTestResult> xrayUrlTest({
    required String xrayConfig,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = false,
  }) async {
    urlTestCalls++;
    return (success: true, latencyMs: 140, error: '', httpStatus: 204);
  }

  @override
  Future<List<ServerUrlTestResult>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    void Function(ServerUrlTestResult)? onEach,
  }) async {
    urlTestCalls++;
    return [
      for (final p in probes)
        (
          id: p.$1,
          success: true,
          latencyMs: 140,
          error: '',
          httpStatus: 204,
        ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    DohLookup.debugDohQuery = null;
    DohLookup.debugDohTransport = null;
    DohLookup.debugWireTransport = null;
    DohLookup.debugEndpointsOverride = null;
    DohLookup.resetCooldownForTesting();
    PingService.debugSystemLookup = null;
    PingService.debugEngine = null;
    SubscriptionService.debugLookupHost = null;
  });

  group('1.8 sameServerKeyOf, cross-format _stableKey & two-pass reconcile', () {
    test('normalizes Clash/Xray remark keys, hy2/hysteria2, ss and socks', () {
      final clashA = jsonEncode({
        'name': 'Node A',
        'proxies': [
          {
            'name': 'Node A',
            'type': 'http',
            'server': '198.51.100.10',
            'port': 8080,
          },
        ],
        'rules': ['MATCH,Node A'],
      });
      final clashB = jsonEncode({
        'name': 'Node B',
        'proxies': [
          {
            'name': 'Node B',
            'type': 'http',
            'server': '198.51.100.10',
            'port': 8080,
          },
        ],
        'rules': ['MATCH,Node B'],
      });
      expect(sameServerKeyOf(clashA), sameServerKeyOf(clashB));

      final xrayA = jsonEncode({
        'name': 'A',
        'label': 'L1',
        'outbounds': <Object>[],
      });
      final xrayB = jsonEncode({
        'ps': 'B',
        'remark': 'R2',
        'outbounds': <Object>[],
      });
      expect(sameServerKeyOf(xrayA), sameServerKeyOf(xrayB));

      expect(
        sameServerKeyOf('hy2://secret@198.51.100.10:443?sni=x.test#A'),
        sameServerKeyOf('hysteria2://secret@198.51.100.10:443?sni=x.test#B'),
      );

      final legacySs =
          'ss://${base64.encode(utf8.encode('aes-256-gcm:pw@198.51.100.11:8388'))}#L';
      final sip002Ss =
          'ss://${base64.encode(utf8.encode('aes-256-gcm:pw'))}@198.51.100.11:8388#S';
      expect(sameServerKeyOf(legacySs), sameServerKeyOf(sip002Ss));

      expect(
        sameServerKeyOf('socks://u:p@198.51.100.12:1080#One'),
        sameServerKeyOf(
          'socks5://${base64.encode(utf8.encode('u:p'))}@198.51.100.12:1080#Two',
        ),
      );
    });

    test('cross-format stableKey matches AWG<->Clash WG and hy2<->hysteria2', () {
      const pubUnpadded = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA';
      const awgConf =
          '[Interface]\n'
          'PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=\n'
          'Address = 10.8.1.2/32\n'
          '[Peer]\n'
          'PublicKey = $pubUnpadded\n'
          'Endpoint = 203.0.113.10:51820\n';
      final clashWg = jsonEncode({
        'name': 'WG-1',
        'proxies': [
          {
            'name': 'WG-1',
            'type': 'wireguard',
            'server': '203.0.113.10',
            'port': 51820,
            'private-key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=',
            'peers': [
              {
                'server': '203.0.113.10',
                'port': 51820,
                'public-key': '$pubUnpadded=',
              },
            ],
          },
        ],
        'rules': ['MATCH,WG-1'],
      });
      expect(
        SubscriptionService.stableKeyForTest(awgConf),
        SubscriptionService.stableKeyForTest(clashWg),
      );

      expect(
        SubscriptionService.stableKeyForTest(
          'hysteria2://my-secret@203.0.113.20:443?sni=a.test#SB',
        ),
        SubscriptionService.stableKeyForTest(
          'hy2://203.0.113.20?auth=my-secret&version=2&sni=a.test#Clash',
        ),
      );
    });

    test(
      'two servers sharing uuid@host:port do not swap identity on pbk rotation + reorder',
      () async {
        const uuid = '11111111-2222-3333-4444-555555555555';
        const fastOld =
            'vless://$uuid@198.51.100.50:443?type=ws&path=%2Ffast&security=reality&pbk=OLD_A&sid=01#Fast';
        const slowOld =
            'vless://$uuid@198.51.100.50:443?type=ws&path=%2Fslow&security=reality&pbk=OLD_B&sid=02#Slow';

        final storage = await buildStorageService();
        const sub = Subscription(
          id: 'sub1',
          name: 'Test',
          url: 'https://panel.example.com/sub',
        );
        await storage.saveSubscriptions([sub]);
        await storage.saveServers([
          ServerItem(
            id: 'id-fast',
            config: fastOld,
            type: ServerItemType.subscription,
            subscriptionId: 'sub1',
            customName: 'Мой быстрый',
            pinnedAt: DateTime.utc(2026, 12, 1),
            pingMs: 25,
          ),
          ServerItem(
            id: 'id-slow',
            config: slowOld,
            type: ServerItemType.subscription,
            subscriptionId: 'sub1',
            autoSkip: true,
            pingMs: 280,
          ),
        ]);

        // Reversed order + rotated pbk/sid + renamed fragments:
        const slowNew =
            'vless://$uuid@198.51.100.50:443?type=ws&path=%2Fslow&security=reality&pbk=NEW_B&sid=99#Slow-v2';
        const fastNew =
            'vless://$uuid@198.51.100.50:443?type=ws&path=%2Ffast&security=reality&pbk=NEW_A&sid=88#Fast-v2';

        final dio = Dio()
          ..httpClientAdapter = _RouteAdapter(
            (_) async => ResponseBody.fromString(
              '$slowNew\n$fastNew',
              200,
              headers: {
                'content-type': ['text/plain'],
              },
            ),
          );
        final res = await SubscriptionService(
          storage,
          dio: dio,
        ).updateSubscription(sub);
        expect(res.success, isTrue);

        final saved = await storage.getServers();
        expect(saved, hasLength(2));
        final slow = saved[0];
        final fast = saved[1];
        expect(slow.id, 'id-slow');
        expect(slow.autoSkip, isTrue);
        expect(slow.pingMs, 280);
        expect(fast.id, 'id-fast');
        expect(fast.customName, 'Мой быстрый');
        expect(fast.isPinned, isTrue);
        expect(fast.pingMs, 25);
      },
    );
  });

  group('1.11 + 2.3 + 2.13 + 2.17 + 3.2 DoH, RFC 1035 & PingService', () {
    test(
      'DohLookup blocks OS DNS fallback on all platforms when localHttpProxyPort != null',
      () async {
        var osLookupCalls = 0;
        final ip = await DohLookup.resolveServerAddress(
          'node.vpn.example',
          localHttpProxyPort: 2081,
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsUseCustom: true,
              dnsServers: '1.1.1.1',
            ),
          ),
          systemLookup: (_) async {
            osLookupCalls++;
            return [InternetAddress('203.0.113.77')];
          },
        );
        expect(ip, isNull);
        expect(osLookupCalls, 0);
      },
    );

    test(
      'DohLookup single custom DNS ignores dnsSplitDirectDomains, >=2 uses first custom DNS',
      () async {
        final seenEndpoints = <List<String>>[];
        DohLookup.debugDohTransport = (
          host, {
          required endpoints,
          required localHttpProxyPort,
        }) async {
          seenEndpoints.add(endpoints);
          return '198.51.100.44';
        };

        // 1 custom DNS: dnsSplitApplies == false -> still uses custom 9.9.9.9
        var sysCalled = false;
        final ipSingle = await DohLookup.resolveServerAddress(
          'gw.corp.example',
          settings: const AppSettings(
            directRules: 'domain:corp.example',
            xrayCore: XrayCoreSettings(
              dnsSplitDirectDomains: true,
              dnsUseCustom: true,
              dnsServers: 'https://9.9.9.9/dns-query',
            ),
          ),
          systemLookup: (_) async {
            sysCalled = true;
            return [InternetAddress('203.0.113.1')];
          },
        );
        expect(ipSingle, '198.51.100.44');
        expect(sysCalled, isFalse);
        expect(seenEndpoints.single, ['https://9.9.9.9/dns-query']);

        // 2 custom DNS: direct domain uses 1st (https://77.88.8.8/dns-query), not 2nd
        seenEndpoints.clear();
        final ipSplit2 = await DohLookup.resolveServerAddress(
          'gw.corp.example',
          settings: const AppSettings(
            directRules: 'domain:corp.example',
            xrayCore: XrayCoreSettings(
              dnsSplitDirectDomains: true,
              dnsUseCustom: true,
              dnsServers:
                  'https://77.88.8.8/dns-query, https://1.1.1.1/dns-query',
            ),
          ),
        );
        expect(ipSplit2, '198.51.100.44');
        expect(seenEndpoints.single, ['https://77.88.8.8/dns-query']);
      },
    );

    test('DohLookup RFC 1035 rejects pointer loops, forward jumps and >255 octets', () {
      // Self-pointing compression loop at QNAME offset 12 -> 0xC0 0x0C
      final loopPacket = Uint8List.fromList([
        0x12, 0x34, 0x81, 0x80,
        0x00, 0x01, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x00,
        0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01,
      ]);
      expect(DohLookup.decodeAddresses(loopPacket), isEmpty);

      // Pointer into 12-byte header (offset 4) -> 0xC0 0x04
      final headerPtrPacket = Uint8List.fromList([
        0x12, 0x34, 0x81, 0x80,
        0x03, 0x66, 0x6F, 0x6F, 0x00, 0x00, 0x00, 0x00,
        0x03, 0x62, 0x61, 0x72, 0x00, 0x00, 0x01, 0x00, 0x01,
        0xC0, 0x04, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C,
        0x00, 0x04, 93, 184, 216, 34,
      ]);
      expect(DohLookup.decodeAddresses(headerPtrPacket), isEmpty);

      // Valid backward compression pointer to offset 12
      final validPacket = Uint8List.fromList([
        0x12, 0x34, 0x81, 0x80,
        0x00, 0x01, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x00,
        0x04, 0x74, 0x65, 0x73, 0x74, 0x00, // "test" at offset 12..17
        0x00, 0x01, 0x00, 0x01, // QTYPE A, QCLASS IN
        0xC0, 0x0C, // pointer -> offset 12
        0x00, 0x01, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x3C,
        0x00, 0x04, 198, 51, 100, 88,
      ]);
      final decoded = DohLookup.decodeAddresses(validPacket);
      expect(decoded.map((a) => a.address), ['198.51.100.88']);
    });

    test(
      'PingService unbrackets IPv6, blocks [-V] flag injection, and does not leak OS DNS under Proxy',
      () async {
        expect(
          PingService.unbracketHost('[2001:4860:4860::8888].'),
          '2001:4860:4860::8888',
        );
        expect(PingService.unbracketHost('[-V]'), '-V');

        final evilIcmp = ServerItem.fromRaw(
          '[Interface]\n'
          'PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=\n'
          'Address = 10.8.1.2/32\n'
          '[Peer]\n'
          'PublicKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA=\n'
          'Endpoint = [-V]:51820\n',
        );
        final icmpRes = await PingService.ping(evilIcmp, PingType.icmp);
        expect(icmpRes.success, isFalse);
        expect(icmpRes.error, contains('Invalid'));

        var sysDnsCalls = 0;
        PingService.debugSystemLookup = (_) async {
          sysDnsCalls++;
          return [InternetAddress.loopbackIPv4];
        };
        DohLookup.debugDohTransport = (
          host, {
          required endpoints,
          required localHttpProxyPort,
        }) async => null;

        final server = ServerItem.fromRaw(
          'vless://11111111-1111-1111-1111-111111111111@secret-node.example:443#N',
        );
        final tcpRes = await PingService.pingTcp(
          server,
          localHttpProxyPort: 2081,
          timeoutSeconds: 1,
        );
        expect(tcpRes.success, isFalse);
        expect(tcpRes.error, contains('DNS lookup failed'));
        expect(sysDnsCalls, 0);
      },
    );

    test('PingService Linux default route parser & kernel >= 5.7 check', () {
      expect(
        PingService.linuxKernelSupportsUnprivilegedBindToDevice(
          '6.6.87.2-microsoft-standard-WSL2',
        ),
        isTrue,
      );
      expect(
        PingService.linuxKernelSupportsUnprivilegedBindToDevice(
          '5.7.0-generic',
        ),
        isTrue,
      );
      expect(
        PingService.linuxKernelSupportsUnprivilegedBindToDevice(
          '5.4.0-200-generic',
        ),
        isFalse,
      );

      const ipv4Route =
          'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n'
          'tun-keqdis\t00000000\t00000000\t0001\t0\t0\t10\t00000000\t1500\t0\t0\n'
          'wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n'
          'eth0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n';
      expect(PingService.parseLinuxDefaultRouteInterface(ipv4Route), 'eth0');

      const ipv6Only =
          '00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 00000001 00000000 00000000 00200201 lo\n'
          '00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 0000000a 00000000 00000000 00000001 tun-keqdis\n'
          '00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000258 00000000 00000000 00000003 wlan0\n';
      expect(
        PingService.parseLinuxDefaultRouteInterface('', ipv6Route: ipv6Only),
        'wlan0',
      );
    });

    test(
      'ServersNotifier switches to URL ping on connecting TUN and discards tainted in-flight TCP pings',
      () async {
        final fakeEngine = _FakePingEngine();
        PingService.debugEngine = fakeEngine;

        final tcpListener = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(tcpListener.close);

        final server = ServerItem(
          id: 'srv-1',
          config:
              'vless://11111111-1111-1111-1111-111111111111@127.0.0.1:${tcpListener.port}?security=none#Local',
          type: ServerItemType.manual,
        );

        // 1) When starting in VpnStatus.connecting + connectionMode: tun (even with activeMode == null), uses URL ping
        final storage1 = await buildStorageService();
        await storage1.saveSettings(
          const AppSettings(
            connectionMode: 'tun',
            connectionModeChosen: true,
            pingType: 'tcp',
          ),
        );
        await storage1.saveServers([server]);
        final vpn1 = _FakeVpnStateNotifier(
          const VpnState(status: VpnStatus.connecting),
        );
        final c1 = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage1),
            vpnStateProvider.overrideWith(() => vpn1),
          ],
        );
        addTearDown(c1.dispose);
        await c1.read(vpnStateProvider.future);
        c1.read(serversProvider);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await c1.read(serversProvider.notifier).pingAll();
        expect(fakeEngine.urlTestCalls, greaterThan(0));
        expect(
          c1.read(serversProvider).servers.single.lastPingType,
          'url',
        );

        // 2) When starting in disconnected (raw TCP), and TUN enters connecting mid-flight, fake 2ms result is discarded
        final storage2 = await buildStorageService();
        await storage2.saveSettings(
          const AppSettings(
            connectionMode: 'tun',
            connectionModeChosen: true,
            pingType: 'tcp',
          ),
        );
        await storage2.saveServers([server]);
        final vpn2 = _FakeVpnStateNotifier(
          const VpnState(status: VpnStatus.disconnected),
        );
        final c2 = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage2),
            vpnStateProvider.overrideWith(() => vpn2),
          ],
        );
        addTearDown(c2.dispose);
        await c2.read(vpnStateProvider.future);

        // Delay DNS resolution on domain server so we can flip TUN to connecting mid-ping:
        final gate = Completer<String?>();
        DohLookup.debugDohTransport = (
          host, {
          required endpoints,
          required localHttpProxyPort,
        }) => gate.future;
        final domainServer = ServerItem(
          id: 'srv-2',
          config:
              'vless://11111111-1111-1111-1111-111111111111@delayed.example:${tcpListener.port}?security=none#Delayed',
          type: ServerItemType.manual,
        );
        await storage2.saveServers([domainServer]);
        await c2.read(serversProvider.notifier).reload();

        final pingFuture = c2.read(serversProvider.notifier).pingAll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        vpn2.emit(const VpnState(status: VpnStatus.connecting));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        gate.complete('127.0.0.1');
        await pingFuture;

        final after = c2.read(serversProvider).servers.single;
        expect(after.pingMs, isNull);
        expect(after.pingSamples, isEmpty);
      },
    );
  });

  group('2.4, 2.5, 2.6, 2.7, 2.9, 2.24, 3.1 SSRF, Import, Parser & Race', () {
    test('SSRF blocks special IPv4/IPv6 ranges while keeping RFC 5737 TEST-NET', () {
      for (final blocked in [
        'https://198.18.0.1/sub',
        'https://192.0.0.1/sub',
        'https://[2001:0000:4136:e378:8000:63bf:3fff:fdd2]/sub',
        'https://[2001:2::1]/sub',
        'https://[2001:db8::1]/sub',
        'https://[0100::1]/sub',
        'https://[64:ff9b:1::1]/sub',
        'https://[64:ff9b::7f00:1]/sub',
        'https://[2001:470:1:1:0:5efe:127.0.0.1]/sub',
      ]) {
        expect(SubscriptionService.isSafeUrl(blocked), isFalse, reason: blocked);
      }
      for (final allowedTestNet in [
        'https://192.0.2.10/sub',
        'https://198.51.100.10/sub',
        'https://203.0.113.10/sub',
      ]) {
        expect(
          SubscriptionService.isSafeUrl(allowedTestNet),
          isTrue,
          reason: allowedTestNet,
        );
      }
    });

    test('HTML crawler ignores cross-domain links and forwards UA + x-hwid to subdomain', () async {
      final storage = await buildStorageService();
      final requested = <String, Map<String, dynamic>>{};
      final dio = Dio()
        ..httpClientAdapter = _RouteAdapter((opts) async {
          requested[opts.uri.toString()] = Map<String, dynamic>.from(
            opts.headers,
          );
          if (opts.uri.toString() == 'https://panel.example.com/page') {
            return ResponseBody.fromString(
              '<html><body>'
              '<a href="https://evil-tracker.org/api/sub?token=leak">x</a>'
              '<a href="https://api.panel.example.com/api/sub?token=ok">ok</a>'
              '</body></html>',
              200,
              headers: {
                'content-type': ['text/html'],
              },
            );
          }
          if (opts.uri.toString() ==
              'https://api.panel.example.com/api/sub?token=ok') {
            return ResponseBody.fromString(
              'vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?security=tls#OK',
              200,
              headers: {
                'content-type': ['text/plain'],
              },
            );
          }
          return ResponseBody.fromString('not found', 404);
        });

      final res = await SubscriptionService(storage, dio: dio).fetchRaw(
        'https://panel.example.com/page',
        identity: const SubscriptionFetchIdentity(
          enabled: true,
          hwid: 'custom-hwid-777',
          userAgent: 'CustomAgent/1.0',
        ),
      );
      expect(res.configs, hasLength(1));
      expect(
        requested.keys,
        isNot(contains('https://evil-tracker.org/api/sub?token=leak')),
      );
      final subHeaders =
          requested['https://api.panel.example.com/api/sub?token=ok']!;
      expect(subHeaders['User-Agent'], 'CustomAgent/1.0');
      expect(subHeaders['x-hwid'], 'custom-hwid-777');
    });

    test('SingboxOutbounds parses JSONC comments and splitServerImportPayload unwraps Base64 & prefixed URIs', () {
      const jsonc = '''
      // leading comment
      {
        /* block comment with "quotes" */
        "outbounds": [
          {
            "type": "vless",
            "tag": "JSONC Node",
            "server": "198.51.100.25",
            "server_port": 443,
            "uuid": "11111111-1111-1111-1111-111111111111",
            "transport": {
              "type": "ws",
              "path": "/ws//not-a-comment"
            },
            "tls": { "enabled": true, "server_name": "sni.example" }
          }
        ]
      }
      ''';
      expect(SingboxOutbounds.looksLike(jsonc), isTrue);
      final translated = SingboxOutbounds.translate(jsonc);
      expect(translated.links, hasLength(1));
      expect(translated.links.single, contains('%2Fws%2F%2Fnot-a-comment'));

      final rawList =
          'vless://11111111-1111-1111-1111-111111111111@198.51.100.1:443#Node 1\n'
          'trojan://secret@198.51.100.2:443#Node 2';
      final doubleB64 = base64.encode(
        utf8.encode(base64.encode(utf8.encode(rawList))),
      );
      expect(splitServerImportPayload(doubleB64), hasLength(2));

      final prefixed = splitServerImportPayload(
        'Ваш ключ: vless://11111111-1111-1111-1111-111111111111@198.51.100.3:443#🇩🇪 Germany Fast',
      );
      expect(
        prefixed,
        [
          'vless://11111111-1111-1111-1111-111111111111@198.51.100.3:443#🇩🇪 Germany Fast',
        ],
      );
    });

    test('Port 1..65535 validation & broken URI filtering in SubscriptionBodyParser', () {
      expect(
        ServersNotifier.validateServerConfig(
          'vless://11111111-1111-1111-1111-111111111111@198.51.100.1:99999#Bad',
        ),
        isNotNull,
      );
      expect(
        ServersNotifier.validateServerConfig(
          'hy2://secret@198.51.100.1:443?mport=20000-70000#BadRange',
        ),
        isNotNull,
      );

      const mixedBody =
          'vmess://!!!not_valid_base64!!!\n'
          'trojan://p@ssword@198.51.100.99:443#Broken1\n'
          'trojan://pass#word@198.51.100.98:443\n'
          'vless://11111111-1111-1111-1111-111111111111@198.51.100.97:99999#BrokenPort\n'
          'vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443#GoodNode';
      final parsed = SubscriptionBodyParser.parseBody(mixedBody);
      expect(parsed, hasLength(1));
      expect(parsed.single, contains('198.51.100.10:443'));

      // 0.0.0.0:0 provider gate stub still reports clear account error:
      expect(
        () => SubscriptionBodyParser.parseBody(
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:0#Subscription expired',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('expired'),
          ),
        ),
      );
    });

    test('x-hwid-limit without x-hwid-active, movedSubscriptionUrl port handling, %XX title, and #subscription-userinfo in body', () async {
      expect(
        movedSubscriptionUrl(
          'https://old.panel.example:8443/api/sub/token',
          newDomain: 'new.panel.example',
        ),
        'https://new.panel.example:8443/api/sub/token',
      );
      expect(
        movedSubscriptionUrl(
          'https://old.panel.example:8443/api/sub/token',
          newDomain: 'new.panel.example:443',
        ),
        'https://new.panel.example/api/sub/token',
      );

      final headers = Headers.fromMap({
        'profile-title': ['%D0%9C%D0%BE%D0%B9%20VPN - 50%!'],
      });
      final prof = SubscriptionService.parseProfileHeadersForTest(headers);
      expect(prof.title, 'Мой VPN - 50%!');

      final meta = SubscriptionBodyParser.extractMetaFromBody(
        '#subscription-userinfo: upload=1024; download=2048; total=1048576; expire=1893456000\n'
        'vless://11111111-1111-1111-1111-111111111111@198.51.100.1:443#Node',
      );
      expect(meta.usedBytes, 3072);
      expect(meta.totalBytes, 1048576);
      expect(
        meta.expiresAt,
        DateTime.fromMillisecondsSinceEpoch(1893456000 * 1000),
      );

      final storage = await buildStorageService();
      final dio = Dio()
        ..httpClientAdapter = _RouteAdapter(
          (_) async => ResponseBody.fromString(
            '<html>limit</html>',
            200,
            headers: {
              'content-type': ['text/html'],
              'x-hwid-limit': ['true'],
            },
          ),
        );
      await expectLater(
        SubscriptionService(storage, dio: dio).fetchRaw(
          'https://panel.example.com/sub',
        ),
        throwsA(
          isA<SubscriptionFetchException>().having(
            (e) => e.message,
            'message',
            contains('device limit reached'),
          ),
        ),
      );
    });

    test('RuleListService unpacks deflate (RFC 1950 & raw RFC 1951) and blocks zip-bombs', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tempDir = await Directory.systemTemp.createTemp('keq_rules_');
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final plainBytes = utf8.encode('example.org\nexample.net\n');
        final zlibBytes = ZLibEncoder(raw: false).convert(plainBytes);
        final rawDeflateBytes = ZLibEncoder(raw: true).convert(plainBytes);
        final bombPlain = Uint8List(64 * 1024); // 64 KB > maxBytes (4 KB)
        bombPlain.fillRange(0, bombPlain.length, 0x61);
        final bombZlib = ZLibEncoder(raw: false).convert(bombPlain);

        server.listen((req) async {
          req.response.headers.set(HttpHeaders.contentEncodingHeader, 'deflate');
          if (req.uri.path == '/zlib') {
            req.response.add(zlibBytes);
          } else if (req.uri.path == '/raw') {
            req.response.add(rawDeflateBytes);
          } else {
            req.response.add(bombZlib);
          }
          await req.response.close();
        });

        final svc = RuleListService(
          root: () async => tempDir,
          allowPlainHttp: true,
          maxBytes: 4096,
        );

        final s1 = await svc.refresh(
          'http://127.0.0.1:${server.port}/zlib',
        );
        expect(s1.failure, isNull);
        expect(s1.domains, 2);

        final s2 = await svc.refresh(
          'http://127.0.0.1:${server.port}/raw',
        );
        expect(s2.failure, isNull);
        expect(s2.domains, 2);

        final sBomb = await svc.refresh(
          'http://127.0.0.1:${server.port}/bomb',
        );
        expect(sBomb.failure, RuleListFailure.tooLarge);
      }, _RealHttpOverrides());
    });

    test('ServerItem.derivedName falls back to readable host:port for ssr, socks, mieru and empty-ps vmess', () {
      String b64(String s) =>
          base64Url.encode(utf8.encode(s)).replaceAll('=', '');
      final ssr = ServerItem.fromRaw(
        'ssr://${b64('198.51.100.7:8388:origin:aes-256-cfb:plain:${b64('pw')}/?')}',
      );
      expect(ssr.derivedName, '198.51.100.7:8388');

      final socks = ServerItem.fromRaw(
        'socks5://${base64.encode(utf8.encode('u:p@198.51.100.8:1080'))}',
      );
      expect(socks.derivedName, '198.51.100.8:1080');

      final mieru = ServerItem.fromRaw(
        'mierus://u:p@198.51.100.9?port=2012-2020&protocol=TCP',
      );
      expect(mieru.derivedName, '198.51.100.9:2012-2020');

      final vmessEmptyPs = ServerItem.fromRaw(
        'vmess://${base64.encode(utf8.encode(jsonEncode({
          'v': '2',
          'ps': '',
          'add': '198.51.100.11',
          'port': 443,
          'id': '11111111-1111-1111-1111-111111111111',
        })))}',
      );
      expect(vmessEmptyPs.derivedName, '198.51.100.11:443');
    });

    test('subscriptionsDiffer checks all 28 fields and position', () {
      const a = Subscription(
        id: '1',
        name: 'Sub',
        url: 'https://a.test/s',
        cardThemeId: 'depth',
        groupChoices: {'PROXY': 'DE'},
      );
      final b = a.copyWith(groupChoices: {'PROXY': 'NL'});
      expect(subscriptionsDiffer([a], [b]), isTrue);
      expect(
        subscriptionsDiffer([a], [a.copyWith(cardVeil: CardVeil.strong)]),
        isTrue,
      );
    });

    test('2.24 background subscription update preserves concurrent user edits and does not resurrect deleted subscription', () async {
      final storage = await buildStorageService();
      const initial = Subscription(
        id: 'sub-race',
        name: 'panel.example.com',
        url: 'https://panel.example.com/sub',
        nameIsAuto: true,
      );
      await storage.saveSubscriptions([initial]);

      final networkGate = Completer<void>();
      final dio = Dio()
        ..httpClientAdapter = _RouteAdapter((_) async {
          await networkGate.future;
          return ResponseBody.fromString(
            'vless://11111111-1111-1111-1111-111111111111@198.51.100.55:443#Node',
            200,
            headers: {
              'content-type': ['text/plain'],
              'profile-title': ['Provider Auto Title'],
            },
          );
        });

      final service = SubscriptionService(storage, dio: dio);
      final inFlight = service.updateSubscription(initial);

      // While download is in flight, user renames card, changes theme & groupChoices:
      await storage.upsertSubscription(
        initial.copyWith(
          name: 'Моё ручное имя',
          nameIsAuto: false,
          cardThemeId: 'depth',
          autoUpdate: false,
          groupChoices: const {'PROXY': 'Fast'},
        ),
      );
      networkGate.complete();
      final updatedRes = await inFlight;
      expect(updatedRes.success, isTrue);
      final saved = (await storage.getSubscriptions()).single;
      expect(saved.name, 'Моё ручное имя');
      expect(saved.nameIsAuto, isFalse);
      expect(saved.cardThemeId, 'depth');
      expect(saved.autoUpdate, isFalse);
      expect(saved.groupChoices, const {'PROXY': 'Fast'});
      expect(saved.serverCount, 1);

      // Now test deletion while download is in flight:
      final delGate = Completer<void>();
      final dioDel = Dio()
        ..httpClientAdapter = _RouteAdapter((_) async {
          await delGate.future;
          return ResponseBody.fromString(
            'vless://11111111-1111-1111-1111-111111111111@198.51.100.55:443#Node',
            200,
            headers: {
              'content-type': ['text/plain'],
            },
          );
        });
      final delFuture = SubscriptionService(
        storage,
        dio: dioDel,
      ).updateSubscription(saved);
      await storage.deleteSubscription('sub-race');
      delGate.complete();
      final delRes = await delFuture;
      expect(delRes.success, isFalse);
      expect(await storage.getSubscriptions(), isEmpty);
      expect(await storage.getServers(), isEmpty);
    });
  });

  group('2.23, 2.25, 3.5 Clash templates in backup, KEQB v2 & transfer retry', () {
    test('Clash templates are backed up, restored, and orphan template keys are pruned', () async {
      final from = await buildStorageService(
        initialValues: {'keqdis_clash_template_orphan': '{"groups":[]}'},
      );
      final prefs = await SharedPreferences.getInstance();
      const sub = Subscription(
        id: 's-clash',
        name: 'ClashSub',
        url: 'https://clash.example/sub',
        groupChoices: {'PROXY': 'DE-1'},
      );
      await from.saveSubscriptions([sub]);
      await from.setClashTemplate('s-clash', '{"mainGroup":"PROXY"}');
      expect(from.getClashTemplate('orphan'), isNull);
      expect(prefs.getString('keqdis_clash_template_orphan'), isNull);

      final backup = await SettingsBackupService.buildBackup(
        from,
        sections: {BackupSection.subscriptions},
      );
      final encoded = await SettingsBackupService.encodeFile(backup);

      final to = await buildStorageService();
      await SettingsBackupService.applyBackup(
        to,
        backup: await SettingsBackupService.decodeFile(encoded),
        sections: {BackupSection.subscriptions},
      );
      expect(to.getClashTemplate('s-clash'), '{"mainGroup":"PROXY"}');
    });

    test('BackupCrypto seals KEQB v2, ignores trailing SAF bytes, rejects tampered boxLen, and still opens v1', () async {
      final key = List<int>.generate(32, (i) => i + 1);
      final plain = utf8.encode('{"hello":"keqdroid v2"}');

      final v2 = await BackupCrypto.seal(
        plain,
        keyId: BackupCrypto.keyDev,
        key: key,
      );
      expect(v2[4], 2);

      // Append 137 trailing leftover SAF bytes: must still open cleanly!
      final withSafTail = Uint8List.fromList([
        ...v2,
        ...List<int>.generate(137, (i) => 0xAA ^ i),
      ]);
      final openedFromTail = await BackupCrypto.open(
        withSafTail,
        keyFor: (_) => key,
      );
      expect(utf8.decode(openedFromTail), '{"hello":"keqdroid v2"}');

      // Truncated by 1 byte -> must throw FormatException
      await expectLater(
        BackupCrypto.open(v2.sublist(0, v2.length - 1), keyFor: (_) => key),
        throwsA(isA<FormatException>()),
      );

      // Tampered boxLen in AAD (even if trailing bytes exist to satisfy length) -> MAC verification fails!
      final tamperedLen = Uint8List.fromList([...v2, 1, 2, 3, 4]);
      final origBoxLen = ByteData.sublistView(tamperedLen, 22, 26).getUint32(
        0,
        Endian.big,
      );
      ByteData.sublistView(
        tamperedLen,
        22,
        26,
      ).setUint32(0, origBoxLen + 2, Endian.big);
      await expectLater(
        BackupCrypto.open(tamperedLen, keyFor: (_) => key),
        throwsA(isA<FormatException>()),
      );

      // Backward compatibility with KEQB v1 (22-byte header):
      final v1 = await BackupCrypto.sealV1ForTesting(
        plain,
        keyId: BackupCrypto.keyDev,
        key: key,
      );
      expect(v1[4], 1);
      final openedV1 = await BackupCrypto.open(v1, keyFor: (_) => key);
      expect(utf8.decode(openedV1), '{"hello":"keqdroid v2"}');
    });

    test('BackupTransferServer does not burn one-time QR code when provide fails, then expires after one successful fetch', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        var attempts = 0;
        var givenCount = 0;
        final givenDone = Completer<void>();
        final server = await BackupTransferServer.start(
          lanAddress: '192.168.1.10',
          bindAddress: InternetAddress.loopbackIPv4,
          direction: BackupTransferDirection.give,
          onGiven: () {
            givenCount++;
            if (!givenDone.isCompleted) givenDone.complete();
          },
          provide: () async {
            attempts++;
            if (attempts == 1) {
              throw const FileSystemException('temporary disk error');
            }
            return utf8.encode('{"format":"keqdis_backup"}');
          },
        );
        addTearDown(server.close);

        final localLink = BackupTransferLink(
          host: '127.0.0.1',
          port: server.link.port,
          direction: BackupTransferDirection.give,
          key: server.link.key,
        );

        // First attempt fails with server error (rejected, NOT expired!)
        await expectLater(
          fetchBackup(localLink),
          throwsA(
            isA<BackupTransferException>().having(
              (e) => e.failure,
              'failure',
              isNot(BackupTransferFailure.expired),
            ),
          ),
        );
        expect(givenCount, 0);

        // Retry with the SAME QR code succeeds!
        final received = await fetchBackup(localLink);
        expect(utf8.decode(received), '{"format":"keqdis_backup"}');
        await givenDone.future;
        expect(givenCount, 1);

        // Third attempt now gets 410 Gone (expired)
        await expectLater(
          fetchBackup(localLink),
          throwsA(
            isA<BackupTransferException>().having(
              (e) => e.failure,
              'failure',
              BackupTransferFailure.expired,
            ),
          ),
        );
      }, _RealHttpOverrides());
    });
  });
}
