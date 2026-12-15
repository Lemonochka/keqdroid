import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/mihomo_dns_policy.dart';
import 'package:keqdroid/utils/rule_lists.dart';

void main() {
  const local = [
    'https://1.1.1.1/dns-query#DIRECT',
    'https://8.8.8.8/dns-query#DIRECT',
  ];
  const remote = [
    'https://1.1.1.1/dns-query#proxy',
    'https://8.8.8.8/dns-query#proxy',
  ];
  const empty = AppSettings(directRules: '');
  RouteAppRules place(String text, RouteTarget target, {String tag = 'r'}) =>
      RouteAppRules(
        tag: tag,
        apps: const [],
        target: target,
        ownOrder: true,
        entries: text,
      );

  test('normal ingress uses explicit DIRECT for domains, not IP or regex', () {
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(
        directRules:
            'geosite:category-ru,geosite:reddit,full:exact.test,'
            'domain:zone.test,bare.test,geoip:ru,192.0.2.0/24,regexp:^www',
      ),
      androidTun: true,
      ruleLists: const RuleListDomains(direct: ['listed.test']),
      systemDirectFallback: true,
    );
    expect(dns['nameserver-policy'], {
      'geosite:category-ru': local,
      'geosite:reddit': local,
      'exact.test': local,
      '+.zone.test': local,
      '+.bare.test': local,
      'rule-set:keq-list-direct': local,
    });
    expect(dns['direct-nameserver'], [
      'https://1.1.1.1/dns-query',
      'https://8.8.8.8/dns-query',
    ]);
    expect(dns['respect-rules'], true);
    expect(dns['enhanced-mode'], 'normal');
  });

  test('higher VPN exact root or suffix beats broad DIRECT trie inserts', () {
    final dns = MihomoConfigGen.buildDns(
      empty,
      appRoutes: [
        place('full:exact.test,protected.test', RouteTarget.vpn),
        place('exact.test,kid.protected.test,test', RouteTarget.direct),
      ],
    );
    expect(dns['nameserver-policy'], {
      'exact.test': remote,
      '+.protected.test': remote,
      '.exact.test': local,
      '+.test': local,
    });
  });

  test('no inferred direct under unrepresentable higher VPN rule', () {
    for (final higher in [
      place('regexp:^vpn', RouteTarget.vpn),
      place('geosite:private', RouteTarget.server),
      place('geoip:ru', RouteTarget.vpn),
    ]) {
      final dns = MihomoConfigGen.buildDns(
        empty,
        appRoutes: [higher, place('test', RouteTarget.direct)],
      );
      expect(dns.containsKey('nameserver-policy'), false);
    }
  });

  test('per-app all-traffic VPN keeps direct site splits alive, while per-app VPN sites lift to remote', () {
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(directRules: 'geosite:category-ru,geosite:reddit,ru.test'),
      androidTun: true,
      appRoutes: const [
        RouteAppRules(
          tag: 'metrolist',
          apps: ['com.metrolist.music'],
          allTraffic: true,
          target: RouteTarget.vpn,
        ),
        RouteAppRules(
          tag: 'mlbb',
          apps: ['com.mobile.legends'],
          allTraffic: true,
          target: RouteTarget.direct,
        ),
        RouteAppRules(
          tag: 'browser-secret',
          apps: ['com.android.chrome'],
          entries: 'secret.ru.test',
          target: RouteTarget.vpn,
        ),
      ],
    );
    expect(dns['nameserver-policy'], {
      '+.secret.ru.test': remote,
      'geosite:category-ru': local,
      'geosite:reddit': local,
      '+.ru.test': local,
    });
  });

  test('port/app-specific direct never authorizes global DNS', () {
    final dns = MihomoConfigGen.buildDns(
      empty,
      appRoutes: const [
        RouteAppRules(
          tag: 'direct',
          apps: ['app'],
          target: RouteTarget.direct,
          allTraffic: true,
        ),
        RouteAppRules(
          tag: 'port',
          apps: [],
          target: RouteTarget.direct,
          ownOrder: true,
          entries: 'test',
          ports: [(123, 123)],
        ),
      ],
    );
    expect(dns.containsKey('nameserver-policy'), false);
  });

  test('explicit user policy before direct, split switch and fake-IP', () {
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(
        directRules: 'test',
        xrayCore: XrayCoreSettings(dnsPolicy: 'test https://9.9.9.9/dns-query'),
      ),
      fakeIp: true,
    );
    expect(dns['nameserver-policy'], {
      'test': ['https://9.9.9.9/dns-query'],
      '.test': local,
    });
    expect(dns['enhanced-mode'], 'fake-ip');
    final off = MihomoConfigGen.buildDns(
      const AppSettings(
        xrayCore: XrayCoreSettings(dnsSplitDirectDomains: false),
      ),
    );
    expect(off.containsKey('nameserver-policy'), false);
  });

  test('custom resolver #1 never reaches ordinary pool after split', () {
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(
        directRules: 'test',
        xrayCore: XrayCoreSettings(
          dnsUseCustom: true,
          dnsServers: 'localhost\nhttps://9.9.9.9/dns-query',
        ),
      ),
    );
    expect(dns['nameserver-policy'], {
      '+.test': ['system'],
    });
    expect(dns['nameserver'], ['https://9.9.9.9/dns-query']);
    expect(pinMihomoDns('dhcp://eth0', 'DIRECT'), 'dhcp://eth0');
    expect(
      pinMihomoDns('2001:4860:4860::8888', 'DIRECT'),
      '[2001:4860:4860::8888]#DIRECT',
    );
    for (final localOnly in ['system', 'dhcp://eth0', '1.1.1.1#DIRECT']) {
      expect(pinMihomoDns(localOnly, 'proxy'), null);
    }
  });

  test(
    'provider DNS stays intact unless ignoreProviderDns; mergeMihomoDnsPolicy preserves trie precedence',
    () {
      final profile = CustomClashConfig.tryParse(
        jsonEncode({
          'proxies': [
            {
              'name': 'edge',
              'type': 'socks5',
              'server': '192.0.2.3',
              'port': 8888,
            },
          ],
          'rules': ['MATCH,edge'],
          'dns': {
            'enable': true,
            'listen': ':53',
            'nameserver': ['https://9.9.9.9/dns-query'],
            'nameserver-policy': {
              '+.protected.test': 'https://9.9.9.9/dns-query#edge',
            },
          },
        }),
      )!;
      final generated = MihomoConfigGen.buildDns(
        const AppSettings(directRules: 'kid.protected.test,test'),
        provider: profile,
      );
      final session = profile.buildSessionConfig(
        inbound: {},
        sniffer: {},
        logLevel: 'silent',
        dns: generated,
      );
      expect(session['dns'], {
        'enable': true,
        'nameserver': ['https://9.9.9.9/dns-query'],
        'nameserver-policy': {
          '+.protected.test': 'https://9.9.9.9/dns-query#edge',
        },
      });
      expect(profile.map['dns']['listen'], ':53');

      final mergedPolicy = mergeMihomoDnsPolicy(
        {'+.protected.test': 'https://9.9.9.9/dns-query#edge'},
        (generated['nameserver-policy'] as Map<dynamic, dynamic>),
      );
      expect(mergedPolicy, {
        '+.protected.test': 'https://9.9.9.9/dns-query#edge',
        '+.test': local,
      });
    },
  );

  test('custom resolver #1 stays scoped to direct policy and out of main', () {
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(
        directRules: 'test',
        xrayCore: XrayCoreSettings(
          dnsUseCustom: true,
          dnsServers: 'localhost\nhttps://9.9.9.9/dns-query',
        ),
      ),
      appRoutes: const [
        RouteAppRules(
          tag: 'vpn',
          apps: ['a'],
          target: RouteTarget.vpn,
          allTraffic: true,
        ),
      ],
    );
    expect(dns['nameserver-policy'], {
      '+.test': ['system'],
    });
    expect(dns['nameserver'], ['https://9.9.9.9/dns-query']);
  });

  test('do not infer a local policy below an earlier provider proxy route', () {
    final profile = CustomClashConfig.tryParse(
      jsonEncode({
        'proxies': [
          {
            'name': 'edge',
            'type': 'socks5',
            'server': '192.0.2.3',
            'port': 8888,
          },
        ],
        'rules': ['DOMAIN-SUFFIX,protected.test,edge', 'MATCH,edge'],
        'dns': {
          'enable': true,
          'nameserver': ['https://9.9.9.9/dns-query'],
        },
      }),
    )!;
    final dns = MihomoConfigGen.buildDns(
      const AppSettings(directRules: 'test'),
      provider: profile,
    );
    expect(dns.containsKey('nameserver-policy'), false);
  });
}
