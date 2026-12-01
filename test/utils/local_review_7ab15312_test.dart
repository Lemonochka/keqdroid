import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/services/connections_service.dart';
import 'package:keqdroid/services/mihomo_groups_api.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/awg_uri.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/proxy_link.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';

import '../helpers/test_storage.dart';

void main() {
  setUp(() {
    Socks5Credentials().init('testuser', 'testpass');
    SubscriptionService.debugLookupHost = null;
    ConnectionsService.debugClashPort = null;
    DohLookup.debugDohTransport = null;
    DohLookup.debugDohQuery = null;
    DohLookup.resetCooldownForTesting();
  });

  tearDown(() {
    SubscriptionService.debugLookupHost = null;
    ConnectionsService.debugClashPort = null;
    DohLookup.debugDohTransport = null;
    DohLookup.debugDohQuery = null;
    DohLookup.resetCooldownForTesting();
  });

  test(
    '1. повтор одного и того же SHA-256 пина сохраняет fingerprint в Mihomo, а разные пины уводят ссылку на Xray или дают явную ошибку',
    () {
      final rawBytes = List<int>.generate(32, (i) => (i * 7 + 3) & 0xff);
      final expectedHex = rawBytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final b64Pin = 'sha256/${base64.encode(rawBytes)}';
      final dashPin = [
        for (var i = 0; i < 32; i++)
          rawBytes[i].toRadixString(16).padLeft(2, '0').toUpperCase(),
      ].join('-');

      final otherHex = List<int>.filled(
        32,
        0xab,
      ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

      // Один и тот же пин в двух записях — отпечаток обязан сохраниться
      final hySame = MihomoConfigGen.buildProxies(
        'hysteria2://pass@hy.example.com:443?sni=hy.example.com&pinSHA256=$b64Pin,$dashPin#Hy',
      ).single;
      expect(hySame['fingerprint'], expectedHex);

      final anySame = MihomoConfigGen.buildProxies(
        'anytls://pass@any.example.com:443?sni=any.example.com&hpkp=$b64Pin,$dashPin#Any',
      ).single;
      expect(anySame['fingerprint'], expectedHex);

      final vlessSame = MihomoConfigGen.buildProxies(
        'vless://00000000-0000-4000-8000-000000000001@v.example.com:443?security=tls&sni=v.example.com&pcs=${Uri.encodeQueryComponent('$b64Pin,$dashPin')}#V',
      ).single;
      expect(vlessSame['fingerprint'], expectedHex);

      // Два разных пина: выбор ядра переключает совместимые ссылки на Xray
      final hyTwoChoice = resolveVpnBackend(
        config:
            'hysteria2://pass@hy.example.com:443?sni=hy.example.com&pinSHA256=$expectedHex,$otherHex#Hy2',
        preference: 'mihomo',
        mihomoAvailable: true,
      );
      expect(hyTwoChoice.backend, VpnBackend.xray);

      final vlessTwoChoice = resolveVpnBackend(
        config:
            'vless://00000000-0000-4000-8000-000000000001@v.example.com:443?security=tls&sni=v.example.com&pcs=$expectedHex,$otherHex#V2',
        preference: 'mihomo',
        mihomoAvailable: true,
      );
      expect(vlessTwoChoice.backend, VpnBackend.xray);

      // Прямой вызов MihomoConfigGen на двух разных пинах обязан бросать ошибку, а не молча снимать пиннинг
      expect(
        () => MihomoConfigGen.buildProxies(
          'anytls://pass@any.example.com:443?sni=any.example.com&hpkp=$expectedHex,$otherHex#Any2',
        ),
        throwsArgumentError,
      );
      expect(
        () => MihomoConfigGen.buildProxies(
          'hysteria2://pass@hy.example.com:443?sni=hy.example.com&pinSHA256=$expectedHex,$otherHex#Hy2',
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    '2. CustomXrayConfig.mergeDns переносит проверенный адрес доменного узла из резервного dns.hosts',
    () {
      final rawJson = jsonEncode({
        'dns': {
          'servers': ['77.88.8.8'],
        },
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'edge.provider.example',
                  'port': 443,
                  'users': [
                    {
                      'id': '00000000-0000-4000-8000-000000000001',
                      'encryption': 'none',
                    },
                  ],
                },
              ],
            },
          },
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
      });

      final session =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  rawJson,
                  const AppSettings(),
                  resolvedServerIp: '198.51.100.27',
                ),
              )
              as Map<String, dynamic>;

      final dns = session['dns'] as Map<String, dynamic>;
      final hosts = dns['hosts'] as Map<String, dynamic>?;
      expect(hosts, isNotNull);
      expect(hosts!['edge.provider.example'], '198.51.100.27');
    },
  );

  test(
    '3. generatePingConfig при привязке к интерфейсу сохраняет доменный DNS провайдера и bootstrap-правила',
    () {
      final rawJson = jsonEncode({
        'dns': {
          'servers': [
            {
              'address': '77.88.8.8',
              'domains': ['domain:provider.example'],
              'expectIPs': ['198.51.100.0/24'],
              'skipFallback': true,
            },
          ],
        },
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'edge.provider.example',
                  'port': 443,
                  'users': [
                    {
                      'id': '00000000-0000-4000-8000-000000000001',
                      'encryption': 'none',
                    },
                  ],
                },
              ],
            },
          },
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
      });

      final bound =
          jsonDecode(
                ConfigGeneratorV2.generatePingConfig(
                  rawJson,
                  const AppSettings(),
                  socksPort: 28150,
                  outboundInterface: 'Ethernet',
                ),
              )
              as Map<String, dynamic>;

      final servers = (bound['dns'] as Map<String, dynamic>)['servers'] as List;
      expect(
        servers.any(
          (s) =>
              s is Map &&
              s['address'] == 'tcp+local://77.88.8.8:53' &&
              (s['domains'] as List?)?.contains('domain:provider.example') ==
                  true &&
              (s['expectIPs'] as List?)?.contains('198.51.100.0/24') == true,
        ),
        isTrue,
      );
      expect(
        servers.any(
          (s) =>
              s is Map &&
              (s['domains'] as List?)?.contains('full:edge.provider.example') ==
                  true,
        ),
        isTrue,
      );
    },
  );

  test(
    '4. пустой #profile-title: перед строкой сервера не захватывает ссылку в заголовок профиля',
    () {
      const body =
          '#profile-title:\n'
          'vless://secret-uuid@198.51.100.10:443?security=tls&sni=a.example#DE\n';
      final parsed = SubscriptionProfileHeaders.empty.withBody(body);
      expect(parsed.title, isNull);

      const validBody =
          '#profile-title: Clean Name\r\n'
          'vless://secret-uuid@198.51.100.10:443?security=tls&sni=a.example#DE\r\n';
      expect(
        SubscriptionProfileHeaders.empty.withBody(validBody).title,
        'Clean Name',
      );
    },
  );

  test(
    '5. tryNormalizeShadowsocks сохраняет символ / внутри стандартного Base64 и не обнуляет порт',
    () {
      // 'aes-256-gcm:pa?ss@198.51.100.9:8388' кодируется в стандартный Base64 со слэшем внутри
      final rawB64 = base64.encode(
        utf8.encode('aes-256-gcm:pa?ss@198.51.100.9:8388'),
      );
      expect(rawB64, contains('/'));

      final link = 'ss://$rawB64/#LegacySS';
      final normalized = ProxyLink.tryNormalizeShadowsocks(link);
      final item = ServerItem.fromRaw(normalized);
      expect(item.port, 8388);
      expect(item.address, '198.51.100.9');

      final proxy = MihomoConfigGen.buildProxies(link).single;
      expect(proxy['port'], 8388);
      expect(proxy['password'], 'pa?ss');
    },
  );

  test(
    '6. AwgUri.toConf раскрывает старую пару числовых DNS через дефис и сохраняет домены поиска с дефисом',
    () {
      final priv = base64.encode(List<int>.filled(32, 1));
      final pub = base64.encode(List<int>.filled(32, 2));
      final conf = AwgUri.toConf(
        'wg://${Uri.encodeComponent(priv)}@198.51.100.20:51820'
        '?publicKey=${Uri.encodeQueryComponent(pub)}'
        '&address=10.8.0.2/32'
        '&dns=1.1.1.1-8.8.8.8,corp-lan.internal#WG',
      );
      expect(conf, contains('DNS = 1.1.1.1, 8.8.8.8, corp-lan.internal'));

      final proxy = MihomoConfigGen.buildProxies(conf).single;
      expect(proxy['dns'], ['1.1.1.1', '8.8.8.8']);
    },
  );

  test(
    '7. обновление подписки не путает Mieru-пароли и AWG-ключи разного регистра в _stableKey',
    () async {
      final storage = await buildStorageService();
      final sub = Subscription.create(
        name: 'Sub',
        url: 'https://sub.example.com/list',
      );
      await storage.upsertSubscription(sub);

      const upperOld =
          'mierus://alice:ABC@198.51.100.50:8443?transport=TCP&multiplexing=MULTIPLEXING_LOW#Upper';
      const lowerOld =
          'mierus://alice:abc@198.51.100.50:8443?transport=TCP&multiplexing=MULTIPLEXING_LOW#Lower';

      final sUpper = ServerItem.fromRaw(
        upperOld,
        subscriptionId: sub.id,
      ).copyWith(
        pinnedAt: DateTime.utc(2026, 12, 1),
        customName: 'Pinned Upper',
      );
      final sLower = ServerItem.fromRaw(lowerOld, subscriptionId: sub.id);
      await storage.replaceServersBySubscription(sub.id, [sLower, sUpper]);

      // В новом ответе оба аккаунта обновили параметр multiplexing:
      // аккаунт с паролем abc НЕ должен забрать id и закрепление аккаунта ABC.
      const lowerUpdated =
          'mierus://alice:abc@198.51.100.50:8443?transport=TCP&multiplexing=MULTIPLEXING_HIGH#Lower';
      const upperUpdated =
          'mierus://alice:ABC@198.51.100.50:8443?transport=TCP&multiplexing=MULTIPLEXING_HIGH#Upper';

      final dio = Dio()
        ..httpClientAdapter = _StringAdapter('$lowerUpdated\n$upperUpdated\n');
      final svc = SubscriptionService(storage, dio: dio);
      final result = await svc.updateSubscription(sub);
      expect(result.success, isTrue);

      final after = await storage.getServers();
      expect(after, hasLength(2));
      final gotLower = after.firstWhere((s) => s.config.contains('alice:abc@'));
      final gotUpper = after.firstWhere((s) => s.config.contains('alice:ABC@'));
      expect(gotLower.id, sLower.id);
      expect(gotLower.isPinned, isFalse);
      expect(gotUpper.id, sUpper.id);
      expect(gotUpper.isPinned, isTrue);
      expect(gotUpper.customName, 'Pinned Upper');
    },
  );

  test(
    '8. hostResolvesToDisallowedIp работает fail-closed при сбое или пустом ответе DNS',
    () async {
      SubscriptionService.debugLookupHost = (_) async =>
          throw const SocketException('DNS timeout');
      expect(
        await SubscriptionService.hostResolvesToDisallowedIp('sub.example.com'),
        isTrue,
      );

      SubscriptionService.debugLookupHost = (_) async => const [];
      expect(
        await SubscriptionService.hostResolvesToDisallowedIp('sub.example.com'),
        isTrue,
      );
    },
  );

  test(
    '9. RuleListService не зависает на редиректе с бесконечным телом ответа',
    () async {
      final root = await Directory.systemTemp.createTemp('keq_rule_redir_');
      addTearDown(() => root.delete(recursive: true));

      final finalServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => finalServer.close(force: true));
      finalServer.listen((req) {
        req.response
          ..statusCode = 200
          ..write('example.org\n')
          ..close();
      });

      final hangingRedirect = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final openClients = <Socket>[];
      addTearDown(() async {
        for (final c in openClients) {
          c.destroy();
        }
        await hangingRedirect.close();
      });
      hangingRedirect.listen((client) {
        openClients.add(client);
        client.listen((_) {
          final target = 'http://127.0.0.1:${finalServer.port}/rules.txt';
          client.write(
            'HTTP/1.1 302 Found\r\n'
            'Location: $target\r\n'
            'Content-Length: 100000\r\n'
            '\r\n'
            'partial',
          );
          // Сервер специально не досылает тело и не закрывает сокет.
        });
      });

      final svc = RuleListService(
        root: () async => root,
        allowPlainHttp: true,
      );
      final status = await svc
          .refresh('http://127.0.0.1:${hangingRedirect.port}/start.txt')
          .timeout(const Duration(seconds: 15));
      expect(status.loaded, isTrue);
      expect(status.domains, 1);
    },
  );

  test(
    '10. MihomoGroupsApi.switchGroupAndCloseStale снимает список соединений до PUT и не рвёт новые сокеты нового узла',
    () async {
      final events = <String>[];
      final deleted = <String>[];
      var switched = false;
      final closeDone = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      ConnectionsService.debugClashPort = server.port;

      server.listen((req) async {
        if (req.method == 'GET' && req.uri.path == '/connections') {
          events.add('GET /connections');
          final conns = [
            {
              'id': 'stale-before-put',
              'chains': ['NodeOld', 'Proxy'],
            },
            if (switched)
              {
                'id': 'fresh-after-put',
                'chains': ['NodeNew', 'Proxy'],
              },
          ];
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'connections': conns}));
          await req.response.close();
          return;
        }
        if (req.method == 'PUT' && req.uri.path == '/proxies/Proxy') {
          events.add('PUT /proxies/Proxy');
          switched = true;
          req.response.statusCode = 204;
          await req.response.close();
          return;
        }
        if (req.method == 'DELETE' &&
            req.uri.path.startsWith('/connections/')) {
          final id = Uri.decodeComponent(
            req.uri.path.substring('/connections/'.length),
          );
          events.add('DELETE $id');
          deleted.add(id);
          req.response.statusCode = 204;
          await req.response.close();
          if (!closeDone.isCompleted) closeDone.complete();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final ok = await MihomoGroupsApi.switchGroupAndCloseStale(
        'Proxy',
        member: 'NodeNew',
      );
      expect(ok, isTrue);
      await closeDone.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(events.sublist(0, 2), ['GET /connections', 'PUT /proxies/Proxy']);
      expect(deleted, ['stale-before-put']);
    },
  );

  test(
    '11. прямая загрузка подписки делает ровно один DNS-запрос в connectionFactory и блокирует приватный/ошибочный ответ',
    () async {
      final storage = await buildStorageService();
      var lookups = 0;
      SubscriptionService.debugLookupHost = (host) async {
        lookups++;
        return [InternetAddress('192.168.1.1')];
      };

      final svc = SubscriptionService(storage);
      await expectLater(
        () => svc.fetchRaw('https://rebind.example.com/sub'),
        throwsA(isA<Exception>()),
      );
      expect(lookups, 1);

      // И при пустом или упавшем DNS — тоже fail-closed за 1 обращение
      var failedLookups = 0;
      SubscriptionService.debugLookupHost = (host) async {
        failedLookups++;
        throw const SocketException('DNS unreachable');
      };
      await expectLater(
        () => svc.fetchRaw('https://broken-dns.example.com/sub'),
        throwsA(isA<Exception>()),
      );
      expect(failedLookups, 1);
    },
  );

  test(
    '12. DohLookup учитывает dnsHosts, сплит-DNS, свои DNS и прокси активного VPN',
    () async {
      final seenCalls = <({String host, List<String> endpoints, int? proxy})>[];
      DohLookup.debugDohTransport =
          (host, {required endpoints, required localHttpProxyPort}) async {
            seenCalls.add((
              host: host,
              endpoints: endpoints,
              proxy: localHttpProxyPort,
            ));
            return '198.51.100.88';
          };

      // 1) Статическая запись из dnsHosts возвращается сразу без обращения к 1.1.1.1
      final fromHosts = await DohLookup.resolveServerAddress(
        'edge.myvpn.example',
        settings: const AppSettings(
          xrayCore: XrayCoreSettings(
            dnsHosts: 'edge.myvpn.example 203.0.113.42',
          ),
        ),
      );
      expect(fromHosts, '203.0.113.42');
      expect(seenCalls, isEmpty);

      // 2) При раздельном DNS домен из Direct не отправляется на публичный 1.1.1.1, а идёт в системный резолвер
      final splitIp = await DohLookup.resolveServerAddress(
        'gw.corp.example',
        settings: const AppSettings(
          directRules: 'domain:corp.example',
          xrayCore: XrayCoreSettings(dnsSplitDirectDomains: true),
        ),
        systemLookup: (_) async => [InternetAddress('203.0.113.55')],
      );
      expect(splitIp, '203.0.113.55');
      expect(seenCalls, isEmpty);

      // 3) Свои DNS с собственным IP-DoH используют только указанный пользователем сервер и локальный прокси активного VPN
      final customDohIp = await DohLookup.resolveServerAddress(
        'node.example.net',
        settings: const AppSettings(
          xrayCore: XrayCoreSettings(
            dnsUseCustom: true,
            dnsServers: 'https://9.9.9.9/dns-query',
          ),
        ),
        localHttpProxyPort: 2081,
      );
      expect(customDohIp, '198.51.100.88');
      expect(seenCalls, hasLength(1));
      expect(seenCalls.single.endpoints, ['https://9.9.9.9/dns-query']);
      expect(seenCalls.single.proxy, 2081);
    },
  );
}

class _StringAdapter implements HttpClientAdapter {
  _StringAdapter(this.body);

  final String body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
    },
  );

  @override
  void close({bool force = false}) {}
}
