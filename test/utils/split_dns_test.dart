import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/desktop_tun.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

const _uuid = '00000000-0000-4000-8000-000000000000';
const _plainLink =
    'vless://$_uuid@198.51.100.10:443?type=tcp&security=tls&sni=nl.example#nl';
void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));
  group('Desktop TUN split tunneling DNS scoping and FakeIP safety', () {
    test(
      'Xray scopes pre-process tun-dns to virtual TUN DNS IPs and places tun-dns-any after process rules',
      () {
        final xray =
            jsonDecode(
                  ConfigGeneratorV2.generateConfig(
                    _plainLink,
                    const AppSettings(),
                    desktopTun: const DesktopTunOptions(
                      windows: false,
                      macos: true,
                      mtu: 1500,
                      routingMode: AppRoutingMode.allExceptSelected,
                      managedProcessNames: ['/Applications/Game.app'],
                      appProcessName: 'keqdroid',
                    ),
                  ),
                )
                as Map<String, dynamic>;
        final rules = ((xray['routing'] as Map)['rules'] as List)
            .cast<Map<String, dynamic>>();
        final tunDnsIdx = rules.indexWhere((r) => r['ruleTag'] == 'tun-dns');
        final excludedIdx = rules.indexWhere(
          (r) => r['ruleTag'] == 'tun-excluded',
        );
        final tunDnsAnyIdx = rules.indexWhere(
          (r) => r['ruleTag'] == 'tun-dns-any',
        );
        expect(tunDnsIdx, 0);
        expect(rules[tunDnsIdx]['ip'], contains('172.19.0.1/32'));
        expect(excludedIdx, greaterThan(tunDnsIdx));
        expect(tunDnsAnyIdx, greaterThan(excludedIdx));
      },
    );

    test('Mihomo оставляет Fake IP и обрабатывает DNS после исключений', () {
      final mihomo = MihomoConfigGen.build(
        _plainLink,
        const AppSettings(fakeIp: true),
        socksPort: 2080,
        tun: const MihomoTunOptions(
          device: 'utun99',
          stack: 'gvisor',
          macos: true,
        ),
        routingMode: AppRoutingMode.allExceptSelected,
        managedProcessNames: const ['/Applications/Game.app'],
        appProcessName: 'keqdroid',
        macos: true,
      );
      expect((mihomo['dns'] as Map)['enhanced-mode'], 'fake-ip');
      expect((mihomo['tun'] as Map)['dns-hijack'], isEmpty);
      final rules = (mihomo['rules'] as List).cast<String>();
      final dns = rules.indexWhere(
        (r) => r.contains('DST-PORT,53)') && r.endsWith(',keq-tun-dns'),
      );
      expect(dns, greaterThan(rules.indexWhere((r) => r.contains('Game'))));
      expect(
        (mihomo['proxies'] as List).any(
          (item) => item['type'] == 'dns' && item['name'] == 'keq-tun-dns',
        ),
        isTrue,
      );
    });
  });

  test(
    'в режиме только выбранных DNS неизвестного процесса остаётся внутри TUN',
    () {
      const settings = AppSettings(fakeIp: true);
      final x =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _plainLink,
                  settings,
                  desktopTun: const DesktopTunOptions(
                    windows: false,
                    mtu: 1500,
                    routingMode: AppRoutingMode.onlySelected,
                    managedProcessNames: ['browser'],
                  ),
                ),
              )
              as Map<String, dynamic>;
      final rules = (x['routing'] as Map)['rules'] as List;
      expect(rules.first['ruleTag'], 'tun-dns');
      expect(rules.first['ip'], isNull);
      expect(x['fakedns'], isNotEmpty);
      final m = MihomoConfigGen.build(
        _plainLink,
        settings,
        socksPort: 2080,
        tun: const MihomoTunOptions(device: 'tun-keqdis', stack: 'gvisor'),
        routingMode: AppRoutingMode.onlySelected,
        managedProcessNames: const ['browser'],
      );
      expect((m['tun'] as Map)['dns-hijack'], isNotEmpty);
      expect((m['dns'] as Map)['enhanced-mode'], 'fake-ip');
    },
  );
  for (final group in [true, false]) {
    test('своё имя DNS не вытесняет ${group ? "группу" : "узел"} автора', () {
      const reserved = 'keq-tun-dns';
      final node = group ? 'NL' : reserved;
      final target = group ? reserved : 'Proxy';
      final yaml =
          '''
mode: rule
proxies:
  - name: "$node"
    type: trojan
    server: 198.51.100.23
    port: 443
    password: password
    sni: nl.example
proxy-groups:
  - name: "$target"
    type: select
    proxies: ["$node"]
rules:
  - MATCH,$target
''';
      final m = MihomoConfigGen.build(
        yaml,
        const AppSettings(fakeIp: true),
        socksPort: 2080,
        tun: const MihomoTunOptions(device: 'tun-keqdis', stack: 'gvisor'),
        routingMode: AppRoutingMode.allExceptSelected,
        managedProcessNames: const ['browser'],
      );
      final proxies = (m['proxies'] as List).cast<Map<dynamic, dynamic>>();
      final dnsName = proxies.singleWhere((p) => p['type'] == 'dns')['name'];
      expect(dnsName, isNot(reserved));
      expect(proxies.singleWhere((p) => p['type'] == 'trojan')['name'], node);
      final groups = (m['proxy-groups'] as List).cast<Map<dynamic, dynamic>>();
      expect(
        groups.singleWhere((g) => g['name'] == target)['proxies'],
        contains(node),
      );
      expect(
        m['rules'],
        contains('AND,((IN-TYPE,TUN),(DST-PORT,53)),$dnsName'),
      );
      expect(m['rules'], contains('MATCH,$target'));
    });
  }
}
