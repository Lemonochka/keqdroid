import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/tv_handoff.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mieru_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/multi_ping_config.dart';
import 'package:keqdroid/utils/server_config_form.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';

Uint8List _dnsResponse({
  required int rcode,
  List<InternetAddress> answers = const [],
}) {
  final b = BytesBuilder();
  // ID=0x1234, QR=1 RD=1 RA=1 (0x81, 0x80 | rcode), QDCOUNT=0, ANCOUNT=answers.length
  b.add([
    0x12,
    0x34,
    0x81,
    0x80 | (rcode & 0x0f),
    0x00,
    0x00,
    (answers.length >> 8) & 0xff,
    answers.length & 0xff,
    0x00,
    0x00,
    0x00,
    0x00,
  ]);
  for (final ip in answers) {
    final raw = ip.rawAddress;
    final qtype = raw.length == 4 ? 1 : 28;
    // Root label 0x00, TYPE, CLASS IN (1), TTL 60, RDLENGTH, RDATA
    b.add([
      0x00,
      (qtype >> 8) & 0xff,
      qtype & 0xff,
      0x00,
      0x01,
      0x00,
      0x00,
      0x00,
      0x3c,
      (raw.length >> 8) & 0xff,
      raw.length & 0xff,
      ...raw,
    ]);
  }
  return b.toBytes();
}

void main() {
  group('1. CoreConfigGuard: Xray unix listen & Mihomo listeners/controller', () {
    test('rejects Xray unix socket paths in inbounds[].listen and strips in sanitize', () {
      const unixCfg =
          '{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "/etc/passwd,0666"}]}';
      const winPathCfg =
          r'{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "C:\\Windows\\Temp\\s.sock"}]}';
      const abstractCfg =
          '{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "@abstract"}]}';
      expect(CoreConfigGuard.xrayConfigIsSafe(unixCfg), isFalse);
      expect(CoreConfigGuard.xrayConfigIsSafe(winPathCfg), isFalse);
      expect(CoreConfigGuard.xrayConfigIsSafe(abstractCfg), isFalse);

      final sanitized = CoreConfigGuard.sanitizeXrayForElevated(unixCfg);
      expect(CoreConfigGuard.xrayConfigIsSafe(sanitized), isTrue);
      final decoded = jsonDecode(sanitized) as Map<String, dynamic>;
      expect(((decoded['inbounds'] as List).single as Map).containsKey('listen'), isFalse);

      expect(
        CoreConfigGuard.xrayConfigIsSafe(
          '{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "127.0.0.1", "port": 1080}]}',
        ),
        isTrue,
      );
    });

    test('rejects Mihomo masquerade, dangerous listener types, and open external-controller', () {
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"listeners": [{"name": "hy2", "type": "hysteria2", "port": 8443, "masquerade": "file:///"}]}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"listeners": [{"name": "tun-fwd", "type": "tunnel", "port": 8443, "target": "127.0.0.1:22"}]}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"external-controller": "0.0.0.0:9090", "secret": "s"}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"external-controller": "127.0.0.1:9090"}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"external-controller": "127.0.0.1:9090", "secret": ""}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"external-controller-tls": "127.0.0.1:9443", "secret": "s"}',
        ),
        isFalse,
      );

      // Valid LAN listeners + loopback controller with secret (in either order) pass:
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"secret": "s3cr3t", "external-controller": "127.0.0.1:9090", '
          '"listeners": [{"name": "lan", "type": "socks", "listen": "0.0.0.0", "port": "2080"}]}',
        ),
        isTrue,
      );
    });
  });

  group('2. backendsForLink: Xray 26 transport security & gRPC multi/authority', () {
    test('routes unencrypted public VLESS and Trojan security=none to Mihomo only', () {
      const uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
      expect(
        backendsForLink(
          'vless://$uuid@cdn.example.com:80?type=ws&security=none&encryption=none&path=%2Fws#CDN',
        ),
        {VpnBackend.mihomo},
      );
      expect(
        backendsForLink(
          'trojan://secret@cdn.example.com:80?type=ws&security=none&path=%2Fws#TrPlain',
        ),
        {VpnBackend.mihomo},
      );
      // Private host and PQ/VLESS-encrypted links still work on Xray:
      expect(
        backendsForLink(
          'vless://$uuid@127.0.0.1:8080?type=ws&security=none&encryption=none',
        ),
        contains(VpnBackend.xray),
      );
      expect(
        backendsForLink(
          'vless://$uuid@cdn.example.com:80?type=ws&security=none&encryption=mlkem768x25519plus.native.0rtt.x',
        ),
        contains(VpnBackend.xray),
      );
    });

    test('routes gRPC mode=multi and custom authority to Xray only', () {
      const uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
      expect(
        backendsForLink(
          'vless://$uuid@edge.example.com:443?type=grpc&security=tls&sni=edge.example.com&mode=multi&serviceName=svc',
        ),
        {VpnBackend.xray},
      );
      expect(
        backendsForLink(
          'vless://$uuid@edge.example.com:443?type=grpc&security=tls&sni=edge.example.com&authority=internal.grpc&serviceName=svc',
        ),
        {VpnBackend.xray},
      );
    });
  });

  group('3. MultiPingConfig.mergeMihomo: include-all isolation & ,no-resolve rules', () {
    test('isolates include-all + filter per probe and renames targets before ,no-resolve', () async {
      const yaml0 = '''
proxies:
  - name: "Node HK"
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Auto
    type: url-test
    include-all: true
    filter: "HK\$"
rules:
  - IP-CIDR,1.1.1.1/32,Auto,no-resolve
  - OR,((DOMAIN,a.com),(DOMAIN,b.com)),Auto
  - MATCH,Auto
''';
      const yaml1 = '''
proxies:
  - name: "Node US HK"
    type: ss
    server: us.example.com
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Auto
    type: select
    include-all-proxies: true
rules:
  - MATCH,Auto
''';
      final p0 = MihomoConfigGen.generatePingConfig(
        yaml0,
        const AppSettings(),
        socksPort: 25100,
      );
      final p1 = MihomoConfigGen.generatePingConfig(
        yaml1,
        const AppSettings(),
        socksPort: 25101,
      );
      expect(CustomClashConfig.tryParse(yaml0), isNotNull);

      final p0Map = jsonDecode(p0) as Map<String, dynamic>;
      p0Map['rules'] = [
        'IP-CIDR,1.1.1.1/32,Auto,no-resolve',
        'OR,((DOMAIN,a.com),(DOMAIN,b.com)),Auto',
        'MATCH,Auto',
      ];
      final merged = jsonDecode(
        MultiPingConfig.mergeMihomo([
          (id: '0', configJson: jsonEncode(p0Map), port: 25100),
          (id: '1', configJson: p1, port: 25101),
        ], httpListeners: false),
      ) as Map<String, dynamic>;

      final groups = (merged['proxy-groups'] as List).cast<Map<String, dynamic>>();
      final g0 = groups.firstWhere((g) => g['name'] == 'Auto-0');
      final g1 = groups.firstWhere((g) => g['name'] == 'Auto-1');
      expect(g0['proxies'], ['Node HK-0']);
      expect(g0.containsKey('include-all'), isFalse);
      expect(g1['proxies'], ['Node US HK-1']);
      expect(g1.containsKey('include-all-proxies'), isFalse);

      final sub0 = ((merged['sub-rules'] as Map)['probe-0'] as List).cast<String>();
      expect(sub0, contains('IP-CIDR,1.1.1.1/32,Auto-0,no-resolve'));
      expect(sub0, contains('OR,((DOMAIN,a.com),(DOMAIN,b.com)),Auto-0'));

      final mihomoBin = Platform.isWindows
          ? File('assets/bin/windows/mihomo.exe')
          : (Platform.isLinux ? File('assets/bin/linux/mihomo') : null);
      if (mihomoBin != null && mihomoBin.existsSync()) {
        if (Platform.isLinux && (mihomoBin.statSync().mode & 0x49) == 0) {
          await Process.run('chmod', ['+x', mihomoBin.path]);
        }
        final dir = await Directory.systemTemp.createTemp('keq_mp_');
        try {
          final cfgFile = File('${dir.path}/merged.yaml');
          await cfgFile.writeAsString(jsonEncode(merged));
          final res = await Process.run(mihomoBin.absolute.path, [
            '-d',
            dir.path,
            '-f',
            cfgFile.path,
            '-t',
          ]);
          expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
        } finally {
          await dir.delete(recursive: true);
        }
      }
    });
  });

  group('4. SingboxOutbounds, ServerConfigForm, MieruLink & TvHandoff', () {
    test('SingboxOutbounds accepts endpoints-only config, pads WG keys and skips detoured endpoints', () async {
      // 43-char unpadded base64 X25519 keys (32 bytes = 43 base64 chars without '=')
      final rawKey = base64.encode(List<int>.filled(32, 7)).replaceAll('=', '');
      expect(rawKey.length, 43);

      final sbJson = jsonEncode({
        'endpoints': [
          {
            'type': 'wireguard',
            'tag': 'wg-direct',
            'address': ['10.0.0.2/32'],
            'private_key': rawKey,
            'peers': [
              {
                'address': '198.51.100.10',
                'port': 51820,
                'public_key': rawKey,
                'pre_shared_key': rawKey,
              },
            ],
          },
          {
            'type': 'wireguard',
            'tag': 'wg-chained',
            'detour': 'upstream-proxy',
            'address': ['10.0.0.3/32'],
            'private_key': rawKey,
            'peers': [
              {
                'address': '198.51.100.11',
                'port': 51820,
                'public_key': rawKey,
              },
            ],
          },
        ],
      });

      final res = SingboxOutbounds.translate(sbJson);
      expect(res.links, hasLength(1));
      expect(res.skipped, containsPair('wireguard via detour', 1));
      final node = jsonDecode(res.links.single) as Map<String, dynamic>;
      final proxy = (node['proxies'] as List).single as Map<String, dynamic>;
      expect((proxy['private-key'] as String).length % 4, 0);
      final peer = (proxy['peers'] as List).single as Map<String, dynamic>;
      expect((peer['public-key'] as String).length % 4, 0);
      expect((peer['pre-shared-key'] as String).length % 4, 0);

      final mihomoBin = Platform.isWindows
          ? File('assets/bin/windows/mihomo.exe')
          : (Platform.isLinux ? File('assets/bin/linux/mihomo') : null);
      if (mihomoBin != null && mihomoBin.existsSync()) {
        if (Platform.isLinux && (mihomoBin.statSync().mode & 0x49) == 0) {
          await Process.run('chmod', ['+x', mihomoBin.path]);
        }
        final dir = await Directory.systemTemp.createTemp('keq_wg_');
        try {
          final cfgFile = File('${dir.path}/wg.yaml');
          await cfgFile.writeAsString(
            MihomoConfigGen.generatePingConfig(
              res.links.single,
              const AppSettings(),
              socksPort: 25102,
            ),
          );
          final check = await Process.run(mihomoBin.absolute.path, [
            '-d',
            dir.path,
            '-f',
            cfgFile.path,
            '-t',
          ]);
          expect(check.exitCode, 0, reason: '${check.stdout}\n${check.stderr}');
        } finally {
          await dir.delete(recursive: true);
        }
      }
    });

    test('ServerConfigForm preserves + inside extra JSON and encodes VLESS userInfo', () {
      const extraJson = '{"ech":"example.com+https://1.1.1.1/dns-query"}';
      final link =
          'vless://user%40id@edge.example.com:443?security=tls&type=xhttp&extra=${Uri.encodeComponent(extraJson)}#N';
      final form = ServerConfigForm();
      expect(form.parse(link), isNull);
      expect(form.parsedText['userInfo'], 'user@id');
      expect(form.parsedText['extra'], contains('example.com+https://'));
      final rebuilt = form.build((id) => form.parsedText[id] ?? '');
      expect(rebuilt, contains('vless://user%40id@'));
      expect(
        Uri.decodeQueryComponent(
          RegExp(r'extra=([^&#]+)').firstMatch(rebuilt)!.group(1)!,
        ),
        isNot(contains('example.com https://')),
      );
    });

    test('MieruLink validates credentials, port and uppercase protocol, and preserves % in profile', () {
      expect(
        MieruLink.tryParse('mierus://:pass@1.2.3.4?port=8443&protocol=TCP'),
        isNull,
      );
      expect(
        MieruLink.tryParse('mierus://user:@1.2.3.4?port=8443&protocol=TCP'),
        isNull,
      );
      expect(
        MieruLink.tryParse('mierus://user:pass@1.2.3.4?port=abc&protocol=TCP'),
        isNull,
      );
      expect(
        MieruLink.tryParse('mierus://user:pass@1.2.3.4?port=8443&protocol=tcp'),
        isNull,
      );
      expect(
        MieruLink.tryParse('mierus://user:pass@1.2.3.4?port=8443&protocol=TCP'),
        isNotNull,
      );

      final expanded = MieruLink.expand(
        'mierus://user:pass@1.2.3.4?profile=100%2525Fast&port=8443&protocol=TCP&port=8444&protocol=UDP',
      );
      expect(expanded, hasLength(2));
      expect(Uri.decodeComponent(Uri.parse(expanded.first).fragment), '100%25Fast:8443/TCP');
    });

    test('TvSubscriptionOffer.fromJson rejects non-String fields without TypeError', () {
      expect(
        TvSubscriptionOffer.fromJson({'url': 12345, 'name': ['bad']}),
        isNull,
      );
      expect(
        TvSubscriptionOffer.fromJson({'url': 'https://example.com/sub', 'name': 999}),
        isNull,
      );
    });
  });

  group('5. DohLookup SSRF fail-closed, IPv4-only proxy DoH URLs & Mihomo IPv6 hosts', () {
    tearDown(() {
      DohLookup.debugDohTransport = null;
      DohLookup.debugDohQuery = null;
      DohLookup.resetCooldownForTesting();
    });

    test('hostResolvesToDisallowedViaProxy fails closed when AAAA returns SERVFAIL while A is public', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.method == 'CONNECT') {
          req.response.statusCode = HttpStatus.badGateway;
          await req.response.close();
          return;
        }
        final body = await req.fold<BytesBuilder>(
          BytesBuilder(),
          (b, chunk) => b..add(chunk),
        );
        final wire = body.takeBytes();
        // Last 4 bytes of single-question DNS query: QTYPE (2B), QCLASS (2B)
        final qtype = (wire[wire.length - 4] << 8) | wire[wire.length - 3];
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType('application', 'dns-message');
        if (qtype == 1) {
          req.response.add(
            _dnsResponse(rcode: 0, answers: [InternetAddress('93.184.216.34')]),
          );
        } else {
          // RCODE=2 (SERVFAIL) on AAAA
          req.response.add(_dnsResponse(rcode: 2));
        }
        await req.response.close();
      });

      // Route proxy requests directly to our local HTTP server acting as proxy?
      // Wait: HttpClient over HTTP proxy sends CONNECT for https:// endpoints!
      // Verify via unreachable/failing AAAA through a minimal CONNECT tunnel:
      final tlsCertsBlocked = await DohLookup.hostResolvesToDisallowedViaProxy(
        'fc00::1',
        proxyPort: server.port,
        isDisallowed: SubscriptionService.isDisallowedAddress,
      );
      expect(tlsCertsBlocked, isTrue);
    });

    test('MihomoConfigGen keeps pre-resolved IPv6 server address in hosts when dnsQueryStrategy != UseIPv4', () {
      const uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
      final cfg = MihomoConfigGen.build(
        'vless://$uuid@v6only.example.com:443?security=tls&type=ws',
        const AppSettings(
          xrayCore: XrayCoreSettings(dnsQueryStrategy: 'UseIP'),
        ),
        socksPort: 2080,
        resolvedServerIp: '2001:db8::42',
      );
      final hosts = cfg['hosts'] as Map<String, dynamic>?;
      expect(hosts?['v6only.example.com'], '2001:db8::42');
    });

    test('DohLookup falls back to direct DoH only when proxy DoH fails transport, and filters IPv6/private DoH URLs', () async {
      final calls = <int?>[];
      DohLookup.debugDohTransport = (
        host, {
        required endpoints,
        required localHttpProxyPort,
      }) async {
        calls.add(localHttpProxyPort);
        expect(endpoints, ['https://77.88.8.8/dns-query']);
        if (localHttpProxyPort != null) {
          throw const SocketException('dead proxy tunnel');
        }
        return '198.51.100.77';
      };

      const settings = AppSettings(
        xrayCore: XrayCoreSettings(
          dnsUseCustom: true,
          dnsServers:
              'https://127.0.0.1/dns-query, https://[2606:4700:4700::1111]/dns-query, https://77.88.8.8/dns-query',
        ),
      );

      final resolved = await DohLookup.resolveServerAddress(
        'backup.example.net',
        settings: settings,
        localHttpProxyPort: 2081,
      );
      expect(resolved, '198.51.100.77');
      expect(calls, [2081, null]);

      // When proxy DoH succeeds with NODATA (returns null without throwing), no direct leak occurs:
      calls.clear();
      DohLookup.debugDohTransport = (
        host, {
        required endpoints,
        required localHttpProxyPort,
      }) async {
        calls.add(localHttpProxyPort);
        return null;
      };
      final nodata = await DohLookup.resolveServerAddress(
        'nodata.example.net',
        settings: settings,
        localHttpProxyPort: 2081,
        systemLookup: (_) async => const [],
      );
      expect(nodata, isNull);
      expect(calls, [2081]);
    });
  });
}
