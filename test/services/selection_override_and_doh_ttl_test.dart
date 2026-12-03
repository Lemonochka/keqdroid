import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/auto_select_home.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/windows_prefs_store.dart';
import 'package:keqdroid/utils/clash_template.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/multi_ping_config.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../helpers/test_storage.dart';

class _ControlledHttpAdapter implements HttpClientAdapter {
  final Future<String> Function() onFetch;
  _ControlledHttpAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = await onFetch();
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FlakyPrefsStore extends SharedPreferencesStorePlatform {
  final SharedPreferencesStorePlatform inner;
  bool failNextSetStringWithFalse = false;
  bool throwOnNextSetString = false;
  int activeServerWriteAttempts = 0;

  _FlakyPrefsStore(this.inner);

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.keqdis_active_server') {
      activeServerWriteAttempts++;
      if (throwOnNextSetString) {
        throwOnNextSetString = false;
        throw const FileSystemException('Simulated transient disk write error');
      }
      if (failNextSetStringWithFalse) {
        failNextSetStringWithFalse = false;
        return false;
      }
    }
    return inner.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) => inner.remove(key);

  @override
  Future<bool> clear() => inner.clear();

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) =>
      inner.clearWithParameters(parameters);

  @override
  Future<Map<String, Object>> getAll() => inner.getAll();

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) => inner.getAllWithParameters(parameters);
}

Uint8List _dnsResponse({
  required String host,
  required List<({int type, int ttl, List<int> rdata})> answers,
}) {
  final out = BytesBuilder(copy: false);
  out.add([
    0x00,
    0x00,
    0x81,
    0x80,
    0x00,
    0x01,
    (answers.length >> 8) & 0xff,
    answers.length & 0xff,
    0x00,
    0x00,
    0x00,
    0x00,
  ]);
  for (final label in host.split('.')) {
    out
      ..addByte(label.length)
      ..add(label.codeUnits);
  }
  out.add(const [0x00, 0x00, 0x01, 0x00, 0x01]);
  for (final ans in answers) {
    out.add(const [0xc0, 0x0c]);
    out.add([
      (ans.type >> 8) & 0xff,
      ans.type & 0xff,
      0x00,
      0x01,
      (ans.ttl >> 24) & 0xff,
      (ans.ttl >> 16) & 0xff,
      (ans.ttl >> 8) & 0xff,
      ans.ttl & 0xff,
      (ans.rdata.length >> 8) & 0xff,
      ans.rdata.length & 0xff,
      ...ans.rdata,
    ]);
  }
  return out.takeBytes();
}

String _vless(int idx, {String? host}) =>
    'vless://00000000-0000-4000-8000-${idx.toRadixString(16).padLeft(12, '0')}'
    '@${host ?? '198.51.100.$idx'}:443?security=tls&sni=node$idx.example.com#Node-$idx';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('правки поверх подписок, выбор сервера, группы mihomo и TTL DoH', () {
    test(
      'повторная ручная правка уже переопределённого сервера при обновлении 35 узлов сохраняет новый адрес и не дёргает AutoSelectFollowStore',
      () async {
        final storage = await buildStorageService();
        const sub = Subscription(
          id: 'sub-35',
          name: 'Sub 35',
          url: 'https://sub35.example/list',
          autoSelectVisible: true,
          autoSelect: true,
        );
        await storage.upsertSubscription(sub);

        final initial = [
          for (var i = 1; i <= 35; i++)
            ServerItem.fromRaw(_vless(i), subscriptionId: sub.id),
        ];
        final firstEdit = initial.first.copyWith(
          config: _vless(1, host: '203.0.113.111'),
          configOverridden: true,
        );
        initial[0] = firstEdit;
        await storage.saveServers(initial);
        await storage.setActiveServerId(firstEdit.id);
        await AutoSelectHomeStore.save(
          AutoSelectHome(
            subscriptionId: sub.id,
            homeId: initial[1].id,
            pickedId: firstEdit.id,
          ),
        );

        final fetchStarted = Completer<void>();
        final allowFetchFinish = Completer<void>();
        final remoteBody = [for (var i = 1; i <= 35; i++) _vless(i)].join('\n');

        final service = SubscriptionService(
          storage,
          dio: Dio()
            ..httpClientAdapter = _ControlledHttpAdapter(() async {
              fetchStarted.complete();
              await allowFetchFinish.future;
              return remoteBody;
            }),
        );

        final updateFuture = service.updateSubscription(sub);
        await fetchStarted.future;
        allowFetchFinish.complete();
        await Future<void>.delayed(Duration.zero);

        final secondEdit = firstEdit.copyWith(
          config: _vless(1, host: '203.0.113.222'),
          configOverridden: true,
        );
        await storage.upsertServer(secondEdit);

        final result = await updateFuture;
        expect(result.success, isTrue, reason: result.error);

        final saved = await storage.getServers();
        final editedAfter = saved.firstWhere((s) => s.id == firstEdit.id);
        expect(editedAfter.configOverridden, isTrue);
        expect(editedAfter.address, '203.0.113.222');
        expect(await AutoSelectFollowStore.take(), isNull);
      },
    );

    test(
      'удаление переопределённого сервера во время обновления большой подписки не возвращает его обратно',
      () async {
        final storage = await buildStorageService();
        const sub = Subscription(
          id: 'sub-del',
          name: 'Sub Del',
          url: 'https://subdel.example/list',
        );
        await storage.upsertSubscription(sub);

        final initial = [
          for (var i = 1; i <= 35; i++)
            ServerItem.fromRaw(_vless(i), subscriptionId: sub.id),
        ];
        final overridden = initial.first.copyWith(
          config: _vless(1, host: '203.0.113.111'),
          configOverridden: true,
        );
        initial[0] = overridden;
        await storage.saveServers(initial);

        final fetchStarted = Completer<void>();
        final allowFetchFinish = Completer<void>();
        final remoteBody = [for (var i = 1; i <= 35; i++) _vless(i)].join('\n');

        final service = SubscriptionService(
          storage,
          dio: Dio()
            ..httpClientAdapter = _ControlledHttpAdapter(() async {
              fetchStarted.complete();
              await allowFetchFinish.future;
              return remoteBody;
            }),
        );

        final updateFuture = service.updateSubscription(sub);
        await fetchStarted.future;
        allowFetchFinish.complete();
        await Future<void>.delayed(Duration.zero);
        await storage.deleteServer(overridden.id);

        final result = await updateFuture;
        expect(result.success, isTrue);
        final saved = await storage.getServers();
        expect(saved.any((s) => s.id == overridden.id), isFalse);
      },
    );

    test(
      'разовый отказ SharedPreferences при выборе сервера не мешает повторной записи и сохраняет выбор после рестарта',
      () async {
        final dir = Directory.systemTemp.createTempSync('set_active_retry_');
        addTearDown(() {
          SharedPreferences.resetStatic();
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        for (final throwMode in [false, true]) {
          final fileStore = WindowsPrefsStore(directory: () async => dir);
          final flaky = _FlakyPrefsStore(fileStore);
          SharedPreferencesStorePlatform.instance = flaky;
          SharedPreferences.resetStatic();

          final storage = StorageService(await SharedPreferences.getInstance());
          final s1 = ServerItem.fromRaw(_vless(1));
          final s2 = ServerItem.fromRaw(_vless(2));
          await storage.saveServers([s1, s2]);
          await storage.setActiveServerId(s1.id);
          await storage.flush();
          await fileStore.flush();
          flaky.activeServerWriteAttempts = 0;

          final container = ProviderContainer(
            overrides: [storageProvider.overrideWithValue(storage)],
          );
          await container.read(serversProvider.notifier).reload();
          expect(container.read(serversProvider).activeServerId, s1.id);

          if (throwMode) {
            flaky.throwOnNextSetString = true;
            await expectLater(
              container.read(serversProvider.notifier).setActive(s2),
              throwsA(isA<FileSystemException>()),
            );
          } else {
            flaky.failNextSetStringWithFalse = true;
            await container.read(serversProvider.notifier).setActive(s2);
          }
          expect(flaky.activeServerWriteAttempts, 1);
          expect(container.read(serversProvider).activeServerId, s2.id);
          expect(storage.isActiveServerPersisted(s2.id), isFalse);

          await container.read(serversProvider.notifier).setActive(s2);
          expect(flaky.activeServerWriteAttempts, 2);
          expect(storage.isActiveServerPersisted(s2.id), isTrue);
          await storage.flush();
          await fileStore.flush();
          container.dispose();

          SharedPreferencesStorePlatform.instance = WindowsPrefsStore(
            directory: () async => dir,
          );
          SharedPreferences.resetStatic();
          final restartedStorage = StorageService(
            await SharedPreferences.getInstance(),
          );
          final restartedContainer = ProviderContainer(
            overrides: [storageProvider.overrideWithValue(restartedStorage)],
          );
          await restartedContainer.read(serversProvider.notifier).reload();
          expect(
            restartedContainer.read(serversProvider).activeServerId,
            s2.id,
          );
          restartedContainer.dispose();
        }
      },
    );

    test(
      'группа Mihomo с default-selected сохраняет выбранный узел в одиночном и пакетном пинге, а шаблон очищает default-selected при ручном выборе',
      () {
        const clashGroupYaml = '''
proxies:
  - name: NL
    type: vless
    server: 198.51.100.10
    port: 443
    uuid: 11111111-1111-4111-8111-111111111111
  - name: FI
    type: vless
    server: 198.51.100.20
    port: 443
    uuid: 22222222-2222-4222-8222-222222222222
proxy-groups:
  - name: MySelect
    type: select
    proxies:
      - NL
      - FI
    default-selected: FI
  - name: Region
    type: select
    proxies:
      - NL
      - FI
    default-selected: FI
rules:
  - MATCH,MySelect
''';

        final singleRaw = MihomoConfigGen.generatePingConfig(
          clashGroupYaml,
          const AppSettings(vpnCore: 'mihomo'),
          socksPort: 28901,
        );
        final single = jsonDecode(singleRaw) as Map<String, dynamic>;
        final singleProxies = (single['proxies'] as List)
            .cast<Map<String, dynamic>>();
        final singleGroup = (single['proxy-groups'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((g) => g['name'] == 'proxy');
        final fiSingleName = singleProxies
            .firstWhere((p) => p['server'] == '198.51.100.20')['name']
            .toString();
        expect(singleGroup['proxies'], contains(fiSingleName));
        expect(singleGroup['default-selected'], fiSingleName);

        final mergedRaw = MultiPingConfig.mergeMihomo([
          (id: 'srv-clash', configJson: singleRaw, port: 28902),
        ], httpListeners: false);
        final batchMap = jsonDecode(mergedRaw) as Map<String, dynamic>;
        final batchProxies = (batchMap['proxies'] as List)
            .cast<Map<String, dynamic>>();
        final batchGroup = (batchMap['proxy-groups'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((g) => g['name'].toString().startsWith('proxy-'));
        final fiBatchName = batchProxies
            .firstWhere((p) => p['server'] == '198.51.100.20')['name']
            .toString();
        expect(batchGroup['proxies'], contains(fiBatchName));
        expect(batchGroup['default-selected'], fiBatchName);

        final tpl = ClashTemplate.fromBody(clashGroupYaml)!;
        final regionGroup = tpl.groups.firstWhere((g) => g.name == 'Region');
        expect(tpl.currentOf(regionGroup, const {}), 'FI');
        final session =
            jsonDecode(tpl.sessionConfig(node: 'NL', choices: {'Region': 'NL'}))
                as Map<String, dynamic>;
        for (final g
            in (session['proxy-groups'] as List).cast<Map<String, dynamic>>()) {
          expect(g.containsKey('default-selected'), isFalse);
          expect((g['proxies'] as List).first, 'NL');
        }
      },
    );

    test(
      'кэш DoH не хранит ответы с нулевым TTL в записи, RRset или CNAME и учитывает dnsHosts при проверке прокси',
      () async {
        DohLookup.resetCooldownForTesting();
        addTearDown(() {
          DohLookup.debugWireTransport = null;
          DohLookup.resetCooldownForTesting();
        });

        var wireCalls = 0;
        late Uint8List currentWireResponse;
        DohLookup.debugWireTransport = (endpoint, wire) async {
          wireCalls++;
          return (bytes: currentWireResponse, transportFailed: false);
        };

        currentWireResponse = _dnsResponse(
          host: 'zero.vpn.example',
          answers: [
            (type: 1, ttl: 0, rdata: [198, 51, 100, 10]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('zero.vpn.example'),
          '198.51.100.10',
        );
        expect(wireCalls, 1);

        currentWireResponse = _dnsResponse(
          host: 'zero.vpn.example',
          answers: [
            (type: 1, ttl: 0, rdata: [198, 51, 100, 20]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('zero.vpn.example'),
          '198.51.100.20',
        );
        expect(wireCalls, 2);

        // RFC 2181 § 5.2: первая запись 127.0.0.1 с TTL=0 снижает TTL всего RRset до 0
        wireCalls = 0;
        currentWireResponse = _dnsResponse(
          host: 'rrset-zero.vpn.example',
          answers: [
            (type: 1, ttl: 0, rdata: [127, 0, 0, 1]),
            (type: 1, ttl: 300, rdata: [198, 51, 100, 31]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('rrset-zero.vpn.example'),
          '198.51.100.31',
        );
        currentWireResponse = _dnsResponse(
          host: 'rrset-zero.vpn.example',
          answers: [
            (type: 1, ttl: 300, rdata: [198, 51, 100, 32]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('rrset-zero.vpn.example'),
          '198.51.100.32',
        );
        expect(wireCalls, 2);

        wireCalls = 0;
        currentWireResponse = _dnsResponse(
          host: 'cname-zero.vpn.example',
          answers: [
            (type: 1, ttl: 60, rdata: [198, 51, 100, 30]),
            (type: 5, ttl: 0, rdata: [0x00]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('cname-zero.vpn.example'),
          '198.51.100.30',
        );
        currentWireResponse = _dnsResponse(
          host: 'cname-zero.vpn.example',
          answers: [
            (type: 1, ttl: 60, rdata: [198, 51, 100, 40]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('cname-zero.vpn.example'),
          '198.51.100.40',
        );
        expect(wireCalls, 2);

        wireCalls = 0;
        currentWireResponse = _dnsResponse(
          host: 'cached.vpn.example',
          answers: [
            (type: 1, ttl: 120, rdata: [198, 51, 100, 50]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('cached.vpn.example.'),
          '198.51.100.50',
        );
        currentWireResponse = _dnsResponse(
          host: 'cached.vpn.example',
          answers: [
            (type: 1, ttl: 120, rdata: [198, 51, 100, 60]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('cached.vpn.example'),
          '198.51.100.50',
        );
        expect(wireCalls, 1);

        final blockedByHosts = await DohLookup.hostResolvesToDisallowedViaProxy(
          'sub.public.example',
          proxyPort: 2081,
          isDisallowed: (addr) => addr.isLoopback,
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsHosts: 'sub.public.example 127.0.0.1',
            ),
          ),
        );
        expect(blockedByHosts, isTrue);

        // RFC 1035: ответ без секции вопросов (QDCOUNT=0) или от чужого qname отклоняется
        final noQuestion = BytesBuilder()
          ..add(const [0, 0, 0x81, 0x80, 0, 0, 0, 1, 0, 0, 0, 0])
          ..add(const [4, 101, 118, 105, 108, 0, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4])
          ..add(const [203, 0, 113, 99]);
        expect(DohLookup.decodeAddresses(noQuestion.takeBytes()), isEmpty);

        currentWireResponse = _dnsResponse(
          host: 'other.vpn.example',
          answers: [
            (type: 1, ttl: 60, rdata: [203, 0, 113, 77]),
          ],
        );
        expect(
          await DohLookup.resolveServerAddress('expected.vpn.example'),
          isNull,
        );
      },
    );

    test(
      'DoH вычитает HTTP Age и учитывает Cache-Control по RFC 8484 § 5.1 и RFC 9111 § 5.1',
      () async {
        expect(
          DohLookup.adjustTtlForHttpHeaders(600, ageValues: const ['250']),
          350,
        );
        expect(
          DohLookup.adjustTtlForHttpHeaders(60, ageValues: const ['75']),
          0,
        );
        // RFC 9111 § 5.1: при нескольких значениях Age берётся первое, без падения HttpHeaders.value
        expect(
          DohLookup.adjustTtlForHttpHeaders(
            100,
            ageValues: const ['40, 10', '5'],
          ),
          60,
        );
        expect(
          DohLookup.adjustTtlForHttpHeaders(100, ageValues: const ['-5']),
          100,
        );
        expect(
          DohLookup.adjustTtlForHttpHeaders(
            100,
            ageValues: const ['99999999999999999999999999'],
          ),
          0,
        );
        expect(
          DohLookup.adjustTtlForHttpHeaders(
            300,
            ageValues: const ['10'],
            cacheControlValues: const ['public, max-age=30'],
          ),
          20,
        );
        expect(
          DohLookup.adjustTtlForHttpHeaders(
            300,
            cacheControlValues: const ['no-store'],
          ),
          0,
        );

        await HttpOverrides.runZoned(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          var httpHits = 0;
          var currentIp = const [198, 51, 100, 71];
          List<String> currentAges = const ['120', '5'];
          String? currentCacheControl;

          server.listen((req) async {
            httpHits++;
            await req.drain<void>();
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType(
              'application',
              'dns-message',
            );
            for (final age in currentAges) {
              req.response.headers.add(HttpHeaders.ageHeader, age);
            }
            final cc = currentCacheControl;
            if (cc != null) {
              req.response.headers.set(HttpHeaders.cacheControlHeader, cc);
            }
            req.response.add(
              _dnsResponse(
                host: 'age.vpn.example',
                answers: [(type: 1, ttl: 60, rdata: currentIp)],
              ),
            );
            await req.response.close();
          });

          DohLookup.resetCooldownForTesting();
          DohLookup.debugAllowHttpInTest = true;
          DohLookup.debugEndpointsOverride = [
            'http://127.0.0.1:${server.port}/dns-query',
          ];
          try {
            // Age=120 >= DNS TTL=60: адрес возвращается, но в кэше не задерживается
            expect(
              await DohLookup.resolveServerAddress('age.vpn.example'),
              '198.51.100.71',
            );
            expect(httpHits, 1);

            currentIp = const [198, 51, 100, 72];
            currentAges = const ['0'];
            currentCacheControl = 'no-store';
            expect(
              await DohLookup.resolveServerAddress('age.vpn.example'),
              '198.51.100.72',
            );
            expect(httpHits, 2);

            // Cache-Control: no-store тоже запрещает кэширование; следующий ответ с Age=10 кэшируется
            currentIp = const [198, 51, 100, 73];
            currentAges = const ['10'];
            currentCacheControl = null;
            expect(
              await DohLookup.resolveServerAddress('age.vpn.example'),
              '198.51.100.73',
            );
            expect(httpHits, 3);

            currentIp = const [198, 51, 100, 74];
            expect(
              await DohLookup.resolveServerAddress('age.vpn.example'),
              '198.51.100.73',
            );
            expect(httpHits, 3);
          } finally {
            DohLookup.debugAllowHttpInTest = false;
            DohLookup.debugEndpointsOverride = null;
            DohLookup.resetCooldownForTesting();
            await server.close(force: true);
          }
        }, createHttpClient: _RealHttpOverrides().createHttpClient);
      },
    );
  });
}

class _RealHttpOverrides extends HttpOverrides {}
