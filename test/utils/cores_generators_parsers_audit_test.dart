import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/mieru_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/server_config_form.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';

const _uuid = '716e3485-d4f9-4471-9660-fb4b0b838100';

void main() {
  setUp(() {
    Socks5Credentials().init('u', 'p');
  });

  group('CoreConfigGuard privilege boundary', () {
    test('rejects masterKeyLog, xdriveSettings, remoteFolder and masquerade in Xray', () {
      for (final field in [
        {'masterKeyLog': '/tmp/keys.log'},
        {'xdriveSettings': {'service': 'local', 'remoteFolder': '/etc'}},
        {'masquerade': {'type': 'file', 'dir': '/'}},
      ]) {
        final cfg = jsonEncode({
          'outbounds': [
            {
              'protocol': 'vless',
              'streamSettings': field,
            },
          ],
        });
        expect(CoreConfigGuard.xrayConfigIsSafe(cfg), isFalse, reason: '$field');
      }
      expect(
        CoreConfigGuard.xrayConfigIsSafe(
          '{"inbounds":[],"outbounds":[],"metrics":{"listen":"127.0.0.1:19090"}}',
        ),
        isTrue,
      );
      expect(
        CoreConfigGuard.xrayConfigIsSafe(
          '{"inbounds":[],"outbounds":[],"metrics":{"listen":"0.0.0.0:19090"}}',
        ),
        isFalse,
      );
    });

    test('strips masterKeyLog and certificateFile inside vless xhttp extra', () {
      final extra = jsonEncode({
        'downloadSettings': {
          'address': '198.51.100.1',
          'port': 443,
          'network': 'xhttp',
          'security': 'tls',
          'tlsSettings': {
            'serverName': 'dl.example.com',
            'masterKeyLog': 'C:/Windows/Temp/pwn.txt',
            'certificates': [
              {'certificateFile': 'C:/secret.pem', 'keyFile': 'C:/secret.key'},
            ],
          },
          'xdriveSettings': {'service': 'local', 'remoteFolder': 'C:/pwn'},
        },
      });
      final link =
          'vless://$_uuid@198.51.100.1:443?type=xhttp&security=tls&sni=up.example.com'
          '&extra=${Uri.encodeComponent(extra)}';
      final raw = ConfigGeneratorV2.generateConfig(link, const AppSettings());
      final lower = raw.toLowerCase();
      expect(lower, isNot(contains('masterkeylog')));
      expect(lower, isNot(contains('certificatefile')));
      expect(lower, isNot(contains('keyfile')));
      expect(lower, isNot(contains('xdrivesettings')));
      expect(lower, isNot(contains('remotefolder')));
      expect(CoreConfigGuard.xrayConfigIsSafe(CoreConfigGuard.sanitizeXrayForElevated(raw)), isTrue);
    });

    test('mihomoConfigIsSafe rejects iptables and dangerous top-level server/UI sections while keeping lanSharing listeners', () {
      for (final key in [
        'iptables',
        'tuic-server',
        'tunnels',
        'ss-config',
        'vmess-config',
        'external-ui',
        'external-doh-server',
        'geox-url',
      ]) {
        final cfg = jsonEncode({
          'mode': 'rule',
          key: {'enable': true},
        });
        expect(CoreConfigGuard.mihomoConfigIsSafe(cfg), isFalse, reason: key);
      }

      final lanCfg = MihomoConfigGen.generate(
        'vless://$_uuid@198.51.100.1:443?security=tls&sni=a.example',
        const AppSettings(lanSharing: true),
        socksPort: 10808,
      );
      expect(CoreConfigGuard.mihomoConfigIsSafe(lanCfg), isTrue);
    });
  });

  group('VpnCoreSupport silent-drop guards', () {
    test('routes VMess with none or zero cipher exclusively to mihomo', () {
      final vmessNone =
          'vmess://${base64Encode(utf8.encode(jsonEncode({'v': '2', 'add': '198.51.100.1', 'port': 443, 'id': _uuid, 'scy': 'none', 'tls': 'tls'})))}';
      final vmessZeroAead =
          'vmess://$_uuid@198.51.100.1:443?security=tls&encryption=zero';
      expect(backendsForLink(vmessNone), const {VpnBackend.mihomo});
      expect(backendsForLink(vmessZeroAead), const {VpnBackend.mihomo});
    });

    test('routes multi-name vcn exclusively to xray', () {
      const link =
          'vless://$_uuid@198.51.100.1:443?security=tls&sni=front.example&vcn=a.example,b.example';
      expect(backendsForLink(link), const {VpnBackend.xray});
    });

    test('routes vless packetEncoding=none and Xray-only downloadSettings to xray', () {
      const noXudp =
          'vless://$_uuid@198.51.100.1:443?security=tls&sni=a.example&packetEncoding=none';
      expect(backendsForLink(noXudp), const {VpnBackend.xray});

      final pqDownload =
          'vless://$_uuid@198.51.100.1:443?type=xhttp&security=reality&pbk=abcd&sni=a.example'
          '&extra=${Uri.encodeComponent(jsonEncode({
            'downloadSettings': {
              'network': 'xhttp',
              'security': 'reality',
              'realitySettings': {'publicKey': 'abcd', 'mldsa65Verify': 'pqkey'},
            },
          }))}';
      expect(backendsForLink(pqDownload), const {VpnBackend.xray});
    });
  });

  group('ConfigGeneratorV2 & MihomoConfigGen fidelity', () {
    test('ConfigGeneratorV2 parses ss:// cleanly when query contains @', () {
      final creds = base64Url
          .encode(utf8.encode('aes-256-gcm:my-secret-pass'))
          .replaceAll('=', '');
      final link =
          'ss://$creds@198.51.100.10:8388?email=alice@example.com#Node';
      final cfg =
          jsonDecode(ConfigGeneratorV2.generateConfig(link, const AppSettings()))
              as Map<String, dynamic>;
      final proxy = (cfg['outbounds'] as List).firstWhere(
        (o) => (o as Map)['tag'] == 'proxy',
      ) as Map<String, dynamic>;
      final settings = proxy['settings'] as Map<String, dynamic>;
      expect(settings['method'], 'aes-256-gcm');
      expect(settings['password'], 'my-secret-pass');
      expect(settings['email'], 'alice@example.com');
    });

    test('MihomoConfigGen downloadSettings isolates alpn, ech-opts and headers from uplink', () {
      final extra = jsonEncode({
        'headers': {'X-Up': '1'},
        'downloadSettings': {
          'address': '198.51.100.20',
          'port': 443,
          'network': 'xhttp',
          'security': 'reality',
          'realitySettings': {
            'serverName': 'dl.example.com',
            'publicKey': 'oYXosxG2YU6_mQkkPTS8JUnoRxqvaBaG5mH-y0pc2nA',
            'shortId': 'abcd',
          },
          'xhttpSettings': {'path': '/dl'},
        },
      });
      final link =
          'vless://$_uuid@198.51.100.10:443?type=xhttp&security=tls&sni=up.example.com'
          '&alpn=h3&ech=AABBCC%3D%3D&extra=${Uri.encodeComponent(extra)}';
      final cfg =
          jsonDecode(
            MihomoConfigGen.generate(link, const AppSettings(), socksPort: 10808),
          )
              as Map<String, dynamic>;
      final proxy = (cfg['proxies'] as List).first as Map<String, dynamic>;
      final dl = (proxy['xhttp-opts'] as Map)['download-settings'] as Map<String, dynamic>;
      expect(dl['alpn'], isEmpty);
      expect(dl['ech-opts'], const {'enable': false});
      expect(dl['headers'], isEmpty);

      final plainDlExtra = jsonEncode({
        'downloadSettings': {
          'address': '198.51.100.21',
          'port': 80,
          'network': 'xhttp',
          'security': 'none',
        },
      });
      final plainDlLink =
          'vless://$_uuid@198.51.100.10:443?type=xhttp&security=tls&sni=up.example.com'
          '&alpn=h3&ech=AABBCC%3D%3D&extra=${Uri.encodeComponent(plainDlExtra)}';
      final plainCfg =
          jsonDecode(
            MihomoConfigGen.generate(plainDlLink, const AppSettings(), socksPort: 10808),
          )
              as Map<String, dynamic>;
      final plainDl =
          (((plainCfg['proxies'] as List).first as Map)['xhttp-opts'] as Map)['download-settings']
              as Map<String, dynamic>;
      expect(plainDl['tls'], isFalse);
      expect(plainDl['alpn'], const ['http/1.1']);
      expect(plainDl['ech-opts'], const {'enable': false});
    });

    test('bracketed IPv6 in VMess JSON and Clash node is unbracketed cleanly', () {
      final vmess =
          'vmess://${base64Encode(utf8.encode(jsonEncode({'v': '2', 'add': '[2001:db8::1]', 'port': 443, 'id': _uuid, 'tls': 'tls', 'sni': 'v6.example'})))}';
      final mihomo =
          jsonDecode(
            MihomoConfigGen.generate(vmess, const AppSettings(), socksPort: 10808),
          )
              as Map<String, dynamic>;
      final proxy = (mihomo['proxies'] as List).first as Map<String, dynamic>;
      expect(proxy['server'], '2001:db8::1');

      expect(
        CustomClashConfig.serverOf({'server': '[2001:db8::2]', 'port': 443}).address,
        '2001:db8::2',
      );
    });

    test('normalizes unencoded + in pbk to RawURLEncoding and preserves mieru traffic-pattern', () {
      const pbkWithPlus = 'abc+def/ghi=';
      const pbkRawUrl = 'abc-def_ghi';
      const link =
          'vless://$_uuid@198.51.100.1:443?security=reality&sni=a.example&pbk=$pbkWithPlus&sid=01';
      final xray =
          jsonDecode(ConfigGeneratorV2.generateConfig(link, const AppSettings()))
              as Map<String, dynamic>;
      final xrayProxy = (xray['outbounds'] as List).firstWhere(
        (o) => (o as Map)['tag'] == 'proxy',
      ) as Map<String, dynamic>;
      expect(
        ((xrayProxy['streamSettings'] as Map)['realitySettings'] as Map)['publicKey'],
        pbkRawUrl,
      );

      final mihomo =
          jsonDecode(
            MihomoConfigGen.generate(link, const AppSettings(), socksPort: 10808),
          )
              as Map<String, dynamic>;
      final mihomoProxy = (mihomo['proxies'] as List).first as Map<String, dynamic>;
      expect((mihomoProxy['reality-opts'] as Map)['public-key'], pbkRawUrl);

      final mieru = MieruLink.tryParse(
        'mierus://user:pass@198.51.100.1?port=8443&protocol=TCP&traffic-pattern=AA+BB/CC==',
      )!;
      expect(mieru.trafficPattern, 'AA+BB/CC==');
    });
  });

  group('Parsers & ServerConfigForm round-trip integrity', () {
    test('ServerConfigForm decodes/encodes Trojan password specials and brackets bare IPv6', () {
      final form = ServerConfigForm();
      expect(form.parse('trojan://pa%40ss@198.51.100.10:443#n'), isNull);
      expect(form.parsedText['userInfo'], 'pa@ss');

      final built = form.build((id) {
        if (id == 'address') return '2001:db8::9';
        if (id == 'userInfo') return 'p@ss#1/2?3';
        return form.parsedText[id] ?? '';
      });
      expect(built, 'trojan://p%40ss%231%2F2%3F3@[2001:db8::9]:443?type=tcp#n');
    });

    test('SubscriptionBodyParser preserves colons in anytls password and brackets IPv6 ss', () {
      const yaml = '''
proxies:
  - name: AnyNode
    type: anytls
    server: 198.51.100.1
    port: 443
    password: "left:right%40end"
  - name: SsV6
    type: ss
    server: 2001:db8::5
    port: 8388
    cipher: aes-128-gcm
    password: secret
''';
      final links = SubscriptionBodyParser.parseBody(yaml);
      expect(links, hasLength(2));

      final anyCfg =
          jsonDecode(
            MihomoConfigGen.generate(links[0], const AppSettings(), socksPort: 10808),
          )
              as Map<String, dynamic>;
      expect(((anyCfg['proxies'] as List).first as Map)['password'], 'left:right%40end');

      final ssCfg =
          jsonDecode(ConfigGeneratorV2.generateConfig(links[1], const AppSettings()))
              as Map<String, dynamic>;
      final ssOut = (ssCfg['outbounds'] as List).firstWhere(
        (o) => (o as Map)['tag'] == 'proxy',
      ) as Map<String, dynamic>;
      expect((ssOut['settings'] as Map)['address'], '2001:db8::5');
    });

    test('SingboxOutbounds preserves %40 literal in trojan password, rejects trojan h2, and keeps hysteria2 gecko/hop_interval_max', () {
      final sb = jsonEncode({
        'outbounds': [
          {
            'type': 'trojan',
            'tag': 'tr-pct',
            'server': '198.51.100.1',
            'server_port': 443,
            'password': 'a%40b',
            'tls': {'enabled': true, 'server_name': 'a.example'},
          },
          {
            'type': 'trojan',
            'tag': 'tr-h2',
            'server': '198.51.100.2',
            'server_port': 443,
            'password': 'pw',
            'tls': {'enabled': true, 'server_name': 'a.example'},
            'transport': {'type': 'http', 'path': '/h2'},
          },
          {
            'type': 'hysteria2',
            'tag': 'hy-gecko',
            'server': '198.51.100.3',
            'server_ports': ['20000:20050'],
            'hop_interval': '10s',
            'hop_interval_max': '30s',
            'password': 'pw',
            'obfs': {
              'type': 'gecko',
              'password': 'obfspw',
              'min_packet_size': 64,
              'max_packet_size': 512,
            },
            'tls': {'enabled': true, 'server_name': 'hy.example'},
          },
        ],
      });
      final res = SingboxOutbounds.translate(sb);
      expect(res.links, hasLength(2));

      final trXray =
          jsonDecode(ConfigGeneratorV2.generateConfig(res.links[0], const AppSettings()))
              as Map<String, dynamic>;
      final trOut = (trXray['outbounds'] as List).firstWhere(
        (o) => (o as Map)['tag'] == 'proxy',
      ) as Map<String, dynamic>;
      expect((trOut['settings'] as Map)['password'], 'a%40b');

      expect(res.links[1], contains('obfs-min-packet-size=64'));
      expect(res.links[1], contains('obfs-max-packet-size=512'));
      expect(res.links[1], contains('hop-interval=10-30'));
    });
  });
}
