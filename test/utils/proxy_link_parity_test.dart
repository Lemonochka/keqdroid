import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/hysteria_uri.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/server_config_form.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';
import 'package:mocktail/mocktail.dart';

class _MockStorageService extends Mock implements StorageService {}

void main() {
  registerFallbackValue(const Subscription(id: '', name: '', url: ''));
  registerFallbackValue(<ServerItem>[]);

  group('Выравнивание разбора ссылок между точками входа и ядрами', () {
    test(
      '1. vmess:// AEAD (uuid@host:port) и base64url проходят validateServerConfig, ServerItem и vpn_core_support',
      () {
        const aead =
            'vmess://11111111-1111-1111-1111-111111111111@edge.example.com:8443'
            '?encryption=auto&type=xhttp&security=tls&sni=edge.example.com#AEAD%20Node';
        expect(ServersNotifier.validateServerConfig(aead), isNull);

        final item = ServerItem.fromRaw(aead);
        expect(item.protocol, 'vmess');
        expect(item.address, 'edge.example.com');
        expect(item.port, 8443);
        expect(item.displayName, 'AEAD Node');
        // xhttp у vmess поддерживает только xray
        expect(backendsForLink(aead), {VpnBackend.xray});

        final jsonMap = {
          'v': '2',
          'ps': 'UrlSafe_Node',
          'add': 'vmess-url.example.com',
          'port': '443',
          'id': '11111111-1111-1111-1111-111111111111',
          'aid': '0',
          'net': 'ws',
          'type': 'none',
          'path': '/ws?a=1&b=2~test_long_padding_check_for_url_safe',
          'tls': 'tls',
        };
        final b64Url = base64Url
            .encode(utf8.encode(jsonEncode(jsonMap)))
            .replaceAll('=', '');
        final urlSafeVmess = 'vmess://$b64Url';
        expect(ServersNotifier.validateServerConfig(urlSafeVmess), isNull);
      },
    );

    test(
      '2. hysteria2:// с прыгающими портами и без порта (дефолт 443) работают в ServerItem, validateServerConfig и HysteriaLinkParams.isV1',
      () {
        const hopping =
            'hysteria2://secret@hy.example.com:20000-20050,443?sni=hy.example.com#HopNode';
        expect(ServersNotifier.validateServerConfig(hopping), isNull);
        final hopItem = ServerItem.fromRaw(hopping);
        expect(hopItem.address, 'hy.example.com');
        expect(hopItem.port, 20000);
        expect(hopItem.displayName, 'HopNode');

        const portless =
            'hy2://secret@hy-default.example.com?sni=hy-default.example.com#DefaultPort';
        expect(ServersNotifier.validateServerConfig(portless), isNull);
        final defItem = ServerItem.fromRaw(portless);
        expect(defItem.address, 'hy-default.example.com');
        expect(defItem.port, 443);
        expect(defItem.displayName, 'DefaultPort');

        const v1Hopping =
            'hysteria://hy.example.com:20000-20050?auth_str=secret&upmbps=50&downmbps=100';
        expect(HysteriaLinkParams.isV1(v1Hopping), isTrue);
      },
    );

    test(
      '3. pinSHA256 с символом + не превращается в пробел в Xray config_gen и редакторе формы сервера',
      () {
        const pin = 'sha256/AbCdEf+GhIjKlMnOpQrStUvWxYz0123456789+AbCd=';
        const link =
            'hysteria2://secret@hy.example.com:443?sni=hy.example.com&pinSHA256=$pin#Pinned';
        final rawXray = ConfigGeneratorV2.generateConfig(
          link,
          const AppSettings(),
        );
        final decoded = jsonDecode(rawXray) as Map<String, dynamic>;
        final outbounds = decoded['outbounds'] as List<dynamic>;
        final proxy =
            outbounds.firstWhere((o) => (o as Map)['tag'] == 'proxy')
                as Map<String, dynamic>;
        final tls =
            (proxy['streamSettings'] as Map<String, dynamic>)['tlsSettings']
                as Map<String, dynamic>;
        expect(tls['pinnedPeerCertSha256'], pin);

        final form = ServerConfigForm();
        expect(form.parse(link), isNull);
        expect(form.parsedText['pinSHA256'], pin);
      },
    );

    test(
      '4. SubscriptionBodyParser извлекает ссылки wg://, wireguard:// и awg:// в профили AmneziaWG',
      () {
        const wgLink =
            'wg://cHJpdmF0ZWtleTEyMzQ1Njc4OTAxMjM0NTY3ODkwMTI=@198.51.100.10:51820'
            '?publicKey=cHVibGlja2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=&address=10.66.66.2/32&mtu=1420#WG-Sub';
        final parsed = SubscriptionBodyParser.parseBody(wgLink);
        expect(parsed, hasLength(1));
        final item = ServerItem.fromRaw(parsed.single);
        expect(item.protocol, 'awg');
        expect(item.address, '198.51.100.10');
        expect(item.port, 51820);
        expect(item.displayName, 'WG-Sub');
      },
    );

    test(
      '5. MihomoConfigGen снимает квадратные скобки с IPv6-адреса в ss://',
      () {
        final userInfo = base64Url
            .encode(utf8.encode('aes-128-gcm:secret'))
            .replaceAll('=', '');
        final ssIpv6 = 'ss://$userInfo@[2001:db8::1]:8388#IPv6-SS';
        final rawMihomo = MihomoConfigGen.generate(
          ssIpv6,
          const AppSettings(),
          socksPort: 10808,
        );
        final decoded = jsonDecode(rawMihomo) as Map<String, dynamic>;
        final proxies = decoded['proxies'] as List<dynamic>;
        final proxy = proxies.first as Map<String, dynamic>;
        expect(proxy['server'], '2001:db8::1');
        expect(proxy['port'], 8388);
      },
    );

    test(
      '6. SubscriptionService сохраняет пинг и индивидуальный id для каждого развёрнутого узла mierus:// при переименовании',
      () async {
        const oldLink1 =
            'mierus://alice:pass@mieru.example.com?port=1000&protocol=TCP#OldName:1000/TCP';
        const oldLink2 =
            'mierus://alice:pass@mieru.example.com?port=2000&protocol=UDP#OldName:2000/UDP';
        const newMultiLink =
            'mierus://alice:pass@mieru.example.com?port=1000&protocol=TCP&port=2000&protocol=UDP#NewName';

        final storage = _MockStorageService();
        var saved = <ServerItem>[];
        when(
          () => storage.getSettings(),
        ).thenAnswer((_) async => const AppSettings(shareDeviceHwid: false));
        when(() => storage.getServers()).thenAnswer(
          (_) async => [
            ServerItem(
              id: 'm-tcp',
              config: oldLink1,
              type: ServerItemType.subscription,
              subscriptionId: 's1',
              pingMs: 42,
            ),
            ServerItem(
              id: 'm-udp',
              config: oldLink2,
              type: ServerItemType.subscription,
              subscriptionId: 's1',
              pingMs: 84,
              autoSkip: true,
            ),
          ],
        );
        when(() => storage.getActiveServerId()).thenReturn(null);
        when(
          () => storage.replaceServersBySubscription(any(), any()),
        ).thenAnswer((inv) async {
          saved = inv.positionalArguments[1] as List<ServerItem>;
        });
        when(() => storage.upsertSubscription(any())).thenAnswer((_) async {});

        final dio = Dio()..httpClientAdapter = _StaticBodyAdapter(newMultiLink);
        final svc = SubscriptionService(storage, dio: dio);
        final res = await svc.updateSubscription(
          const Subscription(
            id: 's1',
            name: 'Sub',
            url: 'https://example.com/sub',
          ),
        );
        expect(res.success, isTrue);
        expect(saved, hasLength(2));
        expect(saved[0].id, 'm-tcp');
        expect(saved[0].pingMs, 42);
        expect(saved[1].id, 'm-udp');
        expect(saved[1].pingMs, 84);
        expect(saved[1].autoSkip, isTrue);
      },
    );

    test(
      '7. sha256/<base64> и дефисный hex в pinSHA256 и pcs приводятся к 64-символьному hex для Xray и Mihomo',
      () {
        const expectedHex =
            '6161616161616161616161616161616161616161616161616161616161616161';
        const b64Pin = 'sha256/YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=';
        const dashPin =
            '61-61-61-61-61-61-61-61-61-61-61-61-61-61-61-61-'
            '61-61-61-61-61-61-61-61-61-61-61-61-61-61-61-61';

        for (final pin in [b64Pin, dashPin]) {
          final hyLink =
              'hysteria2://pass@hy.example.com:443?sni=hy.example.com&pinSHA256=$pin#Hy';
          final xrayCfg =
              jsonDecode(
                    ConfigGeneratorV2.generateConfig(
                      hyLink,
                      const AppSettings(),
                    ),
                  )
                  as Map<String, dynamic>;
          final tls =
              (((xrayCfg['outbounds'] as List).first as Map)['streamSettings']
                      as Map)['tlsSettings']
                  as Map;
          expect(tls['pinnedPeerCertSha256'], expectedHex);

          final mihomoProxy = MihomoConfigGen.buildProxies(hyLink).first;
          expect(mihomoProxy['fingerprint'], expectedHex);
        }

        // несколько пинов через запятую не роняют mihomo (у него поле принимает ровно один отпечаток)
        const multiHy =
            'hysteria2://pass@hy.example.com:443?sni=hy.example.com&pinSHA256=$b64Pin,$dashPin#Hy';
        expect(
          MihomoConfigGen.buildProxies(
            multiHy,
          ).first.containsKey('fingerprint'),
          isFalse,
        );
        const multiAny =
            'anytls://pass@any.example.com:443?sni=any.example.com&hpkp=$b64Pin,$dashPin#Any';
        expect(
          MihomoConfigGen.buildProxies(
            multiAny,
          ).first.containsKey('fingerprint'),
          isFalse,
        );
      },
    );

    test(
      '8. ServerConfigForm открывает и пересобирает hy2:// без порта и с диапазоном портов, а wg:// декодирует %-имя из фрагмента',
      () {
        final portless = ServerConfigForm();
        expect(
          portless.parse(
            'hy2://secret@hy.example.com?sni=hy.example.com#HyNoPort',
          ),
          isNull,
        );
        expect(portless.parsedText['port'], '443');
        expect(int.tryParse(portless.parsedText['port']!), 443);

        final hopping = ServerConfigForm();
        expect(
          hopping.parse(
            'hysteria2://secret@hy.example.com:20000-20050,443?sni=hy.example.com#HyHop',
          ),
          isNull,
        );
        expect(hopping.parsedText['port'], '20000');
        expect(hopping.parsedText['mport'], '20000-20050,443');

        final wgParsed = SubscriptionBodyParser.parseBody(
          'wg://AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEE=@198.51.100.55:51820'
          '?publickey=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBI=&address=10.0.0.2/32#NL%201',
        );
        expect(wgParsed, hasLength(1));
        expect(ServerItem.fromRaw(wgParsed.single).displayName, 'NL 1');
      },
    );
  });
}

class _StaticBodyAdapter implements HttpClientAdapter {
  _StaticBodyAdapter(this.body);

  final String body;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      'content-type': ['text/plain; charset=utf-8'],
    },
  );
}
