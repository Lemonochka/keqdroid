import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/idn_punycode.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/routing_entry.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

const _uuid = '00000000-0000-4000-8000-000000000000';
const _plainLink =
    'vless://$_uuid@198.51.100.10:443?type=tcp&security=tls&sni=nl.example#nl';
void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));
  group('keyword:, ext:/ext-domain:/ext-ip: and RFC 3492 IDN Punycode', () {
    test(
      'encodeDomainToAscii encodes Cyrillic and internationalized domains per RFC 3492',
      () {
        expect(encodeDomainToAscii('рф'), 'xn--p1ai');
        expect(encodeDomainToAscii('сайт.рф'), 'xn--80aswg.xn--p1ai');
        expect(
          encodeDomainToAscii('президент.рф'),
          'xn--d1abbgf6aiiy.xn--p1ai',
        );
        expect(encodeDomainToAscii('München.de'), 'xn--mnchen-3ya.de');
        expect(encodeDomainToAscii('Example.COM'), 'example.com');
      },
    );

    test(
      'splitDomainsAndIps and splitGeoipTokens route ext-ip and ext:geoip.dat to IP rules',
      () {
        final split = splitDomainsAndIps(const [
          'keyword:tracker',
          'ext:geosite.dat:category-ru',
          'ext-domain:custom.dat:ads',
          'ext:geoip.dat:ru',
          'ext-ip:custom.dat:corp',
        ]);
        expect(split.domains, ['keyword:tracker', 'geosite:category-ru']);
        expect(split.ips, ['geoip:ru']);

        final geo = splitGeoipTokens(split.ips);
        expect(geo.geoipCodes, ['ru']);
        expect(geo.plainIps, isEmpty);
      },
    );

    test(
      'Xray and Mihomo generate valid rules for keyword:, ext: and Cyrillic .рф domains',
      () {
        const settings = AppSettings(
          directRules:
              'рф, сайт.рф, keyword:analytics, ext:geosite.dat:category-ru, ext:geoip.dat:ru, ext-ip:custom.dat:corp',
        );

        final xray =
            jsonDecode(ConfigGeneratorV2.generateConfig(_plainLink, settings))
                as Map<String, dynamic>;
        final xrayRules = ((xray['routing'] as Map)['rules'] as List)
            .cast<Map<String, dynamic>>();
        final directDomains =
            xrayRules.firstWhere(
                  (r) => r['ruleTag'] == 'direct-domains',
                )['domain']
                as List;
        expect(
          directDomains,
          containsAll([
            r'regexp:.*\.xn--p1ai$',
            'domain:xn--80aswg.xn--p1ai',
            'keyword:analytics',
            'geosite:category-ru',
          ]),
        );
        final directGeoip =
            xrayRules.firstWhere((r) => r['ruleTag'] == 'direct-geoip')['ip']
                as List;
        expect(directGeoip, contains('geoip:ru'));
        final directPriv =
            xrayRules.firstWhere((r) => r['ruleTag'] == 'direct-private')['ip']
                as List;
        expect(directPriv, isNot(contains('ext-ip:custom.dat:corp')));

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
      },
    );
  });
}
