import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/awg_profile.dart';
import 'package:keqdroid/utils/clash_template.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/deprecated_xray_fields.dart';
import 'package:keqdroid/utils/desktop_tun.dart';
import 'package:keqdroid/utils/hysteria_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/multi_ping_config.dart';
import 'package:keqdroid/utils/provider_routing.dart';
import 'package:keqdroid/utils/proxy_link.dart';
import 'package:keqdroid/utils/route_servers.dart';
import 'package:keqdroid/utils/routing_entry.dart';
import 'package:keqdroid/utils/rule_lists.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:keqdroid/utils/socks_uri.dart';
import 'package:keqdroid/utils/ssr_uri.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';
import 'package:path/path.dart' as p;

void main() {
  setUp(() {
    Socks5Credentials().init('u', 'p');
  });

  final binDir = Platform.isWindows
      ? 'assets/bin/windows'
      : (Platform.isLinux ? 'assets/bin/linux' : null);

  const uuid = '11111111-1111-4111-8111-111111111111';
  const validRealityPbk = 'j8v4mX9nK2pL5qR8tW1yZ4bC7dF0gH3jK6mN9pQ2sU4';

  Future<void> Function(String, String)? liveXrayCheck;
  Future<void> Function(String, String)? liveMihomoCheck;
  Directory? tempRoot;

  setUpAll(() async {
    if (binDir == null) return;
    tempRoot = await Directory.systemTemp.createTemp('audit_wave1_gen_');
    final xrayBin = File(
      p.join(binDir, Platform.isWindows ? 'xray.exe' : 'xray'),
    );
    if (xrayBin.existsSync()) {
      if (Platform.isLinux) {
        await Process.run('chmod', ['+x', xrayBin.path]);
      }
      final geoDir = Directory(p.normalize(xrayBin.parent.absolute.path));
      liveXrayCheck = (String label, String jsonConfig) async {
        final cfgFile = File(p.join(tempRoot!.path, '$label.json'))
          ..writeAsStringSync(jsonConfig);
        final res = await Process.run(
          xrayBin.path,
          ['run', '-test', '-c', cfgFile.path],
          environment: {'XRAY_LOCATION_ASSET': geoDir.path},
        );
        expect(
          res.exitCode,
          0,
          reason: '$label failed xray -test:\n${res.stdout}\n${res.stderr}',
        );
      };
    }

    final mihomoBin = File(
      p.join(binDir, Platform.isWindows ? 'mihomo.exe' : 'mihomo'),
    );
    if (mihomoBin.existsSync()) {
      if (Platform.isLinux) {
        await Process.run('chmod', ['+x', mihomoBin.path]);
      }
      final mihomoHome = Directory(p.join(tempRoot!.path, 'mihomo_home'))
        ..createSync(recursive: true);
      for (final dat in ['geoip.dat', 'geosite.dat']) {
        final src = File(p.join(binDir, dat));
        if (src.existsSync()) {
          src.copySync(p.join(mihomoHome.path, dat));
        }
      }
      liveMihomoCheck = (String label, String configText) async {
        final cfgFile = File(p.join(mihomoHome.path, '$label.yaml'))
          ..writeAsStringSync(configText);
        final res = await Process.run(mihomoBin.path, [
          '-t',
          '-d',
          mihomoHome.path,
          '-f',
          cfgFile.path,
        ]);
        expect(
          res.exitCode,
          0,
          reason: '$label failed mihomo -t:\n${res.stdout}\n${res.stderr}',
        );
      };
    }
  });

  tearDownAll(() async {
    if (tempRoot != null && tempRoot!.existsSync()) {
      await tempRoot!.delete(recursive: true);
    }
  });

  group('1.2 + 1.5: CustomClashConfig scalar names, reserved names & MATCH', () {
    test('coerces num and bool names and references to exact strings', () async {
      const yaml = '''
proxies:
  - name: 1.5
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
  - name: 100
    type: ss
    server: 198.51.100.11
    port: 8388
    cipher: aes-128-gcm
    password: secret
    dialer-proxy: 1.5
  - name: true
    type: ss
    server: 198.51.100.12
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: 200
    type: select
    default-selected: 100
    proxies:
      - 1.5
      - 100
      - true
rules:
  - MATCH,200
''';
      final clash = CustomClashConfig.tryParse(yaml);
      expect(clash, isNotNull);
      final names = [for (final p in clash!.proxies) p['name']];
      expect(names, ['1.5', '100', 'true']);
      expect(clash.proxies[1]['dialer-proxy'], '1.5');
      final group = (clash.map['proxy-groups'] as List).single as Map;
      expect(group['name'], '200');
      expect(group['default-selected'], '100');
      expect(group['proxies'], ['1.5', '100', 'true']);

      final session = MihomoConfigGen.generate(
        yaml,
        const AppSettings(),
        socksPort: 22080,
        httpPort: 22081,
      );
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('clash-scalar-names', session);
      }
    });

    test('renames reserved proxy/group names while allowing GLOBAL group', () async {
      const yaml = '''
proxies:
  - name: GLOBAL
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
  - name: " DIRECT "
    type: ss
    server: 198.51.100.11
    port: 8388
    cipher: aes-128-gcm
    password: secret
    dialer-proxy: GLOBAL
  - name: PASS-RULE
    type: ss
    server: 198.51.100.12
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: GLOBAL
    type: select
    proxies:
      - GLOBAL
      - " DIRECT "
      - PASS-RULE
      - DIRECT
  - name: REJECT
    type: select
    proxies:
      - PASS-RULE
rules:
  - DOMAIN-SUFFIX,example.com,REJECT
  - MATCH,GLOBAL
''';
      final clash = CustomClashConfig.tryParse(yaml);
      expect(clash, isNotNull);
      final proxyNames = [for (final p in clash!.proxies) p['name'] as String];
      for (final reserved in const [
        'GLOBAL',
        'DIRECT',
        'REJECT',
        'REJECT-DROP',
        'COMPATIBLE',
        'PASS',
        'PASS-RULE',
      ]) {
        expect(proxyNames.map((s) => s.trim().toUpperCase()), isNot(contains(reserved)));
      }
      expect(clash.proxies[1]['dialer-proxy'], proxyNames[0]);

      final groups = (clash.map['proxy-groups'] as List)
          .cast<Map<String, dynamic>>();
      expect(groups[0]['name'], 'GLOBAL');
      expect(groups[1]['name'], isNot('REJECT'));
      expect((groups[0]['proxies'] as List), contains('DIRECT'));
      expect((groups[0]['proxies'] as List), contains(proxyNames[0]));
      expect((groups[0]['proxies'] as List), contains(proxyNames[1]));

      final session = MihomoConfigGen.generate(
        yaml,
        const AppSettings(),
        socksPort: 22080,
        httpPort: 22081,
      );
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('clash-reserved-names', session);
      }
    });

    test('appends fallback MATCH in _buildCustom when author rules omit MATCH', () async {
      const yaml = '''
sub-rules:
  sub1:
    - MATCH,DIRECT
proxies:
  - name: NodeA
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: MainProxy
    type: select
    proxies:
      - NodeA
rules:
  - DOMAIN-SUFFIX,example.org,MainProxy
''';
      final parsed = CustomClashConfig.tryParse(yaml)!;
      expect(parsed.hasMatchRule, isFalse);

      final proxyFinal = jsonDecode(
        MihomoConfigGen.generate(
          yaml,
          const AppSettings(finalOutbound: AppSettings.finalOutboundProxy),
          socksPort: 22080,
        ),
      ) as Map<String, dynamic>;
      expect((proxyFinal['rules'] as List).last, 'MATCH,MainProxy');

      final blockFinal = jsonDecode(
        MihomoConfigGen.generate(
          yaml,
          const AppSettings(finalOutbound: AppSettings.finalOutboundBlock),
          socksPort: 22080,
        ),
      ) as Map<String, dynamic>;
      expect((blockFinal['rules'] as List).last, 'MATCH,REJECT');

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('clash-missing-match', jsonEncode(proxyFinal));
      }
    });
  });

  group('1.3: ClashTemplate mainGroup, filters, hop cycles & MATCH rewrite', () {
    test('strips exclude-filter/exclude-type on mainGroup and sets default-selected with filter', () async {
      const yaml = '''
proxies:
  - name: NL-1
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
  - name: RU-Relay
    type: ss
    server: 198.51.100.11
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    include-all: true
    filter: "(?i)NL`(?i)RU"
    exclude-filter: "(?i)Relay"
    exclude-type: "ss"
  - name: Streaming
    type: select
    proxies:
      - Proxy
      - DIRECT
rules:
  - MATCH,Proxy
''';
      final tpl = ClashTemplate.fromBody(yaml);
      expect(tpl, isNotNull);
      expect(tpl!.mainGroup, 'Proxy');

      final sessionRaw = tpl.sessionConfig(node: 'RU-Relay');
      expect(sessionRaw, isNotNull);
      final map = jsonDecode(sessionRaw) as Map<String, dynamic>;
      final main = (map['proxy-groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((g) => g['name'] == 'Proxy');
      expect(main.containsKey('exclude-filter'), isFalse);
      expect(main.containsKey('exclude-type'), isFalse);
      expect(main['default-selected'], 'RU-Relay');

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('template-filter-selected', sessionRaw);
      }
    });

    test('skips hopOnlyGroups for mainGroup and breaks dialer-proxy cycle on entry selection', () async {
      const yaml = '''
proxies:
  - name: Entry-1
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
  - name: Entry-2
    type: ss
    server: 198.51.100.11
    port: 8388
    cipher: aes-128-gcm
    password: secret
  - name: Exit-1
    type: ss
    server: 198.51.100.20
    port: 8388
    cipher: aes-128-gcm
    password: secret
    dialer-proxy: HopGroup
proxy-groups:
  - name: HopGroup
    type: select
    proxies:
      - Entry-1
      - Entry-2
  - name: Main
    type: select
    proxies:
      - Exit-1
      - Entry-1
  - name: Streaming
    type: select
    proxies:
      - Main
      - DIRECT
rules:
  - DOMAIN-SUFFIX,youtube.com,Streaming
  - MATCH,Main
''';
      final tpl = ClashTemplate.fromBody(yaml);
      expect(tpl, isNotNull);
      expect(tpl!.mainGroup, 'Main');

      final sessionRaw = tpl.sessionConfig(
        node: 'Exit-1',
        choices: {'HopGroup': 'Exit-1'},
      );
      expect(sessionRaw, isNotNull);
      final map = jsonDecode(sessionRaw) as Map<String, dynamic>;
      final hopGroup = (map['proxy-groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((g) => g['name'] == 'HopGroup');
      expect(hopGroup['proxies'], isNot(contains('Exit-1')));

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('template-hop-nocycle', sessionRaw);
      }
    });

    test('rewrites dead-end MATCH to mainGroup without breaking split-tunneling MATCH,DIRECT', () async {
      const deadMatchYaml = '''
proxies:
  - name: DE-1
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DE-1
  - name: Streaming
    type: select
    proxies:
      - Proxy
      - DIRECT
  - name: Final
    type: select
    proxies:
      - PASS-RULE
      - DIRECT
rules:
  - DOMAIN-SUFFIX,local,DIRECT
  - MATCH,Final
''';
      final deadTpl = ClashTemplate.fromBody(deadMatchYaml)!;
      expect(deadTpl.mainGroup, 'Proxy');
      final deadSession =
          jsonDecode(deadTpl.sessionConfig(node: 'DE-1'))
              as Map<String, dynamic>;
      expect((deadSession['rules'] as List).last, 'MATCH,Proxy');

      const splitYaml = '''
proxies:
  - name: DE-1
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DE-1
  - name: Streaming
    type: select
    proxies:
      - Proxy
      - DIRECT
rules:
  - DOMAIN-SUFFIX,youtube.com,Proxy
  - MATCH,DIRECT
''';
      final splitTpl = ClashTemplate.fromBody(splitYaml)!;
      final splitSession =
          jsonDecode(splitTpl.sessionConfig(node: 'DE-1'))
              as Map<String, dynamic>;
      expect((splitSession['rules'] as List).last, 'MATCH,DIRECT');

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('template-dead-match', jsonEncode(deadSession));
        await liveMihomoCheck!('template-split-match', jsonEncode(splitSession));
      }
    });
  });

  group('1.4: IPv6 brackets, CIDR validation, invalid domain filters & RegExp.escape', () {
    test('unbrackets IPv6/CIDR and rejects malformed CIDRs and wildcard-only masks', () async {
      expect(normalizeIpOrCidr('[2001:db8::1]'), '2001:db8::1');
      expect(normalizeIpOrCidr('[2001:db8::1]/64'), '2001:db8::1/64');
      expect(normalizeIpOrCidr('1.2.3.4/33'), isNull);
      expect(normalizeIpOrCidr('2001:db8::1/129'), isNull);
      expect(normalizeIpOrCidr('[2001:db8::1]:443'), isNull);

      const dirtyRules =
          '[2001:db8::1], [2001:db8::]/48, 1.2.3.4/999, [2001:db8::1]:443, *, **, *., ., corp+lan, *.valid.example';
      final split = splitDomainsAndIps(routingEntries(dirtyRules));
      expect(split.ips, ['2001:db8::1', '2001:db8::/48']);
      expect(split.domains, ['corp+lan', '*.valid.example']);

      const link =
          'vless://$uuid@edge.example.com:443?type=tcp&security=tls&sni=edge.example.com';
      const settings = AppSettings(directRules: dirtyRules);

      final xrayJson = ConfigGeneratorV2.generateConfig(link, settings);
      final xrayMap = jsonDecode(xrayJson) as Map<String, dynamic>;
      final xrayRules = (xrayMap['routing'] as Map)['rules'] as List;
      final directDom = xrayRules.cast<Map<String, dynamic>>().firstWhere(
        (r) => r['ruleTag'] == 'direct-domains',
      );
      expect(directDom['domain'], [r'regexp:.*\.corp\+lan$', 'domain:valid.example']);
      final directIp = xrayRules.cast<Map<String, dynamic>>().firstWhere(
        (r) => r['ruleTag'] == 'direct-private',
      );
      expect(directIp['ip'], containsAll(['2001:db8::1', '2001:db8::/48']));

      final mihomoJson = MihomoConfigGen.generate(
        link,
        settings,
        socksPort: 22080,
      );
      final mihomoMap = jsonDecode(mihomoJson) as Map<String, dynamic>;
      final mihomoRules = (mihomoMap['rules'] as List).cast<String>();
      expect(
        mihomoRules.any((r) => r.startsWith('IP-CIDR,2001:db8::1/128,DIRECT')),
        isTrue,
      );
      expect(
        mihomoRules.any((r) => r.startsWith('IP-CIDR,2001:db8::/48,DIRECT')),
        isTrue,
      );
      expect(mihomoRules, contains('DOMAIN-SUFFIX,valid.example,DIRECT'));
      expect(mihomoRules.any((r) => r.contains('1.2.3.4/999')), isFalse);

      if (liveXrayCheck != null) {
        await liveXrayCheck!('routing-ipv6-clean', xrayJson);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('routing-ipv6-clean', mihomoJson);
      }
    });
  });

  group('1.6 + 2.6: Shadowsocks slashes/Base64/v2ray-plugin & VMess AEAD port bounds', () {
    test('handles unescaped slash in SS-2022 key and percent-escaped Base64 userInfo', () async {
      const rawSlashKey = '/////////////////////w==';
      const rawSlashLink =
          'ss://2022-blake3-aes-128-gcm:$rawSlashKey@198.51.100.10:8388#SS2022Slash';
      final xray1 = ConfigGeneratorV2.generateConfig(
        rawSlashLink,
        const AppSettings(),
      );
      final mihomo1 = MihomoConfigGen.generate(
        rawSlashLink,
        const AppSettings(),
        socksPort: 22080,
      );
      expect(
        (((jsonDecode(xray1) as Map)['outbounds'] as List).first['settings']
            as Map)['password'],
        rawSlashKey,
      );
      expect(
        (((jsonDecode(mihomo1) as Map)['proxies'] as List).first
            as Map)['password'],
        rawSlashKey,
      );

      final b64User = base64
          .encode(utf8.encode('aes-128-gcm:p+a/s=s'))
          .replaceAll('+', '%2B')
          .replaceAll('/', '%2F')
          .replaceAll('=', '%3D');
      final pctB64Link = 'ss://$b64User@198.51.100.10:8388#PctB64';
      final xray2 = ConfigGeneratorV2.generateConfig(
        pctB64Link,
        const AppSettings(),
      );
      final mihomo2 = MihomoConfigGen.generate(
        pctB64Link,
        const AppSettings(),
        socksPort: 22080,
      );
      expect(
        (((jsonDecode(xray2) as Map)['outbounds'] as List).first['settings']
            as Map)['password'],
        'p+a/s=s',
      );
      expect(
        (((jsonDecode(mihomo2) as Map)['proxies'] as List).first
            as Map)['password'],
        'p+a/s=s',
      );

      if (liveXrayCheck != null) {
        await liveXrayCheck!('ss2022-slash', xray1);
        await liveXrayCheck!('ss-pct-b64', xray2);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('ss2022-slash', mihomo1);
        await liveMihomoCheck!('ss-pct-b64', mihomo2);
      }
    });

    test('Mihomo v2ray-plugin supports bare name, default websocket mode, mux=0 and %2B path', () async {
      const bareLink =
          'ss://YWVzLTEyOC1nY206c2VjcmV0@198.51.100.10:8388?plugin=v2ray-plugin#BarePlugin';
      final bareProxy = MihomoConfigGen.buildProxy(bareLink);
      expect(bareProxy['plugin'], 'v2ray-plugin');
      expect(bareProxy['plugin-opts'], {'mode': 'websocket', 'tls': false});

      final optsEncoded = Uri.encodeQueryComponent(
        'v2ray-plugin;tls;host=cdn.example.com;path=/a+b%2Bc;mux=0',
      );
      final fullLink =
          'ss://YWVzLTEyOC1nY206c2VjcmV0@198.51.100.10:443?plugin=$optsEncoded#FullPlugin';
      final fullProxy = MihomoConfigGen.buildProxy(fullLink);
      expect(fullProxy['plugin-opts'], {
        'mode': 'websocket',
        'host': 'cdn.example.com',
        'path': '/a+b%2Bc',
        'tls': true,
        'mux': false,
      });

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!(
          'ss-v2ray-plugin-bare',
          MihomoConfigGen.generate(
            bareLink,
            const AppSettings(),
            socksPort: 22080,
          ),
        );
        await liveMihomoCheck!(
          'ss-v2ray-plugin-full',
          MihomoConfigGen.generate(
            fullLink,
            const AppSettings(),
            socksPort: 22080,
          ),
        );
      }
    });

    test('ProxyLink.tryParseVmessAead rejects out-of-range ports', () {
      expect(
        ProxyLink.tryParseVmessAead('vmess://$uuid@example.com:0'),
        isNull,
      );
      expect(
        ProxyLink.tryParseVmessAead('vmess://$uuid@example.com:70000'),
        isNull,
      );
      expect(
        ProxyLink.tryParseVmessAead('vmess://$uuid@example.com:443'),
        isNotNull,
      );
    });
  });

  group('1.7: VMess empty JSON fields & legacy aid/cfb core routing', () {
    test('treats empty scy, sni, path, net as absent in both generators', () async {
      final payload = base64.encode(
        utf8.encode(
          jsonEncode({
            'v': '2',
            'ps': 'EmptyFields',
            'add': '198.51.100.15',
            'port': '443',
            'id': uuid,
            'aid': '0',
            'scy': '',
            'net': '',
            'host': 'cdn.example.com',
            'path': '',
            'tls': 'tls',
            'sni': '',
          }),
        ),
      );
      final link = 'vmess://$payload';

      final xrayJson = ConfigGeneratorV2.generateConfig(
        link,
        const AppSettings(),
      );
      final xrayOut =
          ((jsonDecode(xrayJson) as Map)['outbounds'] as List).first as Map;
      expect((xrayOut['settings'] as Map)['security'], 'auto');
      final xrayStream = xrayOut['streamSettings'] as Map;
      expect(xrayStream['network'], 'tcp');
      expect((xrayStream['tlsSettings'] as Map)['serverName'], 'cdn.example.com');

      final mihomoJson = MihomoConfigGen.generate(
        link,
        const AppSettings(),
        socksPort: 22080,
      );
      final mihomoProxy =
          ((jsonDecode(mihomoJson) as Map)['proxies'] as List).first as Map;
      expect(mihomoProxy['cipher'], 'auto');
      expect(mihomoProxy['servername'], 'cdn.example.com');

      if (liveXrayCheck != null) {
        await liveXrayCheck!('vmess-empty-fields', xrayJson);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('vmess-empty-fields', mihomoJson);
      }
    });

    test('routes VMess with aid > 0 or aes-128-cfb exclusively to Mihomo', () {
      String encodeVmess(Map<String, Object> fields) =>
          'vmess://${base64.encode(utf8.encode(jsonEncode(fields)))}';

      final legacyAid = encodeVmess({
        'v': '2',
        'add': '198.51.100.15',
        'port': '443',
        'id': uuid,
        'aid': '16',
        'scy': 'auto',
      });
      final cfb = encodeVmess({
        'v': '2',
        'add': '198.51.100.15',
        'port': '443',
        'id': uuid,
        'aid': 0,
        'scy': 'aes-128-cfb',
      });
      final modern = encodeVmess({
        'v': '2',
        'add': '198.51.100.15',
        'port': '443',
        'id': uuid,
        'aid': 0,
        'scy': '',
      });

      expect(backendsForLink(legacyAid), {VpnBackend.mihomo});
      expect(backendsForLink(cfb), {VpnBackend.mihomo});
      expect(
        backendsForLink(modern),
        {VpnBackend.xray, VpnBackend.mihomo},
      );
    });
  });

  group('1.9: CustomClashConfig cyclic YAML anchors & alias bomb protection', () {
    test('rejects cyclic YAML anchor and >50k alias expansion while keeping DAG anchors', () {
      const cyclic = '''
a: &self
  - *self
proxies:
  - name: P
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-128-gcm
    password: s
''';
      expect(CustomClashConfig.tryParse(cyclic), isNull);
      expect(
        CustomClashConfig.describeProblem(cyclic),
        contains('Cyclic YAML alias'),
      );

      final bombBuf = StringBuffer('l0: &l0 [1, 2, 3, 4]\n');
      for (var i = 1; i <= 9; i++) {
        final prev = '*l${i - 1}';
        bombBuf.writeln('l$i: &l$i [$prev, $prev, $prev, $prev]');
      }
      bombBuf.writeln('''
proxies:
  - name: P
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-128-gcm
    password: s
''');
      final bomb = bombBuf.toString();
      expect(CustomClashConfig.tryParse(bomb), isNull);
      expect(
        CustomClashConfig.describeProblem(bomb),
        contains('expansion limit'),
      );

      const validDag = '''
base: &base
  type: ss
  server: 198.51.100.1
  port: 8388
  cipher: aes-128-gcm
  password: secret
proxies:
  - name: Node1
    <<: *base
  - name: Node2
    <<: *base
''';
      final dagParsed = CustomClashConfig.tryParse(validDag);
      expect(dagParsed, isNotNull);
      expect(dagParsed!.proxies.length, 2);
    });

    test('a provider with more than 50k rules is not taken for an alias bomb', () {
      final body = StringBuffer('''
proxies:
  - {name: P, type: ss, server: 198.51.100.1, port: 8388, cipher: aes-128-gcm, password: s}
rules:
''');
      for (var i = 0; i < 60000; i++) {
        body.writeln('  - DOMAIN-SUFFIX,d$i.example,DIRECT');
      }
      final parsed = CustomClashConfig.tryParse(body.toString());
      expect(parsed, isNotNull);
      expect(parsed!.map['rules'] as List, hasLength(60000));
    });
  });

  group('1.10 + 2.2 + 2.5 + 2.12: Xray env:, reverse, JSONC, proxySettings & tag trimming', () {
    test('blocks env: references in CustomXrayConfig and CoreConfigGuard (except remarks)', () {
      final unsafeAddr = jsonEncode({
        'outbounds': [
          {
            'protocol': 'socks',
            'settings': {'address': 'env:SECRET_HOST', 'port': 1080},
          },
        ],
      });
      expect(CustomXrayConfig.tryParse(unsafeAddr), isNull);
      expect(
        CustomXrayConfig.describeProblem(unsafeAddr),
        contains('env:'),
      );
      expect(CoreConfigGuard.xrayConfigIsSafe(unsafeAddr), isFalse);

      final unsafeList = jsonEncode({
        'outbounds': [
          {
            'protocol': 'socks',
            'settings': {'address': '198.51.100.1', 'port': 1080},
            'streamSettings': {
              'tlsSettings': {'pinnedPeerCertSha256': 'abcd, env:CERT_PIN'},
            },
          },
        ],
      });
      expect(CustomXrayConfig.tryParse(unsafeList), isNull);
      expect(CoreConfigGuard.xrayConfigIsSafe(unsafeList), isFalse);

      final safeRemarks = jsonEncode({
        'remarks': 'env: just a title',
        'outbounds': [
          {
            'protocol': 'socks',
            'settings': {'address': '198.51.100.1', 'port': 1080},
          },
        ],
      });
      expect(CustomXrayConfig.tryParse(safeRemarks), isNotNull);
    });

    test('blocks reverse key in CoreConfigGuard and strips it in CustomXrayConfig', () {
      final topReverse = jsonEncode({
        'log': {'loglevel': 'warning'},
        'reverse': {
          'bridges': [
            {'tag': 'bridge', 'domain': 'test.xray'},
          ],
        },
        'inbounds': <Object>[],
        'outbounds': [
          {'protocol': 'freedom', 'tag': 'direct'},
        ],
      });
      expect(CoreConfigGuard.xrayConfigIsSafe(topReverse), isFalse);

      final nestedReverse = jsonEncode({
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': '198.51.100.10',
                  'port': 443,
                  'users': [
                    {
                      'id': uuid,
                      'encryption': 'none',
                      'reverse': {'tag': 'r-portal'},
                    },
                  ],
                },
              ],
            },
          },
        ],
      });
      final builtSession = jsonDecode(
        ConfigGeneratorV2.generateConfig(nestedReverse, const AppSettings()),
      ) as Map<String, dynamic>;
      final proxySettings =
          (((builtSession['outbounds'] as List).first as Map)['settings']
                  as Map)
              .cast<String, dynamic>();
      expect(proxySettings['id'], uuid);
      expect(proxySettings.containsKey('reverse'), isFalse);
      expect(jsonEncode(builtSession), isNot(contains('"reverse"')));
    });

    test('supports JSONC comments (//, /* */, #) without mangling URLs in strings', () {
      const jsonc = '''
// leading line comment with 'single quote'
# hash comment
{
  "remarks": "https://example.com/#frag // not a comment",
  /* multi-line
     comment */
  "outbounds": [
    {
      "tag": "proxy", # inline hash
      "protocol": "vless",
      "settings": {
        "address": "198.51.100.10", // inline slash
        "port": 443,
        "id": "$uuid",
        "encryption": "none"
      }
    }
  ]
}
''';
      expect(CustomXrayConfig.looksLikeJson(jsonc), isTrue);
      expect(CustomXrayConfig.describeProblem(jsonc), isNull);
      final parsed = CustomXrayConfig.tryParse(jsonc);
      expect(parsed, isNotNull);
      expect(
        parsed!.remarks,
        'https://example.com/#frag // not a comment',
      );
    });

    test('migrates proxySettings.tag, trims tags, avoids proxy collision & rewrites nested dialerProxy', () async {
      final rawMap = <String, dynamic>{
        'outbounds': [
          {
            'protocol': 'vless',
            'settings': {
              'address': 'edge.example.com',
              'port': 443,
              'id': uuid,
              'encryption': 'none',
            },
            'proxySettings': {'tag': '  proxy  '},
            'streamSettings': {
              'network': 'xhttp',
              'security': 'tls',
              'tlsSettings': {'serverName': 'edge.example.com'},
              'xhttpSettings': {
                'path': '/up',
                'extra': {
                  'downloadSettings': {
                    'address': 'dl.example.com',
                    'port': 443,
                    'network': 'xhttp',
                    'security': 'tls',
                    'tlsSettings': {'serverName': 'dl.example.com'},
                    'xhttpSettings': {'path': '/dl'},
                    'sockopt': {'dialerProxy': ' dl-hop '},
                  },
                },
              },
            },
          },
          {
            'tag': ' proxy ',
            'protocol': 'socks',
            'settings': {'address': '198.51.100.11', 'port': 1080},
          },
          {
            'tag': 'dl-hop ',
            'protocol': 'socks',
            'settings': {'address': '198.51.100.12', 'port': 1080},
          },
        ],
      };

      migrateDeprecatedXrayFields(rawMap);
      final firstOut = (rawMap['outbounds'] as List).first as Map;
      expect(firstOut.containsKey('proxySettings'), isFalse);
      expect(
        ((firstOut['streamSettings'] as Map)['sockopt'] as Map)['dialerProxy'],
        'proxy',
      );

      final custom = CustomXrayConfig.tryParse(jsonEncode(rawMap))!;
      expect(custom.primaryOutboundTag, 'keq-primary');

      final routeOuts = custom.routeOutbounds('route-1');
      expect(routeOuts, isNotNull);
      expect(routeOuts!.map((o) => o['tag']).toSet(), {
        'route-1',
        'route-1-1',
        'route-1-2',
      });

      final mergedPing = MultiPingConfig.mergeXray([
        (
          id: 'p1',
          port: 29101,
          configJson: ConfigGeneratorV2.generatePingConfig(
            jsonEncode(rawMap),
            const AppSettings(),
            socksPort: 29101,
          ),
        ),
      ]);

      final fullSession = ConfigGeneratorV2.generateConfig(
        jsonEncode(rawMap),
        const AppSettings(),
      );
      if (liveXrayCheck != null) {
        await liveXrayCheck!('custom-xray-tag-collision', fullSession);
        await liveXrayCheck!('custom-xray-multiping', mergedPing);
      }
    });
  });

  group('2.1 + 2.6: XHTTP extra, Hy2/mKCP +, Trojan fallback, ed=0, SOCKS5 & AWG 1.5', () {
    test('extracts XHTTP host/path/mode and headers.Host in both generators', () async {
      final extraJson = jsonEncode({
        'host': 'extra.example.com',
        'path': '/from-extra',
        'mode': 'packet-up',
        'headers': {'Host': 'hdr.example.com', 'X-Custom': 'ok'},
      });
      final link =
          'vless://$uuid@198.51.100.10:443?type=xhttp&security=tls&sni=sni.example.com'
          '&extra=${Uri.encodeComponent(extraJson)}';

      final xrayJson = ConfigGeneratorV2.generateConfig(
        link,
        const AppSettings(),
      );
      final xhttp = ((((jsonDecode(xrayJson) as Map)['outbounds'] as List).first
              as Map)['streamSettings']
          as Map)['xhttpSettings'] as Map;
      expect(xhttp['host'], 'extra.example.com');
      expect(xhttp['path'], '/from-extra');
      expect(xhttp['mode'], 'packet-up');
      expect(((xhttp['extra'] as Map)['headers'] as Map).containsKey('Host'), isFalse);

      final hdrOnlyExtra = jsonEncode({
        'headers': {'Host': 'hdr-only.example.com', 'X-Custom': 'ok'},
      });
      final hdrLink =
          'vless://$uuid@198.51.100.10:443?type=xhttp&security=tls&sni=sni.example.com'
          '&extra=${Uri.encodeComponent(hdrOnlyExtra)}';
      final mihomoProxy = MihomoConfigGen.buildProxy(hdrLink);
      final mihomoXhttp = mihomoProxy['xhttp-opts'] as Map<String, dynamic>;
      expect(mihomoXhttp['host'], 'hdr-only.example.com');
      expect((mihomoXhttp['headers'] as Map).containsKey('Host'), isFalse);

      if (liveXrayCheck != null) {
        await liveXrayCheck!('xhttp-extra-fields', xrayJson);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!(
          'xhttp-hdr-host',
          MihomoConfigGen.generate(
            hdrLink,
            const AppSettings(),
            socksPort: 22080,
          ),
        );
      }
    });

    test('preserves + in Hy2 passwords & mKCP seed, normalizes obfs=none, 30s and 100mbps', () async {
      const hy2Link =
          'hy2://198.51.100.10:20000-20050?password=p+1/2=&obfs=salamander'
          '&obfs-password=ob+fs&hop-interval=30s&up=100mbps&down=800kbps&sni=hy.example.com';
      final xrayHy = ConfigGeneratorV2.generateConfig(
        hy2Link,
        const AppSettings(),
      );
      final xrayStream =
          (((jsonDecode(xrayHy) as Map)['outbounds'] as List).first
              as Map)['streamSettings'] as Map;
      expect((xrayStream['hysteriaSettings'] as Map)['auth'], 'p+1/2=');
      final udpMasks = ((xrayStream['finalmask'] as Map)['udp'] as List)
          .cast<Map<String, dynamic>>();
      final salamander = udpMasks.firstWhere(
        (m) => m['type'] == 'salamander',
      );
      expect((salamander['settings'] as Map)['password'], 'ob+fs');
      final udphop = udpMasks.firstWhere((m) => m['type'] == 'udphop');
      expect((udphop['settings'] as Map)['interval'], '30');

      final mihomoHyMap = MihomoConfigGen.buildProxy(hy2Link);
      expect(mihomoHyMap['password'], 'p+1/2=');
      expect(mihomoHyMap['obfs-password'], 'ob+fs');
      expect(mihomoHyMap['hop-interval'], '30');
      expect(mihomoHyMap['up'], '100Mbps');
      expect(mihomoHyMap['down'], '800Kbps');

      const hyNoneObfs =
          'hy2://pass@198.51.100.10:443?obfs=none&sni=hy.example.com';
      final parsedNone = HysteriaLinkParams.fromConfig(hyNoneObfs);
      expect(parsedNone.obfsType, '');
      expect(MihomoConfigGen.buildProxy(hyNoneObfs).containsKey('obfs'), isFalse);

      const mkcpLink =
          'vless://$uuid@10.0.0.10:443?type=kcp&security=none&seed=kcp+seed/1=';
      final xrayKcp = ConfigGeneratorV2.generateConfig(
        mkcpLink,
        const AppSettings(),
      );
      final kcpMask = (((((jsonDecode(xrayKcp) as Map)['outbounds'] as List)
                      .first as Map)['streamSettings']
                  as Map)['finalmask']
              as Map)['udp']
          as List;
      expect(((kcpMask.first as Map)['settings'] as Map)['value'], 'kcp+seed/1=');

      if (liveXrayCheck != null) {
        await liveXrayCheck!('hy2-plus-30s', xrayHy);
        await liveXrayCheck!('mkcp-plus-seed', xrayKcp);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!(
          'hy2-plus-mbps',
          MihomoConfigGen.generate(
            hy2Link,
            const AppSettings(),
            socksPort: 22080,
          ),
        );
      }
    });

    test('Trojan uses peer/host SNI fallback and allows security=none link on both cores', () async {
      const trPeer =
          'trojan://secret@198.51.100.10:443?peer=peer.example.com&host=host.example.com&security=none&type=ws&path=%2Fws';
      expect(
        backendsForLink(trPeer),
        {VpnBackend.xray, VpnBackend.mihomo},
      );

      final xrayTr = ConfigGeneratorV2.generateConfig(
        trPeer,
        const AppSettings(),
      );
      final xrayStream =
          (((jsonDecode(xrayTr) as Map)['outbounds'] as List).first
              as Map)['streamSettings'] as Map;
      expect(xrayStream['security'], 'tls');
      expect((xrayStream['tlsSettings'] as Map)['serverName'], 'peer.example.com');

      final mihomoTr = MihomoConfigGen.buildProxy(trPeer);
      expect(mihomoTr['sni'], 'peer.example.com');

      if (liveXrayCheck != null) {
        await liveXrayCheck!('trojan-peer-fallback', xrayTr);
      }
    });

    test('Mihomo omits fast-open / max-early-data when ed=0 on HTTPUpgrade and WS', () {
      const huZero =
          'vless://$uuid@198.51.100.10:80?type=httpupgrade&security=none&path=%2Fhu&ed=0';
      final huOpts =
          MihomoConfigGen.buildProxy(huZero)['ws-opts'] as Map<String, dynamic>;
      expect(huOpts.containsKey('v2ray-http-upgrade-fast-open'), isFalse);

      const wsZero =
          'vless://$uuid@198.51.100.10:80?type=ws&security=none&path=%2Fws&ed=0';
      final wsOpts =
          MihomoConfigGen.buildProxy(wsZero)['ws-opts'] as Map<String, dynamic>;
      expect(wsOpts.containsKey('max-early-data'), isFalse);
    });

    test('SocksLink handles user@host:port, 4-char username and % inside Base64', () {
      final userOnly = SocksLink.tryParse('socks5://myuser@198.51.100.1:1080');
      expect(userOnly, isNotNull);
      expect(userOnly!.username, 'myuser');
      expect(userOnly.password, '');

      final fourChar = SocksLink.tryParse('socks5://AAAA@198.51.100.1:1080');
      expect(fourChar, isNotNull);
      expect(fourChar!.username, 'AAAA');
      expect(fourChar.password, '');

      final b64Pct = base64Url
          .encode(utf8.encode('admin:100%40literal'))
          .replaceAll('=', '');
      final rawPct = SocksLink.tryParse('socks5://$b64Pct@198.51.100.1:1080');
      expect(rawPct, isNotNull);
      expect(rawPct!.username, 'admin');
      expect(rawPct.password, '100%40literal');
    });

    test('AmneziaWG 1.5 sets version: 1 with j1..j3/itime, rejects v1.5+v3 mix, and checks port bounds', () async {
      const key = 'QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUE=';
      const awg15 = '''
[Interface]
PrivateKey = $key
Address = 10.8.0.2/32
DNS = 1.1.1.1
Jc = 4
Jmin = 40
Jmax = 70
S1 = 15
S2 = 20
H1 = 100
H2 = 200
H3 = 300
H4 = 400
I1 = <b 0xc700000001>
J1 = <r 16>
J2 = <r 32>
J3 = <r 64>
Itime = 30

[Peer]
PublicKey = $key
Endpoint = 198.51.100.10:51820
AllowedIPs = 0.0.0.0/0
''';
      final profile = AwgProfile.parse(awg15);
      expect(profile.iface.awgParams['j1'], '<r 16>');
      expect(profile.iface.awgParams['itime'], '30');

      final proxy = MihomoConfigGen.buildProxy(awg15);
      final awgOpt = proxy['amnezia-wg-option'] as Map<String, dynamic>;
      expect(awgOpt['version'], 1);
      expect(awgOpt['j1'], '<r 16>');
      expect(awgOpt['j2'], '<r 32>');
      expect(awgOpt['j3'], '<r 64>');
      expect(awgOpt['itime'], 30);

      if (liveMihomoCheck != null) {
        await liveMihomoCheck!(
          'awg15-session',
          MihomoConfigGen.generate(
            awg15,
            const AppSettings(),
            socksPort: 22080,
          ),
        );
      }

      const mixedAwg = '''
[Interface]
PrivateKey = $key
Address = 10.8.0.2/32
H1 = 100-200
Itime = 30

[Peer]
PublicKey = $key
Endpoint = 198.51.100.10:51820
AllowedIPs = 0.0.0.0/0
''';
      expect(
        () => MihomoConfigGen.buildProxy(mixedAwg),
        throwsArgumentError,
      );

      expect(AwgProfile.splitEndpoint('198.51.100.10:70000').$2, 0);
      expect(AwgProfile.splitEndpoint('198.51.100.10:0').$2, 0);
      expect(
        () => AwgProfile.parse(
          awg15.replaceFirst('51820', '70000'),
        ),
        throwsArgumentError,
      );
      expect(
        () => AwgProfile.parse(
          awg15.replaceFirst('51820', '0'),
        ),
        throwsArgumentError,
      );

      final badSsrPort = base64Url
          .encode(utf8.encode('198.51.100.10:70000:origin:aes-256-cfb:plain:cGFzcw'))
          .replaceAll('=', '');
      expect(SsrLink.tryParse('ssr://$badSsrPort'), isNull);
    });
  });

  group('2.3 + 2.8 + macOS .app routing', () {
    test('adds sniffing to http-in/http-lan, raises level 0 connIdle > 300, and maps doq:// to quic://', () async {
      const link =
          'vless://$uuid@198.51.100.10:443?encryption=none&security=reality'
          '&sni=www.microsoft.com&fp=chrome&pbk=$validRealityPbk&sid=a1b2&type=tcp';
      final xrayJson = ConfigGeneratorV2.generateConfig(
        link,
        const AppSettings(lanSharing: true),
        desktopTun: const DesktopTunOptions(
          windows: true,
          mtu: 1500,
          udpTimeoutSec: 3600,
        ),
      );
      final map = jsonDecode(xrayJson) as Map<String, dynamic>;
      final inbounds = (map['inbounds'] as List).cast<Map<String, dynamic>>();
      final httpIn = inbounds.firstWhere((i) => i['tag'] == 'http-in');
      final httpLan = inbounds.firstWhere((i) => i['tag'] == 'http-lan');
      expect((httpIn['sniffing'] as Map)['enabled'], isTrue);
      expect((httpLan['sniffing'] as Map)['enabled'], isTrue);

      final levels = ((map['policy'] as Map)['levels'] as Map);
      expect((levels['0'] as Map)['connIdle'], 3600);
      expect((levels['1'] as Map)['connIdle'], 3600);

      const doqCore = XrayCoreSettings(
        dnsUseCustom: true,
        dnsServers: 'doq://9.9.9.9:853, doq+local://1.1.1.1',
      );
      expect(MihomoConfigGen.dnsServers(doqCore), [
        'quic://9.9.9.9:853',
        'quic://1.1.1.1#DIRECT',
      ]);

      if (liveXrayCheck != null) {
        await liveXrayCheck!('desktop-tun-udp3600', xrayJson);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!(
          'mihomo-doq-dns',
          MihomoConfigGen.generate(
            link,
            const AppSettings(xrayCore: doqCore),
            socksPort: 22080,
          ),
        );
      }
    });

    test('ProviderRouting skips Xray rule combining both domain and non-catchall ip', () {
      final xrayRouting = jsonEncode({
        'rules': [
          {
            'type': 'field',
            'domain': ['domain:corp.example'],
            'ip': ['10.20.0.0/16'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'domain': ['domain:safe.example'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'ip': ['198.51.100.0/24'],
            'outboundTag': 'block',
          },
        ],
      });
      final parsed = parseProviderRouting(xrayRouting);
      expect(parsed, isA<ProviderRoutingRules>());
      final rules = (parsed as ProviderRoutingRules).routes;
      final allEntries = rules.map((r) => r.sites).join('\n');
      expect(allEntries, isNot(contains('corp.example')));
      expect(allEntries, isNot(contains('10.20.0.0/16')));
      expect(allEntries, contains('safe.example'));
      expect(allEntries, contains('198.51.100.0/24'));
    });

    test('macOS .app bundles, Safari WebKit & bare Helper names work on both cores without touching Android packages', () async {
      expect(ConfigGeneratorV2.extractMacosAppBundleRoot('com.whatsapp'), isNull);
      expect(ConfigGeneratorV2.extractMacosAppBundleRoot('co.notion.app'), isNull);
      expect(
        ConfigGeneratorV2.extractMacosAppBundleRoot(
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        ),
        '/Applications/Google Chrome.app',
      );
      expect(
        ConfigGeneratorV2.expandProcessEntries(
          const ['com.whatsapp', 'co.notion.app'],
          macos: false,
        ),
        ['com.whatsapp', 'co.notion.app'],
      );

      const macApps = [
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        '/System/Applications/Safari.app',
        'Discord',
      ];
      final expandedXray = ConfigGeneratorV2.expandProcessEntries(
        macApps,
        macos: true,
      );
      expect(
        expandedXray,
        containsAll([
          '/Applications/Google Chrome.app/',
          '/System/Applications/Safari.app/',
          'com.apple.WebKit.Networking',
          'Discord',
          'Discord Helper',
          'Discord Helper (Renderer)',
          'Discord Helper (GPU)',
          'Discord Helper (Plugin)',
          'Discord Helper (Network)',
        ]),
      );

      const link =
          'vless://$uuid@198.51.100.10:443?encryption=none&security=reality'
          '&sni=www.microsoft.com&fp=chrome&pbk=$validRealityPbk&sid=a1b2&type=tcp';
      final macRoute = const RouteAppRules(
        tag: 'route-mac',
        apps: ['/Applications/Safari.app', 'Google Chrome'],
        target: RouteTarget.direct,
        allTraffic: true,
      );

      final xrayMac = ConfigGeneratorV2.generateConfig(
        link,
        const AppSettings(),
        desktopTun: const DesktopTunOptions(
          windows: false,
          macos: true,
          mtu: 1500,
          routingMode: AppRoutingMode.onlySelected,
          managedProcessNames: macApps,
          appProcessName: 'keqdroid',
        ),
        appRoutes: [macRoute],
      );
      final xrayRules =
          ((jsonDecode(xrayMac) as Map)['routing'] as Map)['rules'] as List;
      final unselected = xrayRules.cast<Map<String, dynamic>>().firstWhere(
        (r) => r['ruleTag'] == 'tun-unselected',
      );
      expect(
        unselected['process'],
        containsAll([
          '!/Applications/Google Chrome.app/',
          '!/System/Applications/Safari.app/',
          '!com.apple.WebKit.Networking',
          '!Discord Helper (Renderer)',
        ]),
      );
      final appRule = xrayRules.cast<Map<String, dynamic>>().firstWhere(
        (r) => r['ruleTag'] == 'route-mac',
      );
      expect(
        appRule['process'],
        containsAll([
          '/Applications/Safari.app/',
          'com.apple.WebKit.Networking',
          'Google Chrome Helper (Renderer)',
        ]),
      );

      final mihomoMac = MihomoConfigGen.generate(
        link,
        const AppSettings(),
        socksPort: 22080,
        tun: const MihomoTunOptions(
          device: 'utun99',
          stack: 'gvisor',
          macos: true,
        ),
        routingMode: AppRoutingMode.onlySelected,
        managedProcessNames: macApps,
        appProcessName: 'keqdroid',
        macos: true,
        appRoutes: [macRoute],
      );
      final mihomoRules =
          ((jsonDecode(mihomoMac) as Map)['rules'] as List).cast<String>();
      expect(
        mihomoRules.any(
          (r) =>
              r.contains('PROCESS-PATH-REGEX,(?i)^/Applications/Google Chrome\\.app/') &&
              r.contains('PROCESS-NAME,com.apple.WebKit.Networking') &&
              r.contains('PROCESS-NAME-REGEX,(?i)^Discord( Helper'),
        ),
        isTrue,
      );

      if (liveXrayCheck != null) {
        // Tun interface creation is skipped only if tun-in is omitted; test process rules with nativeTunInbound + macos: true
        final xrayTestable = ConfigGeneratorV2.generateConfig(
          link,
          const AppSettings(),
          nativeTunInbound: true,
          macos: true,
          appRoutes: [macRoute],
        );
        await liveXrayCheck!('macos-app-routes', xrayTestable);
      }
      if (liveMihomoCheck != null) {
        await liveMihomoCheck!('macos-app-routes', mihomoMac);
      }
    });
  });

  test('route server unbrackets IPv6 CIDR entry', () {
    const srv = RouteServerOutbound(
      serverId: 's1',
      tag: 'srv-1',
      config: 'socks5://198.51.100.1:1080',
      address: '198.51.100.1',
      entries: '[2001:db8::2]/128',
    );
    final cfg = ConfigGeneratorV2.generateConfig(
      'vless://$uuid@198.51.100.10:443?type=tcp&security=none',
      const AppSettings(),
      routeServers: [srv],
    );
    expect(cfg, contains('2001:db8::2/128'));
  });
}
