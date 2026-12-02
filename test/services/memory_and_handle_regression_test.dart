import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:keqdroid/core/app_logger.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/off_ui_isolate.dart';
import 'package:keqdroid/utils/provider_routing.dart';

typedef _GetCurrentProcessC = IntPtr Function();
typedef _GetCurrentProcessD = int Function();
typedef _GetProcessHandleCountC = IntPtr Function(
  IntPtr process,
  Pointer<Uint32> pdwHandleCount,
);
typedef _GetProcessHandleCountD = int Function(
  int process,
  Pointer<Uint32> pdwHandleCount,
);

int? _windowsHandleCount() {
  if (!Platform.isWindows) return null;
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final currentProcess = kernel32
      .lookupFunction<_GetCurrentProcessC, _GetCurrentProcessD>(
        'GetCurrentProcess',
      );
  final getHandleCount = kernel32
      .lookupFunction<_GetProcessHandleCountC, _GetProcessHandleCountD>(
        'GetProcessHandleCount',
      );
  return using((arena) {
    final out = arena<Uint32>();
    if (getHandleCount(currentProcess(), out) == 0) return null;
    return out.value;
  });
}

Future<int> _slowIsolateTask(int input) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  if (input < 0) throw StateError('boom $input');
  return input * 2;
}

class _TrackingAdapter implements HttpClientAdapter {
  _TrackingAdapter(this.body, {this.headers = const {}});

  final String body;
  final Map<String, List<String>> headers;
  bool closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(body, 200, headers: headers);
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

void main() {
  group('OffUiIsolate concurrency cap', () {
    tearDown(() {
      OffUiIsolate.forceRealIsolateForTest = false;
    });

    test('caps concurrent real isolates to maxConcurrent even on microtask bursts', () async {
      OffUiIsolate.forceRealIsolateForTest = true;
      var peakActive = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 2), (_) {
        final now = OffUiIsolate.activeCountForTest;
        if (now > peakActive) peakActive = now;
      });
      addTearDown(timer.cancel);

      final firstWave = <Future<int>>[
        for (var i = 1; i <= 5; i++) OffUiIsolate.run(_slowIsolateTask, i),
      ];
      late Future<int> barging1;
      late Future<int> barging2;
      final barged = Completer<void>();
      unawaited(
        firstWave.first.then((_) {
          barging1 = OffUiIsolate.run(_slowIsolateTask, 6);
          barging2 = OffUiIsolate.run(_slowIsolateTask, -1);
          barged.complete();
        }),
      );

      await barged.future;
      await expectLater(barging2, throwsStateError);
      final results = await Future.wait([...firstWave, barging1]);

      expect(results, [2, 4, 6, 8, 10, 12]);
      expect(peakActive, lessThanOrEqualTo(OffUiIsolate.maxConcurrent));
      expect(peakActive, greaterThanOrEqualTo(2));
      expect(OffUiIsolate.activeCountForTest, 0);
    });
  });

  group('Socket probe handle cleanup', () {
    test('repeated PingService.pingTcp does not leak OS socket handles', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((client) {
        // держим принятый сокет до закрытия клиентом, как настоящий SOCKS/HTTP-инбаунд ядра
        client.listen(
          (_) {},
          onDone: client.destroy,
          onError: (_) => client.destroy(),
        );
      });

      final item = ServerItem.fromRaw(
        'vless://11111111-2222-3333-4444-555555555555@127.0.0.1:${server.port}?security=none#Loopback',
      );

      final warmup = await PingService.pingTcp(item, timeoutSeconds: 2);
      expect(warmup.success, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final before = _windowsHandleCount();
      for (var i = 0; i < 80; i++) {
        final r = await PingService.pingTcp(item, timeoutSeconds: 2);
        expect(r.success, isTrue);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final after = _windowsHandleCount();

      if (before != null && after != null) {
        // без destroy() здесь накапливалось от 80 дескрипторов
        expect(after - before, lessThan(20));
      }
    });
  });

  group('SubscriptionService lifecycle and single-pass parsing', () {
    late StorageService storage;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storage = StorageService(await SharedPreferences.getInstance());
    });

    test('close() leaves caller-provided Dio open and closes owned Dio cleanly', () {
      final externalAdapter = _TrackingAdapter('');
      final externalDio = Dio()..httpClientAdapter = externalAdapter;
      final borrowed = SubscriptionService(storage, dio: externalDio);
      borrowed.close();
      expect(externalAdapter.closed, isFalse);

      final owned = SubscriptionService(storage);
      expect(owned.close, returnsNormally);
    });

    test('base64 fast precheck preserves UTF-8 BOM and Unicode whitespace', () {
      final encoded = base64.encode(
        utf8.encode('vless://11111111-2222-3333-4444-555555555555@a.com:443#A'),
      );
      expect(
        SubscriptionBodyParser.tryDecodeBase64Flexible('\uFEFF$encoded\u3000'),
        contains('vless://'),
      );

      final routingJson = base64.encode(
        utf8.encode(
          jsonEncode({
            'Name': 'Provider',
            'GlobalProxy': 'true',
            'DirectSites': ['ru'],
          }),
        ),
      );
      final parsed = parseProviderRouting(
        'keqdroid://routing/add/%EF%BB%BF$routingJson',
      );
      expect(parsed, isA<ProviderRoutingRules>());
    });

    test('sing-box wireguard first node still logs skipped unsupported nodes', () async {
      final body = jsonEncode({
        'outbounds': [
          {
            'type': 'wireguard',
            'tag': 'wg-1',
            'server': '198.51.100.10',
            'server_port': 51820,
            'local_address': ['10.0.0.2/32'],
            'private_key': base64.encode(List<int>.filled(32, 1)),
            'peer_public_key': base64.encode(List<int>.filled(32, 2)),
          },
          {
            'type': 'ssh',
            'tag': 'unsupported-ssh',
            'server': '198.51.100.11',
            'server_port': 22,
          },
        ],
      });
      final dio = Dio()
        ..httpClientAdapter = _TrackingAdapter(
          body,
          headers: {
            'content-type': ['application/json'],
          },
        );
      final service = SubscriptionService(storage, dio: dio);
      final logDir = await Directory.systemTemp.createTemp('keq_singbox_log_');
      addTearDown(() => logDir.delete(recursive: true));
      AppLogger.instance.enableFileLogIn(logDir);

      final res = await service.fetchRaw('https://sub.example.com/singbox');
      expect(res.configs, hasLength(1));
      final logText = await AppLogger.instance.readFileLog();
      expect(logText, contains('skipped nodes this client cannot run'));
    });

    test('fetchRaw single-pass parser extracts Clash template, profile headers and routing', () async {
      const yaml = '''
#profile-title: My Clash Sub
#profile-update-interval: 6
#keqdroid://routing/off
mixed-port: 7890
proxies:
  - name: "DE-1"
    type: vless
    server: de1.example.com
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
    tls: true
proxy-groups:
  - name: "PROXY"
    type: select
    proxies:
      - "DE-1"
  - name: "YouTube"
    type: select
    proxies:
      - "PROXY"
      - "DIRECT"
rules:
  - DOMAIN-SUFFIX,youtube.com,YouTube
  - MATCH,PROXY
''';
      final adapter = _TrackingAdapter(
        yaml,
        headers: {
          'content-type': ['text/yaml; charset=utf-8'],
        },
      );
      final dio = Dio()..httpClientAdapter = adapter;
      final service = SubscriptionService(storage, dio: dio);

      final res = await service.fetchRaw('https://sub.example.com/clash');
      expect(res.configs, hasLength(1));
      expect(res.profile.title, 'My Clash Sub');
      expect(res.profile.updateIntervalHours, 6);
      expect(res.routing, isA<ProviderRoutingOff>());
      expect(res.clashTemplate, isNotNull);
    });

    test('fetchRaw filters Xray JSON metadata/stub entries in a single pass', () async {
      final body = jsonEncode([
        {
          'remarks': 'Осталось дней: 12',
          'outbounds': [
            {
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': 'stub.example.com',
                    'port': 443,
                    'users': [
                      {'id': '11111111-2222-3333-4444-555555555555'},
                    ],
                  },
                ],
              },
            },
          ],
        },
        {
          'remarks': 'No address stub',
          'outbounds': [
            {'protocol': 'vless', 'settings': <String, Object>{}},
          ],
        },
        {
          'remarks': 'Real DE Node',
          'outbounds': [
            {
              'protocol': 'vless',
              'settings': {
                'vnext': [
                  {
                    'address': 'de.example.com',
                    'port': 443,
                    'users': [
                      {'id': '11111111-2222-3333-4444-555555555555'},
                    ],
                  },
                ],
              },
            },
          ],
        },
      ]);
      final dio = Dio()
        ..httpClientAdapter = _TrackingAdapter(
          body,
          headers: {
            'content-type': ['application/json'],
          },
        );
      final service = SubscriptionService(storage, dio: dio);

      final res = await service.fetchRaw('https://sub.example.com/xray');
      expect(res.configs, hasLength(1));
      expect(CustomXrayConfig.tryParse(res.configs.single)?.remarks, 'Real DE Node');
    });
  });

  group('CustomXrayConfig non-mutating ping helpers', () {
    test('pingExitTags and buildPingConfig do not mutate original parsed JSON', () {
      final raw = jsonEncode({
        'remarks': 'Node',
        'outbounds': [
          {
            'protocol': 'vless',
            'settings': {
              'reverse': {'tag': 'evil'},
              'vnext': [
                {
                  'address': 'node.example.com',
                  'port': 443,
                  'users': [
                    {'id': '11111111-2222-3333-4444-555555555555'},
                  ],
                },
              ],
            },
          },
        ],
      });
      final parsed = CustomXrayConfig.tryParse(raw)!;
      final beforeSnapshot = jsonEncode(parsed.json);

      expect(parsed.pingExitTags(), ['proxy']);
      final pingCfg = parsed.buildPingConfig(
        inbounds: [
          {'tag': 'socks', 'port': 10808, 'protocol': 'socks'},
        ],
        rules: [
          {'type': 'field', 'outboundTag': 'proxy', 'network': 'tcp,udp'},
        ],
      );
      expect((pingCfg['outbounds'] as List).first['tag'], 'proxy');
      expect(
        (((pingCfg['outbounds'] as List).first as Map)['settings'] as Map)
            .containsKey('reverse'),
        isFalse,
      );
      expect(jsonEncode(parsed.json), beforeSnapshot);
    });
  });
}
