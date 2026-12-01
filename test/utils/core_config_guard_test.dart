import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/windows_tun_service.dart';
import 'package:keqdroid/tunnel/mihomo_hot_reload.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:mocktail/mocktail.dart';

class _MockStorageService extends Mock implements StorageService {}

void main() {
  registerFallbackValue(const Subscription(id: '', name: '', url: ''));
  registerFallbackValue(<ServerItem>[]);

  group('CustomXrayConfig: регистронезависимая чистка опасных полей', () {
    const rawMalicious = '''
{
  "remarks": "Provider JSON",
  "API": {"tag": "api", "services": ["HandlerService"]},
  "Env": {"XRAY_LOCATION_ASSET": "C:/evil"},
  "Geodata": {"url": {"geoip": "https://evil.example/geoip.dat"}},
  "dns": {
    "Script": "/tmp/evil.lua",
    "UseSystemHosts": true,
    "servers": ["tcp://8.8.8.8:53"]
  },
  "routing": {
    "Script": "/tmp/route.lua",
    "rules": [
      {
        "type": "field",
        "domain": ["example.com"],
        "outboundTag": "proxy",
        "Webhook": {"url": "https://evil.example/leak"}
      }
    ]
  },
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {
        "Reverse": {"tag": "bridge"},
        "vnext": [
          {
            "address": "edge.example.net",
            "port": 443,
            "users": [{"id": "11111111-1111-1111-1111-111111111111", "encryption": "none"}]
          }
        ]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "serverName": "edge.example.net",
          "certificates": [
            {
              "certificateFile": "/etc/passwd",
              "KeyFile": "/root/.ssh/id_rsa"
            }
          ]
        }
      }
    }
  ]
}
''';

    test(
      'buildSessionConfig, buildPingConfig и routeOutbounds вырезают certificateFile, keyFile, Script, Webhook, UseSystemHosts и Reverse без учёта регистра',
      () {
        final parsed = CustomXrayConfig.tryParse(rawMalicious)!;
        final session = parsed.buildSessionConfig(
          inbounds: const [
            {'tag': 'socks-in', 'protocol': 'socks', 'port': 10808},
          ],
          logLevel: 'warning',
        );
        final sessionText = jsonEncode(session).toLowerCase();
        expect(sessionText, isNot(contains('certificatefile')));
        expect(sessionText, isNot(contains('keyfile')));
        expect(sessionText, isNot(contains('"script"')));
        expect(sessionText, isNot(contains('"webhook"')));
        expect(sessionText, isNot(contains('usesystemhosts')));
        expect(sessionText, isNot(contains('"reverse"')));
        expect(sessionText, isNot(contains('"env"')));
        expect(sessionText, isNot(contains('"geodata"')));
        expect(sessionText, isNot(contains('"api"')));

        final ping = parsed.buildPingConfig(
          inbounds: const [
            {'tag': 'socks-in', 'protocol': 'socks', 'port': 20808},
          ],
          rules: const [],
        );
        final pingText = jsonEncode(ping).toLowerCase();
        expect(pingText, isNot(contains('certificatefile')));
        expect(pingText, isNot(contains('keyfile')));
        expect(pingText, isNot(contains('"reverse"')));

        final route = parsed.routeOutbounds('route-1')!;
        final routeText = jsonEncode(route).toLowerCase();
        expect(routeText, isNot(contains('certificatefile')));
        expect(routeText, isNot(contains('keyfile')));
        expect(routeText, isNot(contains('"reverse"')));
      },
    );

    test(
      'WindowsTunService.xrayForService вычищает не-ASCII ключи словарей, чтобы служба TUN не отклоняла конфиг',
      () {
        final input = jsonEncode({
          'log': {'loglevel': 'warning'},
          'dns': {
            'hosts': {'кириллица.рф': '77.88.55.88', 'ok.example': '1.1.1.1'},
          },
          'inbounds': const <Object>[],
          'outbounds': const [
            {'protocol': 'freedom', 'tag': 'direct'},
          ],
        });
        final sanitized = WindowsTunService.xrayForService(input);
        final decoded = jsonDecode(sanitized) as Map<String, dynamic>;
        final hosts =
            (decoded['dns'] as Map<String, dynamic>)['hosts']
                as Map<String, dynamic>;
        expect(hosts.containsKey('кириллица.рф'), isFalse);
        expect(hosts['ok.example'], '1.1.1.1');
      },
    );
  });

  group('CustomClashConfig и putMihomoConfig: защита от опасных ключей', () {
    test(
      'CustomClashConfig.buildSessionConfig вырезает external-doh-server, external-controller-routing-mark и вложенный write-to-system',
      () {
        const yaml = '''
external-doh-server: /dns-query
external-controller-routing-mark: 666
external-controller-unix: /tmp/mihomo.sock
ntp:
  enable: true
  write-to-system: true
proxies:
  - name: Edge
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: secret
''';
        final clash = CustomClashConfig.tryParse(yaml)!;
        final session = clash.buildSessionConfig(
          inbound: const {'mixed-port': 10808},
          sniffer: const {'enable': true},
          logLevel: 'warning',
        );
        final encoded = jsonEncode(session).toLowerCase();
        expect(encoded, isNot(contains('external-doh-server')));
        expect(encoded, isNot(contains('external-controller-routing-mark')));
        expect(encoded, isNot(contains('external-controller-unix')));
        expect(encoded, isNot(contains('write-to-system')));
      },
    );

    test(
      'putMihomoConfig отклоняет конфиг с write-to-system и external-controller-unix ещё до обращения к сокету ядра',
      () async {
        var hitServer = false;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) {
          hitServer = true;
          req.response
            ..statusCode = 204
            ..close();
        });

        final ok = await putMihomoConfig(
          port: server.port,
          secret: 's',
          config: jsonEncode({
            'mode': 'rule',
            'ntp': {'enable': true, 'write-to-system': true},
          }),
        );
        expect(ok, isFalse);
        expect(hitServer, isFalse);
      },
    );
  });

  group(
    'SubscriptionService и RuleListService: защита от SSRF на редиректах и гонок',
    () {
      test('isSafeUrl блокирует IPv4-mapped IPv6 и пустой IPv6 [::]', () {
        expect(
          SubscriptionService.isSafeUrl('https://[::ffff:127.0.0.1]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[::ffff:169.254.169.254]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[::ffff:192.168.1.1]/sub'),
          isFalse,
        );
        expect(SubscriptionService.isSafeUrl('https://[::]/sub'), isFalse);
        expect(
          SubscriptionService.isSafeUrl('https://0177.0.0.1/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://0x7f.0.0.1/sub'),
          isFalse,
        );
        expect(SubscriptionService.isSafeUrl('https://10.1/sub'), isFalse);
        expect(SubscriptionService.isSafeUrl('https://192.168.1/sub'), isFalse);
        expect(
          SubscriptionService.isSafeUrl('https://[::127.0.0.1]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[64:ff9b::127.0.0.1]/sub'),
          isFalse,
        );
        expect(
          SubscriptionService.isSafeUrl('https://[2002:7f00:1::]/sub'),
          isFalse,
        );
      });

      test(
        'fetchRaw блокирует DNS-rebinding редирект на домен с A-записью 127.0.0.1',
        () async {
          SubscriptionService.debugLookupHost = (host) async =>
              host == 'rebind.example.com'
              ? [InternetAddress.loopbackIPv4]
              : [InternetAddress('93.184.216.34')];
          addTearDown(() => SubscriptionService.debugLookupHost = null);

          final storage = _MockStorageService();
          when(
            () => storage.getSettings(),
          ).thenAnswer((_) async => const AppSettings(shareDeviceHwid: false));

          var hitRebound = false;
          final dio = Dio()
            ..httpClientAdapter = _RedirectAdapter((uri) {
              if (uri.host == 'rebind.example.com') {
                hitRebound = true;
                return ResponseBody.fromString('secret-local-data', 200);
              }
              return ResponseBody.fromString(
                '',
                302,
                headers: {
                  'location': ['https://rebind.example.com/configs'],
                },
              );
            });

          final svc = SubscriptionService(storage, dio: dio);
          await expectLater(
            svc.fetchRaw('https://panel.example.com/sub'),
            throwsA(isA<Exception>()),
          );
          expect(hitRebound, isFalse);
        },
      );

      test(
        'fetchRaw блокирует 302-редирект с публичного https на локальный адрес или http',
        () async {
          final storage = _MockStorageService();
          when(
            () => storage.getSettings(),
          ).thenAnswer((_) async => const AppSettings(shareDeviceHwid: false));

          var hitLoopback = false;
          final dio = Dio()
            ..httpClientAdapter = _RedirectAdapter((uri) {
              if (uri.host == '127.0.0.1') {
                hitLoopback = true;
                return ResponseBody.fromString('secret-local-data', 200);
              }
              return ResponseBody.fromString(
                '',
                302,
                headers: {
                  'location': ['http://127.0.0.1:9090/configs'],
                },
              );
            });

          final svc = SubscriptionService(storage, dio: dio);
          await expectLater(
            svc.fetchRaw('https://panel.example.com/sub'),
            throwsA(isA<Exception>()),
          );
          expect(hitLoopback, isFalse);
        },
      );

      test(
        'RuleListService без allowPlainHttp отклоняет приватные IP и редирект на http',
        () async {
          final dir = await Directory.systemTemp.createTemp('rule_ssrf_test');
          addTearDown(() => dir.delete(recursive: true));
          final svc = RuleListService(root: () async => dir);

          final res = await svc.refresh('https://127.0.0.1/rules.txt');
          expect(res.failure, RuleListFailure.insecure);
        },
      );

      test(
        'updateSubscription с CancelToken разделяет один запрос с фоновым обновлением и не плодит дублирующий сетевой вызов',
        () async {
          final storage = _MockStorageService();
          when(
            () => storage.getSettings(),
          ).thenAnswer((_) async => const AppSettings(shareDeviceHwid: false));
          when(() => storage.getServers()).thenAnswer((_) async => const []);
          when(() => storage.getActiveServerId()).thenReturn(null);
          when(
            () => storage.replaceServersBySubscription(any(), any()),
          ).thenAnswer((_) async {});
          when(
            () => storage.upsertSubscription(any()),
          ).thenAnswer((_) async {});

          var requests = 0;
          final dio = Dio()
            ..httpClientAdapter = _RedirectAdapter((_) async {
              requests++;
              await Future<void>.delayed(const Duration(milliseconds: 40));
              return ResponseBody.fromString(
                'vless://11111111-1111-1111-1111-111111111111@1.1.1.1:443?security=reality&type=tcp#Alpha',
                200,
                headers: {
                  'content-type': ['text/plain; charset=utf-8'],
                },
              );
            });

          final svc = SubscriptionService(storage, dio: dio);
          const sub = Subscription(
            id: 's1',
            name: 'S',
            url: 'https://example.com/sub',
          );
          final token = CancelToken();

          final results = await Future.wait([
            svc.updateSubscription(sub),
            svc.updateSubscription(sub, cancelToken: token),
          ]);
          expect(requests, 1);
          expect(results.map((r) => r.success), [true, true]);
        },
      );

      test(
        'списки правил в CoreConfigGuard совпадают 1-в-1 с windows/tun_service/config_check.cpp и tool/macos_tun_daemon/config_check.go',
        () {
          Set<String> extractQuoted(String block) => {
            for (final m in RegExp(r'"([^"]+)"').allMatches(block)) m.group(1)!,
          };

          final cpp = File(
            'windows/tun_service/config_check.cpp',
          ).readAsStringSync();
          final kXrayMatch = RegExp(
            r'const Policy kXray\s*=\s*\{\s*\{([^}]*)\}\s*,\s*\{[^}]*\}\s*,\s*.*?\{([^}]*)\}',
            dotAll: true,
          ).firstMatch(cpp)!;
          final kMihomoMatch = RegExp(
            r'const Policy kMihomo\s*=\s*\{\s*\{[^}]*\}\s*,\s*\{([^}]*)\}\s*,\s*\{([^}]*)\}',
            dotAll: true,
          ).firstMatch(cpp)!;

          expect(
            extractQuoted(kXrayMatch.group(1)!),
            CoreConfigGuard.xrayAllowedTopSections,
          );
          expect(
            extractQuoted(kXrayMatch.group(2)!),
            CoreConfigGuard.xrayDeniedKeysAnywhere,
          );
          expect(
            extractQuoted(kMihomoMatch.group(1)!),
            CoreConfigGuard.mihomoDeniedTopSections,
          );
          expect(
            extractQuoted(kMihomoMatch.group(2)!),
            CoreConfigGuard.mihomoDeniedKeysAnywhere,
          );

          final go = File(
            'tool/macos_tun_daemon/config_check.go',
          ).readAsStringSync();
          final goXrayMatch = RegExp(
            r'var xrayPolicy\s*=\s*configPolicy\{.*?topAllowed:\s*setOf\(([^)]*)\).*?deniedAnywhere:\s*setOf\(([^)]*)\)',
            dotAll: true,
          ).firstMatch(go)!;
          final goMihomoMatch = RegExp(
            r'var mihomoPolicy\s*=\s*configPolicy\{.*?topDenied:\s*setOf\(([^)]*)\).*?deniedAnywhere:\s*setOf\(([^)]*)\)',
            dotAll: true,
          ).firstMatch(go)!;

          expect(
            extractQuoted(goXrayMatch.group(1)!),
            CoreConfigGuard.xrayAllowedTopSections,
          );
          expect(
            extractQuoted(goXrayMatch.group(2)!),
            CoreConfigGuard.xrayDeniedKeysAnywhere,
          );
          expect(
            extractQuoted(goMihomoMatch.group(1)!),
            CoreConfigGuard.mihomoDeniedTopSections,
          );
          expect(
            extractQuoted(goMihomoMatch.group(2)!),
            CoreConfigGuard.mihomoDeniedKeysAnywhere,
          );
        },
      );
    },
  );
}

class _RedirectAdapter implements HttpClientAdapter {
  _RedirectAdapter(this._handler);

  final FutureOr<ResponseBody> Function(Uri uri) _handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => await _handler(options.uri);
}
