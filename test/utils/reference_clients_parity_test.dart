import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/awg_profile.dart';
import 'package:keqdroid/utils/awg_uri.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/hysteria_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/proxy_link.dart';
import 'package:keqdroid/utils/singbox_outbounds.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';

void main() {
  setUp(() => Socks5Credentials().init('u', 'p'));

  const uuid = '00000000-0000-4000-8000-000000000000';
  const settings = AppSettings();

  test('пустые параметры запроса ?path=&host=&sni=&security= из 3x-ui берут умолчания', () {
    const vlessWs =
        'vless://$uuid@edge.example.com:443?type=ws&security=tls&sni=&host=&path=#3xui';
    final xray = jsonDecode(
      ConfigGeneratorV2.generateConfig(vlessWs, settings),
    ) as Map<String, dynamic>;
    final xrayProxy = (xray['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['tag'] == 'proxy');
    final xrayStream = xrayProxy['streamSettings'] as Map<String, dynamic>;
    expect((xrayStream['tlsSettings'] as Map)['serverName'], 'edge.example.com');
    expect((xrayStream['wsSettings'] as Map)['path'], '/');

    final mihomo = MihomoConfigGen.buildProxy(vlessWs);
    expect(mihomo['servername'], 'edge.example.com');
    expect((mihomo['ws-opts'] as Map)['path'], '/');

    const trojanEmptySec = 'trojan://secret@tr.example.com:443?security=&sni=#tr';
    final trojanXray = jsonDecode(
      ConfigGeneratorV2.generateConfig(trojanEmptySec, settings),
    ) as Map<String, dynamic>;
    final trojanStream = ((trojanXray['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['tag'] == 'proxy'))['streamSettings'] as Map;
    expect(trojanStream['security'], 'tls');
    expect((trojanStream['tlsSettings'] as Map)['serverName'], 'tr.example.com');
  });

  test('старая форма ss://base64(method:pass@host:port)#tag и плагин v2ray без ложного tls', () {
    final legacyPayload = base64Url
        .encode(utf8.encode('aes-256-gcm:p@ss:word@198.51.100.55:8388'))
        .replaceAll('=', '');
    final legacy = 'ss://$legacyPayload#Legacy%20SS';

    final parsed = ProxyLink.parseStandardUri(legacy);
    expect(parsed, isNotNull);
    expect(parsed!.host, '198.51.100.55');
    expect(parsed.port, 8388);
    expect(ServerItem.fromRaw(legacy).displayName, 'Legacy SS');

    final xray = jsonDecode(
      ConfigGeneratorV2.generateConfig(legacy, settings),
    ) as Map<String, dynamic>;
    final xraySs = ((xray['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['tag'] == 'proxy'))['settings'] as Map;
    expect(xraySs['address'], '198.51.100.55');
    expect(xraySs['port'], 8388);
    expect(xraySs['method'], 'aes-256-gcm');
    expect(xraySs['password'], 'p@ss:word');

    final mihomo = MihomoConfigGen.buildProxy(legacy);
    expect(mihomo['server'], '198.51.100.55');
    expect(mihomo['port'], 8388);
    expect(mihomo['cipher'], 'aes-256-gcm');
    expect(mihomo['password'], 'p@ss:word');

    final userInfo = base64Url
        .encode(utf8.encode('aes-256-gcm:secret'))
        .replaceAll('=', '');
    final withNotlsHost =
        'ss://$userInfo@198.51.100.55:8388/?plugin=${Uri.encodeComponent('v2ray-plugin;mode=websocket;host=notls.example.com;path=/a+b')}#p';
    final pluginProxy = MihomoConfigGen.buildProxy(withNotlsHost);
    final opts = pluginProxy['plugin-opts'] as Map<String, dynamic>;
    expect(opts['tls'], isFalse);
    expect(opts['host'], 'notls.example.com');
    expect(opts['path'], '/a+b');
  });

  test('Hysteria2: IPv6 со списком портов в адресе и обфускация gecko', () {
    const ipv6Hop =
        'hy2://secret@[2001:db8::1]:20000-20050,443?sni=hy2.example#v6hop';
    final split = HysteriaLinkParams.splitPorts(ipv6Hop);
    expect(split.$2, '20000-20050,443');
    expect(HysteriaLinkParams.port(ipv6Hop), 20000);

    final mihomoV6 = MihomoConfigGen.buildProxy(ipv6Hop);
    expect(mihomoV6['server'], '2001:db8::1');
    expect(mihomoV6['port'], 20000);
    expect(mihomoV6['ports'], '20000-20050,443');

    const geckoLink =
        'hysteria2://secret@198.51.100.16:443?sni=hy2.example&obfs=gecko&obfs-password=gpass&obfs-min-packet-size=64&obfs-max-packet-size=1200#gecko';
    final xrayGecko = jsonDecode(
      ConfigGeneratorV2.generateConfig(geckoLink, settings),
    ) as Map<String, dynamic>;
    final finalmask = (((xrayGecko['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['tag'] == 'proxy'))['streamSettings']
        as Map)['finalmask'] as Map;
    expect(finalmask['udp'], [
      {
        'type': 'salamander',
        'settings': {'password': 'gpass', 'packetSize': '64-1200'},
      },
    ]);

    final mihomoGecko = MihomoConfigGen.buildProxy(geckoLink);
    expect(mihomoGecko['obfs'], 'gecko');
    expect(mihomoGecko['obfs-password'], 'gpass');
    expect(mihomoGecko['obfs-min-packet-size'], 64);
    expect(mihomoGecko['obfs-max-packet-size'], 1200);
  });

  test('выбор ядра: pqv у REALITY и fm у Hysteria2/SS идут только в xray', () {
    expect(
      backendsForLink(
        'vless://$uuid@198.51.100.10:443?security=reality&pbk=pub&pqv=mldsa#pq',
      ),
      const {VpnBackend.xray},
    );
    expect(
      backendsForLink(
        'hy2://secret@198.51.100.10:443?fm=%7B%22udp%22%3A%5B%5D%7D#fm',
      ),
      const {VpnBackend.xray},
    );
  });

  test('TUIC и AnyTLS без порта берут 443 и переносят флаги QUIC/пиннинга', () {
    const tuicNoPort =
        'tuic://$uuid:pass@tuic.example.com?sni=tuic.example.com&disable_sni=true&reduce_rtt=1&fast_open=true#tuic';
    expect(ProxyLink.parseStandardUri(tuicNoPort)?.port, 443);
    final tuic = MihomoConfigGen.buildProxy(tuicNoPort);
    expect(tuic['port'], 443);
    expect(tuic['disable-sni'], isTrue);
    expect(tuic['reduce-rtt'], isTrue);
    expect(tuic['fast-open'], isTrue);

    const anytlsNoPort =
        'anytls://pass@any.example.com?peer=any.example.com&vcn=cert.example.com#any';
    expect(ProxyLink.parseStandardUri(anytlsNoPort)?.port, 443);
    final anytls = MihomoConfigGen.buildProxy(anytlsNoPort);
    expect(anytls['port'], 443);
    expect(anytls['sni'], 'any.example.com');
    expect(anytls['name-cert-verify'], 'cert.example.com');
  });

  test('WireGuard/AWG: повторяющиеся Address, комментарий в строке и Reserved', () {
    const warpConf = '''
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA= # inline comment
Address = 172.16.0.2/32
Address = 2606:4700:110::2/128
Jc = 4
Jmin = 40
Jmax = 70

[Peer]
PublicKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA=
Endpoint = 162.159.192.1:2408
AllowedIPs = 0.0.0.0/0
AllowedIPs = ::/0
Reserved = 1, 2, 3
''';
    final profile = AwgProfile.parse(warpConf);
    expect(profile.iface.addresses, ['172.16.0.2/32', '2606:4700:110::2/128']);
    expect(profile.peer.allowedIps, ['0.0.0.0/0', '::/0']);
    expect(profile.peer.reserved, [1, 2, 3]);

    final mihomoWg = MihomoConfigGen.buildProxy(warpConf);
    expect(mihomoWg['ip'], '172.16.0.2/32');
    expect(mihomoWg['ipv6'], '2606:4700:110::2/128');
    expect(((mihomoWg['peers'] as List).first as Map)['reserved'], [1, 2, 3]);

    final fromUri = AwgUri.toConf(
      'wg://AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=@162.159.192.1:2408'
      '?publicKey=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA='
      '&address=172.16.0.2/32&dns=my-dns.local,1.1.1.1&reserved=AQID#WARP',
    );
    final parsedUri = AwgProfile.parse(fromUri);
    expect(parsedUri.iface.dns, ['my-dns.local', '1.1.1.1']);
    expect(parsedUri.peer.reserved, [1, 2, 3]);
  });

  test('SingboxOutbounds переносит ECH в hy2/tuic и base64 reserved в wireguard', () {
    const pem =
        '-----BEGIN ECH CONFIGS-----\nAEX+DQBBzQAgAA==\n-----END ECH CONFIGS-----';
    final sb = jsonEncode({
      'outbounds': [
        {
          'type': 'hysteria2',
          'tag': 'hy2-ech',
          'server': '198.51.100.16',
          'server_port': 443,
          'password': 'secret',
          'tls': {
            'enabled': true,
            'server_name': 'hy2.example',
            'ech': {
              'enabled': true,
              'config': [pem],
            },
          },
        },
        {
          'type': 'wireguard',
          'tag': 'warp',
          'server': '162.159.192.1',
          'server_port': 2408,
          'local_address': ['172.16.0.2/32'],
          'private_key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=',
          'peer_public_key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA=',
          'reserved': 'AQID',
        },
      ],
    });
    final translated = SingboxOutbounds.translate(sb).links;
    expect(translated, hasLength(2));
    expect(translated.first, contains('ech='));
    final wgJson = jsonDecode(translated.last) as Map<String, dynamic>;
    final wgPeers = ((wgJson['proxies'] as List).first as Map)['peers'] as List;
    expect((wgPeers.first as Map)['reserved'], [1, 2, 3]);
  });

  test('имя сервера режет хвост ?serverDescription=, а шапка подписки читается и из #комментариев тела', () {
    const withDesc =
        'vless://$uuid@198.51.100.10:443?security=tls#🇩🇪%20Germany?serverDescription=%D0%91%D1%8B%D1%81%D1%82%D1%80%D1%8B%D0%B9';
    expect(ServerItem.fromRaw(withDesc).displayName, '🇩🇪 Germany');

    final titleB64 = base64.encode(utf8.encode('Мой VPN'));
    final body = '''
#profile-title: base64:$titleB64
#announce: Плановые работы ночью
#support-url: https://t.me/example_support
#profile-web-page-url: https://cabinet.example.com
#profile-update-interval: 6
vless://$uuid@198.51.100.10:443?security=tls#DE
''';
    final profile = SubscriptionProfileHeaders.empty.withBody(body);
    expect(profile.title, 'Мой VPN');
    expect(profile.announce, 'Плановые работы ночью');
    expect(profile.supportUrl, 'https://t.me/example_support');
    expect(profile.webPageUrl, 'https://cabinet.example.com');
    expect(profile.updateIntervalHours, 6);
  });
}
