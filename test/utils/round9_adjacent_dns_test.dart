import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

const _vless =
    'vless://uuid@de.example.com:443?security=reality&pbk=pub&sid=aa&fp=chrome&sni=de.example.com&type=tcp#DE';

void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  test('FakeDNS keeps geosite:private above FakeIP-filtered general DoH', () {
    final settings = const AppSettings().copyWith(fakeIp: true);
    final config =
        jsonDecode(
              ConfigGeneratorV2.generateConfig(
                _vless,
                settings,
                nativeTunInbound: true,
              ),
            )
            as Map<String, dynamic>;
    final servers = ((config['dns'] as Map<String, dynamic>)['servers'] as List)
        .cast<Map<String, dynamic>>();

    final privateIdx = servers.indexWhere(
      (s) =>
          s['address'] == 'localhost' &&
          (s['domains'] as List?)?.contains('geosite:private') == true,
    );
    final filterIdx = servers.indexWhere(
      (s) =>
          s['address'].toString().startsWith('https://') &&
          (s['domains'] as List?)?.isNotEmpty == true,
    );

    expect(privateIdx, isNonNegative);
    expect(filterIdx, isNonNegative);
    expect(privateIdx, lessThan(filterIdx));
  });

  test('single app-lifted VPN domain gets routed DNS when rest is direct', () {
    final settings = const AppSettings().copyWith(finalOutbound: 'direct');
    final config =
        jsonDecode(
              ConfigGeneratorV2.generateConfig(
                _vless,
                settings,
                nativeTunInbound: true,
                appRoutes: const [
                  RouteAppRules(
                    tag: 'app-0',
                    apps: ['org.example.browser'],
                    target: RouteTarget.vpn,
                    entries: 'remote.example.org',
                  ),
                ],
              ),
            )
            as Map<String, dynamic>;
    final servers = ((config['dns'] as Map<String, dynamic>)['servers'] as List)
        .cast<Map<String, dynamic>>();

    final lifted = servers.where(
      (s) =>
          s['tag'] == 'keq-dns-lifted' &&
          (s['domains'] as List?)?.contains('domain:remote.example.org') ==
              true,
    );
    expect(lifted, isNotEmpty);
  });
}
