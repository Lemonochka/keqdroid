import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/tunnel/tunnel_backend.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';

import '../helpers/fake_tunnel_backend.dart';

typedef _Probe = ({
  String id,
  bool success,
  int? latencyMs,
  String error,
  int? httpStatus,
});

const _badIp = '192.0.2.66';

bool _isBad(String config) =>
    config.contains('bad.example.com') || config.contains(_badIp);

// ядро с плохим сервером в пачке не поднимается: нативная часть отдаёт пустой список, бэкенд null
class _OneBadServerBackend extends FakeTunnelBackend {
  final multiSizes = <int>[];

  static _Probe _answer(String id, {required bool alive}) => (
    id: id,
    success: alive,
    latencyMs: alive ? 120 : null,
    error: alive ? '' : 'dead',
    httpStatus: alive ? 204 : null,
  );

  @override
  Future<List<_Probe>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    UrlTestProgress? onEach,
  }) async {
    multiSizes.add(probes.length);
    if (probes.any((p) => p.$1 == 'bad')) return null;
    return [for (final p in probes) _answer(p.$1, alive: true)];
  }

  @override
  Future<List<_Probe>> xrayUrlTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
  }) async => [
    for (final item in items) _answer(item.$1, alive: !_isBad(item.$2)),
  ];
}

class _ConcurrencyProbeBackend extends FakeTunnelBackend {
  final firstTwoCalls = Completer<void>();
  final release = Completer<void>();

  var calls = 0;
  var active = 0;
  var peak = 0;

  @override
  Future<List<_Probe>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    UrlTestProgress? onEach,
  }) async {
    calls++;
    active += probes.length;
    if (active > peak) peak = active;
    if (calls == 2 && !firstTwoCalls.isCompleted) firstTwoCalls.complete();
    await release.future;
    active -= probes.length;
    return [
      for (final p in probes)
        (id: p.$1, success: true, latencyMs: 50, error: '', httpStatus: 204),
    ];
  }
}

// Кого можно измерить общим конфигом, а кого нельзя.
//
// Генераторы замера выбрасывают входы, DNS и маршруты автора, оставляя только
// выходной узел и его цепочку или группу, поэтому в пачку ложатся и ссылки, и
// готовые конфиги. Не складывается только нераспознанный текст, чтобы одна
// мусорная строка не роняла соседние серверы.
void main() {
  const loopbackConfig = '''
{
  "outbounds": [
    {"tag":"primary","protocol":"socks","settings":{"servers":[{"address":"192.0.2.1","port":1080}]}},
    {"tag":"reserve","protocol":"socks","settings":{"servers":[{"address":"192.0.2.2","port":1080}]}},
    {"tag":"unused","protocol":"socks","settings":{"servers":[{"address":"192.0.2.3","port":1080}]}},
    {"tag":"next","protocol":"loopback","settings":{"inboundTag":"retry"}},
    {"tag":"direct","protocol":"freedom"}
  ],
  "routing": {
    "balancers": [
      {"tag":"main","selector":["primary"],"fallbackTag":"next"},
      {"tag":"backup","selector":["reserve"],"fallbackTag":"direct"}
    ],
    "rules": [
      {"type":"field","inboundTag":["retry"],"balancerTag":"backup"},
      {"type":"field","network":"tcp,udp","balancerTag":"main"}
    ]
  }
}
''';

  String profile({
    int count = 1,
    bool flat = false,
    bool twice = false,
    Map<String, dynamic>? before,
  }) {
    final config = jsonDecode(loopbackConfig) as Map<String, dynamic>;
    final nodes = config['outbounds'] as List;
    final routing = config['routing'] as Map;
    final rules = routing['rules'] as List;
    for (var i = 2; i <= count; i++) {
      nodes.add({
        'tag': 'primary-$i',
        'protocol': 'socks',
        'settings': {
          'servers': [
            {'address': '192.0.2.${i + 10}', 'port': 1080},
          ],
        },
      });
    }
    if (flat) routing['balancers'][0]['fallbackTag'] = 'reserve';
    if (twice) {
      nodes.add({
        'tag': 'second',
        'protocol': 'loopback',
        'settings': {'inboundTag': 'retry2'},
      });
      rules.first['inboundTag'] = ['retry2'];
      rules.insert(0, {'inboundTag': 'retry', 'outboundTag': 'second'});
    }
    if (before != null) rules.insert(0, before);
    return jsonEncode(config);
  }

  for (final (name, config) in [
    ('шесть основных', profile(count: 6)),
    ('семь основных', profile(count: 7)),
    ('обычный fallbackTag', profile(count: 6, flat: true)),
    (
      'правило UDP до входа',
      profile(before: {'network': 'udp', 'outboundTag': 'direct'}),
    ),
    (
      'правило UDP на входе',
      profile(
        before: {
          'inboundTag': ['retry'],
          'network': ['udp'],
          'outboundTag': 'direct',
        },
      ),
    ),
    ('два loopback подряд', profile(twice: true)),
  ]) {
    test('резерв Xray: $name', () {
      final parsed = CustomXrayConfig.tryParse(config)!;
      final tags = parsed.pingExitTags();
      expect(tags.first, 'primary');
      expect(tags.last, 'reserve');
      expect(tags, hasLength(lessThanOrEqualTo(6)));
      expect(tags.toSet(), hasLength(tags.length));
      expect(parsed.pingExitTags(maxCandidates: 1), ['primary']);
    });
  }

  test('цикл между loopback не подставляет чужой выход', () {
    final config = profile(
      twice: true,
    ).replaceFirst('"balancerTag":"backup"', '"outboundTag":"next"');
    expect(CustomXrayConfig.tryParse(config)!.pingExitTags(), ['primary']);
  });

  test('имя резерва совпадает с префиксом основной группы', () {
    final config = profile(
      count: 7,
      flat: true,
    ).replaceFirst('"fallbackTag":"reserve"', '"fallbackTag":"primary-7"');
    final tags = CustomXrayConfig.tryParse(config)!.pingExitTags();
    expect(tags.first, 'primary');
    expect(tags, contains('primary-7'));
    expect(tags.toSet(), hasLength(6));
  });

  test('правило с TCP и UDP по-прежнему останавливает переход', () {
    final config = profile(
      before: {
        'inboundTag': ['retry'],
        'network': ['udp', 'tcp'],
        'outboundTag': 'direct',
      },
    );
    expect(CustomXrayConfig.tryParse(config)!.pingExitTags(), ['primary']);
  });

  test('отказ всей цепочки даёт один итог на сервер', () async {
    final backend = _BalancerProbeBackend(
      aliveOutboundPrefixes: const {},
      onMultiCall: (_) {},
    );
    PingService.debugMultiPingSupported = true;
    PingService.debugEngine = VpnEngine.withBackend(backend);
    addTearDown(() {
      PingService.debugMultiPingSupported = null;
      PingService.debugEngine = null;
    });
    final emitted = <PingResult>[];
    final results = await PingService.pingUrlBatch(
      [
        for (final id in ['a', 'b'])
          ServerItem(
            id: id,
            config: profile(count: 7, twice: true),
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
      ],
      const AppSettings(),
      resolvedIps: const {},
      onResult: emitted.add,
    );
    expect(results.map((r) => r.success), [false, false]);
    expect(emitted.map((r) => r.serverId), ['a', 'b']);
    expect(backend.tried, hasLength(12));
    expect(backend.tried, isNot(contains('direct')));
  });

  for (final primaryAlive in [false, true]) {
    test(
      'порядок выходов для URL и скорости, второй основной доступен: $primaryAlive',
      () async {
        final backend = _BalancerProbeBackend(
          aliveOutboundPrefixes: {'reserve', if (primaryAlive) 'primary-2'},
          latencyByTag: const {'primary-2': 300, 'reserve': 25},
          onMultiCall: (_) {},
        );
        PingService.debugMultiPingSupported = true;
        PingService.debugEngine = VpnEngine.withBackend(backend);
        addTearDown(() {
          PingService.debugMultiPingSupported = null;
          PingService.debugEngine = null;
        });
        final servers = [
          for (final id in ['a', 'b'])
            ServerItem(
              id: id,
              config: profile(
                count: primaryAlive ? 2 : 7,
                twice: !primaryAlive,
              ),
              type: ServerItemType.subscription,
              subscriptionId: 's',
            ),
        ];
        const settings = AppSettings();
        final speed = await PingService.pingSpeedBatch(
          [servers.first],
          settings,
          resolvedIps: const {},
        );
        expect(speed.single.success, isTrue);
        final single = await PingService.pingUrl(
          servers.first,
          settings,
          resolvedServerIp: '192.0.2.1',
        );
        final emitted = <PingResult>[];
        final batch = await PingService.pingUrlBatch(
          servers,
          settings,
          resolvedIps: const {},
          onResult: emitted.add,
        );
        expect(single.latencyMs, primaryAlive ? 300 : 25);
        expect(batch.map((r) => r.latencyMs), [
          single.latencyMs,
          single.latencyMs,
        ]);
        expect(emitted.map((r) => (r.serverId, r.success)), [
          ('a', true),
          ('b', true),
        ]);
        expect(
          backend.tried.where((t) => t == 'reserve'),
          hasLength(primaryAlive ? 0 : 4),
        );
      },
    );
  }

  test(
    'loopback ведёт к резерву без прямого выхода, повторов и зацикливания',
    () {
      final parsed = CustomXrayConfig.tryParse(loopbackConfig)!;
      expect(parsed.pingExitTags(), ['primary', 'reserve']);
      expect(parsed.pingExitTags(maxCandidates: 1), ['primary']);
      final overlap = loopbackConfig.replaceFirst(
        '["reserve"]',
        '["primary","reserve"]',
      );
      expect(
        CustomXrayConfig.tryParse(overlap)!.pingExitTags(maxCandidates: 2),
        ['primary', 'reserve'],
      );
      final cycle = loopbackConfig.replaceFirst(
        '"fallbackTag":"direct"',
        '"fallbackTag":"next"',
      );
      expect(CustomXrayConfig.tryParse(cycle)!.pingExitTags(), [
        'primary',
        'reserve',
      ]);
      final chain = loopbackConfig
          .replaceFirst('"fallbackTag":"direct"', '"fallbackTag":"last"')
          .replaceFirst(
            '{"tag":"direct"',
            '{"tag":"last","protocol":"loopback","settings":{"inboundTag":"end"}},{"tag":"direct"',
          )
          .replaceFirst(
            '"rules": [',
            '"rules": [{"inboundTag":"end","outboundTag":"unused"},',
          );
      expect(CustomXrayConfig.tryParse(chain)!.pingExitTags(), [
        'primary',
        'reserve',
        'unused',
      ]);
    },
  );

  test('loopback не перескакивает через первое правило или условие по сайту', () {
    for (final earlier in [
      '{"inboundTag":["retry"],"outboundTag":"direct"}',
      '{"inboundTag":["retry"],"domain":["example.org"],"outboundTag":"unused"}',
      '{"network":"tcp,udp","outboundTag":"primary"}',
    ]) {
      final config = loopbackConfig.replaceFirst(
        '"rules": [',
        '"rules": [$earlier,',
      );
      expect(CustomXrayConfig.tryParse(config)!.pingExitTags(), ['primary']);
    }
  });

  test(
    'пинг через loopback выдаёт один итог на сервер после отказа основного выхода',
    () async {
      final calls = <List<String>>[];
      final backend = _BalancerProbeBackend(
        aliveOutboundPrefixes: const {'reserve'},
        onMultiCall: calls.add,
      );
      PingService.debugMultiPingSupported = true;
      PingService.debugEngine = VpnEngine.withBackend(backend);
      addTearDown(() {
        PingService.debugMultiPingSupported = null;
        PingService.debugEngine = null;
      });
      final servers = [
        for (final id in ['a', 'b'])
          ServerItem(
            id: id,
            config: loopbackConfig,
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
      ];
      final emitted = <PingResult>[];
      final results = await PingService.pingUrlBatch(
        servers,
        const AppSettings(),
        resolvedIps: const {},
        onResult: emitted.add,
      );
      expect(results.map((r) => r.latencyMs), [55, 55]);
      expect(emitted.map((r) => (r.serverId, r.success)), [
        ('a', true),
        ('b', true),
      ]);
      expect(calls, [
        ['a', 'b'],
        ['a#1', 'b#1'],
      ]);
      final single = await PingService.pingUrl(
        servers.first,
        const AppSettings(),
        resolvedServerIp: '192.0.2.1',
      );
      expect(single.latencyMs, 55);
    },
  );

  const vless =
      'vless://bfd62637-6d18-49ea-b726-82274f5dda83@a.example.com:443?encryption=none&type=tcp&security=reality&sni=www.nvidia.com&pbk=KlybaLW0-grtjEATyTVFIYoWIaoW-Duxi4lcM54_t2U#a';
  const hysteria = 'hy2://secret@b.example.com:443?sni=b.example.com#b';
  const chain =
      'keqchain://?name=hop&hop=vless%3A%2F%2Fbfd62637-6d18-49ea-b726-82274f5dda83%40a.example.com%3A443%3Fencryption%3Dnone%23a&hop=hy2%3A%2F%2Fsecret%40b.example.com%3A443%23b';
  const awg = '''
[Interface]
PrivateKey = aQ==
Address = 10.0.0.2/32

[Peer]
PublicKey = bQ==
Endpoint = c.example.com:51820
''';
  const clashYaml = '''
proxies:
  - name: node
    type: vless
    server: d.example.com
    port: 443
    uuid: bfd62637-6d18-49ea-b726-82274f5dda83
''';
  const xrayJson =
      '{"outbounds":[{"protocol":"vless","tag":"proxy","settings":{"vnext":[{"address":"e.example.com","port":443,"users":[{"id":"bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}}]}';

  for (final grouped in [true, false]) {
    test(
      'URL-пинг показывает готовые результаты до конца DNS (пачка $grouped)',
      () async {
        final backend = _OneBadServerBackend();
        PingService.debugEngine = VpnEngine.withBackend(backend);
        PingService.debugMultiPingSupported = grouped;
        addTearDown(() {
          PingService.debugEngine = null;
          PingService.debugMultiPingSupported = null;
          backend.dispose();
        });

        final releaseLastHost = Completer<void>();
        final firstResult = Completer<void>();
        final queries = <String, int>{};
        final delivered = <String>[];
        var inFlight = 0;
        var peak = 0;
        final servers = [
          for (var i = 0; i < 40; i++)
            ServerItem(
              id: 'node-$i',
              config: vless.replaceFirst(
                'a.example.com',
                'node-${i == 39 ? 0 : i}.example.com',
              ),
              type: ServerItemType.subscription,
              subscriptionId: 's1',
            ),
        ];

        final pending = PingService.pingBatch(
          servers,
          PingType.url,
          resolveServerIp: (server) async {
            final host = server.address;
            queries.update(host, (count) => count + 1, ifAbsent: () => 1);
            ++inFlight;
            if (inFlight > peak) peak = inFlight;
            if (server.id == 'node-38') await releaseLastHost.future;
            await Future<void>.delayed(Duration.zero);
            --inFlight;
            return '192.0.2.1';
          },
          onResult: (result) {
            delivered.add(result.serverId);
            if (!firstResult.isCompleted) firstResult.complete();
          },
        );

        await firstResult.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        final deliveredBeforeLastHost = delivered.isNotEmpty;
        releaseLastHost.complete();
        final results = await pending;

        expect(deliveredBeforeLastHost, isTrue);
        expect(peak, inInclusiveRange(2, 8));
        expect(queries, hasLength(39));
        expect(queries.values, everyElement(1));
        expect(
          results.map((result) => result.serverId),
          servers.map((server) => server.id),
        );
        expect(results.map((result) => result.success), everyElement(isTrue));
        expect(delivered, unorderedEquals(servers.map((server) => server.id)));
      },
    );
  }

  test(
    'серверы с готовым IP не ждут восемь подвисших доменов, а сбой резолвера не роняет пачку',
    () async {
      final backend = _OneBadServerBackend();
      PingService.debugEngine = VpnEngine.withBackend(backend);
      PingService.debugMultiPingSupported = true;
      addTearDown(() {
        PingService.debugEngine = null;
        PingService.debugMultiPingSupported = null;
        backend.dispose();
      });

      final releaseDomains = Completer<void>();
      final ipBatchDone = Completer<void>();
      final queries = <String, int>{};
      final delivered = <String>[];
      final servers = <ServerItem>[
        for (var i = 0; i < 10; i++)
          ServerItem(
            id: 'dom-$i',
            config: vless.replaceFirst(
              'a.example.com',
              i == 9 ? 'DOM-0.EXAMPLE.COM.' : 'dom-$i.example.com',
            ),
            type: ServerItemType.subscription,
            subscriptionId: 's1',
          ),
        for (var i = 0; i < 10; i++)
          ServerItem(
            id: 'ip-$i',
            config: vless.replaceFirst(
              'a.example.com',
              i == 9 ? '[2001:db8::1]' : '198.51.100.${10 + i}',
            ),
            type: ServerItemType.subscription,
            subscriptionId: 's1',
          ),
      ];

      final pending = PingService.pingBatch(
        servers,
        PingType.url,
        resolveServerIp: (server) async {
          queries.update(server.address, (n) => n + 1, ifAbsent: () => 1);
          if (server.id == 'ip-0') throw StateError('resolver crashed');
          if (server.id.startsWith('dom-')) {
            await releaseDomains.future;
            return '192.0.2.10';
          }
          return server.address.replaceAll('[', '').replaceAll(']', '');
        },
        onResult: (result) {
          delivered.add(result.serverId);
          if (delivered.where((id) => id.startsWith('ip-')).length == 10 &&
              !ipBatchDone.isCompleted) {
            ipBatchDone.complete();
          }
        },
      );

      await ipBatchDone.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      final ipFinishedWhileDomainsBlocked =
          delivered.where((id) => id.startsWith('ip-')).length == 10;
      releaseDomains.complete();
      final results = await pending;

      expect(ipFinishedWhileDomainsBlocked, isTrue);
      // dom-0.example.com и DOM-0.EXAMPLE.COM. делят одну запись в кэше пачки
      expect(
        queries.keys.where((h) => h.toLowerCase().contains('dom-0')),
        hasLength(1),
      );
      expect(results, hasLength(20));
      expect(results.map((r) => r.success), everyElement(isTrue));
    },
  );

  test('ссылки и готовые конфиги складываются в пачку', () {
    expect(PingService.mergeableForMultiPing(vless), isTrue);
    expect(PingService.mergeableForMultiPing(hysteria), isTrue);
    expect(PingService.mergeableForMultiPing(chain), isTrue);
    expect(PingService.mergeableForMultiPing(clashYaml), isTrue);
    expect(PingService.mergeableForMultiPing(xrayJson), isTrue);
    expect(PingService.mergeableForMultiPing(awg), isTrue);
  });

  test('мусор не складывается тоже', () {
    // Иначе первая же непонятная строка уронила бы весь общий конфиг, а с ним
    // и замеры двадцати здоровых серверов рядом.
    expect(PingService.mergeableForMultiPing('какая-то строка'), isFalse);
    expect(PingService.mergeableForMultiPing(''), isFalse);
  });

  test('на ПК пачку тоже меряет одно ядро', () {
    // #18, 13.11.2026: на Windows пинг всех поднимал по ядру на сервер,
    // шестнадцать разом, и у пользователя не ответил ни один, а поштучно все.
    // keqrnel, из-за которого общий конфиг на ПК не годился, с 19.10.2026
    // не собирается: на ПК те же xray и mihomo, что на телефоне.
    expect(PingService.multiPingSupported, isTrue, reason: 'тесты идут на ПК');

    PingService.debugMultiPingSupported = false;
    addTearDown(() => PingService.debugMultiPingSupported = null);
    expect(PingService.multiPingSupported, isFalse);
  });

  test('на десктопе замеров идёт больше, чем на телефоне', () {
    // Цена замера в процессе ядра: 28 МБ у keqrnel, 19 у mihomo (замерено).
    // На ПК шестнадцать таких стоят 450 МБ на несколько секунд, на телефоне
    // столько не удержать: там подписку меряет общий конфиг.
    PlatformBootstrap.debugIsDesktopOverride = true;
    addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
    expect(PingService.urlPingConcurrency, 16);

    PlatformBootstrap.debugIsDesktopOverride = false;
    expect(PingService.urlPingConcurrency, 6);
  });

  test('конфигов в полёте несколько, но немного', () {
    // Ядро с десятком проб стоит 20 МБ против 19 у ядра с одним сервером
    // (замерено): платим за Go-рантайм, а не за содержимое конфига, поэтому держать
    // их по очереди незачем. Потолок ставит не память, а экран: результаты
    // пачки приезжают разом.
    expect(PingService.multiPingBatches, greaterThan(1));
    expect(
      PingService.multiPingBatches * PingService.multiPingChunk,
      lessThanOrEqualTo(40),
    );
  });

  test(
    'ядро не поднялось — пачку делим, живые соседи плохого сервера живы',
    () async {
      // Раньше нативная часть отдавала на такой случай список отказов той же длины,
      // и все десять серверов пачки уходили в красные из-за одного.
      final backend = _OneBadServerBackend();
      PingService.debugMultiPingSupported = true;
      PingService.debugEngine = VpnEngine.withBackend(backend);
      addTearDown(() {
        PingService.debugMultiPingSupported = null;
        PingService.debugEngine = null;
      });
      ServerItem server(String id) => ServerItem(
        id: id,
        config: vless.replaceFirst('a.example.com', '$id.example.com'),
        type: ServerItemType.subscription,
        subscriptionId: 's1',
      );
      final servers = [
        for (final id in ['a', 'b', 'bad', 'c']) server(id),
      ];

      final results = await PingService.pingUrlBatch(
        servers,
        const AppSettings(),
        resolvedIps: {
          'a': '192.0.2.1',
          'b': '192.0.2.2',
          'bad': _badIp,
          'c': '192.0.2.3',
        },
      );

      expect(
        {for (final r in results) r.serverId: r.success},
        {'a': true, 'b': true, 'bad': false, 'c': true},
      );
      expect(
        backend.multiSizes.first,
        4,
        reason: 'сначала пачкой, а не поштучно',
      );
    },
  );

  test('размер чанка не «все разом»', () {
    // Пачка падает целиком из-за одного негодного сервера: чем она больше, тем
    // дороже деление пополам, которым мы ищем виноватого.
    expect(PingService.multiPingChunk, lessThanOrEqualTo(25));
    expect(PingService.multiPingChunk, greaterThan(1));
  });

  test('настраиваемый лимит ограничивает все одновременные проверки', () async {
    final backend = _ConcurrencyProbeBackend();
    PingService.debugMultiPingSupported = true;
    PingService.debugEngine = VpnEngine.withBackend(backend);
    addTearDown(() {
      if (!backend.release.isCompleted) backend.release.complete();
      PingService.debugMultiPingSupported = null;
      PingService.debugEngine = null;
      backend.dispose();
    });
    final servers = [
      for (var i = 0; i < 14; i++)
        ServerItem(
          id: 'limited-$i',
          config: vless.replaceFirst('a.example.com', 'limited-$i.example.com'),
          type: ServerItemType.subscription,
          subscriptionId: 's1',
        ),
    ];

    final pending = PingService.pingUrlBatch(
      servers,
      const AppSettings(pingConcurrency: 13),
      resolvedIps: {
        for (var i = 0; i < 14; i++) 'limited-$i': '192.0.2.${i + 1}',
      },
    );
    await backend.firstTwoCalls.future.timeout(const Duration(seconds: 2));
    backend.release.complete();
    final results = await pending;

    expect(results, hasLength(14));
    expect(backend.peak, lessThanOrEqualTo(13));
  });

  test(
    'подписка из готовых Xray JSON пингуется пачкой и делит битый пополам',
    () async {
      final backend = _OneBadServerBackend();
      PingService.debugMultiPingSupported = true;
      PingService.debugEngine = VpnEngine.withBackend(backend);
      addTearDown(() {
        PingService.debugMultiPingSupported = null;
        PingService.debugEngine = null;
      });
      ServerItem jsonServer(String id, String host) => ServerItem(
        id: id,
        config: xrayJson.replaceFirst('e.example.com', host),
        type: ServerItemType.subscription,
        subscriptionId: 'json-sub',
      );
      final servers = [
        jsonServer('j1', 'j1.example.com'),
        jsonServer('j2', 'j2.example.com'),
        jsonServer('bad', 'bad.example.com'),
        jsonServer('j3', 'j3.example.com'),
      ];

      final results = await PingService.pingUrlBatch(
        servers,
        const AppSettings(),
        resolvedIps: {
          'j1': '192.0.2.11',
          'j2': '192.0.2.12',
          'bad': _badIp,
          'j3': '192.0.2.13',
        },
      );

      expect(
        {for (final r in results) r.serverId: r.success},
        {'j1': true, 'j2': true, 'bad': false, 'j3': true},
      );
      expect(backend.multiSizes.first, 4);
    },
  );

  test(
    'Clash с include-all-proxies идёт в одиночный замер, чтобы не затянуть чужие узлы пачки',
    () {
      const includeAllClash = '''
proxies:
  - name: n1
    type: vless
    server: d.example.com
    port: 443
    uuid: bfd62637-6d18-49ea-b726-82274f5dda83
proxy-groups:
  - name: Select
    type: select
    include-all-proxies: true
rules:
  - MATCH,Select
''';
      expect(PingService.mergeableForMultiPing(includeAllClash), isFalse);
    },
  );

  test(
    'балансировщик в готовом JSON пробует лучший выход в первой пачке и добирает запасной во второй без ложного отказа в onResult',
    () async {
      final calls = <List<String>>[];
      final backend = _BalancerProbeBackend(
        aliveOutboundPrefixes: {'proxy-3', 'auto-2'},
        onMultiCall: calls.add,
      );
      PingService.debugMultiPingSupported = true;
      PingService.debugEngine = VpnEngine.withBackend(backend);
      addTearDown(() {
        PingService.debugMultiPingSupported = null;
        PingService.debugEngine = null;
      });

      const penalizedBridgeJson = '''
{
  "routing": {
    "balancers": [
      {
        "tag": "Home_Balancer",
        "selector": ["proxy"],
        "strategy": {"type": "leastLoad", "settings": {"costs": [{"match": "^proxy(-2)?\$", "value": 1000000, "regexp": true}]}},
        "fallbackTag": "proxy"
      }
    ],
    "rules": [{"type": "field", "network": "tcp,udp", "balancerTag": "Home_Balancer"}]
  },
  "outbounds": [
    {"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.10", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "proxy-2", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.11", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "proxy-3", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.12", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}}
  ]
}
''';
      const unpenalizedAutoJson = '''
{
  "routing": {
    "balancers": [
      {
        "tag": "Super_Balancer",
        "selector": ["auto"],
        "strategy": {"type": "leastLoad"},
        "fallbackTag": "auto-1"
      }
    ],
    "rules": [{"type": "field", "network": "tcp,udp", "balancerTag": "Super_Balancer"}]
  },
  "outbounds": [
    {"tag": "auto-1", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.21", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "auto-2", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.22", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "auto-3", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.23", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}}
  ]
}
''';

      final emitted = <PingResult>[];
      final results = await PingService.pingUrlBatch(
        [
          ServerItem(
            id: 'home',
            config: penalizedBridgeJson,
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
          ServerItem(
            id: 'super',
            config: unpenalizedAutoJson,
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
        ],
        const AppSettings(),
        resolvedIps: const {'home': '198.51.100.10', 'super': '198.51.100.21'},
        onResult: emitted.add,
      );

      expect(
        {for (final r in results) r.serverId: r.success},
        {'home': true, 'super': true},
      );
      // onResult вызывается по разу на сервер и без промежуточного false у super
      expect(emitted.map((r) => (r.serverId, r.success)).toList(), [
        ('home', true),
        ('super', true),
      ]);
      // Первая пачка проверила оба сервера, вторая — только запасные выходы super
      expect(calls, [
        ['home', 'super'],
        ['super#1', 'super#2'],
      ]);
    },
  );

  test(
    'пачечный пинг перебирает запасные узлы балансировщика даже при блокировке ::/0 выше него',
    () async {
      final calls = <List<String>>[];
      final backend = _BalancerProbeBackend(
        aliveOutboundPrefixes: const {'proxy-3'},
        onMultiCall: calls.add,
      );
      PingService.debugMultiPingSupported = true;
      PingService.debugEngine = VpnEngine.withBackend(backend);
      addTearDown(() {
        PingService.debugMultiPingSupported = null;
        PingService.debugEngine = null;
      });

      const autoWithIpv6Block = '''
{
  "routing": {
    "balancers": [
      {
        "tag": "Auto_Balancer",
        "selector": ["proxy"],
        "strategy": {"type": "leastLoad"},
        "fallbackTag": "direct"
      }
    ],
    "rules": [
      {"type": "field", "ip": ["::/0"], "outboundTag": "block"},
      {"type": "field", "network": "tcp,udp", "balancerTag": "Auto_Balancer"}
    ]
  },
  "outbounds": [
    {"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.1", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "proxy-2", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.2", "port": 443, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "proxy-3", "protocol": "vless", "settings": {"vnext": [{"address": "198.51.100.3", "port": 20040, "users": [{"id": "bfd62637-6d18-49ea-b726-82274f5dda83"}]}]}},
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "block", "protocol": "blackhole"}
  ]
}
''';
      const plainLink =
          'vless://bfd62637-6d18-49ea-b726-82274f5dda83@198.51.100.99:443?security=tls&sni=example.com#plain';

      final emitted = <PingResult>[];
      final results = await PingService.pingUrlBatch(
        [
          ServerItem(
            id: 'auto',
            config: autoWithIpv6Block,
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
          ServerItem(
            id: 'plain',
            config: plainLink,
            type: ServerItemType.subscription,
            subscriptionId: 's',
          ),
        ],
        const AppSettings(),
        resolvedIps: const {'auto': '198.51.100.1', 'plain': '198.51.100.99'},
        onResult: emitted.add,
      );

      expect(results.firstWhere((r) => r.serverId == 'auto').success, isTrue);
      expect(emitted.where((r) => r.serverId == 'auto').map((r) => r.success), [
        true,
      ]);
      expect(calls, [
        ['auto', 'plain'],
        ['auto#1', 'auto#2'],
      ]);
    },
  );
}

class _BalancerProbeBackend extends FakeTunnelBackend {
  _BalancerProbeBackend({
    required this.aliveOutboundPrefixes,
    required this.onMultiCall,
    this.latencyByTag = const {},
  });

  final Set<String> aliveOutboundPrefixes;
  final void Function(List<String> probeIds) onMultiCall;
  final Map<String, int> latencyByTag;
  final tried = <String>[];

  int? _latency(String tag) {
    tried.add(tag);
    return aliveOutboundPrefixes.contains(tag) ? latencyByTag[tag] ?? 55 : null;
  }

  @override
  Future<List<ServerSpeedTestResult>> xraySpeedTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String downloadUrl = kDefaultSpeedTestUrl,
    int timeoutMs = 20000,
  }) async => items.map((item) {
    final rules = jsonDecode(item.$2)['routing']['rules'] as List;
    final alive = _latency(rules.last['outboundTag'] as String) != null;
    return (
      id: item.$1,
      success: alive,
      kbps: alive ? 1000 : null,
      error: alive ? '' : 'Timeout',
    );
  }).toList();

  @override
  Future<List<_Probe>> xrayUrlTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
  }) async => items.map((item) {
    final rules = jsonDecode(item.$2)['routing']['rules'] as List;
    final latency = _latency(rules.last['outboundTag'] as String);
    final alive = latency != null;
    return (
      id: item.$1,
      success: alive,
      latencyMs: latency,
      error: alive ? '' : 'Timeout',
      httpStatus: alive ? 204 : null,
    );
  }).toList();

  @override
  Future<List<_Probe>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    UrlTestProgress? onEach,
  }) async {
    onMultiCall([for (final p in probes) p.$1]);
    final decoded = jsonDecode(config) as Map<String, dynamic>;
    final inbounds = (decoded['inbounds'] as List).cast<Map<String, dynamic>>();
    final rules = ((decoded['routing'] as Map)['rules'] as List)
        .cast<Map<String, dynamic>>();
    final tagByPort = <int, String>{
      for (final i in inbounds) i['port'] as int: i['tag'] as String,
    };

    final out = <_Probe>[];
    for (final (id, port) in probes) {
      final inTag = tagByPort[port];
      final catchAll = rules.lastWhere(
        (r) =>
            (r['inboundTag'] as List?)?.contains(inTag) == true &&
            r['network'] == 'tcp,udp',
      );
      final outTag = catchAll['outboundTag'] as String;
      final latency = _latency(outTag.replaceFirst(RegExp(r'-\d+$'), ''));
      final alive = latency != null;
      final probe = (
        id: id,
        success: alive,
        latencyMs: latency,
        error: alive ? '' : 'Timeout',
        httpStatus: alive ? 204 : null,
      );
      onEach?.call(probe);
      out.add(probe);
    }
    return out;
  }
}
