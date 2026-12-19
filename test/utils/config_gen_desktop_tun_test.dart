import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/desktop_tun.dart';
import 'package:keqdroid/utils/proxy_chain.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

// TUN на ПК держит сам xray. Здесь то, что раньше решал sing-box перед
// xray: кто идёт мимо туннеля, куда девается IPv6, как ведут себя режимы
// сплита. Порядок правил целиком фиксируют голдены vless-desktop-tun-*.
const _link =
    'vless://00000000-0000-4000-8000-000000000000@198.51.100.40:443'
    '?type=tcp&security=tls&sni=pc.example#pc';

Map<String, dynamic> _config(
  DesktopTunOptions tun, {
  AppSettings settings = const AppSettings(),
  String input = _link,
  List<RouteAppRules> appRoutes = const [],
}) {
  Socks5Credentials().init('u', 'p');
  return jsonDecode(
        ConfigGeneratorV2.generateConfig(
          input,
          settings,
          desktopTun: tun,
          appRoutes: appRoutes,
        ),
      )
      as Map<String, dynamic>;
}

List<Map<String, dynamic>> _rules(Map<String, dynamic> config) =>
    ((config['routing'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic>? _rule(Map<String, dynamic> config, String tag) {
  for (final rule in _rules(config)) {
    if (rule['ruleTag'] == tag) return rule;
  }
  return null;
}

Map<String, dynamic> _tunSettings(Map<String, dynamic> config) =>
    ((config['inbounds'] as List).first as Map)['settings']
        as Map<String, dynamic>;

const _windows = DesktopTunOptions(windows: true, mtu: 9000);
const _linux = DesktopTunOptions(windows: false, mtu: 9000);

void main() {
  test('своё приложение и ядра замера мимо туннеля, только из TUN', () {
    final own = _rule(
      _config(
        const DesktopTunOptions(
          windows: true,
          mtu: 9000,
          appProcessName: 'keqdroid.exe',
        ),
      ),
      'tun-own',
    )!;
    expect(own['inboundTag'], ['tun-in']);
    expect(own['process'], ['keqdroid.exe', 'xray', 'mihomo']);
    expect(own['outboundTag'], 'direct');
  });

  test('DNS любой программы перехватывается раньше правил по процессам', () {
    final rules = _rules(_config(_windows));
    final dns = rules.indexWhere((r) => r['ruleTag'] == 'tun-dns');
    final own = rules.indexWhere((r) => r['ruleTag'] == 'tun-own');
    expect(dns, 0);
    expect(own, greaterThan(dns));
  });

  test('чужие VPN-клиенты мимо туннеля только в режиме весь трафик', () {
    expect(
      _rule(_config(_windows), 'tun-other-vpn')!['process'],
      contains('openvpn-gui'),
    );
    expect(
      _rule(_config(_linux), 'tun-other-vpn')!['process'],
      isNot(contains('openvpn-gui')),
    );
    expect(
      _rule(
        _config(
          const DesktopTunOptions(
            windows: true,
            mtu: 9000,
            routingMode: AppRoutingMode.allExceptSelected,
            managedProcessNames: ['steam.exe'],
          ),
        ),
        'tun-other-vpn',
      ),
      isNull,
    );
  });

  test('только выбранные: невыбранные одним правилом с отрицанием', () {
    final config = _config(
      const DesktopTunOptions(
        windows: true,
        mtu: 9000,
        routingMode: AppRoutingMode.onlySelected,
        managedProcessNames: ['firefox.exe', r'C:\Apps\chat.exe', '  '],
      ),
    );
    expect(_rule(config, 'tun-unselected')!['process'], [
      '!firefox.exe',
      r'!C:\Apps\chat.exe',
    ]);
    // финал остаётся настройкой Всё остальное: выбранные идут по всем правилам
    expect(_rules(config).last['outboundTag'], 'proxy');
  });

  test(
    'только выбранные без единого имени: остальное напрямую, как у mihomo',
    () {
      final rules = _rules(
        _config(
          const DesktopTunOptions(
            windows: true,
            mtu: 9000,
            routingMode: AppRoutingMode.onlySelected,
            managedProcessNames: [''],
          ),
        ),
      );
      final catchAll = rules[rules.length - 2];
      expect(catchAll['ruleTag'], 'tun-unselected');
      expect(catchAll['inboundTag'], ['tun-in']);
      expect(catchAll['outboundTag'], 'direct');
      expect(catchAll.containsKey('process'), isFalse);
    },
  );

  test('кроме выбранных: выбранные напрямую', () {
    final rule = _rule(
      _config(
        const DesktopTunOptions(
          windows: false,
          mtu: 9000,
          routingMode: AppRoutingMode.allExceptSelected,
          managedProcessNames: ['steam', '/opt/game/game'],
        ),
      ),
      'tun-excluded',
    )!;
    expect(rule['process'], ['steam', '/opt/game/game']);
    expect(rule['outboundTag'], 'direct');
  });

  test('IPv6 закрывается выше маршрутов и приватных диапазонов, но после DNS и сплита', () {
    final rules = _rules(
      _config(
        const DesktopTunOptions(
          windows: true,
          mtu: 9000,
          captureIpv6: true,
          routingMode: AppRoutingMode.allExceptSelected,
          managedProcessNames: ['steam.exe'],
        ),
        settings: const AppSettings(directRules: 'ru'),
      ),
    );
    final dnsIdx = rules.indexWhere((r) => r['ruleTag'] == 'tun-dns');
    final ownIdx = rules.indexWhere((r) => r['ruleTag'] == 'tun-own');
    final exclIdx = rules.indexWhere((r) => r['ruleTag'] == 'tun-excluded');
    final ipv6Idx = rules.indexWhere((r) => r['ruleTag'] == 'tun-ipv6');
    final directIdx = rules.indexWhere((r) => r['ruleTag'] == 'direct-domains');
    final privateIdx = rules.indexWhere((r) => r['ruleTag'] == 'direct-private');
    expect(ipv6Idx, greaterThan(dnsIdx));
    expect(ipv6Idx, greaterThan(ownIdx));
    expect(ipv6Idx, greaterThan(exclIdx));
    expect(ipv6Idx, lessThan(directIdx));
    expect(ipv6Idx, lessThan(privateIdx));
    final ipv6 = rules[ipv6Idx];
    expect(
      ipv6['ruleTag'],
      'tun-ipv6',
      reason: 'по этому тегу ядро отвечает сбросом до рукопожатия',
    );
    expect(ipv6['ip'], ['::/0']);
    expect(ipv6['inboundTag'], ['tun-in']);
    expect(ipv6['outboundTag'], 'block');
    expect(_rule(_config(_windows), 'tun-ipv6'), isNull);
  });

  test('без захвата IPv6 на адаптере нет IPv6-адреса и маршрута', () {
    final settings = _tunSettings(_config(_windows));
    expect(settings['gateway'], [kTunInterfacePrefix]);
    expect(settings['autoSystemRoutingTable'], ['0.0.0.0/0']);
  });

  test('на Linux маршрут по умолчанию в таблицу ядра, без DNS и WFP', () {
    final settings = _tunSettings(
      _config(
        const DesktopTunOptions(windows: false, mtu: 1500, strictRoute: true),
      ),
    );
    expect(settings['autoSystemRoutingTable'], ['0.0.0.0/0']);
    expect(settings.containsKey('dns'), isFalse);
    expect(settings.containsKey('autoSystemWfpBlockLeak'), isFalse);
    expect(settings['mtu'], 1500);
  });

  test('строгий маршрут на Windows закрывает DNS и семейство без маршрута', () {
    final strict = _tunSettings(
      _config(
        const DesktopTunOptions(windows: true, mtu: 9000, strictRoute: true),
      ),
    );
    expect(strict['dns'], [kTunDnsAddress]);
    expect(strict['autoSystemWfpBlockLeak'], ['dns', 'misconfigtun']);
    expect(
      _tunSettings(_config(_windows)).containsKey('autoSystemWfpBlockLeak'),
      isFalse,
    );
  });

  test('без своих маршрутов ядро их не ставит и WFP не включает', () {
    final settings = _tunSettings(
      _config(
        const DesktopTunOptions(
          windows: true,
          mtu: 9000,
          autoRoute: false,
          strictRoute: true,
        ),
      ),
    );
    expect(settings.containsKey('autoSystemRoutingTable'), isFalse);
    expect(settings.containsKey('autoSystemWfpBlockLeak'), isFalse);
    expect(settings['autoOutboundsInterface'], 'auto');
  });

  test('таймаут UDP по умолчанию не пишет политику', () {
    expect(_config(_windows).containsKey('policy'), isFalse);
  });

  test('свой таймаут UDP: уровень 1 со всеми четырьмя таймаутами', () {
    final config = _config(
      const DesktopTunOptions(windows: true, mtu: 9000, udpTimeoutSec: 60),
    );
    // одно поле обнулило бы остальные: ToCorePolicy берёт все четыре
    expect((config['policy'] as Map)['levels'], {
      '1': {
        'handshake': 60,
        'connIdle': 60,
        'uplinkOnly': 1,
        'downlinkOnly': 1,
      },
    });
  });

  test('маршруты по приложениям работают в TUN на ПК', () {
    final config = _config(
      _windows,
      appRoutes: const [
        RouteAppRules(
          tag: 'keq-app-0',
          apps: ['discord.exe'],
          target: RouteTarget.direct,
          allTraffic: true,
        ),
      ],
    );
    final rule = _rule(config, 'keq-app-0')!;
    expect(rule['process'], ['discord.exe']);
    expect(rule['inboundTag'], ['tun-in']);
  });

  test('Fake IP включается и на ПК', () {
    final config = _config(_windows, settings: const AppSettings(fakeIp: true));
    expect(config.containsKey('fakedns'), isTrue);
  });

  test('цепочка получает те же правила TUN', () {
    final chain = const ProxyChainConfig(
      name: 'chain',
      hops: [
        ProxyChainHop(config: _link),
        ProxyChainHop(
          config:
              'vless://00000000-0000-4000-8000-000000000000'
              '@198.51.100.41:443?type=tcp&security=tls&sni=b.example#b',
        ),
      ],
    ).encode();
    final config = _config(_windows, input: chain);
    expect(_rule(config, 'tun-own'), isNotNull);
    expect(_tunSettings(config)['name'], kTunInterfaceName);
  });

  test(
    'готовый конфиг со своим fakedns в TUN перехватывает только tun-in и включает fakedns в снифере',
    () {
      final config = _config(
        _windows,
        input: jsonEncode({
          'fakedns': [
            {'ipPool': '198.18.0.0/15', 'poolSize': 65535},
          ],
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': {
                'address': '198.51.100.42',
                'port': 443,
                'id': '00000000-0000-4000-8000-000000000000',
                'encryption': 'none',
              },
            },
          ],
        }),
      );
      expect(_rule(config, 'tun-dns'), isNotNull);
      expect(_rule(config, 'dns-out')!['inboundTag'], ['tun-in']);
      expect(_rule(config, 'tun-own'), isNotNull);
      final tunInbound = (config['inbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((i) => i['tag'] == 'tun-in');
      expect(
        (tunInbound['sniffing'] as Map)['destOverride'],
        contains('fakedns'),
      );
    },
  );

  test('готовый конфиг с catch-all автора всё равно несёт правило tun-ipv6', () {
    // ядро применяет правило по тегу отдельно от остальных, поэтому общий catch-all провайдера сброс не отменяет
    final config = _config(
      const DesktopTunOptions(windows: true, mtu: 9000, captureIpv6: true),
      input: jsonEncode({
        'outbounds': [
          {
            'tag': 'auto-5',
            'protocol': 'vless',
            'settings': {
              'address': '198.51.100.43',
              'port': 443,
              'id': '00000000-0000-4000-8000-000000000000',
              'encryption': 'none',
            },
          },
        ],
        'routing': {
          'rules': [
            {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'auto-5'},
          ],
        },
      }),
    );
    final ipv6 = _rule(config, 'tun-ipv6')!;
    expect(ipv6['inboundTag'], ['tun-in']);
    expect(ipv6['ip'], ['::/0']);
    expect(_tunSettings(config)['autoSystemRoutingTable'], [
      '0.0.0.0/0',
      '::/0',
    ]);
  });

  test('авторский ruleTag tun-ipv6 переименовывается и не перехватывает системный сброс', () {
    final config = _config(
      const DesktopTunOptions(windows: true, mtu: 9000, captureIpv6: true),
      input: jsonEncode({
        'outbounds': [
          {
            'tag': 'auto-5',
            'protocol': 'vless',
            'settings': {
              'address': '198.51.100.43',
              'port': 443,
              'id': '00000000-0000-4000-8000-000000000000',
              'encryption': 'none',
            },
          },
        ],
        'routing': {
          'rules': [
            {
              'type': 'field',
              'ruleTag': 'tun-ipv6',
              'ip': ['198.51.100.99/32'],
              'outboundTag': 'auto-5',
            },
          ],
        },
      }),
    );
    final rules = _rules(config);
    final matches = rules.where((r) => r['ruleTag'] == 'tun-ipv6').toList();
    expect(matches, hasLength(1));
    expect(matches.single['outboundTag'], 'keq-block');
    expect(
      rules.any(
        (r) =>
            r['ruleTag'] == 'author-tun-ipv6' && r['outboundTag'] == 'auto-5',
      ),
      isTrue,
    );
    expect(
      rules.indexWhere((r) => r['ruleTag'] == 'tun-ipv6'),
      lessThan(rules.indexWhere((r) => r['ruleTag'] == 'author-tun-ipv6')),
    );
  });

  group('IPv6 через VPN', () {
    test('TUN берёт IPv6, а правила tun-ipv6 нет: ядро его не сбросит', () {
      final config = _config(
        const DesktopTunOptions(
          windows: true,
          mtu: 9000,
          captureIpv6: true,
          passIpv6: true,
        ),
      );
      expect(_rule(config, 'tun-ipv6'), isNull);
      final tun = _tunSettings(config);
      expect(tun['gateway'], contains(kTunInterfaceIpv6Prefix));
      expect(tun['autoSystemRoutingTable'], ['0.0.0.0/0', '::/0']);
    });

    test('без захвата пропускать нечего, конфиг как без IPv6', () {
      final passed = _config(
        const DesktopTunOptions(windows: true, mtu: 9000, passIpv6: true),
      );
      expect(passed, _config(_windows));
    });

    test(
      'на Android адрес IPv6 в конфиге для VpnService, и только по флагу',
      () {
        Map<String, dynamic> androidTun({required bool ipv6}) {
          Socks5Credentials().init('u', 'p');
          final config =
              jsonDecode(
                    ConfigGeneratorV2.generateConfig(
                      _link,
                      const AppSettings(),
                      nativeTunInbound: true,
                      nativeTunIpv6: ipv6,
                    ),
                  )
                  as Map<String, dynamic>;
          return ((config['inbounds'] as List)
                  .cast<Map<String, dynamic>>()
                  .firstWhere((i) => i['tag'] == 'tun-in'))['settings']
              as Map<String, dynamic>;
        }

        expect(androidTun(ipv6: true)['gateway'], [kTunInterfaceIpv6Prefix]);
        expect(androidTun(ipv6: false).containsKey('gateway'), isFalse);
      },
    );

    test('флаг Android на ПК ничего не меняет', () {
      Socks5Credentials().init('u', 'p');
      final config =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _link,
                  const AppSettings(),
                  desktopTun: _windows,
                  nativeTunIpv6: true,
                ),
              )
              as Map<String, dynamic>;
      expect(config, _config(_windows));
    });

    test('на macOS TUN берёт utun99 и отдаёт системному DNS адрес шлюза', () {
      final macos = _tunSettings(
        _config(
          const DesktopTunOptions(
            windows: false,
            macos: true,
            mtu: 9000,
            strictRoute: true,
          ),
        ),
      );
      expect(macos['name'], kMacosTunInterfaceName);
      // у utun на Darwin свой адрес 172.19.0.2 уходит в lo0, в туннель попадает только peer 172.19.0.1
      expect(macos['dns'], [kTunInterfaceAddress]);
      expect(macos['autoSystemRoutingTable'], ['0.0.0.0/0']);
      expect(macos.containsKey('autoSystemWfpBlockLeak'), isFalse);

      final manual = _tunSettings(
        _config(
          const DesktopTunOptions(
            windows: false,
            macos: true,
            mtu: 9000,
            autoRoute: false,
          ),
        ),
      );
      expect(manual.containsKey('dns'), isFalse);
      expect(manual.containsKey('autoSystemRoutingTable'), isFalse);
    });
  });
}
