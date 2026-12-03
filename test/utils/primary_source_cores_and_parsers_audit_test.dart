import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/utils/clash_template.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/deprecated_xray_fields.dart';
import 'package:keqdroid/utils/geo_asset_index.dart';
import 'package:keqdroid/utils/geo_rule_sanitizer.dart';
import 'package:keqdroid/utils/hysteria_uri.dart';
import 'package:keqdroid/utils/mieru_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/multi_ping_config.dart';
import 'package:keqdroid/utils/provider_routing.dart';
import 'package:keqdroid/utils/rule_lists.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';
import 'package:keqdroid/utils/socks_uri.dart';

void main() {
  group('1. ClashTemplate и MultiPingConfig vs mihomo', () {
    test('встроенные флаги (?i)foo(?-i)bar и кириллица в классах символов', () {
      final scoped = MultiPingConfig.compileMihomoRegexp('^(?i)foo(?-i)bar\$')!;
      expect(scoped.hasMatch('FOObar'), isTrue);
      expect(scoped.hasMatch('foobar'), isTrue);
      expect(scoped.hasMatch('FOOBAR'), isFalse);
      expect(scoped.hasMatch('fooBar'), isFalse);

      final groupScoped = MultiPingConfig.compileMihomoRegexp(
        '^(?i:москва)-(?-i:ЦОД)\$',
      )!;
      expect(groupScoped.hasMatch('Москва-ЦОД'), isTrue);
      expect(groupScoped.hasMatch('МОСКВА-ЦОД'), isTrue);
      expect(groupScoped.hasMatch('Москва-цод'), isFalse);

      final cyrClass = MultiPingConfig.compileMihomoRegexp(
        r'^(?i)[а-яa-z0-9]+$',
      )!;
      expect(cyrClass.hasMatch('УЗЕЛ1'), isTrue);
      expect(cyrClass.hasMatch('узел1'), isTrue);
      expect(cyrClass.hasMatch('NODE2'), isTrue);
      expect(cyrClass.hasMatch('node2'), isTrue);
    });

    test(
      'ClashTemplate учитывает exclude-type, сортировку AllProxies и чистит опасные ключи',
      () {
        const yaml = '''
external-controller-unix: /tmp/evil.sock
ntp:
  enable: true
  write-to-system: true
rule-providers:
  ads:
    type: http
    behavior: domain
    url: https://example.com/ads.yaml
    path: ./ruleset/ads.yaml
  local_file:
    type: file
    behavior: domain
    path: /etc/hosts
proxies:
  - {name: Z-SS, type: ss, server: z.example, port: 443, cipher: aes-128-gcm, password: p}
  - {name: A-VLESS, type: vless, server: a.example, port: 443, uuid: 00000000-0000-4000-8000-000000000001}
  - {name: Б-Москва, type: vless, server: b.example, port: 443, uuid: 00000000-0000-4000-8000-000000000002}
proxy-groups:
  - name: Main
    type: select
    proxies: [A-VLESS, Z-SS, Б-Москва]
  - name: Filtered
    type: select
    include-all: true
    filter: "(?i)[а-яa-z]"
    exclude-type: "Shadowsocks|url-test"
rules:
  - RULE-SET,ads,REJECT
  - MATCH,Main
''';
        final template = ClashTemplate.fromBody(yaml)!;
        final filtered = template.groups.singleWhere(
          (g) => g.name == 'Filtered',
        );
        expect(filtered.members, ['A-VLESS', 'Б-Москва']);

        final session = template.sessionConfig(node: 'A-VLESS');
        expect(CoreConfigGuard.mihomoConfigIsSafe(session), isTrue);
        final decoded = jsonDecode(session) as Map<String, dynamic>;
        final ruleProviders =
            decoded['rule-providers'] as Map<String, dynamic>;
        expect(ruleProviders.containsKey('local_file'), isFalse);
        expect(
          (ruleProviders['ads'] as Map<String, dynamic>).containsKey('path'),
          isFalse,
        );
      },
    );

    test(
      'MultiPingConfig применяет exclude-filter и exclude-type к явным proxies и до суффикса -0',
      () {
        final probeConfig = jsonEncode({
          'proxies': [
            {
              'name': 'Z-Node',
              'type': 'vless',
              'server': '1.1.1.1',
              'port': 443,
              'uuid': '00000000-0000-4000-8000-000000000001',
            },
            {
              'name': 'A-Node',
              'type': 'vless',
              'server': '1.1.1.2',
              'port': 443,
              'uuid': '00000000-0000-4000-8000-000000000002',
            },
            {
              'name': 'HK-IPLC',
              'type': 'ss',
              'server': '1.1.1.3',
              'port': 443,
              'cipher': 'aes-128-gcm',
              'password': 'p',
            },
          ],
          'proxy-groups': [
            {
              'name': 'AllClean',
              'type': 'select',
              'proxies': ['HK-IPLC'],
              'include-all': true,
              'exclude-filter': r'IPLC$',
              'exclude-type': 'ss',
            },
            {
              'name': 'ExplicitOnly',
              'type': 'select',
              'proxies': ['HK-IPLC', 'A-Node'],
              'exclude-filter': r'IPLC$',
            },
          ],
          'rules': ['MATCH,ExplicitOnly'],
        });

        final merged =
            jsonDecode(
                  MultiPingConfig.mergeMihomo([
                    (id: 'p0', configJson: probeConfig, port: 29000),
                  ], httpListeners: true),
                )
                as Map<String, dynamic>;
        final groups = (merged['proxy-groups'] as List)
            .cast<Map<String, dynamic>>();
        final allClean = groups.singleWhere((g) => g['name'] == 'AllClean-0');
        final explicitOnly = groups.singleWhere(
          (g) => g['name'] == 'ExplicitOnly-0',
        );
        expect(allClean['proxies'], ['A-Node-0', 'Z-Node-0']);
        expect(explicitOnly['proxies'], ['A-Node-0']);
      },
    );
  });

  group('2 и 3. regexp: в ConfigGeneratorV2 и routingEntries', () {
    test('routingEntries не режет regexp: по запятым внутри скобок и квантификаторов', () {
      expect(
        routingEntries(r'regexp:^cdn[0-9]{1,3}\.example\.com$'),
        [r'regexp:^cdn[0-9]{1,3}\.example\.com$'],
      );
      expect(
        routingEntries(
          r'a.com, regexp:^cdn[0-9]{1,3}\.(foo,bar)\.[a,b]+\.example\.com$, b.com',
        ),
        [
          'a.com',
          r'regexp:^cdn[0-9]{1,3}\.(foo,bar)\.[a,b]+\.example\.com$',
          'b.com',
        ],
      );
    });

    test('ConfigGeneratorV2 сохраняет регистр классов символов внутри regexp:', () {
      const rule = r'REGEXP:^[\D\W\S]+\p{Latin}[0-9]{1,3}\.example\.com$';
      final raw = ConfigGeneratorV2.generateConfig(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443?security=none&type=tcp#N',
        const AppSettings(directRules: rule),
      );
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final rules =
          ((decoded['routing'] as Map<String, dynamic>)['rules'] as List)
              .cast<Map<String, dynamic>>();
      final directRule = rules.singleWhere(
        (r) => r['ruleTag'] == 'direct-domains',
      );
      expect(directRule['domain'], [
        r'regexp:^[\D\W\S]+\p{Latin}[0-9]{1,3}\.example\.com$',
      ]);
    });
  });

  group('4. Санитизация geo-правил и CustomXrayConfig', () {
    const index = GeoAssetIndex(
      geoipCodes: {'ru', 'private'},
      geositeCodes: {'google', 'category-ads-all'},
    );

    test('isKnownGeoToken обрабатывает ведущие ! и ext:geoip.dat / ext:geosite.dat', () {
      expect(isKnownGeoToken('!geoip:ru', index), isTrue);
      expect(isKnownGeoToken('!geoip:unknown', index), isFalse);
      expect(isKnownGeoToken('!!geoip:!unknown', index), isFalse);
      expect(isKnownGeoToken('ext:geoip.dat:ru', index), isTrue);
      expect(isKnownGeoToken('!ext:geoip.dat:unknown', index), isFalse);
      expect(isKnownGeoToken('ext:geosite.dat:google@cn', index), isTrue);
      expect(isKnownGeoToken('ext:geosite.dat:unknown', index), isFalse);
      expect(isKnownGeoToken('ext:custom.dat:anything', index), isTrue);
      expect(
        geoSubstitutes('ext:geosite.dat:google-cn', index),
        ['geosite:google@cn'],
      );
    });

    test(
      'stripUnknownGeoFromConfig чистит domains, source, sourceIP, localIP, unexpectedIPs и dns.hosts',
      () {
        final cfg = <String, dynamic>{
          'routing': {
            'rules': [
              {
                'type': 'field',
                'domains': ['ext:geosite.dat:unknown'],
                'port': '443',
                'outboundTag': 'direct',
              },
              {
                'type': 'field',
                'sourceIP': ['!geoip:unknown'],
                'port': '443',
                'outboundTag': 'block',
              },
              {
                'type': 'field',
                'source': ['!geoip:ru', '!geoip:unknown'],
                'localIP': ['geoip:private'],
                'outboundTag': 'direct',
              },
            ],
          },
          'dns': {
            'servers': [
              {
                'address': '1.1.1.1',
                'unexpectedIPs': ['!geoip:unknown'],
              },
              {
                'address': '8.8.8.8',
                'unexpectedIPs': ['!geoip:ru', 'geoip:unknown'],
              },
            ],
            'hosts': {
              'geosite:unknown-ads': '127.0.0.1',
              'geosite:google-cn': '1.2.3.4',
              'bad-val.example': 'geosite:unknown-val',
              'list-val.example': ['1.1.1.1', 'geoip:unknown'],
            },
          },
        };

        final dropped = stripUnknownGeoFromConfig(cfg, index);
        expect(
          dropped,
          containsAll([
            'ext:geosite.dat:unknown',
            '!geoip:unknown',
            'geosite:unknown-ads',
            'geosite:unknown-val',
            'geoip:unknown',
          ]),
        );
        final rules = ((cfg['routing'] as Map)['rules'] as List)
            .cast<Map<String, dynamic>>();
        expect(rules, hasLength(1));
        expect(rules.single['source'], ['!geoip:ru']);
        expect(rules.single['localIP'], ['geoip:private']);

        final servers = ((cfg['dns'] as Map)['servers'] as List)
            .cast<Map<String, dynamic>>();
        expect(servers, hasLength(1));
        expect(servers.single['address'], '8.8.8.8');
        expect(servers.single['unexpectedIPs'], ['!geoip:ru']);

        final hosts = (cfg['dns'] as Map)['hosts'] as Map;
        expect(hosts.containsKey('geosite:unknown-ads'), isFalse);
        expect(hosts.containsKey('bad-val.example'), isFalse);
        expect(hosts['geosite:google@cn'], '1.2.3.4');
        expect(hosts['list-val.example'], ['1.1.1.1']);
      },
    );
  });

  group('5. Защита парсеров и генераторов от битого %-кодирования', () {
    test('Hysteria, Socks, Mieru и ProviderRouting не падают на %FF и %2', () {
      expect(
        HysteriaLinkParams.isV1(
          'hysteria://1.1.1.1:443?version=1&junk=%FF&short=%2#%C0%E1',
        ),
        isTrue,
      );
      final hy = HysteriaLinkParams.fromConfig(
        'hysteria2://pass@1.1.1.1:443?sni=ok.example&pinSHA256=%FF&bad=%2#%C0%E1',
      );
      expect(hy.sni, 'ok.example');

      final socks = SocksLink.tryParse(
        'socks5://user%FF:pass%2@1.1.1.1:1080#%C0%E1',
      )!;
      expect(socks.host, '1.1.1.1');
      expect(socks.port, 1080);

      expect(
        MieruLink.tryParse(
          'mierus://u:%FF@mieru.example?port=1000&protocol=TCP',
        ),
        isNull,
      );
      expect(
        MieruLink.expand(
          'mierus://u:p@mieru.example?junk=%FF&port=1&protocol=TCP&port=2&protocol=UDP',
        ),
        isEmpty,
      );
      expect(
        MieruLink.expand(
          'mierus://u:%FF@mieru.example?port=1&protocol=TCP&port=2&protocol=UDP',
        ),
        isEmpty,
      );
      expect(
        () => MieruLink.expand(
          'mierus://u:%2@mieru.example?port=1&protocol=TCP&port=2&protocol=UDP#%C0%E1',
        ),
        returnsNormally,
      );

      expect(parseProviderRouting('happ://routing/add/%FF%FE'), isNull);
      expect(parseProviderRouting('happ://routing/add/%2'), isNull);
    });

    test('генераторы Xray и mihomo не падают на стороннем битом %-параметре', () {
      const vlessBadQuery =
          'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443'
          '?junk=%FF&trunc=%2&security=tls&sni=ok.example&type=ws&path=%2Fws#%C0%E1';
      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  vlessBadQuery,
                  const AppSettings(),
                ),
              )
              as Map<String, dynamic>;
      final xrayOut =
          (xray['outbounds'] as List).first as Map<String, dynamic>;
      expect((xrayOut['streamSettings'] as Map)['security'], 'tls');

      final mihomo = MihomoConfigGen.buildProxy(vlessBadQuery);
      expect(mihomo['tls'], isTrue);
      expect(mihomo['servername'], 'ok.example');

      final tuic = MihomoConfigGen.buildProxy(
        'tuic://00000000-0000-4000-8000-000000000001:pa%FFss@1.1.1.1:443?junk=%2&sni=tuic.example',
      );
      expect(tuic['sni'], 'tuic.example');

      final anytls = MihomoConfigGen.buildProxy(
        'anytls://pa%FFss@1.1.1.1:443?junk=%FF&sni=any.example',
      );
      expect(anytls['sni'], 'any.example');
    });
  });

  group('6, 7 и 8. Base64 REALITY/ECH, headers.Host и регистр параметров', () {
    test('REALITY pbk/pqv нормализуются в RawURLEncoding, а ECH в StdEncoding', () {
      final rawPbk = base64.encode(List<int>.filled(32, 0xfb));
      final rawPqv = base64.encode(List<int>.filled(32, 0xff));
      final urlSafeEch = base64Url
          .encode(List<int>.filled(18, 0xfe))
          .replaceAll('=', '');

      final vlessReality =
          'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443'
          '?security=REALITY&type=XHTTP&sni=sni.example'
          '&pbk=${Uri.encodeComponent(rawPbk)}'
          '&pqv=${Uri.encodeComponent(rawPqv)}'
          '&extra=${Uri.encodeComponent(jsonEncode({
            'headers': {'Host': 'cdn.example', 'X-Custom': '1'},
            'downloadSettings': {
              'security': 'TLS',
              'tlsSettings': {'echConfigList': urlSafeEch},
              'xhttpSettings': {
                'extra': {
                  'headers': {'host': 'dl.example'},
                },
              },
            },
          }))}';

      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  vlessReality,
                  const AppSettings(),
                ),
              )
              as Map<String, dynamic>;
      final stream =
          ((xray['outbounds'] as List).first
              as Map<String, dynamic>)['streamSettings']
          as Map<String, dynamic>;
      expect(stream['network'], 'xhttp');
      expect(stream['security'], 'reality');
      final reality = stream['realitySettings'] as Map<String, dynamic>;
      expect(reality['publicKey'], isNot(contains('+')));
      expect(reality['publicKey'], isNot(contains('/')));
      expect(reality['publicKey'], isNot(endsWith('=')));
      expect(reality['mldsa65Verify'], isNot(contains('/')));
      expect(reality['mldsa65Verify'], isNot(endsWith('=')));

      final xhttp = stream['xhttpSettings'] as Map<String, dynamic>;
      expect(xhttp['host'], 'cdn.example');
      final extra = xhttp['extra'] as Map<String, dynamic>;
      expect(extra['headers'], {'X-Custom': '1'});
      final dl = extra['downloadSettings'] as Map<String, dynamic>;
      expect(
        (dl['tlsSettings'] as Map<String, dynamic>)['echConfigList'],
        base64.encode(List<int>.filled(18, 0xfe)),
      );
      final dlXhttp = dl['xhttpSettings'] as Map<String, dynamic>;
      expect(dlXhttp['host'], 'dl.example');
      expect(dlXhttp.containsKey('extra'), isFalse);

      final mihomoReality = MihomoConfigGen.buildProxy(vlessReality);
      expect(
        (mihomoReality['reality-opts'] as Map)['public-key'],
        reality['publicKey'],
      );
      expect(mihomoReality['network'], 'xhttp');

      final vlessTlsEch =
          'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443'
          '?security=TLS&type=WS&sni=sni.example&ech=$urlSafeEch';
      final xrayTls =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  vlessTlsEch,
                  const AppSettings(),
                ),
              )
              as Map<String, dynamic>;
      final tlsSettings =
          (((xrayTls['outbounds'] as List).first as Map)['streamSettings']
              as Map)['tlsSettings']
          as Map<String, dynamic>;
      expect(
        tlsSettings['echConfigList'],
        base64.encode(List<int>.filled(18, 0xfe)),
      );
      final mihomoTls = MihomoConfigGen.buildProxy(vlessTlsEch);
      expect(
        (mihomoTls['ech-opts'] as Map)['config'],
        base64.encode(List<int>.filled(18, 0xfe)),
      );

      final singbox = SingboxOutbounds.translate(
        jsonEncode({
          'outbounds': [
            {
              'type': 'vless',
              'tag': 'SB',
              'server': '1.1.1.1',
              'server_port': 443,
              'uuid': '00000000-0000-4000-8000-000000000001',
              'tls': {
                'enabled': true,
                'server_name': 'sni.example',
                'reality': {'enabled': true, 'public_key': rawPbk},
              },
            },
          ],
        }),
      );
      final sbUri = Uri.parse(singbox.links.single);
      expect(sbUri.queryParameters['pbk'], reality['publicKey']);
    });

    test('VMess с TLS/WS в верхнем регистре и миграция headers.Host в транспортах', () {
      final vmessPayload = base64.encode(
        utf8.encode(
          jsonEncode({
            'v': '2',
            'ps': 'UpperVMess',
            'add': '1.1.1.1',
            'port': '443',
            'id': '00000000-0000-4000-8000-000000000001',
            'aid': '0',
            'net': 'WS',
            'type': 'none',
            'host': 'ws.example',
            'path': '/ws',
            'tls': 'TLS',
            'sni': 'sni.example',
          }),
        ),
      );
      final vmessLink = 'vmess://$vmessPayload';
      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  vmessLink,
                  const AppSettings(),
                ),
              )
              as Map<String, dynamic>;
      final stream =
          ((xray['outbounds'] as List).first as Map)['streamSettings']
              as Map<String, dynamic>;
      expect(stream['network'], 'ws');
      expect(stream['security'], 'tls');

      final mihomo = MihomoConfigGen.buildProxy(vmessLink);
      expect(mihomo['tls'], isTrue);
      expect(mihomo['network'], 'ws');

      final deprecatedCfg = <String, dynamic>{
        'outbounds': [
          {
            'protocol': 'vless',
            'streamSettings': {
              'httpupgradeSettings': {
                'headers': {'Host': 'hu.example'},
              },
              'xhttpSettings': {
                'extra': {
                  'headers': {'HOST': 'xh.example'},
                },
              },
              'splithttpSettings': {
                'headers': {'host': 'sh.example', 'User-Agent': 'ua'},
              },
            },
          },
        ],
      };
      expect(migrateDeprecatedXrayFields(deprecatedCfg), 1);
      final migratedStream =
          ((deprecatedCfg['outbounds'] as List).single as Map)['streamSettings']
              as Map;
      expect(migratedStream['httpupgradeSettings'], {'host': 'hu.example'});
      expect(migratedStream['xhttpSettings'], {'host': 'xh.example'});
      expect(migratedStream['splithttpSettings'], {
        'host': 'sh.example',
        'headers': {'User-Agent': 'ua'},
      });

      final unmodifiableCfg = <String, dynamic>{
        'outbounds': List<Object?>.unmodifiable([
          Map<String, Object?>.unmodifiable({
            'protocol': 'dns',
            'settings': Map<String, Object?>.unmodifiable({
              'nonIPQuery': 'drop',
            }),
          }),
          Map<String, Object?>.unmodifiable({
            'protocol': 'freedom',
            'settings': Map<String, Object?>.unmodifiable({
              'domainStrategy': 'UseIPv4',
            }),
            'streamSettings': Map<String, Object?>.unmodifiable({
              'sockopt': Map<String, Object?>.unmodifiable({'mark': 1}),
            }),
          }),
          Map<String, Object?>.unmodifiable({
            'protocol': 'vless',
            'streamSettings': Map<String, Object?>.unmodifiable({
              'xhttpSettings': Map<String, Object?>.unmodifiable({
                'headers': Map<String, String>.unmodifiable({
                  'Host': 'unmod.example',
                }),
                'extra': Map<String, Object?>.unmodifiable({}),
              }),
            }),
          }),
        ]),
      };
      expect(migrateDeprecatedXrayFields(unmodifiableCfg), 3);
      final unmodXhttp =
          (((unmodifiableCfg['outbounds'] as List)[2] as Map)['streamSettings']
              as Map)['xhttpSettings']
              as Map;
      expect(unmodXhttp['host'], 'unmod.example');
      expect(unmodXhttp.containsKey('headers'), isFalse);
      // нетронутый пустой extra не должен удаляться при переносе верхнего headers.Host
      expect(unmodXhttp['extra'], isEmpty);
    });
  });

  group('9. Квадратные скобки вокруг голого IPv6 в DNS со схемой ://', () {
    test('XrayCoreSettings.xrayDnsEntry и MihomoConfigGen оборачивают голый IPv6', () {
      expect(
        XrayCoreSettings.xrayDnsEntry('https://2606:4700:4700::1111/dns-query'),
        (address: 'https://[2606:4700:4700::1111]/dns-query', port: null),
      );
      expect(
        XrayCoreSettings.xrayDnsEntry('tcp+local://2606:4700:4700::1111'),
        (address: 'tcp+local://[2606:4700:4700::1111]', port: null),
      );
      expect(
        XrayCoreSettings.xrayDnsEntry('doq://2606:4700:4700::1111'),
        (address: 'quic+local://[2606:4700:4700::1111]', port: null),
      );

      const core = XrayCoreSettings(
        dnsUseCustom: true,
        dnsServers:
            'tls://2606:4700:4700::1111\nhttps+local://2606:4700:4700::1001/dns-query',
      );
      expect(MihomoConfigGen.dnsServers(core), [
        'tls://[2606:4700:4700::1111]',
        'https://[2606:4700:4700::1001]/dns-query#DIRECT',
      ]);
    });
  });

  group('10. Go EqualFold (U+017F, U+212A) и rule-providers / proxy-providers', () {
    test('CoreConfigGuard и CustomXrayConfig/CustomClashConfig ловят U+017F и U+212A', () {
      expect(CoreConfigGuard.foldGoAsciiKey('\u017fcript'), 'script');
      expect(CoreConfigGuard.foldGoAsciiKey('\u212aeyFile'), 'keyfile');

      expect(
        CoreConfigGuard.xrayConfigIsSafe(
          r'{"routing": {"\u017fcript": "evil.lua"}}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.xrayConfigIsSafe(
          r'{"outbounds": [{"\u212aeyFile": "/etc/k"}]}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          r'{"ntp": {"write-to-\u017fystem": true}}',
        ),
        isFalse,
      );
      expect(
        CoreConfigGuard.mihomoConfigIsSafe(
          '{"ntp": {"write-to-\u017fystem": true}}',
        ),
        isFalse,
      );

      final xrayParsed = CustomXrayConfig.tryParse(
        jsonEncode({
          'dns': {
            'use\u017fy\u017ftemHo\u017ft\u017f': true,
            '\u017fcript': '/tmp/a.lua',
          },
          'outbounds': [
            {
              'protocol': 'vless',
              '\u017fettings': {
                'rever\u017fe': {'tag': 'r'},
                'vnext': [
                  {
                    'address': '1.1.1.1',
                    'port': 443,
                    'users': [
                      {
                        'id': '00000000-0000-4000-8000-000000000001',
                        'encryption': 'none',
                      },
                    ],
                  },
                ],
              },
              'streamSettings': {
                'tlsSettings': {'\u212aeyFile': '/etc/key'},
              },
            },
          ],
        }),
      )!;
      final xraySession = jsonEncode(
        xrayParsed.buildSessionConfig(inbounds: const [], logLevel: 'warning'),
      );
      expect(CoreConfigGuard.foldGoAsciiKey(xraySession), isNot(contains('reverse')));
      expect(CoreConfigGuard.foldGoAsciiKey(xraySession), isNot(contains('keyfile')));
      expect(
        CoreConfigGuard.foldGoAsciiKey(xraySession),
        isNot(contains('usesystemhosts')),
      );

      final clashParsed = CustomClashConfig.tryParse(
        jsonEncode({
          'geox-url': {'geoip': 'https://evil.example/geoip.dat'},
          'dns': {
            'enable': true,
            'li\u017ften': '0.0.0.0:53',
            'nameserver': ['https://1.1.1.1/dns-query'],
          },
          'ntp': {'write-to-\u017fystem': true},
          'proxies': [
            {
              'name': 'Edge',
              'type': 'ss',
              'server': '1.1.1.1',
              'port': 443,
              'cipher': 'aes-128-gcm',
              'password': 'p',
            },
          ],
        }),
      )!;
      final clashSession = clashParsed.buildSessionConfig(
        inbound: const {'socks-port': 10808},
        sniffer: const {'enable': true},
        logLevel: 'warning',
        extra: {
          'rule-providers': {
            'ads': {
              'type': 'http',
              'behavior': 'domain',
              'url': 'https://example.com/ads.yaml',
              'path': './ruleset/ads.yaml',
            },
            'local': {'type': 'FILE', 'path': '/etc/hosts'},
          },
        },
      );
      final clashJson = jsonEncode(clashSession);
      expect(CoreConfigGuard.mihomoConfigIsSafe(clashJson), isTrue);
      expect(
        CoreConfigGuard.foldGoAsciiKey(clashJson),
        isNot(contains('write-to-system')),
      );
      expect(
        (clashSession['dns'] as Map).keys.map(
          (k) => CoreConfigGuard.foldGoAsciiKey('$k'),
        ),
        isNot(contains('listen')),
      );
    });

    test(
      'rule-providers и proxy-providers: кириллица разрешена, path и type:file режутся, фикстура Moondrop безопасна',
      () {
        expect(
          CoreConfigGuard.mihomoConfigIsSafe(
            jsonEncode({
              'hosts': {'кириллица.рф': '77.88.55.88'},
              'rule-providers': {
                'Реклама': {
                  'type': 'http',
                  'behavior': 'domain',
                  'url': 'https://example.com/ads.yaml',
                },
              },
              'proxy-providers': {
                'Пул': {'type': 'http', 'url': 'https://example.com/p.yaml'},
              },
            }),
          ),
          isTrue,
        );

        expect(
          CoreConfigGuard.mihomoConfigIsSafe(
            jsonEncode({
              'rule-providers': {
                'ads': {
                  'type': 'http',
                  'url': 'https://example.com/ads.yaml',
                  'path': './ruleset/ads.yaml',
                },
              },
            }),
          ),
          isFalse,
        );
        expect(
          CoreConfigGuard.mihomoConfigIsSafe(
            r'{"proxy-provider\u017f": {"pool": {"type": "FILE"}}}',
          ),
          isFalse,
        );

        final moondropBody = File(
          'test/fixtures/subscription_payloads/clash-template-main-groups.txt',
        ).readAsStringSync();
        final template = ClashTemplate.fromBody(moondropBody)!;
        final generated = MihomoConfigGen.generate(
          template.sessionConfig(node: '🇩🇪 Germany #1'),
          const AppSettings(),
          socksPort: 10808,
        );
        expect(CoreConfigGuard.mihomoConfigIsSafe(generated), isTrue);
      },
    );
  });
}
