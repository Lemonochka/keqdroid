import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/fake_ip.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

// Fake-ip на Android: TUN держит сам xray, подменный адрес отдаёт его
// fakedns, а обратно в домен его превращает снифер tun-инбаунда.
const _link =
    'vless://0e0f3003-f4d9-46ef-b0b5-79c4223caa6c@198.51.100.25:443'
    '?type=tcp&security=none#t';

Map<String, dynamic> _gen(
  String input,
  AppSettings settings, {
  bool nativeTun = true,
  bool nativeTunIpv6 = false,
}) =>
    jsonDecode(
          ConfigGeneratorV2.generateConfig(
            input,
            settings,
            nativeTunInbound: nativeTun,
            nativeTunIpv6: nativeTunIpv6,
          ),
        )
        as Map<String, dynamic>;

List<Object?> _servers(Map<String, dynamic> c) =>
    (c['dns'] as Map)['servers'] as List;

String _address(Object? s) =>
    s is String ? s : ((s as Map)['address'] as String);

Map<String, dynamic> _tunSniffing(Map<String, dynamic> c) =>
    ((c['inbounds'] as List).cast<Map<Object?, Object?>>().firstWhere(
              (i) => i['tag'] == 'tun-in',
            )['sniffing']
            as Map)
        .cast<String, dynamic>();

void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  test('включённый: пул, подмена в DNS и снифер с fakedns', () {
    final c = _gen(_link, const AppSettings(fakeIp: true));
    expect(c['fakedns'], [
      {'ipPool': kFakeIpRange, 'poolSize': 65535},
    ]);
    expect(_servers(c).map(_address), contains('fakedns'));
    expect(_tunSniffing(c)['destOverride'], contains('fakedns'));
    final dnsOutRule = ((c['routing'] as Map)['rules'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((r) => r['ruleTag'] == 'dns-out');
    expect(dnsOutRule['inboundTag'], ['tun-in']);
  });

  // Ядро опрашивает по доменам, потом всех остальных по порядку, кроме
  // skipFallback: подмена обязана быть первой в этом переборе.
  test('fakedns — первый в общем переборе, исключения только за своих', () {
    final c = _gen(_link, const AppSettings(fakeIp: true));
    final servers = _servers(c);
    final fakeAt = servers.indexWhere((s) => _address(s) == 'fakedns');
    for (final s in servers.take(fakeAt)) {
      expect(
        (s as Map)['skipFallback'],
        isTrue,
        reason: '$s ответил бы раньше подмены',
      );
    }
    final exclusions = servers[fakeAt - 1] as Map;
    expect(exclusions['domains'], fakeIpFilterAsRules());
    expect(
      exclusions['finalQuery'],
      isTrue,
      reason: 'таймаут DoH на последнем исключении не должен проваливаться в fakedns',
    );
    expect(
      (c['dns'] as Map)['disableFallbackIfMatch'],
      isTrue,
      reason: 'NODATA/NXDOMAIN на прямом домене не должен выдавать подменный IP',
    );
    expect(
      servers.skip(fakeAt + 1),
      isNotEmpty,
      reason: 'резолверы после подмены нужны собственным запросам ядра',
    );
  });

  test('без своего туннеля и в пробе пинга подмены нет', () {
    final proxyMode = _gen(
      _link,
      const AppSettings(fakeIp: true),
      nativeTun: false,
    );
    expect(proxyMode.containsKey('fakedns'), isFalse);
    expect(jsonEncode(proxyMode), isNot(contains('fakedns')));

    final ping =
        jsonDecode(
              ConfigGeneratorV2.generatePingConfig(
                _link,
                const AppSettings(fakeIp: true),
                socksPort: 20999,
              ),
            )
            as Map<String, dynamic>;
    expect(jsonEncode(ping), isNot(contains('fakedns')));
  });

  test('выключенный снифер оживает только на fakedns', () {
    final c = _gen(
      _link,
      const AppSettings(fakeIp: true).copyWith(
        xrayCore: const AppSettings().xrayCore.copyWith(sniffingEnabled: false),
      ),
    );
    expect(_tunSniffing(c), {
      'enabled': true,
      'destOverride': ['fakedns'],
      'metadataOnly': true,
    });
  });

  group('готовый конфиг', () {
    String custom(Map<String, dynamic> dns) => jsonEncode({
      'dns': dns,
      'outbounds': [
        {
          'tag': 'proxy',
          'protocol': 'freedom',
          'settings': <String, dynamic>{},
        },
      ],
    });

    // Как у провайдера из жалобы: первым стоит голый 1.1.1.1.
    test('подмена встаёт перед первым общим сервером автора', () {
      final servers = _servers(
        _gen(
          custom({
            'servers': [
              '1.1.1.1',
              {
                'address': 'localhost',
                'domains': ['domain:corp.example'],
                'skipFallback': true,
              },
            ],
          }),
          const AppSettings(fakeIp: true),
        ),
      );
      final fakeAt = servers.indexWhere((s) => _address(s) == 'fakedns');
      expect(fakeAt, greaterThan(0));
      expect(_address(servers[0]), 'tcp://1.1.1.1:53');
      for (final s in servers.take(fakeAt)) {
        expect((s as Map)['skipFallback'], isTrue);
      }
      expect(servers[fakeAt + 1], 'tcp://1.1.1.1:53');
    });

    test('свой fakedns автора не трогаем, но перехват и снифер остаются', () {
      final c = _gen(
        custom({
          'servers': ['fakedns', '1.1.1.1'],
        }),
        const AppSettings(fakeIp: false),
      );
      expect(_servers(c).where((s) => _address(s) == 'fakedns'), hasLength(1));
      expect(c.containsKey('fakedns'), isFalse);
      expect(_tunSniffing(c)['destOverride'], contains('fakedns'));
      final ruleTags = [
        for (final r in ((c['routing'] as Map)['rules'] as List))
          (r as Map)['ruleTag'],
      ];
      expect(ruleTags, containsAll(['dns-out-tun', 'dns-out']));
    });

    test('закрытый IPv6 в TUN сбрасывает queryStrategy автора в UseIPv4 и убирает IPv6-пул FakeDNS', () {
      final c = _gen(
        jsonEncode({
          'dns': {
            'queryStrategy': 'UseIP',
            'servers': [
              'fakedns',
              {'address': '1.1.1.1', 'queryStrategy': 'UseIPv6'},
            ],
          },
          'fakedns': [
            {'ipPool': kFakeIpRange, 'poolSize': 32768},
            {'ippool': kFakeIpv6Range, 'poolSize': 32768},
          ],
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'freedom',
              'settings': <String, dynamic>{},
            },
            {
              'tag': 'author-dns',
              'protocol': 'dns',
              'settings': {
                'network': 'tcp',
                'rules': [
                  {'action': 'hijack', 'qType': '1,28'},
                  {'action': 'return', 'rCode': 5},
                ],
              },
            },
          ],
        }),
        const AppSettings(fakeIp: false),
      );
      expect((c['dns'] as Map)['queryStrategy'], 'UseIPv4');
      final srv = ((c['dns'] as Map)['servers'] as List)[1] as Map;
      expect(srv['queryStrategy'], 'UseIPv4');
      expect(c['fakedns'], [
        {'ipPool': kFakeIpRange, 'poolSize': 32768},
      ]);
      final dnsOut = (c['outbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((o) => o['protocol'] == 'dns');
      expect((dnsOut['settings'] as Map)['network'], 'tcp');
      expect((dnsOut['settings'] as Map)['rules'], [
        {'action': 'return', 'qType': '28', 'rCode': 0},
        {'action': 'hijack', 'qType': '1'},
        {'action': 'return', 'rCode': 5},
      ]);
    });

    test('условное авторское правило AAAA не подавляет общий запрет', () {
      final c = _gen(
        jsonEncode({
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'freedom',
              'settings': <String, dynamic>{},
            },
            {
              'tag': 'author-dns',
              'protocol': 'dns',
              'settings': {
                'rules': [
                  {
                    'action': 'return',
                    'qType': '28',
                    'rCode': 0,
                    'domain': ['only.example'],
                  },
                  {'action': 'direct'},
                ],
              },
            },
          ],
        }),
        const AppSettings(fakeIp: false),
      );
      final dnsOut = (c['outbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((o) => o['protocol'] == 'dns');
      expect((dnsOut['settings'] as Map)['rules'], [
        {'action': 'return', 'qType': '28', 'rCode': 0},
        {
          'action': 'return',
          'qType': '28',
          'rCode': 0,
          'domain': ['only.example'],
        },
        {'action': 'direct'},
      ]);
    });

    test('PascalCase Settings и Rules в авторском dns outbound сливаются без дублей', () {
      final c = _gen(
        jsonEncode({
          'outbounds': [
            {
              'tag': 'proxy',
              'protocol': 'freedom',
              'settings': <String, dynamic>{},
            },
            {
              'tag': 'author-dns',
              'protocol': 'dns',
              'Settings': {
                'Rules': [
                  {'Action': 'hijack', 'QType': '1,28'},
                  {'Action': 'direct'},
                ],
              },
            },
          ],
        }),
        const AppSettings(fakeIp: false),
      );
      final dnsOut = (c['outbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((o) => o['protocol'] == 'dns');
      expect(dnsOut.containsKey('settings'), isFalse);
      final settings = (dnsOut['Settings'] as Map).cast<String, dynamic>();
      expect(settings.containsKey('rules'), isFalse);
      expect(settings['Rules'], [
        {'action': 'return', 'qType': '28', 'rCode': 0},
        {'Action': 'hijack', 'QType': '1'},
        {'Action': 'direct'},
      ]);
    });
  });

  test('двойной стек с IPv6 через туннель добавляет пул 2001:2::/48', () {
    final noTunV6 = _gen(
      _link,
      const AppSettings(fakeIp: true).copyWith(
        xrayCore: const AppSettings().xrayCore.copyWith(
          dnsQueryStrategy: 'UseIP',
        ),
      ),
    );
    expect(noTunV6['fakedns'], [
      {'ipPool': kFakeIpRange, 'poolSize': 65535},
    ]);

    final dual = _gen(
      _link,
      const AppSettings(fakeIp: true).copyWith(
        xrayCore: const AppSettings().xrayCore.copyWith(
          dnsQueryStrategy: 'UseIP',
        ),
      ),
      nativeTunIpv6: true,
    );
    expect(dual['fakedns'], [
      {'ipPool': kFakeIpRange, 'poolSize': 32768},
      {'ipPool': '2001:2::/48', 'poolSize': 32768},
    ]);

    final v6OnlyClosed = _gen(
      _link,
      const AppSettings(fakeIp: true).copyWith(
        xrayCore: const AppSettings().xrayCore.copyWith(
          dnsQueryStrategy: 'UseIPv6',
        ),
      ),
    );
    expect(v6OnlyClosed['fakedns'], [
      {'ipPool': kFakeIpRange, 'poolSize': 65535},
    ]);

    final v6OnlyOpen = _gen(
      _link,
      const AppSettings(fakeIp: true).copyWith(
        xrayCore: const AppSettings().xrayCore.copyWith(
          dnsQueryStrategy: 'UseIPv6',
        ),
      ),
      nativeTunIpv6: true,
    );
    expect(v6OnlyOpen['fakedns'], [
      {'ipPool': '2001:2::/48', 'poolSize': 65535},
    ]);
  });
}
