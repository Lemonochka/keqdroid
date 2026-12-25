import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/geo_asset_index.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

import '../helpers/xray_rules_sim.dart';

// Не учитывать правила провайдера: уходят его сайты напрямую и в блок и его
// всё остальное, а правила к его же узлам и технические остаются, иначе
// ломаются конфиги на несколько узлов.
void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  group('xray JSON', () {
    CustomXrayConfig config(List<Map<String, dynamic>> rules) =>
        CustomXrayConfig.tryParse(
          jsonEncode({
            'outbounds': [
              {'tag': 'proxy', 'protocol': 'vless'},
              {'tag': 'proxy-fast', 'protocol': 'vless'},
              {'tag': 'direct', 'protocol': 'freedom'},
              {'tag': 'block', 'protocol': 'blackhole'},
              {'tag': 'dns-out', 'protocol': 'dns'},
            ],
            'routing': {'rules': rules},
          }),
        )!;

    List<Object?> kept(List<Map<String, dynamic>> rules) =>
        (config(rules).withoutProviderRules().json['routing'] as Map)['rules']
            as List;

    test('сайты и адреса напрямую и в блок уходят', () {
      expect(
        kept([
          {
            'domain': ['geosite:category-ru'],
            'outboundTag': 'direct',
          },
          {
            'ip': ['geoip:private'],
            'outboundTag': 'direct',
          },
          {
            'domain': ['domain:ads.example'],
            'outboundTag': 'block',
          },
          {
            'ip': ['::/0'],
            'outboundTag': 'block',
          },
          {
            'domains': ['geosite:category-ru'],
            'outboundTag': 'direct',
          },
        ]),
        isEmpty,
      );
      expect(
        config([
          {
            'domains': ['geosite:category-ru'],
            'outboundTag': 'direct',
          },
        ]).hasProviderRules,
        isTrue,
      );
    });

    test('правила к его узлам и балансировщику остаются', () {
      final rules = [
        {
          'domain': ['domain:video.example'],
          'outboundTag': 'proxy-fast',
        },
        {
          'ip': ['203.0.113.0/24'],
          'balancerTag': 'auto',
        },
      ];
      expect(kept(rules), rules);
    });

    test('технические правила остаются', () {
      final rules = [
        {
          'protocol': ['bittorrent'],
          'outboundTag': 'direct',
        },
        {'port': '53', 'domain': <String>[], 'outboundTag': 'direct'},
        {
          'inboundTag': ['dns-in'],
          'outboundTag': 'dns-out',
        },
      ];
      expect(kept(rules), rules);
    });

    test('общее UDP-правило и catch-all с domainMatcher уходят при без-правил', () {
      expect(
        kept([
          {'network': 'udp', 'outboundTag': 'block'},
          {
            'type': 'field',
            'domainMatcher': 'hybrid',
            'network': 'tcp,udp',
            'outboundTag': 'direct',
          },
          {
            'ip': ['0.0.0.0/1', '128.0.0.0/1'],
            'outboundTag': 'direct',
          },
        ]),
        isEmpty,
      );
    });

    test('его «всё остальное» уходит, к какому бы узлу оно ни вело', () {
      expect(
        kept([
          {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'direct'},
          {'port': '0-65535', 'outboundTag': 'direct'},
          {'type': 'field', 'outboundTag': 'proxy'},
        ]),
        isEmpty,
      );
    });

    test('«всё остальное» через любой адрес тоже уходит', () {
      expect(
        kept([
          {
            'type': 'field',
            'ip': ['0.0.0.0/0', '::/0'],
            'outboundTag': 'proxy',
          },
          {
            'ip': ['::/0'],
            'outboundTag': 'proxy-fast',
          },
          {
            'ip': ['0.0.0.0/0'],
            'balancerTag': 'auto',
          },
        ]),
        isEmpty,
      );
      expect(
        config([
          {
            'ip': ['0.0.0.0/0', '::/0'],
            'outboundTag': 'proxy',
          },
        ]).hasProviderRules,
        isTrue,
      );
      // с другим условием правило уже не про всё остальное
      final narrowed = [
        {
          'ip': ['0.0.0.0/0'],
          'port': '443',
          'outboundTag': 'proxy',
        },
      ];
      expect(kept(narrowed), narrowed);
    });

    // шаблон панели 16.11.2026: последним правилом ip 0.0.0.0/0 в прокси, и оно забирало маршрут напрямую
    test(
      'маршрут напрямую при выключенных правилах провайдера не уезжает в его прокси',
      () {
        final input = jsonEncode({
          'remarks': 'FI',
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': '198.51.100.70',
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
              'streamSettings': {'network': 'tcp', 'security': 'tls'},
            },
            {'tag': 'direct', 'protocol': 'freedom'},
            {'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': {
            'domainStrategy': 'IPIfNonMatch',
            'rules': [
              {
                'type': 'field',
                'domain': ['domain:ru'],
                'outboundTag': 'direct',
              },
              {
                'type': 'field',
                'ip': ['0.0.0.0/0', '::/0'],
                'outboundTag': 'proxy',
              },
            ],
          },
        });
        // без имени: снифер с routeOnly false подменил бы адрес доменом, и ip-правило его не поймало бы
        String routeOf(AppSettings settings) => simulateXray(
          jsonDecode(ConfigGeneratorV2.generateConfig(input, settings))
              as Map<String, dynamic>,
          const XrayConn(ip: '93.184.215.14'),
        )!;

        const own = AppSettings(directRules: '93.184.215.0/24');
        expect(routeOf(own.copyWith(ignoreProviderRules: true)), 'direct');
        // выключенный переключатель: решает провайдер, как раньше
        expect(routeOf(own), 'proxy');
      },
    );

    group('через VPN туда, куда вело его «всё остальное»', () {
      Map<String, dynamic> vless(String tag, String address) => {
        'tag': tag,
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': address,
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
        'streamSettings': {'network': 'tcp', 'security': 'tls'},
      };

      List<Map<String, dynamic>> rulesOf(
        Map<String, dynamic> catchAll,
        AppSettings settings,
      ) {
        final input = jsonEncode({
          'remarks': 'Auto',
          'outbounds': [
            vless('auto', '198.51.100.71'),
            vless('auto-2', '198.51.100.72'),
            {'tag': 'direct', 'protocol': 'freedom'},
            {'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': {
            'balancers': [
              {
                'tag': 'auto-lb',
                'selector': ['auto'],
              },
            ],
            'rules': [
              {
                'type': 'field',
                'ip': ['geoip:private'],
                'outboundTag': 'direct',
              },
              {'type': 'field', ...catchAll},
            ],
          },
        });
        final out =
            jsonDecode(ConfigGeneratorV2.generateConfig(input, settings))
                as Map;
        return ((out['routing'] as Map)['rules'] as List)
            .cast<Map<String, dynamic>>();
      }

      Map<String, dynamic> tagged(
        List<Map<String, dynamic>> rules,
        String tag,
      ) => rules.firstWhere((r) => r['ruleTag'] == tag);

      const own = AppSettings(
        ignoreProviderRules: true,
        directRules: 'corp.example',
        proxyRules: 'vpn.example',
      );
      const toBalancer = {'network': 'tcp,udp', 'balancerTag': 'auto-lb'};

      test('балансировщик', () {
        final rules = rulesOf(toBalancer, own);
        for (final tag in ['final', 'user-proxy-domains', 'exit-ip-probe']) {
          expect(tagged(rules, tag)['balancerTag'], 'auto-lb', reason: tag);
          expect(
            tagged(rules, tag).containsKey('outboundTag'),
            isFalse,
            reason: tag,
          );
        }
        expect(tagged(rules, 'user-direct-domains')['outboundTag'], 'direct');
        expect(tagged(rules, 'direct-private')['outboundTag'], 'direct');
      });

      test(
        'блокировка IPv6 и правило только на UDP выше балансировщика не сбивают providerExit',
        () {
          final input = jsonEncode({
            'remarks': 'Auto',
            'outbounds': [
              vless('auto', '198.51.100.71'),
              vless('auto-2', '198.51.100.72'),
              {'tag': 'direct', 'protocol': 'freedom'},
              {'tag': 'block', 'protocol': 'blackhole'},
            ],
            'routing': {
              'balancers': [
                {
                  'tag': 'auto-lb',
                  'selector': ['auto'],
                },
              ],
              'rules': [
                {
                  'type': 'field',
                  'ip': ['::/0'],
                  'outboundTag': 'block',
                },
                {
                  'type': 'field',
                  'network': 'udp',
                  'outboundTag': 'block',
                },
                {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'auto-lb'},
              ],
            },
          });
          expect(CustomXrayConfig.tryParse(input)!.providerExit, {
            'balancerTag': 'auto-lb',
          });
          final out =
              jsonDecode(ConfigGeneratorV2.generateConfig(input, own)) as Map;
          final rules = ((out['routing'] as Map)['rules'] as List)
              .cast<Map<String, dynamic>>();
          for (final tag in ['final', 'user-proxy-domains', 'exit-ip-probe']) {
            expect(tagged(rules, tag)['balancerTag'], 'auto-lb', reason: tag);
            expect(
              tagged(rules, tag).containsKey('outboundTag'),
              isFalse,
              reason: tag,
            );
          }
        },
      );

      group('страна выхода при включённых правилах провайдера', () {
        Map<String, dynamic> probe(
          Map<String, dynamic> catchAll, [
          AppSettings settings = const AppSettings(),
        ]) => tagged(rulesOf(catchAll, settings), 'exit-ip-probe');

        test('идёт через балансировщик, как и трафик', () {
          final rule = probe(toBalancer);
          expect(rule['balancerTag'], 'auto-lb');
          expect(rule.containsKey('outboundTag'), isFalse);
        });

        test('идёт через другой сервер, если туда ведёт общее правило', () {
          final rule = probe(const {
            'network': 'tcp,udp',
            'outboundTag': 'auto-2',
          });
          expect(rule['outboundTag'], 'auto-2');
          expect(rule.containsKey('balancerTag'), isFalse);
        });

        test('остаётся на главном сервере', () {
          for (final catchAll in const [
            {'network': 'tcp,udp', 'outboundTag': 'auto'},
            {
              'domain': ['domain:only.example'],
              'balancerTag': 'auto-lb',
            },
          ]) {
            final rule = probe(catchAll);
            expect(rule['outboundTag'], 'auto', reason: '$catchAll');
            expect(rule.containsKey('balancerTag'), isFalse);
          }
        });

        test('свои proxy-домены по-прежнему идут на главный сервер', () {
          final rules = rulesOf(
            toBalancer,
            const AppSettings(proxyRules: 'vpn.example'),
          );
          expect(tagged(rules, 'user-proxy-domains')['outboundTag'], 'auto');
        });
      });

      test('другой его сервер', () {
        final rules = rulesOf(const {
          'port': '0-65535',
          'outboundTag': 'auto-2',
        }, own);
        expect(tagged(rules, 'final')['outboundTag'], 'auto-2');
        expect(tagged(rules, 'user-proxy-domains')['outboundTag'], 'auto-2');
      });

      test('всё остальное у человека напрямую: так и остаётся', () {
        final rules = rulesOf(
          toBalancer,
          own.copyWith(finalOutbound: AppSettings.finalOutboundDirect),
        );
        expect(tagged(rules, 'final')['outboundTag'], 'direct');
        expect(tagged(rules, 'user-proxy-domains')['balancerTag'], 'auto-lb');
      });

      test(
        'его «всё остальное» напрямую: через VPN как раньше, на первый сервер',
        () {
          final rules = rulesOf(const {
            'network': 'tcp,udp',
            'outboundTag': 'direct',
          }, own);
          expect(tagged(rules, 'final')['outboundTag'], 'auto');
          expect(tagged(rules, 'user-proxy-domains')['outboundTag'], 'auto');
        },
      );

      test(
        'с его правилами всё как раньше: решает его балансировщик, наши на первый сервер',
        () {
          final rules = rulesOf(
            toBalancer,
            own.copyWith(ignoreProviderRules: false),
          );
          expect(
            [
              for (final r in rules)
                if (r['balancerTag'] == 'auto-lb') r['ruleTag'],
            ],
            ['exit-ip-probe', null],
          );
          expect(tagged(rules, 'final')['outboundTag'], 'auto');
        },
      );
    });

    test('ключи в разном регистре и пробелы в теге тоже отфильтровываются', () {
      final mixed = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {'TAG': 'proxy', 'Protocol': 'vless'},
            {'tag': ' direct ', 'protocol': 'FREEDOM'},
            {'tag': 'block', 'PROTOCOL': 'Blackhole'},
          ],
          'Routing': {
            'Rules': [
              {
                'Domain': ['geosite:category-ru'],
                'OutboundTag': 'direct',
              },
              {
                'DOMAINS': ['domain:old.example'],
                'outboundtag': ' direct ',
              },
              {
                'IP': ['geoip:private'],
                'outboundTag': 'block',
              },
            ],
          },
        }),
      )!;
      expect(mixed.hasProviderRules, isTrue);
      final cleaned = mixed.withoutProviderRules().json['routing'] as Map;
      expect(cleaned['rules'], isEmpty);
      expect(mixed.withoutProviderRules().json.containsKey('Routing'), isFalse);
    });

    test(
      'при выключенных правилах провайдера личные маршруты и DNS идут выше оставшихся правил к его узлам',
      () {
        final input = jsonEncode({
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': '198.51.100.70',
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
              'streamSettings': {'network': 'tcp', 'security': 'tls'},
            },
            {
              'tag': 'proxy-fast',
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': '198.51.100.71',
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
              'streamSettings': {'network': 'tcp', 'security': 'tls'},
            },
            {'tag': 'direct', 'protocol': 'freedom'},
            {'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': {
            'balancers': [
              {
                'tag': 'auto-lb',
                'selector': ['proxy'],
              },
            ],
            'rules': [
              {'type': 'field', 'port': '53', 'outboundTag': 'direct'},
              {
                'type': 'field',
                'domain': ['domain:video.example'],
                'outboundTag': 'proxy-fast',
              },
              {
                'type': 'field',
                'domain': ['domain:other.example'],
                'outboundTag': 'proxy-fast',
              },
              {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'auto-lb'},
            ],
          },
        });
        const own = AppSettings(
          ignoreProviderRules: true,
          directRules: 'video.example',
          blockedRules: 'ads.example',
        );
        final generated =
            jsonDecode(
                  ConfigGeneratorV2.generateConfig(
                    input,
                    own,
                    pinnedExitTag: 'proxy-fast',
                  ),
                )
                as Map<String, dynamic>;
        final rules = ((generated['routing'] as Map)['rules'] as List)
            .cast<Map<String, dynamic>>();
        final dnsOutIdx = rules.indexWhere((r) => r['ruleTag'] == 'dns-out');
        final directIdx = rules.indexWhere(
          (r) => r['ruleTag'] == 'user-direct-domains',
        );
        final providerPort53Idx = rules.indexWhere(
          (r) => r['ruleTag'] == null && r['port'] == '53',
        );
        expect(dnsOutIdx, lessThan(providerPort53Idx));
        expect(directIdx, lessThan(providerPort53Idx));
        expect(
          simulateXray(generated, const XrayConn(host: 'video.example')),
          'direct',
        );
        expect(
          simulateXray(generated, const XrayConn(host: 'ads.example')),
          'block',
        );
        expect(
          simulateXray(generated, const XrayConn(host: 'other.example')),
          'proxy-fast',
        );
        expect(
          simulateXray(generated, const XrayConn(host: 'rest.example')),
          'proxy-fast',
        );
        expect(
          simulateXray(
            generated,
            const XrayConn(inbound: 'socks-in', port: 53, network: 'udp'),
          ),
          'keq-dns-out',
        );
        // даже при ignoreProviderRules: false без исходного catch-all закреплённый выход не глушит личные правила
        final withoutCatchAll = jsonEncode({
          'outbounds': (jsonDecode(input) as Map)['outbounds'],
          'routing': {
            'balancers': [
              {
                'tag': 'auto-lb',
                'selector': ['proxy'],
              },
            ],
            'rules': [
              {
                'type': 'field',
                'domain': ['domain:only-provider.example'],
                'balancerTag': 'auto-lb',
              },
            ],
          },
        });
        final pinnedNoIgnore =
            jsonDecode(
                  ConfigGeneratorV2.generateConfig(
                    withoutCatchAll,
                    const AppSettings(
                      blockedRules: 'ads.example',
                      directRules: 'direct.example',
                    ),
                    pinnedExitTag: 'proxy-fast',
                  ),
                )
                as Map<String, dynamic>;
        expect(
          simulateXray(pinnedNoIgnore, const XrayConn(host: 'ads.example')),
          'block',
        );
        expect(
          simulateXray(pinnedNoIgnore, const XrayConn(host: 'direct.example')),
          'direct',
        );
        expect(
          simulateXray(pinnedNoIgnore, const XrayConn(host: 'rest.example')),
          'proxy-fast',
        );
        expect(
          simulateXray(
            pinnedNoIgnore,
            const XrayConn(inbound: 'socks-in', port: 53, network: 'udp'),
          ),
          'keq-dns-out',
        );
      },
    );

    test('что выбросит, видно заранее', () {
      expect(
        config([
          {
            'domain': ['domain:x'],
            'outboundTag': 'direct',
          },
        ]).hasProviderRules,
        isTrue,
      );
      expect(
        config([
          {'port': '53', 'outboundTag': 'direct'},
        ]).hasProviderRules,
        isFalse,
      );
      expect(
        CustomXrayConfig.tryParse(
          '{"outbounds":[{"tag":"proxy","protocol":"vless"}]}',
        )!.hasProviderRules,
        isFalse,
      );
    });

    test('дубликаты ключей в разном регистре берутся по последнему ключу, а ruleTag не конфликтуют', () {
      final dup = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'vless'},
            {'tag': 'proxy-2', 'protocol': 'vless'},
            {'tag': 'direct', 'Protocol': 'freedom'},
            {'tag': 'block', 'Protocol': 'blackhole'},
          ],
          'routing': {
            'domainStrategy': 'AsIs',
            'rules': [
              {
                'type': 'field',
                'ruleTag': 'final',
                'domain': ['domain:keep.example'],
                'outboundTag': 'proxy',
              },
            ],
          },
          'Routing': {
            'DomainStrategy': 'ipifnonmatch',
            'Rules': [
              {
                'type': 'field',
                'ruleTag': 'dns-out',
                'outboundTag': 'proxy',
                'OutboundTag': 'direct',
                'domain': ['geosite:category-ru'],
              },
              {
                'type': 'field',
                'network': 'tcp,udp',
                'outboundTag': 'direct',
              },
            ],
          },
        }),
      )!;
      expect(dup.providerExit, isNull);
      expect(dup.hasLocalCatchAll, isTrue);
      final cleaned = dup.withoutProviderRules();
      expect(cleaned.json.containsKey('Routing'), isFalse);
      expect(((cleaned.json['routing'] as Map)['rules'] as List), isEmpty);

      final gen = jsonDecode(
        ConfigGeneratorV2.generateConfig(
          jsonEncode({
            'outbounds': [
              {
                'tag': 'proxy',
                'protocol': 'vless',
                'settings': {
                  'vnext': [
                    {
                      'address': '198.51.100.70',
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
                'streamSettings': {'network': 'tcp', 'security': 'tls'},
              },
              {
                'tag': 'proxy-2',
                'protocol': 'vless',
                'settings': {
                  'vnext': [
                    {
                      'address': '198.51.100.71',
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
                'streamSettings': {'network': 'tcp', 'security': 'tls'},
              },
              {'tag': 'direct', 'Protocol': 'freedom'},
            ],
            'routing': {
              'domainStrategy': 'ipifnonmatch',
              'rules': [
                {
                  'type': 'field',
                  'ruleTag': 'final',
                  'domain': ['domain:keep.example'],
                  'outboundTag': 'proxy-2',
                },
                {
                  'type': 'field',
                  'port': '53',
                  'outboundTag': 'direct',
                },
              ],
            },
          }),
          const AppSettings(
            ignoreProviderDns: true,
            proxyRules: '0.0.0.0/0',
          ),
          pinnedExitTag: 'proxy-2',
        ),
      ) as Map<String, dynamic>;
      final rules = ((gen['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      final tags = [
        for (final r in rules)
          if (r['ruleTag'] != null) r['ruleTag'],
      ];
      expect(tags.length, tags.toSet().length);
      expect(
        rules.indexWhere((r) => r['ruleTag'] == 'dns-out'),
        lessThan(
          rules.indexWhere((r) => r['port'] == '53' && r['ruleTag'] == null),
        ),
      );
      expect(rules.last['ip'], equals(['0.0.0.0/0', '::/0']));
      expect((gen['outbounds'] as List).first['tag'], 'proxy-2');
      expect(
        simulateXray(gen, const XrayConn(ip: '192.168.1.1')),
        'direct',
      );
    });

    test('withPinnedExit уважает outboundTag раньше balancerTag и переписывает udp и ::/0', () {
      final cfg = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {'tag': 'proxy-1', 'protocol': 'vless'},
            {'tag': 'proxy-2', 'protocol': 'vless'},
            {'tag': 'direct', 'Protocol': 'freedom'},
            {'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': {
            'balancers': [
              {
                'tag': 'auto-lb',
                'selector': ['proxy-'],
              },
            ],
            'rules': [
              {
                'type': 'field',
                'domain': ['domain:direct.example'],
                'outboundTag': 'direct',
                'balancerTag': 'auto-lb',
              },
              {
                'type': 'field',
                'network': 'udp',
                'outboundTag': 'proxy-1',
              },
              {
                'type': 'field',
                'ip': ['::/0'],
                'outboundTag': 'proxy-1',
              },
              {
                'type': 'field',
                'network': 'tcp',
                'outboundTag': 'proxy-1',
              },
            ],
          },
        }),
      )!.withPinnedExit('proxy-2', addCatchAll: false);
      final rules = ((cfg.json['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      expect(rules[0]['outboundTag'], 'direct');
      expect(rules[1]['outboundTag'], 'proxy-2');
      expect(rules[2]['outboundTag'], 'proxy-2');
      expect(rules[3]['outboundTag'], 'proxy-2');
    });

    test('hasProviderRules не падает без rules, loopback учитывает catch-all выше и previewUnknownGeo видит Routing', () {
      final noRules = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'vless'},
          ],
          'Routing': {'domainStrategy': 'AsIs'},
        }),
      )!;
      expect(noRules.hasProviderRules, isFalse);

      final loopbackShadowed = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'vless'},
            {
              'tag': 'loop',
              'protocol': 'loopback',
              'settings': {'inboundTag': 'loop-in'},
            },
            {'tag': 'direct', 'protocol': 'freedom'},
          ],
          'routing': {
            'rules': [
              {
                'type': 'field',
                'domain': ['domain:via-loop.example'],
                'outboundTag': 'loop',
              },
              {
                'type': 'field',
                'network': 'tcp,udp',
                'outboundTag': 'proxy',
              },
              {
                'type': 'field',
                'inboundTag': ['loop-in'],
                'outboundTag': 'direct',
              },
            ],
          },
        }),
      )!;
      expect(loopbackShadowed.hasLocalCatchAll, isFalse);
      final afterLoop = loopbackShadowed.withoutProviderRules().json['routing'] as Map;
      expect(
        (afterLoop['rules'] as List).any(
          (r) => (r as Map)['outboundTag'] == 'loop',
        ),
        isTrue,
      );

      final mixedGeo = previewUnknownGeo(
        {
          'Routing': {
            'Rules': [
              {
                'domain': ['geosite:missing'],
                'outboundTag': 'proxy',
              },
              {
                'domain': ['domain:ok.example'],
                'outboundTag': 'proxy',
              },
            ],
          },
        },
        const GeoAssetIndex(geoipCodes: {'ru'}, geositeCodes: {'category-ru'}),
      );
      expect(mixedGeo.removedRules, 1);

      final firewallFreedom = jsonDecode(
        ConfigGeneratorV2.generateConfig(
          jsonEncode({
            'outbounds': [
              {
                'tag': 'proxy',
                'protocol': 'vless',
                'settings': {
                  'vnext': [
                    {
                      'address': '198.51.100.70',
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
                'streamSettings': {'network': 'tcp', 'security': 'tls'},
              },
              {
                'tag': 'fw-block',
                'protocol': 'freedom',
                'settings': {
                  'firewall': [
                    {'action': 'block'},
                  ],
                },
              },
              {'tag': 'plain-dir', 'protocol': 'direct'},
            ],
            'routing': {
              'rules': [
                {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'proxy'},
              ],
            },
          }),
          const AppSettings(directRules: 'direct.example'),
        ),
      ) as Map<String, dynamic>;
      final directRule = ((firewallFreedom['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((r) => r['ruleTag'] == 'user-direct-domains');
      expect(directRule['outboundTag'], 'plain-dir');
    });
  });

  group('Clash', () {
    CustomClashConfig config(List<String> rules) =>
        CustomClashConfig.tryParse('''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.60
    port: 443
    password: password
proxy-groups:
  - name: "Proxy"
    type: select
    proxies: ["NL"]
rules:
${rules.map((r) => '  - "$r"').join('\n')}
''')!;

    List<String> kept(List<String> rules) => [
      for (final r in config(rules).withoutProviderRules().map['rules'] as List)
        r.toString(),
    ];

    test(
      'сайты, наборы и составные правила в DIRECT и REJECT уходят, MATCH тоже',
      () {
        expect(
          kept([
            'DOMAIN-SUFFIX,ru,DIRECT',
            'GEOIP,private,DIRECT,no-resolve',
            'IP-CIDR,203.0.113.0/24,REJECT,no-resolve',
            'RULE-SET,ads,REJECT-DROP',
            'AND,((DOMAIN-SUFFIX,quic.example),(NETWORK,UDP)),REJECT',
            ' DOMAIN-KEYWORD , ads , REJECT ',
            'MATCH,Proxy',
          ]),
          isEmpty,
        );
      },
    );

    // в регулярке свои запятые, ядро берёт цель последней (ParseRulePayload в rules/common/base.go)
    test(
      'регулярка с запятой в DIRECT и REJECT уходит, к его группе остаётся',
      () {
        expect(
          kept([
            r'DOMAIN-REGEX,^ads[0-9]{1,3}[.]example$,REJECT',
            r'DOMAIN-REGEX,^(cdn|img){1,2}[.]ru$,DIRECT',
            r'DOMAIN-REGEX,^v{1,3}[.]example$,Proxy',
          ]),
          [r'DOMAIN-REGEX,^v{1,3}[.]example$,Proxy'],
        );
        expect(
          config([
            r'DOMAIN-REGEX,^ads[0-9]{1,3}[.]example$,REJECT',
          ]).hasProviderRules,
          isTrue,
        );
      },
    );

    test('к его группам и технические остаются', () {
      final rules = [
        'DOMAIN-SUFFIX,video.example,Proxy',
        'DST-PORT,53,DIRECT',
        'PROCESS-NAME,tool.exe,DIRECT',
        'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT',
        'SUB-RULE,(NETWORK,tcp),sub',
      ];
      expect(kept(rules), rules);
    });

    test('своё «всё остальное» ставит генератор, как у ссылок', () {
      const yaml = '''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.61
    port: 443
    password: password
rules:
  - DOMAIN-SUFFIX,provider-only.example,DIRECT
  - MATCH,DIRECT
''';
      List<String> rulesOf(
        AppSettings s, {
        AppRoutingMode mode = AppRoutingMode.allProxy,
      }) {
        final out =
            jsonDecode(MihomoConfigGen.generate(yaml, s, socksPort: 2080))
                as Map;
        return [for (final r in out['rules'] as List) r.toString()];
      }

      const on = AppSettings(ignoreProviderRules: true);
      expect(rulesOf(on).last, 'MATCH,NL');
      expect(
        rulesOf(
          on.copyWith(finalOutbound: AppSettings.finalOutboundDirect),
        ).last,
        'MATCH,DIRECT',
      );
      expect(
        rulesOf(on),
        isNot(contains('DOMAIN-SUFFIX,provider-only.example,DIRECT')),
      );
      // выключенный переключатель: всё как раньше, решает MATCH провайдера
      expect(rulesOf(const AppSettings()).last, 'MATCH,DIRECT');
      expect(
        rulesOf(const AppSettings()),
        contains('DOMAIN-SUFFIX,provider-only.example,DIRECT'),
      );
    });

    test('«всё остальное» через любой адрес уходит, как MATCH', () {
      expect(
        kept(['IP-CIDR,0.0.0.0/0,Proxy', 'IP-CIDR6,::/0,Proxy,no-resolve']),
        isEmpty,
      );
      expect(config(['IP-CIDR,0.0.0.0/0,Proxy']).hasProviderRules, isTrue);
      expect(kept(['IP-CIDR,203.0.113.0/24,Proxy']), [
        'IP-CIDR,203.0.113.0/24,Proxy',
      ]);
    });

    test('через VPN идёт в его первую группу, автовыбор остаётся', () {
      const yaml = '''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.62
    port: 443
    password: password
  - name: "DE"
    type: trojan
    server: 198.51.100.63
    port: 443
    password: password
proxy-groups:
  - name: "Auto"
    type: url-test
    proxies: ["NL", "DE"]
    url: "https://www.gstatic.com/generate_204"
    interval: 300
rules:
  - MATCH,Auto
''';
      final out =
          jsonDecode(
                MihomoConfigGen.generate(
                  yaml,
                  const AppSettings(
                    ignoreProviderRules: true,
                    proxyRules: 'vpn.example',
                  ),
                  socksPort: 2080,
                ),
              )
              as Map;
      final rules = [for (final r in out['rules'] as List) r.toString()];
      expect(rules.last, 'MATCH,Auto');
      expect(rules, contains('DOMAIN-SUFFIX,vpn.example,Auto'));
    });

    test('при выключенных правилах провайдера личные маршруты идут выше оставшихся правил к его группам', () {
      const yaml = '''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
proxy-groups:
  - name: "Proxy"
    type: select
    proxies: ["NL"]
rules:
  - DST-PORT,53,DIRECT
  - DOMAIN-SUFFIX,video.example,Proxy
  - MATCH,Proxy
''';
      final out =
          jsonDecode(
                MihomoConfigGen.generate(
                  yaml,
                  const AppSettings(
                    ignoreProviderRules: true,
                    directRules: 'video.example',
                  ),
                  socksPort: 2080,
                ),
              )
              as Map;
      final rules = [for (final r in out['rules'] as List) r.toString()];
      expect(
        rules.indexOf('DOMAIN-SUFFIX,video.example,DIRECT'),
        lessThan(rules.indexOf('DOMAIN-SUFFIX,video.example,Proxy')),
      );
      expect(
        rules.indexOf('DOMAIN-SUFFIX,video.example,DIRECT'),
        lessThan(rules.indexOf('DST-PORT,53,DIRECT')),
      );
    });

    test('что выбросит, видно заранее', () {
      expect(config(['DOMAIN-SUFFIX,ru,DIRECT']).hasProviderRules, isTrue);
      expect(config(['DST-PORT,53,DIRECT']).hasProviderRules, isFalse);
    });

    test('sub-rules, COMPATIBLE, пробелы в AND и неиспользуемые rule-providers очищаются', () {
      final parsed = CustomClashConfig.tryParse('''
proxies:
  - name: "FAST"
    type: direct
  - name: " FAST "
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
proxy-groups:
  - name: "AdBlock"
    type: select
    proxies: ["REJECT", "DIRECT"]
rule-providers:
  ads:
    type: http
    behavior: domain
    url: https://provider.example/ads.yaml
sub-rules:
  domestic:
    - GEOSITE,category-ru,COMPATIBLE
    - MATCH,DIRECT
rules:
  - SUB-RULE,(NETWORK,TCP),domestic
  - AND,(( GEOSITE , ru ),(NETWORK,TCP)),DIRECT
  - RULE-SET,ads,AdBlock
  - IP-CIDR6,0:0:0:0:0:0:0:0/0,FAST
  - MATCH,PASS-RULE
''')!;
      expect(parsed.hasProviderRules, isTrue);
      expect(parsed.hasMatchRule, isTrue);
      expect(parsed.primaryTarget, 'FAST (keq)');
      final cleaned = parsed.withoutProviderRules();
      expect(cleaned.map['rules'], isEmpty);
      expect(cleaned.map.containsKey('sub-rules'), isFalse);
      expect(cleaned.map.containsKey('rule-providers'), isFalse);

      final geoCleaned = CustomClashConfig.tryParse('''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
dns:
  enable: true
  nameserver: [https://1.1.1.1/dns-query]
  fallback: [https://8.8.8.8/dns-query]
  nameserver-policy:
    "geosite:ru-direct@cn": https://77.88.8.8/dns-query
rules:
  - SRC-GEOIP,CUSTOM,DIRECT
  - AND,((GEOSITE,ru-direct),(NETWORK,TCP)),DIRECT
  - OR,((GEOSITE,ru-direct),(NETWORK,UDP)),DIRECT
  - MATCH,NL
''')!.withKnownGeo(
        const GeoAssetIndex(
          geoipCodes: {'ru'},
          geositeCodes: {'category-ru', 'ru-available-only-inside', 'tld-ru'},
        ),
      );
      final outRules = geoCleaned.config.map['rules'] as List;
      expect(outRules.any((r) => r.toString().contains('SRC-GEOIP')), isFalse);
      expect(
        outRules.any(
          (r) => r.toString().startsWith('AND,((GEOSITE,category-ru)'),
        ),
        isTrue,
      );
      expect(
        outRules.any(
          (r) => r.toString().contains(
            '(GEOSITE,category-ru),(GEOSITE,ru-available-only-inside)',
          ),
        ),
        isTrue,
      );
      final dns = geoCleaned.config.map['dns'] as Map;
      expect((dns['fallback-filter'] as Map)['geoip'], isFalse);
      expect(
        (dns['nameserver-policy'] as Map).keys.single.toString(),
        contains('@cn'),
      );
      expect(
        CustomClashConfig.tryParse('''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
rules:
  - DOMAIN-SUFFIX,ru,direct
  - MATCH,NL
''')!.hasPriorDnsOverride,
        isTrue,
      );
      expect(
        CustomClashConfig.tryParse('''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
rules:
  - DOMAIN-SUFFIX,ru,DIRECT
  - MATCH,NL
''')!.hasPriorDnsOverride,
        isFalse,
      );

      // ревью: nested NOT/AND, вторые неизвестные коды, висячие SUB-RULE, регистр целей и пробелы в rule-providers
      final tricky = CustomClashConfig.tryParse('''
proxies:
  - name: "FAST"
    type: direct
  - name: "fast"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
proxy-groups:
  - name: "Mixed"
    type: select
    proxies: ["DIRECT", "fast"]
rule-providers:
  my ads:
    type: http
    behavior: domain
    url: https://provider.example/ads.yaml
sub-rules:
  parent:
    - SUB-RULE,(NETWORK,TCP),child
  child:
    - GEOSITE,category-ru,DIRECT
  corp:
    - DOMAIN-SUFFIX,a.example,fast
    - MATCH,fast
rules:
  - SUB-RULE,(NETWORK,TCP),parent
  - SUB-RULE,(NETWORK,TCP),corp
  - RULE-SET,my ads,Mixed
  - DOMAIN-SUFFIX,video.example,fast
  - MATCH,fast
''')!.withoutProviderRules();
      expect(tricky.map['rule-providers'], contains('my ads'));
      expect((tricky.map['sub-rules'] as Map).containsKey('child'), isFalse);
      expect((tricky.map['sub-rules'] as Map).containsKey('parent'), isFalse);
      expect(
        (tricky.map['sub-rules'] as Map)['corp'],
        contains('MATCH,fast'),
      );
      expect(
        tricky.map['rules'],
        containsAll([
          'SUB-RULE,(NETWORK,TCP),corp',
          'RULE-SET,my ads,Mixed',
          'DOMAIN-SUFFIX,video.example,fast',
        ]),
      );
      expect(
        tricky.map['rules'],
        isNot(contains('SUB-RULE,(NETWORK,TCP),parent')),
      );

      final nestedGeo = CustomClashConfig.tryParse('''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
rules:
  - OR,((NOT,((GEOSITE,ru-direct))),(NETWORK,UDP)),NL
  - AND,((NOT,((GEOSITE,ru-direct))),(NETWORK,TCP)),NL
  - OR,((AND,((GEOSITE,ru-direct),(DST-PORT,443))),(NETWORK,UDP)),NL
  - AND,((GEOSITE,ru-direct),(GEOSITE,unknown-xyz)),DIRECT
  - AND,((GEOSITE,ru-direct),(GEOSITE,ru-direct)),DIRECT
  - MATCH,NL
''')!.withKnownGeo(
        const GeoAssetIndex(
          geoipCodes: {'ru'},
          geositeCodes: {'category-ru', 'ru-available-only-inside', 'tld-ru'},
        ),
      );
      final nestedRules = [
        for (final r in nestedGeo.config.map['rules'] as List) r.toString(),
      ];
      expect(nestedRules.any((r) => r.contains('ru-direct')), isFalse);
      expect(nestedRules.any((r) => r.contains('unknown-xyz')), isFalse);
      expect(nestedRules.any((r) => r.contains('NOT')), isFalse);
      expect(nestedRules.any((r) => r.contains('DST-PORT,443')), isFalse);
      expect(nestedRules.where((r) => r.startsWith('AND,')).length, 9);

      final onlySelectedNoIgnore = jsonDecode(
        MihomoConfigGen.generate(
          '''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
rules:
  - MATCH,NL
''',
          const AppSettings(blockedRules: 'ads.example'),
          socksPort: 2080,
          routingMode: AppRoutingMode.onlySelected,
          managedProcessNames: const [],
          tun: const MihomoTunOptions(
            device: 'keq0',
            mtu: 1500,
            stack: 'gvisor',
          ),
        ),
      ) as Map<String, dynamic>;
      final tunRulesNoIgnore = [
        for (final r in onlySelectedNoIgnore['rules'] as List) r.toString(),
      ];
      expect(
        tunRulesNoIgnore.indexOf('DOMAIN-SUFFIX,ads.example,REJECT'),
        lessThan(tunRulesNoIgnore.indexOf('IN-TYPE,TUN,DIRECT')),
      );
      expect(
        tunRulesNoIgnore.indexOf('IN-TYPE,TUN,DIRECT'),
        lessThan(tunRulesNoIgnore.indexOf('MATCH,NL')),
      );

      final onlySelectedEmpty = jsonDecode(
        MihomoConfigGen.generate(
          '''
proxies:
  - name: "NL"
    type: trojan
    server: 198.51.100.64
    port: 443
    password: password
rules:
  - MATCH,NL
''',
          const AppSettings(),
          socksPort: 2080,
          routingMode: AppRoutingMode.onlySelected,
          managedProcessNames: const [],
          tun: const MihomoTunOptions(
            device: 'keq0',
            mtu: 1500,
            stack: 'gvisor',
          ),
        ),
      ) as Map<String, dynamic>;
      final tunRules = [for (final r in onlySelectedEmpty['rules'] as List) r.toString()];
      expect(
        tunRules.indexOf('IN-TYPE,TUN,DIRECT'),
        lessThan(tunRules.indexOf('MATCH,NL')),
      );
    });
  });
}
