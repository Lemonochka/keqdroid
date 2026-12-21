import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/desktop_tun.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/route_servers.dart';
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
  group(
    'Explicit private-subnet proxy/server/app rules override default private bypass',
    () {
      test(
        'Xray and Mihomo route explicit corporate RFC1918/CGNAT ranges via proxy/server while keeping other LAN direct',
        () {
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
          expect(
            simulateXray(xray, const XrayConn(ip: '100.64.1.20')),
            'keq-srv-0',
          );
          // Other private LAN addresses remain direct
          expect(
            simulateXray(xray, const XrayConn(ip: '192.168.1.1')),
            'direct',
          );
          expect(simulateXray(xray, const XrayConn(ip: '10.99.0.1')), 'direct');

          final mihomo = MihomoConfigGen.build(
            _plainLink,
            settings,
            socksPort: 2080,
            routeServers: const [_routeServer],
          );
          expect(
            simulateMihomo(mihomo, const SimConn(ip: '10.20.0.1')),
            'DIRECT',
          );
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
          expect(
            simulateMihomo(mihomo, const SimConn(ip: '10.99.0.1')),
            'DIRECT',
          );
        },
      );

      test(
        'App-specific route with explicit private IP takes precedence over app-private while allTraffic app route still protects LAN',
        () {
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
            (r) => r['ruleTag'] == 'lan-keq-app-0-ips',
          );
          final appPrivIdx = rules.indexWhere(
            (r) => r['ruleTag'] == 'app-private',
          );
          final allAppIdx = rules.indexWhere(
            (r) => r['ruleTag'] == 'keq-app-1',
          );
          expect(workRuleIdx, isNonNegative);
          expect(appPrivIdx, isNonNegative);
          expect(workRuleIdx, lessThan(appPrivIdx));
          expect(appPrivIdx, lessThan(allAppIdx));
        },
      );
    },
  );

  group(
    'VLESS Vision block-quic preserves IPIfNonMatch 2nd pass for direct/route-server IPs',
    () {
      test(
        'Xray and Mihomo allow QUIC to direct and route-server resolved IPs while blocking QUIC to proxy',
        () {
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
        },
      );
    },
  );

  group(
    'CustomXrayConfig respects routingDomainStrategy, hasUserIpRules and routeServer bootstrapDomains',
    () {
      const customJson =
          '''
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

      test(
        'lifts domainStrategy to IPIfNonMatch for user IP rules and adds routeServer address to bootstrap DNS',
        () {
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
        },
      );

      test(
        'applies explicit user routingDomainStrategy=IPOnDemand on custom Xray JSON',
        () {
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
        },
      );
    },
  );
  test(
    'общий маршрут вместе с корпоративным адресом оставляет остальную LAN напрямую',
    () {
      const settings = AppSettings(proxyRules: '10.20.1.1, 0.0.0.0/0');
      final x =
          jsonDecode(ConfigGeneratorV2.generateConfig(_plainLink, settings))
              as Map<String, dynamic>;
      final m = MihomoConfigGen.build(_plainLink, settings, socksPort: 2080);
      expect(simulateXray(x, const XrayConn(ip: '10.20.1.1')), 'proxy');
      expect(
        simulateMihomo(m, const SimConn(ip: '10.20.1.1')),
        MihomoConfigGen.proxyName,
      );
      expect(simulateXray(x, const XrayConn(ip: '10.20.1.2')), 'direct');
      expect(simulateMihomo(m, const SimConn(ip: '10.20.1.2')), 'DIRECT');
    },
  );
}
