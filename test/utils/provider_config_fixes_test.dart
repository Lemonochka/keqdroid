import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/deprecated_xray_fields.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';

import '../helpers/xray_rules_sim.dart';

const _id = '00000000-0000-4000-8000-000000000000';

Map<String, dynamic> _vless(String tag, String host) => {
  'tag': tag,
  'protocol': 'vless',
  'settings': {'address': host, 'port': 443, 'id': _id, 'encryption': 'none'},
  'streamSettings': {'network': 'tcp', 'security': 'tls'},
};

Map<String, dynamic> _session(
  Map<String, dynamic> raw, {
  AppSettings settings = const AppSettings(),
  String? pin,
}) =>
    jsonDecode(
          ConfigGeneratorV2.generateConfig(
            jsonEncode(raw),
            settings,
            nativeTunInbound: true,
            pinnedExitTag: pin,
          ),
        )
        as Map<String, dynamic>;

Map<String, dynamic> _outbound(Map<String, dynamic> config, String tag) =>
    (config['outbounds'] as List).cast<Map<String, dynamic>>().firstWhere(
      (o) => o['tag'] == tag,
    );

void main() {
  group('набор правил Clash со скобкой в имени', () {
    Map<String, dynamic> build(String provider, String rule) =>
        jsonDecode(
              MihomoConfigGen.generate(
                jsonEncode({
                  'proxies': [
                    {
                      'name': 'A',
                      'type': 'ss',
                      'server': '198.51.100.1',
                      'port': 443,
                      'cipher': 'aes-128-gcm',
                      'password': 'x',
                    },
                  ],
                  'rule-providers': {
                    provider: {
                      'type': 'http',
                      'behavior': 'domain',
                      'url': 'https://example.com/a.yaml',
                      'interval': 86400,
                    },
                    'unused': {
                      'type': 'http',
                      'behavior': 'domain',
                      'url': 'https://example.com/b.yaml',
                      'interval': 86400,
                    },
                  },
                  'rules': [rule, 'MATCH,A'],
                }),
                const AppSettings(ignoreProviderRules: true),
                socksPort: 22808,
              ),
            )
            as Map<String, dynamic>;

    for (final (provider, rule) in [
      ('Google(CN)', 'RULE-SET,Google(CN),A'),
      ('g)1', 'RULE-SET,g)1,A'),
      ('g(1)', 'AND,((RULE-SET,g(1)),(NETWORK,tcp)),A'),
      ('g(1)', 'AND,((NETWORK,tcp),(OR,((RULE-SET, g(1) ),(DOMAIN,a.b)))),A'),
      ('plain', 'AND,((RULE-SET,plain),(NETWORK,tcp)),A'),
    ]) {
      test(rule, () {
        final config = build(provider, rule);
        final providers = (config['rule-providers'] as Map).keys;
        expect(config['rules'], contains(rule));
        expect(providers, contains(provider));
        expect(providers, isNot(contains('unused')));
      });
    }
  });

  group('ключи Xray в другом регистре', () {
    final raw = {
      'Outbounds': [
        {
          'Tag': 'proxy',
          'Protocol': 'vless',
          'Settings': {
            'Vnext': [
              {
                'Address': 'a.example.com',
                'Port': 443,
                'Users': [
                  {'ID': _id, 'Encryption': 'none', 'Flow': 'xtls-rprx-vision'},
                ],
              },
            ],
          },
          'StreamSettings': {
            'Network': 'ws',
            'WsSettings': {
              'Headers': {'Host': 'cdn.example.com', 'X-Own': '1'},
            },
          },
          'Mux': {'Enabled': true, 'Concurrency': 8},
        },
        {'Tag': 'direct', 'Protocol': 'freedom'},
      ],
      'Routing': {
        'Rules': [
          {
            'Domain': ['full:site.example'],
            'OutboundTag': 'direct',
          },
        ],
      },
    };

    test('вложенный vnext переводится в плоский вид', () {
      final proxy = _outbound(_session(raw), 'proxy');
      final settings = proxy['settings'] as Map;
      expect(settings['address'], 'a.example.com');
      expect(settings['port'], 443);
      expect(settings['id'], _id);
      expect(settings['flow'], 'xtls-rprx-vision');
      expect(
        settings.keys.map((k) => '$k'.toLowerCase()),
        isNot(contains('vnext')),
      );
      expect((settings['multiplex'] as Map)['maxInnerConns'], 0);
      expect(proxy.keys.map((k) => k.toLowerCase()), isNot(contains('mux')));
      final ws = (proxy['streamSettings'] as Map)['wsSettings'] as Map;
      expect(ws['host'], 'cdn.example.com');
      expect(ws['headers'], {'X-Own': '1'});
    });

    test('адрес сервера и выход видны приложению', () {
      final config = CustomXrayConfig.tryParse(jsonEncode(raw))!;
      expect(config.address, 'a.example.com');
      expect(config.proxyOutboundTags, {'proxy'});
      expect(config.pingExitTags(), ['proxy']);
    });

    test('одиночный пинг тоже без vnext', () {
      final ping =
          jsonDecode(
                ConfigGeneratorV2.generatePingConfig(
                  jsonEncode(raw),
                  const AppSettings(),
                  socksPort: 21808,
                ),
              )
              as Map<String, dynamic>;
      expect(jsonEncode(ping).toLowerCase(), isNot(contains('vnext')));
    });

    test('последний из повторов ключа побеждает, как в encoding/json', () {
      final config = CustomXrayConfig.tryParse(
        '{"outbounds":[{"tag":"old","Tag":"new","protocol":"vless",'
        '"settings":{"address":"a.example.com","port":443}}]}',
      )!;
      expect(config.primaryOutboundTag, 'new');
    });

    test('имена заголовков и hosts не трогаются', () {
      final config = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': {'address': 'a.example.com', 'port': 443},
              'streamSettings': {
                'network': 'xhttp',
                'xhttpSettings': {
                  'headers': {'Path': 'a', 'Mode': 'b'},
                },
              },
            },
          ],
          'dns': {
            'hosts': {'Tag': '1.1.1.1', 'Servers': '1.0.0.1'},
          },
        }),
      )!;
      expect(
        jsonEncode(config.json),
        contains('"headers":{"Path":"a","Mode":"b"}'),
      );
      expect(
        jsonEncode(config.json),
        contains('"hosts":{"Tag":"1.1.1.1","Servers":"1.0.0.1"}'),
      );
    });

    test('сохранённый текст подписки остаётся прежним', () {
      final text = jsonEncode(raw);
      final stored = CustomXrayConfig.extractConfigs(text).single;
      expect(jsonDecode(stored), raw);
    });
  });

  test('testpre и testseed вложенного пользователя VLESS не теряются', () {
    final config = <String, dynamic>{
      'outbounds': [
        {
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': 'a.example.com',
                'port': 443,
                'users': [
                  {
                    'id': _id,
                    'encryption': 'none',
                    'testpre': 3,
                    'testseed': [900, 500, 900, 256],
                  },
                ],
              },
            ],
          },
        },
      ],
    };
    migrateDeprecatedXrayFields(config);
    final settings =
        ((config['outbounds'] as List).single as Map)['settings'] as Map;
    expect(settings['testpre'], 3);
    expect(settings['testseed'], [900, 500, 900, 256]);
  });

  group('авторский dns-аутбаунд', () {
    String dnsTarget(Map<String, dynamic> settings) {
      final config = _session({
        'outbounds': [
          _vless('proxy', '198.51.100.70'),
          {'tag': 'dns-x', 'protocol': 'dns', 'settings': settings},
        ],
      });
      return simulateXray(
        config,
        const XrayConn(ip: '172.19.0.2', port: 53, network: 'udp'),
      )!;
    }

    test('с действием direct не получает системный DNS', () {
      for (final rules in [
        [
          {'action': 'direct'},
        ],
        [
          {'action': 'hijack', 'qType': '1,28'},
          {'Action': 'Direct'},
        ],
      ]) {
        expect(dnsTarget({'rules': rules}), isNot('dns-x'));
      }
    });

    test('без direct используется как раньше', () {
      expect(
        dnsTarget({
          'rules': [
            {'action': 'hijack', 'qType': '1,28'},
            {'action': 'return', 'rCode': 5},
          ],
        }),
        'dns-x',
      );
      expect(dnsTarget({}), 'dns-x');
    });
  });

  group('закреплённый выход при loopback с частными правилами', () {
    Map<String, dynamic> raw({Map<String, dynamic>? exit}) => {
      'outbounds': [
        _vless('p1', 'a.example.com'),
        _vless('p2', 'b.example.com'),
        _vless('p3', 'c.example.com'),
        {
          'tag': 'loop',
          'protocol': 'loopback',
          'settings': {'inboundTag': 'li'},
        },
        {
          'tag': 'side',
          'protocol': 'loopback',
          'settings': {'inboundTag': 'side-in'},
        },
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
      'routing': {
        'rules': [
          {
            'inboundTag': ['li'],
            'domain': ['full:ru.example'],
            'outboundTag': 'direct',
          },
          {
            'inboundTag': ['li', 'side-in'],
            'network': 'tcp,udp',
            'ruleTag': 'inner',
            ...(exit ?? {'outboundTag': 'p1'}),
          },
          {
            'domain': ['full:side.example'],
            'outboundTag': 'side',
          },
          {'network': 'tcp,udp', 'outboundTag': 'loop'},
        ],
      },
    };

    String? follow(Map<String, dynamic> config, String host) {
      final first = simulateXray(config, XrayConn(host: host));
      final inbound = {'loop': 'li', 'side': 'side-in'}[first];
      return inbound == null
          ? first
          : simulateXray(config, XrayConn(host: host, inbound: inbound));
    }

    test('общий трафик идёт в закреплённый выход', () {
      final config = _session(raw(), pin: 'p2');
      expect(follow(config, 'any.example'), 'p2');
      expect(follow(config, 'ru.example'), 'direct');
      expect(follow(config, 'side.example'), 'p1');
      final tags = [
        for (final r in (config['routing'] as Map)['rules'] as List)
          if ((r as Map)['ruleTag'] != null) r['ruleTag'],
      ];
      expect(tags.toSet().length, tags.length);
    });

    test('прямой выход внутри loopback не подменяется', () {
      final config = _session(raw(exit: {'outboundTag': 'direct'}), pin: 'p2');
      expect(follow(config, 'any.example'), 'direct');
    });

    test('без закрепления маршрут автора прежний', () {
      expect(follow(_session(raw()), 'any.example'), 'p1');
    });
  });
}
