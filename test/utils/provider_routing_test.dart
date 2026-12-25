import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/utils/provider_routing.dart';

// пример своего профиля из dev-docs/routing.md Happ
const _happChina = {
  'Name': 'China',
  'GlobalProxy': 'true',
  'RemoteDNSType': 'DoH',
  'RemoteDNSDomain': 'https://cloudflare-dns.com/dns-query',
  'RemoteDNSIP': '1.1.1.1',
  'DomesticDNSType': 'DoU',
  'DomesticDNSDomain': '',
  'DomesticDNSIP': '8.8.8.8',
  'Geoipurl':
      'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat',
  'Geositeurl':
      'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat',
  'LastUpdated': '',
  'DnsHosts': {'cloudflare-dns.com': '1.1.1.1'},
  'DirectSites': ['geosite:cn', 'geosite:geolocation-cn'],
  'DirectIp': ['geoip:cn', '10.0.0.0/8', '192.168.0.0/16'],
  'ProxySites': ['geosite:cn'],
  'ProxyIp': ['geoip:amazon'],
  'BlockSites': ['geosite:ads'],
  'BlockIp': ['geoip:ads'],
  'DomainStrategy': 'IPIfNonMatch',
  'FakeDNS': 'false',
};

// заголовок routing из docs.v2raytun.com/overview/supported-headers
const _v2rayTunHeader =
    'eyJkb21haW5TdHJhdGVneSI6IkFzSXMiLCJpZCI6IjFFQUE4OEJCLUI1RjUtNEY2OS04MkQwLTlGRjQ0OTkwODc5NCIsImJhbGFuY2VycyI6W10sImRvbWFpbk1hdGNoZXIiOiJoeWJyaWQiLCJydWxlcyI6W3siZG9tYWluIjpbInJlZ2V4cDouKlxcXFwucnUkIiwiZ2Vvc2l0ZTpjYXRlZ29yeS1ydSJdLCJpZCI6IjlDQTYyQzY5LTNEN0EtNEZFNS05RTE5LTIxODlFMkU0ODUzRSIsIm91dGJvdW5kVGFnIjoiZGlyZWN0IiwidHlwZSI6ImZpZWxkIiwiX19uYW1lX18iOiJEaXJlY3QgUnVzc2lhIiwiaXAiOlsiZ2VvaXA6cnUiXX1dLCJuYW1lIjoiRXhhbXBsZSJ9';

String _link(
  String scheme,
  Map<String, Object?> profile, {
  String kind = 'onadd',
}) =>
    '$scheme://routing/$kind/${base64.encode(utf8.encode(jsonEncode(profile)))}';

ProviderRoutingRules _rules(ProviderRouting? parsed) {
  expect(parsed, isA<ProviderRoutingRules>());
  return parsed! as ProviderRoutingRules;
}

void main() {
  group('профиль Happ', () {
    test('списки ложатся маршрутами: блок, напрямую, через VPN', () {
      final rules = _rules(parseProviderRouting(_link('happ', _happChina)));
      expect(rules.name, 'China');
      expect(rules.finalOutbound, AppSettings.finalOutboundProxy);
      expect(rules.routes.map((r) => r.target), [
        RouteTarget.block,
        RouteTarget.direct,
        RouteTarget.vpn,
      ]);
      expect(rules.routes[0].sites, 'geosite:ads\ngeoip:ads');
      expect(
        rules.routes[1].sites,
        'geosite:cn\ngeosite:geolocation-cn\ngeoip:cn\n10.0.0.0/8\n192.168.0.0/16',
      );
      expect(rules.routes[2].sites, 'geosite:cn\ngeoip:amazon');
      expect(rules.routes.every((r) => r.allApps), isTrue);
    });

    test('add и onadd одинаковы, Incy и наша схема тоже', () {
      final names = [
        for (final link in [
          _link('happ', _happChina, kind: 'add'),
          _link('incy', _happChina),
          _link('keqdroid', _happChina),
          _link('keqdis', _happChina, kind: 'add'),
          _link('HAPP', _happChina),
        ])
          _rules(parseProviderRouting(link)).name,
      ];
      expect(names, everyElement('China'));
    });

    test('GlobalProxy false отправляет остальное напрямую', () {
      final rules = _rules(
        parseProviderRouting(
          _link('happ', {'Name': 'RU', 'GlobalProxy': 'false'}),
        ),
      );
      expect(rules.finalOutbound, AppSettings.finalOutboundDirect);
      expect(rules.routes, isEmpty);
    });

    test('пустые списки маршрутов не дают, без имени имя пустое', () {
      final rules = _rules(
        parseProviderRouting(
          _link('happ', {
            'DirectSites': <String>[],
            'ProxySites': ['  '],
          }),
        ),
      );
      expect(rules.name, isNull);
      expect(rules.routes, isEmpty);
    });

    test('base64 без паддинга и в url-safe алфавите', () {
      final payload = base64Url
          .encode(
            utf8.encode(
              jsonEncode({
                'Name': 'Ютуб?',
                'ProxySites': ['geosite:youtube'],
              }),
            ),
          )
          .replaceAll('=', '');
      final rules = _rules(
        parseProviderRouting('happ://routing/onadd/$payload'),
      );
      expect(rules.name, 'Ютуб?');
      expect(rules.routes.single.sites, 'geosite:youtube');
    });

    test('голый JSON в заголовке тоже профиль', () {
      final rules = _rules(parseProviderRouting(jsonEncode(_happChina)));
      expect(rules.routes, hasLength(3));
    });

    test('keyword становится regexp, ext, ext-site, отрицания и ссылки на списки выпадают', () {
      final rules = _rules(
        parseProviderRouting(
          _link('happ', {
            'DirectSites': [
              'keyword:sber',
              'ext:custom.dat:ru',
              'ext-site:custom.dat:ru',
              '!geoip:ru',
              'https://example.com/list.txt',
              'full:gosuslugi.ru',
            ],
            'BlockIp': ['::/0', '203.0.113.5/32'],
          }),
        ),
      );
      expect(rules.routes.map((r) => (r.target, r.sites)), [
        (RouteTarget.block, '203.0.113.5/32'),
        (RouteTarget.direct, 'regexp:sber\nfull:gosuslugi.ru'),
      ]);
    });

    test('off выключает, мусор не профиль', () {
      expect(
        parseProviderRouting('happ://routing/off'),
        isA<ProviderRoutingOff>(),
      );
      expect(
        parseProviderRouting('keqdroid://routing/off'),
        isA<ProviderRoutingOff>(),
      );
      expect(parseProviderRouting('happ://routing/onadd/не-base64'), isNull);
      expect(parseProviderRouting('happ://routing/add/'), isNull);
      expect(
        parseProviderRouting('happ://add/https://example.com/sub'),
        isNull,
      );
      expect(parseProviderRouting(jsonEncode({'foo': 1})), isNull);
      expect(parseProviderRouting(''), isNull);
    });
  });

  group('правила xray, как у v2RayTun', () {
    test('пример из их документации', () {
      final rules = _rules(parseProviderRouting(_v2rayTunHeader));
      expect(rules.name, 'Example');
      expect(rules.finalOutbound, AppSettings.finalOutboundProxy);
      final route = rules.routes.single;
      expect(route.target, RouteTarget.direct);
      expect(
        route.sites,
        r'regexp:.*\\.ru$'
        '\ngeosite:category-ru\ngeoip:ru',
      );
    });

    test('правило с портом пропускается, правило на всё задаёт остальное', () {
      final routing = {
        'rules': [
          {
            'type': 'field',
            'port': '443',
            'domain': ['a.example'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'domain': ['b.example'],
            'outboundTag': 'block',
          },
          {
            'type': 'field',
            'domain': ['c.example'],
            'outboundTag': 'my-balancer',
          },
          {
            'type': 'field',
            'network': 'udp',
            'ip': ['1.1.1.1'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'domain': ['d.example'],
            'outboundTag': 'proxy',
            'enabled': false,
          },
          {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'direct'},
          {
            'type': 'field',
            'domain': ['e.example'],
            'outboundTag': 'proxy',
          },
        ],
      };
      final rules = _rules(
        parseProviderRouting(base64.encode(utf8.encode(jsonEncode(routing)))),
      );
      expect(rules.routes.map((r) => (r.target, r.sites)), [
        (RouteTarget.block, 'b.example'),
      ]);
      expect(rules.finalOutbound, AppSettings.finalOutboundDirect);
    });

    test('правило с полностью отсеянными записями пропускается, а не становится catch-all', () {
      final routing = {
        'rules': [
          {
            'type': 'field',
            'domain': ['ext:ru-bundle.dat:ru', 'https://example.com/list.txt'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'domain': ['youtube.com'],
            'outboundTag': 'proxy',
          },
        ],
      };
      final rules = _rules(
        parseProviderRouting(base64.encode(utf8.encode(jsonEncode(routing)))),
      );
      expect(rules.finalOutbound, AppSettings.finalOutboundProxy);
      expect(rules.routes.map((r) => (r.target, r.sites)), [
        (RouteTarget.vpn, 'youtube.com'),
      ]);
    });

    test('правило только на ::/0 пропускается, а 0.0.0.0/0 задаёт остальное', () {
      final onlyIpv6Block = {
        'rules': [
          {
            'type': 'field',
            'ip': ['::/0'],
            'outboundTag': 'block',
          },
          {
            'type': 'field',
            'domain': ['youtube.com'],
            'outboundTag': 'proxy',
          },
        ],
      };
      final parsedV6 = _rules(
        parseProviderRouting(
          base64.encode(utf8.encode(jsonEncode(onlyIpv6Block))),
        ),
      );
      expect(parsedV6.finalOutbound, AppSettings.finalOutboundProxy);
      expect(parsedV6.routes.map((r) => (r.target, r.sites)), [
        (RouteTarget.vpn, 'youtube.com'),
      ]);

      final catchAllIp = {
        'rules': [
          {
            'type': 'field',
            'ip': ['::/0'],
            'outboundTag': 'block',
          },
          {
            'type': 'field',
            'ip': ['0.0.0.0/0', '::/0'],
            'outboundTag': 'direct',
          },
          {
            'type': 'field',
            'domain': ['after.example'],
            'outboundTag': 'proxy',
          },
        ],
      };
      final parsedCatchAll = _rules(
        parseProviderRouting(
          base64.encode(utf8.encode(jsonEncode(catchAllIp))),
        ),
      );
      expect(parsedCatchAll.finalOutbound, AppSettings.finalOutboundDirect);
      expect(parsedCatchAll.routes, isEmpty);
    });

    test('принимает domains, строковые значения и регистр outboundTag', () {
      final routing = {
        'rules': [
          {
            'type': 'field',
            'domains': 'a.example, b.example',
            'ip': '1.1.1.1',
            'outboundTag': 'DIRECT',
          },
          {
            'type': 'field',
            'domain': ['c.example'],
            'outboundTag': 'BLOCK',
          },
          {
            'type': 'field',
            'domain': ['d.example'],
            'outboundTag': 'PROXY',
          },
        ],
      };
      final rules = _rules(
        parseProviderRouting(base64.encode(utf8.encode(jsonEncode(routing)))),
      );
      expect(rules.routes.map((r) => (r.target, r.sites)), [
        (RouteTarget.direct, 'a.example\nb.example\n1.1.1.1'),
        (RouteTarget.block, 'c.example'),
        (RouteTarget.vpn, 'd.example'),
      ]);
    });

    test(
      'AND-правило с вычищенным доменом или ::/0 пропускается и не расширяется',
      () {
        final routing = {
          'rules': [
            {
              'type': 'field',
              'domain': ['geosite:youtube'],
              'ip': ['::/0'],
              'outboundTag': 'block',
            },
            {
              'type': 'field',
              'domain': ['ext:custom.dat:ads'],
              'ip': ['104.16.0.0/12'],
              'outboundTag': 'block',
            },
            {
              'type': 'field',
              'domain': <String>[],
              'outboundTag': 'direct',
            },
            {
              'type': 'field',
              'port': '0-65535',
              'outboundTag': 'direct',
            },
          ],
        };
        final rules = _rules(
          parseProviderRouting(base64.encode(utf8.encode(jsonEncode(routing)))),
        );
        expect(rules.routes, isEmpty);
        expect(rules.finalOutbound, AppSettings.finalOutboundDirect);
      },
    );

    test(
      'пустой или чисто технический JSON без маршрутов и catch-all возвращает null',
      () {
        expect(parseProviderRouting(jsonEncode({'rules': <Object>[]})), isNull);
        expect(
          parseProviderRouting(
            jsonEncode({
              'rules': [
                {
                  'type': 'field',
                  'protocol': ['bittorrent'],
                  'outboundTag': 'direct',
                },
                {
                  'type': 'field',
                  'port': '443',
                  'outboundTag': 'direct',
                },
              ],
            }),
          ),
          isNull,
        );
      },
    );
  });

  group('где профиль приходит', () {
    test('в теле подписки строкой, в том числе внутри base64', () {
      final link = _link('happ', _happChina);
      final body = '#profile-title: X\n$link\nvless://u@198.51.100.1:443#A\n';
      expect(_rules(providerRoutingInBody(body)).name, 'China');
      expect(
        _rules(providerRoutingInBody(base64.encode(utf8.encode(body)))).name,
        'China',
      );
      expect(providerRoutingInBody('vless://u@198.51.100.1:443#A'), isNull);
      expect(
        providerRoutingInBody('happ://routing/off\n'),
        isA<ProviderRoutingOff>(),
      );
    });

    test('заголовки: Routing-Enable 0 сильнее правил рядом', () {
      final link = _link('happ', _happChina);
      String? Function(String) headers(Map<String, String> h) =>
          (n) => h[n];
      expect(
        _rules(providerRoutingFromHeaders(headers({'routing': link}))).name,
        'China',
      );
      expect(
        providerRoutingFromHeaders(
          headers({'routing': link, 'routing-enable': '0'}),
        ),
        isA<ProviderRoutingOff>(),
      );
      expect(
        _rules(
          providerRoutingFromHeaders(
            headers({'routing': link, 'routing-enable': 'true'}),
          ),
        ).name,
        'China',
      );
      expect(providerRoutingFromHeaders(headers({})), isNull);
    });
  });

  group('профиль ссылкой', () {
    test('получатель разбирает ту же ссылку в те же маршруты', () {
      final share = routingLinkOf(
        name: 'Для друзей',
        finalOutbound: AppSettings.finalOutboundProxy,
        routes: const [
          TrafficRoute(
            id: 'a',
            content: RouteContent.preset,
            presetId: 'ru',
            target: RouteTarget.direct,
          ),
          TrafficRoute(
            id: 'b',
            sites: 'gosuslugi.ru, 10.0.0.0/8\nru\ngeoip:by\n2001:db8::/32',
            target: RouteTarget.direct,
          ),
          TrafficRoute(id: 'c', sites: 'youtube.com', target: RouteTarget.vpn),
          TrafficRoute(
            id: 'd',
            sites: 'doubleclick.net',
            target: RouteTarget.block,
          ),
        ],
      );
      expect(share.skipped, 0);
      expect(share.link, startsWith('keqdroid://routing/add/'));
      expect(isRoutingLink(share.link), isTrue);

      final rules = _rules(parseProviderRouting(share.link));
      expect(rules.name, 'Для друзей');
      expect(rules.finalOutbound, AppSettings.finalOutboundProxy);
      expect(
        {for (final r in rules.routes) r.target: r.sites},
        {
          RouteTarget.block: 'doubleclick.net',
          RouteTarget.direct:
              'geosite:category-ru\ngosuslugi.ru\nru\n10.0.0.0/8\ngeoip:by\n2001:db8::/32',
          RouteTarget.vpn: 'youtube.com',
        },
      );
    });

    test(
      'чего формат не передаёт, считается, а выключенное молча остаётся дома',
      () {
        final share = routingLinkOf(
          name: 'Основной',
          finalOutbound: AppSettings.finalOutboundBlock,
          routes: const [
            TrafficRoute(
              id: 'app',
              apps: ['org.telegram.messenger'],
              content: RouteContent.allTraffic,
            ),
            TrafficRoute(
              id: 'srv',
              sites: 'netflix.com',
              target: RouteTarget.server,
              serverId: 's1',
            ),
            TrafficRoute(
              id: 'list',
              sites: 'https://example.com/ads.txt',
              target: RouteTarget.block,
            ),
            TrafficRoute(
              id: 'mixed',
              sites: 'vk.com\nhttps://example.com/ru.txt',
              target: RouteTarget.direct,
            ),
            TrafficRoute(
              id: 'off',
              enabled: false,
              sites: 'mail.ru',
              target: RouteTarget.direct,
            ),
          ],
        );
        // приложение, сервер, список, частично список и остальное в блок
        expect(share.skipped, 5);
        final rules = _rules(parseProviderRouting(share.link));
        expect(rules.routes.single.sites, 'vk.com');
      },
    );

    test('всё остальное напрямую доезжает', () {
      final share = routingLinkOf(
        name: 'x',
        finalOutbound: AppSettings.finalOutboundDirect,
        routes: const [],
      );
      expect(
        _rules(parseProviderRouting(share.link)).finalOutbound,
        AppSettings.finalOutboundDirect,
      );
    });

    test('Routing-Enable: 0 и false сильнее ссылки в теле подписки', () {
      final link = routingLinkOf(
        name: 'x',
        finalOutbound: AppSettings.finalOutboundProxy,
        routes: const [],
      ).link;
      final body = parseProviderRouting(link);
      expect(body, isA<ProviderRoutingRules>());
      expect(
        resolveProviderRouting(
          body,
          (name) => name == 'routing-enable' ? '0' : null,
        ),
        isA<ProviderRoutingOff>(),
      );
      expect(
        resolveProviderRouting(
          body,
          (name) => name == 'routing-enable' ? 'false' : null,
        ),
        isA<ProviderRoutingOff>(),
      );
      expect(
        resolveProviderRouting(
          body,
          (name) => name == 'routing-enable' ? '1' : null,
        ),
        same(body),
      );
    });
  });
}
