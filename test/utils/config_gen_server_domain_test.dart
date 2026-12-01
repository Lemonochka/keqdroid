import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/proxy_chain.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

// Кто резолвит адрес самого сервера.
//
// Без sockopt.domainStrategy ядро отдаёт домен сервера резолверу своего
// процесса, а на Android он почти не отвечает: в логе бесконечное
// dial tcp: lookup <сервер>: operation was canceled, трафика нет, хотя
// сервер живой. Голден-фикстуры это не ловят: в них у всех серверов адрес
// IP-литералом, а на IP правило и не должно срабатывать.
const _domainServer =
    'vless://uuid@nl.example.com:443?security=tls&sni=nl.example.com&type=tcp#NL';
const _ipServer =
    'vless://uuid@198.51.100.10:443?security=tls&sni=nl.example.com&type=tcp#IP';
const _secondHop = 'trojan://pass@de.example.com:8443?sni=de.example.com#DE';

Map<String, dynamic> _outboundByTag(Map<String, dynamic> config, String tag) =>
    (config['outbounds'] as List).cast<Map<String, dynamic>>().firstWhere(
      (o) => o['tag'] == tag,
    );

Map<String, dynamic>? _sockoptOf(Map<String, dynamic> outbound) {
  final stream = outbound['streamSettings'] as Map<String, dynamic>?;
  return stream?['sockopt'] as Map<String, dynamic>?;
}

Map<String, dynamic> _generate(String link, [AppSettings? settings]) =>
    jsonDecode(
          ConfigGeneratorV2.generateConfig(
            link,
            settings ?? const AppSettings(),
          ),
        )
        as Map<String, dynamic>;

void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  test('домен сервера резолвится встроенным DNS', () {
    final config = _generate(_domainServer);
    expect(
      _sockoptOf(_outboundByTag(config, 'proxy'))?['domainStrategy'],
      'UseIPv4',
    );
  });

  test('IP-адрес сервера остаётся без стратегии — резолвить нечего', () {
    final config = _generate(_ipServer);
    final sockopt = _sockoptOf(_outboundByTag(config, 'proxy'));
    expect(sockopt?.containsKey('domainStrategy') ?? false, isFalse);
  });

  test('семейство адресов совпадает с queryStrategy', () {
    final config = _generate(
      _domainServer,
      const AppSettings(xrayCore: XrayCoreSettings(dnsQueryStrategy: 'UseIP')),
    );
    expect(
      _sockoptOf(_outboundByTag(config, 'proxy'))?['domainStrategy'],
      'UseIP',
    );
  });

  // Prefer* xray понимает только при дозвоне, и там они называются UseIPv4v6 и UseIPv6v4
  // (infra/conf/transport_sockopt.go). В DNS им соответствует обычный UseIP: спросить оба семейства.
  for (final (choice, dial) in [
    ('PreferIPv4', 'UseIPv4v6'),
    ('PreferIPv6', 'UseIPv6v4'),
  ]) {
    test('$choice: при дозвоне $dial, в DNS оба семейства', () {
      final config = _generate(
        _domainServer,
        AppSettings(xrayCore: XrayCoreSettings(dnsQueryStrategy: choice)),
      );
      expect(
        _sockoptOf(_outboundByTag(config, 'proxy'))?['domainStrategy'],
        dial,
      );
      expect((config['dns'] as Map<String, dynamic>)['queryStrategy'], 'UseIP');
    });
  }

  test('в цепочке стратегия только у входного узла', () {
    final link = ProxyChainConfig(
      name: 'chain',
      hops: const [
        ProxyChainHop(config: _domainServer),
        ProxyChainHop(config: _secondHop),
      ],
    ).encode();
    final config = _generate(link);

    // Входной узел дозванивается сам, и ему резолв нужен.
    expect(
      _sockoptOf(_outboundByTag(config, 'chain-0'))?['domainStrategy'],
      'UseIPv4',
    );
    // Выходной идёт уже через предыдущий (dialerProxy), его адрес резолвит
    // удалённый узел: локальная стратегия там только заставляет ждать.
    final exit = _sockoptOf(_outboundByTag(config, 'proxy'));
    expect(exit?['dialerProxy'], 'chain-0');
    expect(exit?.containsKey('domainStrategy') ?? false, isFalse);
  });

  test(
    'в общем переборе только DoH, системный DNS закрыт на приватные зоны',
    () {
      final all =
          ((_generate(_domainServer)['dns'] as Map<String, dynamic>)['servers']
                  as List)
              .cast<Map<String, dynamic>>();
      final servers = all
          .where((s) => !s.containsKey('domains'))
          .map((s) => s['address'])
          .toList();
      // Через туннель: так все DNS-запросы устройства идут одним постоянным
      // HTTP/2-соединением, а не отдельным TCP до сервера на каждый запрос.
      expect(servers, [
        'https://1.1.1.1/dns-query',
        'https://8.8.8.8/dns-query',
      ]);
      expect(all.last['address'], 'localhost');
      expect(all.last['domains'], ['geosite:private']);
      expect(all.last['skipFallback'], isTrue);
      expect(all.last['finalQuery'], isTrue);
    },
  );

  // Адрес сервера остаётся единственным, что нельзя резолвить через туннель: чтобы до
  // сервера дозвониться, его адрес уже нужен. Отсюда отдельные записи со схемой
  // +local (запрос идёт напрямую, минуя роутинг) и системный резолвер
  // следом. Обрывает перебор finalQuery, а не skipFallback: последний лишь
  // убирает сервер из общей очереди, но свалиться с записи на другие не мешает,
  // и промах ушёл бы в DoH, а тот в ещё не поднятый туннель.
  test('адрес сервера резолвится в обход туннеля', () {
    final servers =
        ((_generate(_domainServer)['dns'] as Map<String, dynamic>)['servers']
                as List)
            .cast<Map<String, dynamic>>();
    // Только bootstrap: direct-домены тоже несут domains, но с иными
    // префиксами, а адреса серверов уходят сюда как full:.
    final bootstrap = servers
        .where(
          (s) =>
              (s['domains'] as List?)?.any(
                (d) => d.toString().startsWith('full:'),
              ) ??
              false,
        )
        .toList();

    expect(bootstrap.map((s) => s['address']), [
      'https+local://1.1.1.1/dns-query',
      'localhost',
    ]);
    expect(bootstrap.every((s) => s['skipFallback'] == true), isTrue);
    expect(bootstrap.last['finalQuery'], isTrue);
    for (final server in bootstrap) {
      expect(
        (server['domains'] as List).single.toString(),
        startsWith('full:'),
      );
    }
  });

  // Открытый UDP-53 у части провайдеров подменяется: ответ приходит с
  // подставленным адресом источника, так что ни по конфигу, ни по dig это не
  // видно. Пока домены серверов в реестр не попадают, коннект не ломается, но
  // провайдеру уходит список узлов, к которым подключается пользователь.
  test('адрес сервера не ищется открытым UDP-53', () {
    final servers =
        ((_generate(_domainServer)['dns'] as Map<String, dynamic>)['servers']
                as List)
            .cast<Map<String, dynamic>>();
    final bootstrap = servers.firstWhere(
      (s) =>
          (s['domains'] as List?)?.any(
            (d) => d.toString().startsWith('full:'),
          ) ??
          false,
    );
    expect(bootstrap['address'], startsWith('https+local://'));
  });

  test('пинг резолвит сервер тем же путём, что и подключение', () {
    final ping =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _domainServer,
                const AppSettings(),
                socksPort: 10800,
              ),
            )
            as Map<String, dynamic>;

    expect(
      _sockoptOf(_outboundByTag(ping, 'proxy'))?['domainStrategy'],
      'UseIPv4',
    );
    final servers = ((ping['dns'] as Map<String, dynamic>)['servers'] as List)
        .map((s) => s is Map ? s['address'] : s)
        .toList();
    expect(servers.first, startsWith('https+local://'));

    final bootstrap = ((ping['dns'] as Map<String, dynamic>)['servers'] as List)
        .whereType<Map<String, dynamic>>()
        .where(
          (s) =>
              (s['domains'] as List?)?.contains('full:nl.example.com') ?? false,
        )
        .toList();
    expect(bootstrap.map((s) => s['address']), [
      'https+local://1.1.1.1/dns-query',
      'https+local://8.8.8.8/dns-query',
      'localhost',
    ]);
    expect(bootstrap.last['finalQuery'], isTrue);
    expect(bootstrap.last['unexpectedIPs'], [
      '198.18.0.0/15',
      '2001:2::/48',
      'fc00::/18',
    ]);
  });

  test('при белых списках пинг кладёт уже найденный IPv4 домена в hosts, '
      'отсекая Fake IP и одиночный IPv6', () {
    final resolved =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _domainServer,
                const AppSettings(),
                socksPort: 10800,
                resolvedServerIp: '198.51.100.77',
              ),
            )
            as Map<String, dynamic>;
    expect((resolved['dns'] as Map)['hosts'], {
      'nl.example.com': '198.51.100.77',
    });

    final fake =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _domainServer,
                const AppSettings(),
                socksPort: 10800,
                resolvedServerIp: '198.18.0.42',
              ),
            )
            as Map<String, dynamic>;
    expect((fake['dns'] as Map).containsKey('hosts'), isFalse);

    // Одиночный IPv6 в hosts при queryStrategy UseIPv4 роняет StaticHosts.Lookup в ErrEmptyResponse
    final v6Only =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _domainServer,
                const AppSettings(),
                socksPort: 10800,
                resolvedServerIp: '2a01:4f8:c2c:1234::1',
              ),
            )
            as Map<String, dynamic>;
    expect((v6Only['dns'] as Map).containsKey('hosts'), isFalse);

    // В TUN на ПК проверенный не-Fake IPv4 сохраняется в hosts, а Fake IP режется
    final bound =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _domainServer,
                const AppSettings(),
                socksPort: 10800,
                resolvedServerIp: '198.51.100.77',
                outboundInterface: 'Ethernet',
              ),
            )
            as Map<String, dynamic>;
    expect((bound['dns'] as Map)['hosts'], {'nl.example.com': '198.51.100.77'});

    expect(ConfigGeneratorV2.isUsableResolvedServerIp('fc01::1'), isTrue);
    expect(ConfigGeneratorV2.isUsableResolvedServerIp('fc00::1'), isFalse);
    expect(
      ConfigGeneratorV2.isUsableResolvedServerIp('fc00:0:3fff::1'),
      isFalse,
    );
    expect(
      ConfigGeneratorV2.isUsableResolvedServerIp('::ffff:198.18.0.42'),
      isFalse,
    );
    expect(
      ConfigGeneratorV2.isUsableResolvedServerIp('::ffff:198.51.100.77'),
      isTrue,
    );
  });

  test(
    'боевые сессии Mihomo и Xray тоже получают проверенный IPv4 домена в hosts, отсекая Fake IP из правил, а готовый JSON Xray получает sockopt.domainStrategy',
    () {
      Socks5Credentials().init('u', 'p');
      final mihomoLive = MihomoConfigGen.build(
        _domainServer,
        const AppSettings(),
        socksPort: 10808,
        httpPort: 10809,
        resolvedServerIp: '198.51.100.77',
      );
      expect(mihomoLive['hosts'], {'nl.example.com': '198.51.100.77'});

      final mihomoFake = MihomoConfigGen.build(
        _domainServer,
        const AppSettings(),
        socksPort: 10808,
        httpPort: 10809,
        resolvedServerIp: '198.18.0.42',
      );
      expect(mihomoFake.containsKey('hosts'), isFalse);
      expect(
        (mihomoFake['rules'] as List).join('\n'),
        isNot(contains('198.18.0.42')),
      );

      final xrayLive =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _domainServer,
                  const AppSettings(),
                  resolvedServerIp: '198.51.100.77',
                ),
              )
              as Map<String, dynamic>;
      expect((xrayLive['dns'] as Map)['hosts'], {
        'nl.example.com': '198.51.100.77',
      });

      final xrayFake = ConfigGeneratorV2.generateConfig(
        _domainServer,
        const AppSettings(),
        resolvedServerIp: '198.18.0.42',
      );
      expect(xrayFake, isNot(contains('198.18.0.42')));

      final customDomainJson = jsonEncode({
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'edge.example.com',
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
      final customPing =
          jsonDecode(
                ConfigGeneratorV2.generatePingConfig(
                  customDomainJson,
                  const AppSettings(),
                  socksPort: 10810,
                  resolvedServerIp: '198.51.100.88',
                ),
              )
              as Map<String, dynamic>;
      final customPingOut = _outboundByTag(customPing, 'proxy');
      expect(
        ((customPingOut['streamSettings'] as Map)['sockopt']
            as Map)['domainStrategy'],
        'UseIPv4',
      );
      expect((customPing['dns'] as Map)['hosts'], {
        'edge.example.com': '198.51.100.88',
      });
    },
  );
}
