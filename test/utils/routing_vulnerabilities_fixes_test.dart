import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/tunnel/connection_mode.dart';
import 'package:keqdroid/tunnel/macos_system_proxy.dart';
import 'package:keqdroid/tunnel/macos_tunnel_backend.dart';
import 'package:keqdroid/tunnel/tunnel_session_request.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/desktop_tun.dart';
import 'package:keqdroid/utils/idn_punycode.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/route_servers.dart';
import 'package:keqdroid/utils/routing_entry.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

import '../helpers/mihomo_rules_sim.dart';
import '../helpers/xray_rules_sim.dart';

const _uuid = '00000000-0000-4000-8000-000000000000';
const _visionLink =
    'vless://$_uuid@198.51.100.10:443?type=tcp&security=reality'
    '&sni=decoy.example&pbk=publickey&sid=aabb&fp=chrome'
    '&flow=xtls-rprx-vision#vision';
const _plainLink =
    'vless://$_uuid@198.51.100.10:443?type=tcp&security=tls&sni=nl.example#nl';
const _routeServer = RouteServerOutbound(
  serverId: 'de',
  tag: 'keq-srv-0',
  config: 'trojan://pw@de.example:443?security=tls&sni=de.example#DE',
  address: 'de.example',
  entries: '100.64.0.0/10, 9.9.9.9',
);

void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  group('1. Explicit private-subnet proxy/server/app rules override default private bypass', () {
    test('Xray and Mihomo route explicit corporate RFC1918/CGNAT ranges via proxy/server while keeping other LAN direct', () {
      const settings = AppSettings(
        directRules: '10.20.0.1',
        proxyRules: '10.20.0.0/16',
        finalOutbound: AppSettings.finalOutboundProxy,
      );

      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _plainLink,
                  settings,
                  routeServers: const [_routeServer],
                ),
              )
              as Map<String, dynamic>;
      // Explicit direct IP inside 10.20.0.0/16 stays direct
      expect(simulateXray(xray, const XrayConn(ip: '10.20.0.1')), 'direct');
      // Explicit proxy CIDR goes to proxy
      expect(simulateXray(xray, const XrayConn(ip: '10.20.0.50')), 'proxy');
      // Explicit routeServer CGNAT range goes to keq-srv-0
      expect(simulateXray(xray, const XrayConn(ip: '100.64.1.20')), 'keq-srv-0');
      // Other private LAN addresses remain direct
      expect(simulateXray(xray, const XrayConn(ip: '192.168.1.1')), 'direct');
      expect(simulateXray(xray, const XrayConn(ip: '10.99.0.1')), 'direct');

      final mihomo = MihomoConfigGen.build(
        _plainLink,
        settings,
        socksPort: 2080,
        routeServers: const [_routeServer],
      );
      expect(simulateMihomo(mihomo, const SimConn(ip: '10.20.0.1')), 'DIRECT');
      expect(
        simulateMihomo(mihomo, const SimConn(ip: '10.20.0.50')),
        MihomoConfigGen.proxyName,
      );
      expect(
        simulateMihomo(mihomo, const SimConn(ip: '100.64.1.20')),
        'keq-srv-0',
      );
      expect(
        simulateMihomo(mihomo, const SimConn(ip: '192.168.1.1')),
        'DIRECT',
      );
      expect(simulateMihomo(mihomo, const SimConn(ip: '10.99.0.1')), 'DIRECT');
    });

    test('App-specific route with explicit private IP takes precedence over app-private while allTraffic app route still protects LAN', () {
      final appRoutes = const [
        RouteAppRules(
          tag: 'keq-app-0',
          apps: ['/Applications/Work.app'],
          target: RouteTarget.vpn,
          entries: '10.50.0.0/16',
        ),
        RouteAppRules(
          tag: 'keq-app-1',
          apps: ['/Applications/All.app'],
          target: RouteTarget.server,
          serverTag: 'keq-srv-0',
          allTraffic: true,
        ),
      ];
      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _plainLink,
                  const AppSettings(),
                  desktopTun: const DesktopTunOptions(
                    windows: false,
                    macos: true,
                    mtu: 1500,
                    routingMode: AppRoutingMode.allProxy,
                    appProcessName: 'keqdroid',
                  ),
                  routeServers: const [_routeServer],
                  appRoutes: appRoutes,
                ),
              )
              as Map<String, dynamic>;
      final rules = ((xray['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      final workRuleIdx = rules.indexWhere(
        (r) => r['ruleTag'] == 'keq-app-0-ips',
      );
      final appPrivIdx = rules.indexWhere((r) => r['ruleTag'] == 'app-private');
      final allAppIdx = rules.indexWhere((r) => r['ruleTag'] == 'keq-app-1');
      expect(workRuleIdx, isNonNegative);
      expect(appPrivIdx, isNonNegative);
      expect(workRuleIdx, lessThan(appPrivIdx));
      expect(appPrivIdx, lessThan(allAppIdx));
    });
  });

  group('2. VLESS Vision block-quic preserves IPIfNonMatch 2nd pass for direct/route-server IPs', () {
    test('Xray and Mihomo allow QUIC to direct and route-server resolved IPs while blocking QUIC to proxy', () {
      const settings = AppSettings(
        directRules: '198.18.9.9',
        proxyRules: 'youtube.com',
        finalOutbound: AppSettings.finalOutboundProxy,
      );

      final xray =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  _visionLink,
                  settings,
                  routeServers: const [_routeServer],
                ),
              )
              as Map<String, dynamic>;
      expect((xray['routing'] as Map)['domainStrategy'], 'IPIfNonMatch');
      // Direct IP-matched domain over UDP/443 must reach direct on 2nd pass
      expect(
        simulateXray(
          xray,
          const XrayConn(
            host: 'direct-cdn.example',
            resolvesTo: '198.18.9.9',
            network: 'udp',
            port: 443,
          ),
        ),
        'direct',
      );
      // Route-server IP-matched domain over UDP/443 must reach keq-srv-0
      expect(
        simulateXray(
          xray,
          const XrayConn(
            host: 'alt-srv.example',
            resolvesTo: '9.9.9.9',
            network: 'udp',
            port: 443,
          ),
        ),
        'keq-srv-0',
      );
      // Proxy domain and default proxy destination over UDP/443 must be blocked
      expect(
        simulateXray(
          xray,
          const XrayConn(host: 'youtube.com', network: 'udp', port: 443),
        ),
        'block',
      );
      expect(
        simulateXray(
          xray,
          const XrayConn(
            host: 'other.example',
            resolvesTo: '93.184.216.34',
            network: 'udp',
            port: 443,
          ),
        ),
        'block',
      );

      final mihomo = MihomoConfigGen.build(
        _visionLink,
        settings,
        socksPort: 2080,
        routeServers: const [_routeServer],
      );
      expect(
        simulateMihomo(
          mihomo,
          const SimConn(
            host: 'direct-cdn.example',
            resolvesTo: '198.18.9.9',
            network: 'UDP',
            port: 443,
          ),
        ),
        'DIRECT',
      );
      expect(
        simulateMihomo(
          mihomo,
          const SimConn(
            host: 'alt-srv.example',
            resolvesTo: '9.9.9.9',
            network: 'UDP',
            port: 443,
          ),
        ),
        'keq-srv-0',
      );
      expect(
        simulateMihomo(
          mihomo,
          const SimConn(host: 'youtube.com', network: 'UDP', port: 443),
        ),
        'REJECT',
      );
      expect(
        simulateMihomo(
          mihomo,
          const SimConn(
            host: 'other.example',
            resolvesTo: '93.184.216.34',
            network: 'UDP',
            port: 443,
          ),
        ),
        'REJECT',
      );
    });
  });

  group('4. CustomXrayConfig respects routingDomainStrategy, hasUserIpRules and routeServer bootstrapDomains', () {
    const customJson = '''
{
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {"vnext": [{"address": "entry.example", "port": 443,
        "users": [{"id": "$_uuid", "encryption": "none"}]}]}
    },
    {"tag": "direct", "protocol": "freedom"}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": []
  }
}
''';

    test('lifts domainStrategy to IPIfNonMatch for user IP rules and adds routeServer address to bootstrap DNS', () {
      final cfg =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  customJson,
                  const AppSettings(
                    directRules: '198.18.9.9',
                    ignoreProviderRules: true,
                  ),
                  routeServers: const [_routeServer],
                ),
              )
              as Map<String, dynamic>;
      expect((cfg['routing'] as Map)['domainStrategy'], 'IPIfNonMatch');
      final rules = ((cfg['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      final finalRule = rules.firstWhere((r) => r['ruleTag'] == 'final');
      expect(finalRule['ip'], ['0.0.0.0/0', '::/0']);
      expect(jsonEncode(cfg['dns']), contains('full:de.example'));
    });

    test('applies explicit user routingDomainStrategy=IPOnDemand on custom Xray JSON', () {
      final cfg =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  customJson,
                  const AppSettings(
                    xrayCore: XrayCoreSettings(
                      routingDomainStrategy: 'IPOnDemand',
                    ),
                  ),
                ),
              )
              as Map<String, dynamic>;
      expect((cfg['routing'] as Map)['domainStrategy'], 'IPOnDemand');
    });
  });

  group('5. Desktop TUN split tunneling DNS scoping and FakeIP safety', () {
    test('Xray scopes pre-process tun-dns to virtual TUN DNS IPs and places tun-dns-any after process rules', () {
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
    });

    test('Mihomo disables fake-ip and omits any:53 hijack during desktop split tunneling', () {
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
      expect((mihomo['dns'] as Map)['enhanced-mode'], 'normal');
      expect((mihomo['tun'] as Map)['dns-hijack'], isEmpty);
    });
  });

  group('6. macOS Mihomo IPv6 private ranges, physical DNS change detection and compound system proxy bypass', () {
    test('Mihomo includes IPv6 private ranges (::1, fc00::/7, fe80::/10) as DIRECT no-resolve', () {
      final mihomo = MihomoConfigGen.build(
        _plainLink,
        const AppSettings(),
        socksPort: 2080,
      );
      final rules = (mihomo['rules'] as List).cast<String>();
      expect(
        rules,
        containsAll([
          'IP-CIDR6,::1/128,DIRECT,no-resolve',
          'IP-CIDR6,fc00::/7,DIRECT,no-resolve',
          'IP-CIDR6,fe80::/10,DIRECT,no-resolve',
        ]),
      );
    });

    test('MacosTunnelBackend.physicalDnsChanged detects Wi-Fi/network DNS switches accurately', () {
      expect(
        MacosTunnelBackend.physicalDnsChanged(
          const ['192.168.1.1'],
          const ['192.168.1.1'],
        ),
        isFalse,
      );
      expect(
        MacosTunnelBackend.physicalDnsChanged(
          const ['192.168.1.1'],
          const ['172.20.10.1'],
        ),
        isTrue,
      );
      expect(
        MacosTunnelBackend.physicalDnsChanged(
          const ['192.168.1.1'],
          const ['172.19.0.1'],
        ),
        isFalse,
      );
    });

    test('extractSystemProxyBypassConfig parses Mihomo SUB-RULE, AND, RULE-SET, IP-CIDR6 and DOMAIN-REGEX', () {
      final req = TunnelSessionRequest(
        mode: ConnectionMode.proxy,
        vpnBackend: VpnBackend.mihomo,
        xrayConfig: '{}',
        mihomoConfig: jsonEncode({
          'rule-providers': {
            'corp-list': {
              'type': 'inline',
              'behavior': 'domain',
              'payload': ['+.printer.local'],
            },
          },
          'sub-rules': {
            'proto-sub': ['IP-CIDR,10.30.0.0/16,proxy,no-resolve'],
          },
          'rules': [
            'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
            'IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
            'SUB-RULE,(NETWORK,tcp),proto-sub',
            'AND,((NETWORK,tcp),(IP-CIDR,192.168.50.0/24,no-resolve)),proxy',
            'RULE-SET,corp-list,proxy',
            'IP-CIDR6,fc00::/7,DIRECT,no-resolve',
            'MATCH,proxy',
          ],
        }),
      );
      final bypass = MacosTunnelBackend.extractSystemProxyBypassConfig(req);
      expect(bypass.bypassLan, isTrue);
      final domains = MacosSystemProxy.buildBypassDomains(
        bypassLan: bypass.bypassLan,
        proxiedEntries: bypass.proxiedEntries,
      );
      expect(domains, isNot(contains('10.0.0.0/8')));
      expect(domains, isNot(contains('192.168.0.0/16')));
      expect(domains, isNot(contains('*.local')));
      expect(domains, contains('172.16.0.0/12'));
    });
  });

  group('7 & 8. keyword:, ext:/ext-domain:/ext-ip: and RFC 3492 IDN Punycode', () {
    test('encodeDomainToAscii encodes Cyrillic and internationalized domains per RFC 3492', () {
      expect(encodeDomainToAscii('рф'), 'xn--p1ai');
      expect(encodeDomainToAscii('сайт.рф'), 'xn--80aswg.xn--p1ai');
      expect(encodeDomainToAscii('президент.рф'), 'xn--d1abbgf6aiiy.xn--p1ai');
      expect(encodeDomainToAscii('München.de'), 'xn--mnchen-3ya.de');
      expect(encodeDomainToAscii('Example.COM'), 'example.com');
    });

    test('splitDomainsAndIps and splitGeoipTokens route ext-ip and ext:geoip.dat to IP rules', () {
      final split = splitDomainsAndIps(const [
        'keyword:tracker',
        'ext:geosite.dat:category-ru',
        'ext-domain:custom.dat:ads',
        'ext:geoip.dat:ru',
        'ext-ip:custom.dat:corp',
      ]);
      expect(split.domains, [
        'keyword:tracker',
        'ext:geosite.dat:category-ru',
        'ext-domain:custom.dat:ads',
      ]);
      expect(split.ips, ['ext:geoip.dat:ru', 'ext-ip:custom.dat:corp']);

      final geo = splitGeoipTokens(split.ips);
      expect(geo.geoipCodes, ['ru']);
      expect(geo.plainIps, ['ext-ip:custom.dat:corp']);
    });

    test('Xray and Mihomo generate valid rules for keyword:, ext: and Cyrillic .рф domains', () {
      const settings = AppSettings(
        directRules:
            'рф, сайт.рф, keyword:analytics, ext:geosite.dat:category-ru, ext:geoip.dat:ru, ext-ip:custom.dat:corp',
      );

      final xray =
          jsonDecode(ConfigGeneratorV2.generateConfig(_plainLink, settings))
              as Map<String, dynamic>;
      final xrayRules = ((xray['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      final directDomains = xrayRules.firstWhere(
        (r) => r['ruleTag'] == 'direct-domains',
      )['domain'] as List;
      expect(
        directDomains,
        containsAll([
          r'regexp:.*\.xn--p1ai$',
          'domain:xn--80aswg.xn--p1ai',
          'keyword:analytics',
          'geosite:category-ru',
        ]),
      );
      final directGeoip = xrayRules.firstWhere(
        (r) => r['ruleTag'] == 'direct-geoip',
      )['ip'] as List;
      expect(directGeoip, contains('geoip:ru'));
      final directPriv = xrayRules.firstWhere(
        (r) => r['ruleTag'] == 'direct-private',
      )['ip'] as List;
      expect(directPriv, contains('ext-ip:custom.dat:corp'));

      final mihomo = MihomoConfigGen.build(
        _plainLink,
        settings,
        socksPort: 2080,
      );
      final mRules = (mihomo['rules'] as List).cast<String>();
      expect(
        mRules,
        containsAll([
          'DOMAIN-SUFFIX,xn--p1ai,DIRECT',
          'DOMAIN-SUFFIX,xn--80aswg.xn--p1ai,DIRECT',
          'DOMAIN-KEYWORD,analytics,DIRECT',
          'GEOSITE,category-ru,DIRECT',
          'GEOIP,ru,DIRECT,no-resolve',
        ]),
      );
      // Custom external .dat file is skipped in Mihomo rather than emitted as malformed IP-CIDR
      expect(mRules.any((r) => r.contains('ext-ip:custom.dat')), isFalse);
    });
  });
}
