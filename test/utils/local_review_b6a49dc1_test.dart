import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/tunnel/linux_tunnel_backend.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/multi_ping_config.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';

void main() {
  group('Review b6a49dc1: 4 findings', () {
    test(
      r'1. Linux TUN wrapper enforces passwordless integrity whenever $0 != sh (including /var/usrlocal ostree and symlinks)',
      () {
        expect(LinuxTunnelBackend.helperVersionMarkForTest, '[wrap v11');
        final body = LinuxTunnelBackend.tunWrapperBodyForTest;
        // Must not rely on [ "$0" = "$HELPER" ] which misses /var/usrlocal/... and symlinks:
        expect(body, isNot(contains(r'[ "$0" = "$HELPER" ]')));
        expect(body, isNot(contains(r'[ "$0" != "$HELPER" ]')));
        expect(body, contains(r'[ "$0" != sh ]'));
        expect(body, contains(r'if [ -n "$IS_HELPER" ]; then'));
      },
    );

    test(
      '2. DohLookup over active VPN does not treat HTTP 429 or wrong MIME as transport failure and never leaks directly',
      () async {
        DohLookup.resetCooldownForTesting();
        addTearDown(DohLookup.resetCooldownForTesting);

        var proxyRequests = 0;
        var currentStatus = 429;
        var currentContentType = 'text/plain';
        final fakeProxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => fakeProxy.close(force: true));

        // Fake HTTP endpoint speaking directly so we can test _postWireToFirstReachable HTTP status handling,
        // plus proxy CONNECT tunnel returning HTTP 429 / text/html inside tunnel.
        fakeProxy.listen((req) async {
          proxyRequests++;
          req.response.statusCode = currentStatus;
          req.response.headers.set(HttpHeaders.contentTypeHeader, currentContentType);
          req.response.write('rate limited or html');
          await req.response.close();
        });

        final testEndpoint = 'http://127.0.0.1:${fakeProxy.port}/dns-query';
        var transportFailedCalled = false;
        final wire = DohLookup.encodeAQuery('node.vpn.example')!;

        // 2a) HTTP 429 from reachable DoH endpoint is NOT a transport failure:
        final res429 = await DohLookup.postWireForTest(
          wire,
          endpoints: [testEndpoint],
          localHttpProxyPort: null,
          onAllTransportFailed: () => transportFailedCalled = true,
        );
        expect(res429, isNull);
        expect(proxyRequests, 1);
        expect(transportFailedCalled, isFalse);

        // 2b) HTTP 200 with wrong Content-Type (text/html) is NOT a transport failure:
        currentStatus = 200;
        currentContentType = 'text/html; charset=utf-8';
        final resHtml = await DohLookup.postWireForTest(
          wire,
          endpoints: [testEndpoint],
          localHttpProxyPort: null,
          onAllTransportFailed: () => transportFailedCalled = true,
        );
        expect(resHtml, isNull);
        expect(proxyRequests, 2);
        expect(transportFailedCalled, isFalse);

        // 2c) When active VPN DoH completes without transport failure (returns null),
        // Desktop & Android both skip systemLookup / InternetAddress.lookup:
        var systemCalled = false;
        final dohCalls = <int?>[];
        DohLookup.debugDohTransport = (
          host, {
          required endpoints,
          required localHttpProxyPort,
        }) async {
          dohCalls.add(localHttpProxyPort);
          return null;
        };
        addTearDown(() => DohLookup.debugDohTransport = null);

        final noLeak = await DohLookup.resolveServerAddress(
          'node.vpn.example',
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsUseCustom: true,
              dnsServers: 'https://9.9.9.9/dns-query',
            ),
          ),
          localHttpProxyPort: 2081,
          systemLookup: (_) async {
            systemCalled = true;
            return [InternetAddress('203.0.113.99')];
          },
        );
        expect(noLeak, isNull);
        expect(dohCalls, [2081]);
        expect(systemCalled, isFalse);

        // 2d) Mass ping (allowDirectFallback: false) never sends direct DoH or system DNS even if proxy port is dead:
        dohCalls.clear();
        DohLookup.debugDohTransport = (
          host, {
          required endpoints,
          required localHttpProxyPort,
        }) async {
          dohCalls.add(localHttpProxyPort);
          throw const SocketException('proxy busy');
        };
        final pingNoLeak = await DohLookup.resolveServerAddress(
          'massping.vpn.example',
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsUseCustom: true,
              dnsServers: 'https://9.9.9.9/dns-query',
            ),
          ),
          localHttpProxyPort: 2081,
          allowDirectFallback: false,
          systemLookup: (_) async {
            systemCalled = true;
            return [InternetAddress('203.0.113.99')];
          },
        );
        expect(pingNoLeak, isNull);
        expect(dohCalls, [2081]);
        expect(systemCalled, isFalse);

        // 2e) PingService mass ping with active VPN proxy port never falls back to direct DoH:
        dohCalls.clear();
        await PingService.pingUrlBatch(
          [ServerItem.fromRaw('socks5://massbatch.vpn.example:1080#S1')],
          const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsUseCustom: true,
              dnsServers: 'https://9.9.9.9/dns-query',
            ),
          ),
          timeoutSeconds: 1,
          localHttpProxyPort: 2081,
        );
        expect(dohCalls, [2081]);
      },
    );

    test(
      '3. MultiPingConfig.mergeMihomo supports (?i)hk inline flags and renames default-selected',
      () async {
        const yaml = '''
proxies:
  - {name: "US", type: ss, server: 198.51.100.1, port: 8388, cipher: aes-128-gcm, password: secret}
  - {name: "HK", type: ss, server: 198.51.100.2, port: 8388, cipher: aes-128-gcm, password: secret}
  - {name: "sg-node", type: ss, server: 198.51.100.3, port: 8388, cipher: aes-128-gcm, password: secret}
proxy-groups:
  - name: AutoHK
    type: url-test
    include-all: true
    filter: "(?i)hk"
  - name: ScopedAsia
    type: url-test
    include-all: true
    filter: "US|(?i)sg"
    exclude-filter: "(?i)^us\$"
  - name: Manual
    type: select
    default-selected: HK
    proxies: [AutoHK, ScopedAsia, US, HK]
rules:
  - MATCH,Manual
''';
        final cfg = MihomoConfigGen.generatePingConfig(
          yaml,
          const AppSettings(),
          socksPort: 25200,
        );
        final mergedRaw = MultiPingConfig.mergeMihomo(
          [(id: 'p0', configJson: cfg, port: 25200)],
          httpListeners: false,
        );
        final merged = jsonDecode(mergedRaw) as Map<String, dynamic>;
        final groups = (merged['proxy-groups'] as List).cast<Map<String, dynamic>>();

        final autoHk = groups.singleWhere((g) => g['name'] == 'AutoHK-0');
        expect(autoHk['proxies'], ['HK-0']);

        final scopedAsia = groups.singleWhere((g) => g['name'] == 'ScopedAsia-0');
        expect(scopedAsia['proxies'], ['sg-node-0']);

        final manual = groups.singleWhere((g) => g['name'] == 'Manual-0');
        expect(manual['default-selected'], 'HK-0');

        final mihomoBin = Platform.isWindows
            ? File('assets/bin/windows/mihomo.exe')
            : (Platform.isLinux ? File('assets/bin/linux/mihomo') : null);
        if (mihomoBin != null && mihomoBin.existsSync()) {
          final dir = await Directory.systemTemp.createTemp('keq_rev_');
          try {
            final f = File('${dir.path}/m.yaml')..writeAsStringSync(mergedRaw);
            final res = await Process.run(mihomoBin.absolute.path, ['-d', dir.path, '-f', f.path, '-t']);
            expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
          } finally {
            await dir.delete(recursive: true);
          }
        }
      },
    );

    test(
      '4. SingboxOutbounds.translate skips WireGuard endpoint with invalid Base64 without aborting valid SOCKS node',
      () {
        final raw = jsonEncode({
          'outbounds': [
            {
              'type': 'socks',
              'tag': 'good-socks',
              'server': '198.51.100.10',
              'server_port': 1080,
            },
            {
              'type': 'vless',
              'tag': 'bad-host-uri',
              'server': '1234@host',
              'server_port': 443,
              'uuid': '11111111-1111-1111-1111-111111111111',
            },
          ],
          'endpoints': [
            {
              'type': 'wireguard',
              'tag': 'bad-wg-len5',
              'address': ['10.0.0.2/32'],
              'private_key': 'abcde',
              'peers': [
                {
                  'address': '198.51.100.20',
                  'port': 51820,
                  'public_key': 'YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=',
                },
              ],
            },
            {
              'type': 'wireguard',
              'tag': 'bad-wg-chars16',
              'address': ['10.0.0.2/32'],
              'private_key': 'not!valid!base64',
              'peers': [
                {
                  'address': '198.51.100.21',
                  'port': 51820,
                  'public_key': 'YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=',
                },
              ],
            },
            {
              'type': 'wireguard',
              'tag': 'bad-wg-psk',
              'address': ['10.0.0.2/32'],
              'private_key': 'YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=',
              'peers': [
                {
                  'address': '198.51.100.22',
                  'port': 51820,
                  'public_key': 'YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=',
                  'pre_shared_key': 'abcde',
                },
              ],
            },
          ],
        });

        final res = SingboxOutbounds.translate(raw);
        expect(res.links, ['socks5://198.51.100.10:1080#good-socks']);
        expect(res.skipped, {'vless': 1, 'wireguard': 3});
      },
    );
  });
}
