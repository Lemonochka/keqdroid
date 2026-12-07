import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/utils/error_messages.dart';
import 'package:keqdroid/utils/import_payload.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/same_server_key.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

import '../helpers/test_storage.dart';

const _privKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA=';
const _pubKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA=';
const _pskKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJA=';
const _hpkKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMA=';

const _awgTailEncoded =
    '[Interface]\n'
    'PrivateKey = $_privKey\n'
    'Address = 10.100.0.3/32\n'
    'DNS = 1.1.1.1\n'
    'MTU = 1280\n'
    'Jc = 4\n'
    'Jmin = 50\n'
    'Jmax = 1000\n'
    'S1 = 49\n'
    'S2 = 122\n'
    'S3 = 60\n'
    'S4 = 12\n'
    'H1 = 349784\n'
    'H2 = 3887485\n'
    'H3 = 62935517\n'
    'H4 = 348792725\n'
    'ContentPaddingAddition = 10-100\n'
    'RekeyAfterTime = 100-120\n'
    'RekeyTimeout = 3-7\n'
    'RejectAfterTime = 150-180\n'
    'KeepaliveTimeout = 5-15\n'
    'MaxHandshakeAttempts = 15-20\n'
    'RandomTrailers = on\n'
    'DisableCookies = off\n'
    'HeaderProtectionKey = $_hpkKey\n'
    '\n'
    '[Peer]\n'
    'PublicKey = $_pubKey\n'
    'PresharedKey = $_pskKey\n'
    'Endpoint = 203.0.113.204:47123\n'
    'AllowedIPs = 10.100.0.0/24, 0.0.0.0/0, ::/0\n'
    'PersistentKeepalive = 25-35#%F0%9F%87%B3%F0%9F%87%B1%20%D0%9D%D0%B8%D0%B4%D0%B5%D1%80%D0%BB%D0%B0%D0%BD%D0%B4%D1%8B%20(AWG)';

const _awgTailUtf8 =
    '[Interface]\n'
    'PrivateKey = $_privKey\n'
    'Address = 10.100.0.3/32\n'
    'DNS = 1.1.1.1\n'
    'MTU = 1280\n'
    'Jc = 4\n'
    'Jmin = 50\n'
    'Jmax = 1000\n'
    'S1 = 49\n'
    'S2 = 122\n'
    'H1 = 1\n'
    'H2 = 2\n'
    'H3 = 3\n'
    'H4 = 4\n'
    '\n'
    '[Peer]\n'
    'PublicKey = $_pubKey\n'
    'Endpoint = 203.0.113.204:47123\n'
    'AllowedIPs = 0.0.0.0/0, ::/0\n'
    'PersistentKeepalive = 25-35#🇳🇱 Нидерланды (AWG)';

const _plainLinksAndAwg =
    'vless://00000000-0000-4000-8000-000000000001@203.0.113.204:43000?type=tcp&security=reality&pbk=$_pubKey&fp=chrome&sid=0123abcd&spx=%2F&flow=xtls-rprx-vision#%F0%9F%87%B3%F0%9F%87%B1%20%D0%9D%D0%B8%D0%B4%D0%B5%D1%80%D0%BB%D0%B0%D0%BD%D0%B4%D1%8B%20(VLESS)\n'
    'trojan://password@203.0.113.204:44001?type=tcp&security=reality&pbk=$_pubKey&fp=chrome&sni=&sid=4567ef01&spx=%2F#%F0%9F%87%B3%F0%9F%87%B1%20%D0%9D%D0%B8%D0%B4%D0%B5%D1%80%D0%BB%D0%B0%D0%BD%D0%B4%D1%8B%20(Trojan)\n'
    'vless://00000000-0000-4000-8000-000000000002@203.0.113.204:63117?type=xhttp&security=reality&pbk=$_pubKey&fp=chrome&sni=&sid=89abcdef&spx=%2F#%F0%9F%87%B3%F0%9F%87%B1%20%D0%9D%D0%B8%D0%B4%D0%B5%D1%80%D0%BB%D0%B0%D0%BD%D0%B4%D1%8B%20(xHTTP)\n'
    'hysteria2://password@203.0.113.204:8443?sni=nodes.example&obfs=salamander&obfs-password=secret#%F0%9F%87%B3%F0%9F%87%B1%20%D0%9D%D0%B8%D0%B4%D0%B5%D1%80%D0%BB%D0%B0%D0%BD%D0%B4%D1%8B%20(Hysteria)\n'
    '$_awgTailEncoded';

Map<String, dynamic> _xrayNode(String remark, int port) => {
  'remarks': remark,
  'outbounds': [
    {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {
            'address': '203.0.113.204',
            'port': port,
            'users': [
              {
                'id': '00000000-0000-4000-8000-000000000001',
                'encryption': 'none',
              },
            ],
          },
        ],
      },
      'streamSettings': {'network': 'tcp', 'security': 'tls'},
    },
    {'tag': 'direct', 'protocol': 'freedom'},
  ],
};

class _ScenarioAdapter implements HttpClientAdapter {
  _ScenarioAdapter(this._respond);

  final ResponseBody Function(RequestOptions options) _respond;
  final requestedUserAgents = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedUserAgents.add('${options.headers['User-Agent'] ?? ''}');
    return _respond(options);
  }
}

void main() {
  setUpAll(() {
    Socks5Credentials().init('u', 'p');
  });

  group('non-HTML payload served with text/html Content-Type', () {
    test(
      'keeps first response without rotating into Happ/Clash and extracts inline AWG',
      () async {
        final storage = await buildStorageService();
        final adapter = _ScenarioAdapter((options) {
          final ua = '${options.headers['User-Agent'] ?? ''}';
          if (ua.startsWith('Happ/')) {
            return ResponseBody.fromString(
              '${jsonEncode([_xrayNode('NL VLESS', 43000)])}\n$_awgTailUtf8',
              200,
              headers: {
                'content-type': ['application/json; charset=utf-8'],
              },
            );
          }
          return ResponseBody.fromString(
            _plainLinksAndAwg,
            200,
            headers: {
              'content-type': ['text/html; charset=utf-8'],
            },
          );
        });
        final service = SubscriptionService(
          storage,
          dio: Dio()..httpClientAdapter = adapter,
        );

        final result = await service.fetchRaw('https://sub.example/to/token');

        expect(adapter.requestedUserAgents, hasLength(1));
        expect(adapter.requestedUserAgents.single, startsWith('keqdroid'));
        expect(result.usedUserAgent, startsWith('keqdroid'));
        expect(result.configs, hasLength(5));

        final items = [for (final c in result.configs) ServerItem.fromRaw(c)];
        expect(
          [for (final s in items) s.protocol],
          ['vless', 'trojan', 'vless', 'hysteria2', 'awg'],
        );
        expect(Uri.parse(result.configs[2]).queryParameters['type'], 'xhttp');
        expect(items[4].displayName, '🇳🇱 Нидерланды (AWG)');
        expect(items[4].countryCode, 'NL');
        expect(items[4].address, '203.0.113.204');
        expect(items[4].port, 47123);

        final mihomo = MihomoConfigGen.build(
          result.configs[4],
          const AppSettings(),
          socksPort: 2080,
        );
        final wg = (mihomo['proxies'] as List).first as Map<String, dynamic>;
        expect(wg['type'], 'wireguard');
        expect((wg['amnezia-wg-option'] as Map)['version'], 3);
      },
    );
  });

  group('Xray JSON array glued with inline [Interface] AWG block', () {
    test('parses single-line JSON array followed by AWG block', () {
      final payload =
          '${jsonEncode([_xrayNode('🇳🇱 Нидерланды (VLESS)', 43000), _xrayNode('🇳🇱 Нидерланды (xHTTP)', 63117)])}\n$_awgTailUtf8';

      final configs = SubscriptionBodyParser.parseBody(payload);

      expect(configs, hasLength(3));
      final items = [for (final c in configs) ServerItem.fromRaw(c)];
      expect([for (final s in items) s.protocol], ['custom', 'custom', 'awg']);
      expect(items[2].displayName, '🇳🇱 Нидерланды (AWG)');
    });

    test('parses pretty-printed multi-line JSON array followed by AWG block', () {
      final prettyJson = const JsonEncoder.withIndent(
        '  ',
      ).convert([_xrayNode('Node 1', 443), _xrayNode('Node 2', 8443)]);
      final payload = '$prettyJson\n$_awgTailEncoded';

      final configs = SubscriptionBodyParser.parseBody(payload);
      expect(configs, hasLength(3));
      expect(ServerItem.fromRaw(configs[2]).displayName, '🇳🇱 Нидерланды (AWG)');

      final imported = splitServerImportPayload(payload);
      expect(imported, hasLength(3));
      expect(ServerItem.fromRaw(imported[2]).protocol, 'awg');
    });
  });

  group('device limit detection across headers, links, and Clash stubs', () {
    test('X-Device-Error: limit_reached maps to UiErrorCode.deviceLimit', () async {
      final storage = await buildStorageService();
      final adapter = _ScenarioAdapter(
        (_) => ResponseBody.fromString(
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?security=&type=tcp#%E2%9D%8C%20%D0%9B%D0%B8%D0%BC%D0%B8%D1%82%20%D1%83%D1%81%D1%82%D1%80%D0%BE%D0%B9%D1%81%D1%82%D0%B2%20%D0%B8%D1%81%D1%87%D0%B5%D1%80%D0%BF%D0%B0%D0%BD',
          200,
          headers: {
            'content-type': ['text/html; charset=utf-8'],
            'x-device-error': ['limit_reached'],
          },
        ),
      );
      final service = SubscriptionService(
        storage,
        dio: Dio()..httpClientAdapter = adapter,
      );

      Object? caught;
      try {
        await service.fetchRaw('https://sub.example/to/token');
      } catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(adapter.requestedUserAgents, hasLength(1));
      expect(explainError(caught!).code, UiErrorCode.deviceLimit);
    });

    test('URI 0.0.0.0:1 device-limit stub without header maps to deviceLimit', () {
      const stub =
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?security=&type=tcp#❌ Лимит устройств исчерпан';

      Object? caught;
      try {
        SubscriptionBodyParser.parseBody(stub);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<FormatException>());
      expect(explainError(caught!).code, UiErrorCode.deviceLimit);
    });

    test(
      'Clash YAML with only 0.0.0.0:1 device-limit stub is rejected as deviceLimit instead of imported',
      () {
        const clashStub = '''
mixed-port: 7890
proxies:
  - name: "❌ Лимит устройств исчерпан"
    type: "vless"
    server: "0.0.0.0"
    port: 1
    uuid: "00000000-0000-0000-0000-000000000000"
    network: "tcp"
    udp: true
    tls: false
proxy-groups:
  - name: "Provider VPN"
    type: "select"
    proxies:
      - "❌ Лимит устройств исчерпан"
rules:
  - "MATCH,Provider VPN"
''';

        Object? caught;
        try {
          SubscriptionBodyParser.parseBody(clashStub);
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<FormatException>());
        expect(explainError(caught!).code, UiErrorCode.deviceLimit);
      },
    );

    test(
      'pinned UA receiving text/html 0.0.0.0:1 stub does not import dead server',
      () async {
        final storage = await buildStorageService();
        final adapter = _ScenarioAdapter(
          (_) => ResponseBody.fromString(
            '<html><body><pre>vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?type=tcp#❌ Лимит устройств исчерпан</pre></body></html>',
            200,
            headers: {
              'content-type': ['text/html; charset=utf-8'],
            },
          ),
        );
        final service = SubscriptionService(
          storage,
          dio: Dio()..httpClientAdapter = adapter,
        );

        await expectLater(
          service.fetchRaw(
            'https://sub.example/to/token',
            identity: const SubscriptionFetchIdentity(
              enabled: true,
              userAgent: 'v2rayN/7.24.9',
            ),
          ),
          throwsA(isA<SubscriptionFetchException>()),
        );
      },
    );
  });

  group('HTTP 4xx error responses preserve HTTP status instead of configInvalid', () {
    test('HTTP 404 with plain/JSON error body maps to subUrlInvalid', () async {
      final storage = await buildStorageService();
      final dio = Dio();
      dio.httpClientAdapter = _ScenarioAdapter(
        (options) => throw DioException.badResponse(
          statusCode: 404,
          requestOptions: options,
          response: Response(
            requestOptions: options,
            statusCode: 404,
            data: '{"status":false,"message":"not found"}',
          ),
        ),
      );
      SubscriptionService.debugLookupHost = (_) async => [
        InternetAddress('203.0.113.10'),
      ];
      addTearDown(() => SubscriptionService.debugLookupHost = null);

      final failingFallbackService = SubscriptionService(
        storage,
        dio: dio,
        httpClientFactory: () => _FixedStatusHttpClient(
          statusCode: 404,
          body: '{"status":false,"message":"not found"}',
          contentType: ContentType.json,
        ),
      );

      Object? caught;
      try {
        await failingFallbackService.fetchRaw('https://sub.example/to/missing');
      } catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(explainError(caught!).code, UiErrorCode.subUrlInvalid);
      failingFallbackService.close();
    });
  });

  group('independent audit regression suite', () {
    test('Clash YAML with groups + trailing inline AWG keeps both Clash nodes, template, and AWG', () async {
      const clashWithAwg = '''
mixed-port: 7890
proxies:
  - name: "NL VLESS"
    type: vless
    server: 203.0.113.10
    port: 443
    uuid: 00000000-0000-4000-8000-000000000001
    tls: true
    servername: example.com
    network: tcp
proxy-groups:
  - name: "Main"
    type: select
    proxies: ["NL VLESS"]
  - name: "YouTube"
    type: select
    proxies: ["NL VLESS", "DIRECT"]
rules:
  - DOMAIN-SUFFIX,youtube.com,YouTube
  - MATCH,Main
$_awgTailUtf8''';

      final storage = await buildStorageService();
      final adapter = _ScenarioAdapter(
        (_) => ResponseBody.fromString(
          clashWithAwg,
          200,
          headers: {
            'content-type': ['text/yaml; charset=utf-8'],
          },
        ),
      );
      final service = SubscriptionService(
        storage,
        dio: Dio()..httpClientAdapter = adapter,
      );

      final result = await service.fetchRaw('https://sub.example/to/clash-awg');
      expect(result.configs, hasLength(2));
      expect(ServerItem.fromRaw(result.configs[0]).protocol, 'vless');
      expect(ServerItem.fromRaw(result.configs[1]).protocol, 'awg');
      expect(result.clashTemplate, isNotNull);
    });

    test('base64 link list followed by inline AWG extracts both decoded links and AWG', () {
      final b64Links = base64.encode(
        utf8.encode(
          'vless://00000000-0000-4000-8000-000000000001@203.0.113.10:443?security=tls&type=tcp#B64Node',
        ),
      );
      final payload = '$b64Links\n$_awgTailUtf8';

      final configs = SubscriptionBodyParser.parseBody(payload);
      expect(configs, hasLength(2));
      expect(ServerItem.fromRaw(configs[0]).displayName, 'B64Node');
      expect(ServerItem.fromRaw(configs[1]).protocol, 'awg');
    });

    test('two consecutive AWG blocks keep their own names without stealing remarks', () {
      final secondAwg = _awgTailUtf8
          .replaceFirst('203.0.113.204:47123', '203.0.113.205:47124')
          .replaceFirst('#🇳🇱 Нидерланды (AWG)', '');
      final payload = '$_awgTailUtf8\n\n# 🇩🇪 Германия (AWG)\n$secondAwg';

      final configs = SubscriptionBodyParser.parseBody(payload);
      expect(configs, hasLength(2));
      expect(ServerItem.fromRaw(configs[0]).displayName, '🇳🇱 Нидерланды (AWG)');
      expect(ServerItem.fromRaw(configs[1]).displayName, '🇩🇪 Германия (AWG)');
    });

    test('leading # Name after links, #happ://routing, empty ###, and glued }][Interface] all preserve AWG name', () {
      final unnamedAwg = _awgTailUtf8.replaceFirst('#🇳🇱 Нидерланды (AWG)', '');
      final afterLink =
          'vless://00000000-0000-4000-8000-000000000001@203.0.113.10:443?security=tls&type=tcp#First\n'
          '# 🇫🇮 Финляндия (AWG)\n'
          '$unnamedAwg';
      final parsedAfterLink = SubscriptionBodyParser.parseBody(afterLink);
      expect(parsedAfterLink, hasLength(2));
      expect(
        ServerItem.fromRaw(parsedAfterLink[1]).displayName,
        '🇫🇮 Финляндия (AWG)',
      );

      final withRoutingAndDivider =
          '#happ://routing/add/eyJydWxlcyI6W119\n'
          '###\n'
          '$_awgTailUtf8';
      final parsedWithRouting = SubscriptionBodyParser.parseBody(
        withRoutingAndDivider,
      );
      expect(parsedWithRouting, hasLength(1));
      expect(
        ServerItem.fromRaw(parsedWithRouting.single).displayName,
        '🇳🇱 Нидерланды (AWG)',
      );

      final gluedJsonAndAwg =
          '${jsonEncode([_xrayNode('Glued Xray', 443)])}$_awgTailUtf8';
      final parsedGlued = SubscriptionBodyParser.parseBody(gluedJsonAndAwg);
      expect(parsedGlued, hasLength(2));
      expect(ServerItem.fromRaw(parsedGlued[0]).protocol, 'custom');
      expect(ServerItem.fromRaw(parsedGlued[1]).protocol, 'awg');
    });

    test('base64 Xray JSON line with = padding right after [Peer] is not swallowed into AWG', () {
      final xrayB64 = base64Url.encode(
        utf8.encode(jsonEncode(_xrayNode('After AWG', 8443))),
      );
      expect(xrayB64, endsWith('='));
      final payload = '$_awgTailUtf8\n$xrayB64';

      final configs = SubscriptionBodyParser.parseBody(payload);
      expect(configs, hasLength(2));
      final names = [for (final c in configs) ServerItem.fromRaw(c).displayName];
      expect(names, containsAll(['After AWG', '🇳🇱 Нидерланды (AWG)']));
    });

    test('HTML <pre> wrapper does not strip AmneziaWG I1 <b 0x...> signature tags', () {
      final awgWithI1 = _awgTailUtf8.replaceFirst(
        'H4 = 4\n',
        'H4 = 4\nI1 = <b 0xc100000001><rc 8><t><r 100>\n',
      );
      final html = '<html><body><pre>$awgWithI1</pre></body></html>';
      final extracted = SubscriptionBodyParser.extractConfigsFromHtml(html);
      expect(extracted, isNotNull);
      expect(extracted, hasLength(1));
      expect(extracted!.single, contains('I1 = <b 0xc100000001><rc 8><t><r 100>'));
    });

    test('vmess base64, Clash socks5, and sing-box 0.0.0.0:1 device-limit stubs all map to deviceLimit', () {
      final vmessStub =
          'vmess://${base64.encode(utf8.encode(jsonEncode({
            'v': '2',
            'ps': '❌ Лимит устройств исчерпан',
            'add': '0.0.0.0',
            'port': '1',
            'id': '00000000-0000-4000-8000-000000000000',
            'aid': '0',
            'net': 'tcp',
          })))}';
      expect(
        () => SubscriptionBodyParser.parseBody(vmessStub),
        throwsA(
          predicate<Object>(
            (e) => explainError(e).code == UiErrorCode.deviceLimit,
          ),
        ),
      );

      const clashSocksStub = '''
proxies:
  - name: "❌ Лимит устройств исчерпан"
    type: socks5
    server: 0.0.0.0
    port: 1
proxy-groups:
  - name: P
    type: select
    proxies: ["❌ Лимит устройств исчерпан"]
rules:
  - MATCH,P
''';
      expect(
        () => SubscriptionBodyParser.parseBody(clashSocksStub),
        throwsA(
          predicate<Object>(
            (e) => explainError(e).code == UiErrorCode.deviceLimit,
          ),
        ),
      );

      final singboxStub = jsonEncode({
        'outbounds': [
          {
            'type': 'vless',
            'tag': '❌ Лимит устройств исчерпан',
            'server': '0.0.0.0',
            'server_port': 1,
            'uuid': '00000000-0000-4000-8000-000000000000',
          },
          {'type': 'direct', 'tag': 'direct'},
        ],
      });
      expect(
        () => SubscriptionBodyParser.parseBody(singboxStub),
        throwsA(
          predicate<Object>(
            (e) => explainError(e).code == UiErrorCode.deviceLimit,
          ),
        ),
      );
    });

    test('expired stub with informational device count line does not false-match deviceLimit', () {
      const expiredWithInfo =
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?type=tcp#❌ Подписка истекла\n'
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?type=tcp#📱 Лимит устройств: 1 / 3';
      expect(
        () => SubscriptionBodyParser.parseBody(expiredWithInfo),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('expired'),
          ),
        ),
      );
    });

    test('sameServerKeyOf ignores leading # Name changes on AWG configs', () {
      const confA = '# 🇳🇱 Нидерланды [15%]\n[Interface]\nPrivateKey = $_privKey\nAddress = 10.0.0.2/32\n[Peer]\nPublicKey = $_pubKey\nEndpoint = 203.0.113.1:51820';
      const confB = '# 🇳🇱 Нидерланды [42%]\n[Interface]\nPrivateKey = $_privKey\nAddress = 10.0.0.2/32\n[Peer]\nPublicKey = $_pubKey\nEndpoint = 203.0.113.1:51820';
      expect(sameServerKeyOf(confA), sameServerKeyOf(confB));
    });

    test('pasting mixed text subscription skips #profile-title comments and text/html device-limit stub stops in 1 request', () async {
      final pasted = splitServerImportPayload(
        '#profile-title: My Provider\n#announce: Welcome\n$_plainLinksAndAwg',
      );
      expect(pasted, hasLength(5));
      expect(pasted.every((c) => !c.startsWith('#profile-title')), isTrue);

      expect(
        explainError(
          const FormatException(
            'Unsupported subscription format: JSON array config',
          ),
        ).code,
        UiErrorCode.configInvalid,
      );

      final storage = await buildStorageService();
      final adapter = _ScenarioAdapter(
        (_) => ResponseBody.fromString(
          'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1?type=tcp#❌ Лимит устройств исчерпан',
          200,
          headers: {
            'content-type': ['text/html; charset=utf-8'],
          },
        ),
      );
      final service = SubscriptionService(
        storage,
        dio: Dio()..httpClientAdapter = adapter,
      );
      Object? caught;
      try {
        await service.fetchRaw('https://sub.example/to/stub-no-header');
      } catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(explainError(caught!).code, UiErrorCode.deviceLimit);
      expect(adapter.requestedUserAgents, hasLength(1));
    });

    test('Round 2 re-audit: domain:443 expired stub, HTML <pre> JSON+AWG with v1/v3 CPS tags, and base64 meta+AWG', () async {
      expect(
        () => SubscriptionBodyParser.parseBody(
          'vless://00000000-0000-0000-0000-000000000000@panel.example.com:443?type=tcp#Subscription expired',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('expired'),
          ),
        ),
      );

      final awgAllCps = _awgTailUtf8.replaceFirst(
        'H4 = 4\n',
        'H4 = 4\nI1 = <b deadbeef><ds><dz 2><d><wt 5><wr><c>\n',
      );
      final htmlJsonAndAwg =
          '<html><body><pre>${jsonEncode([_xrayNode('HTML Xray', 443)])}\n$awgAllCps</pre></body></html>';
      final fromHtml = SubscriptionBodyParser.extractConfigsFromHtml(
        htmlJsonAndAwg,
      );
      expect(fromHtml, isNotNull);
      expect(fromHtml, hasLength(2));
      expect(ServerItem.fromRaw(fromHtml![0]).protocol, 'custom');
      expect(
        fromHtml[1],
        contains('I1 = <b deadbeef><ds><dz 2><d><wt 5><wr><c>'),
      );

      final routingJson = base64.encode(
        utf8.encode(
          jsonEncode({
            'Name': 'SubRoute',
            'GlobalProxy': 'true',
            'DirectSites': ['example.ru'],
          }),
        ),
      );
      final b64WithMeta = base64.encode(
        utf8.encode(
          '#profile-title: Encoded Title\n'
          '#happ://routing/add/$routingJson\n'
          'vless://00000000-0000-4000-8000-000000000001@203.0.113.10:443?security=tls&type=tcp#B64MetaNode',
        ),
      );
      final storage = await buildStorageService();
      final adapter = _ScenarioAdapter(
        (_) => ResponseBody.fromString(
          '$b64WithMeta\n$_awgTailUtf8',
          200,
          headers: {
            'content-type': ['text/plain; charset=utf-8'],
          },
        ),
      );
      final service = SubscriptionService(
        storage,
        dio: Dio()..httpClientAdapter = adapter,
      );
      final fetched = await service.fetchRaw('https://sub.example/to/b64-meta-awg');
      expect(fetched.configs, hasLength(2));
      expect(fetched.profile.title, 'Encoded Title');
      expect(fetched.routing, isNotNull);
    });
  });
}

class _FixedStatusHttpClient implements HttpClient {
  _FixedStatusHttpClient({
    required this.statusCode,
    required this.body,
    required this.contentType,
  });

  final int statusCode;
  final String body;
  final ContentType contentType;

  @override
  Duration? connectionTimeout;

  @override
  void close({bool force = false}) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FixedStatusRequest(
    uri: url,
    statusCode: statusCode,
    body: body,
    contentType: contentType,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FixedStatusRequest implements HttpClientRequest {
  _FixedStatusRequest({
    required this.uri,
    required this.statusCode,
    required this.body,
    required this.contentType,
  });

  @override
  final Uri uri;
  final int statusCode;
  final String body;
  final ContentType contentType;

  @override
  final HttpHeaders headers = _SimpleHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _FixedStatusResponse(
    statusCode: statusCode,
    body: utf8.encode(body),
    contentType: contentType,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FixedStatusResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FixedStatusResponse({
    required this.statusCode,
    required List<int> body,
    required ContentType contentType,
  }) : _bytes = body,
       headers = _SimpleHttpHeaders()..contentType = contentType;

  final List<int> _bytes;

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(_bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SimpleHttpHeaders implements HttpHeaders {
  final _map = <String, List<String>>{};

  @override
  ContentType? contentType;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = ['$value'];
  }

  @override
  String? value(String name) => _map[name.toLowerCase()]?.firstOrNull;

  @override
  void forEach(void Function(String name, List<String> values) action) {
    if (contentType != null) {
      action('content-type', [contentType.toString()]);
    }
    _map.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
