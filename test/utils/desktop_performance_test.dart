import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/ping_sample.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/services/windows_prefs_store.dart';
import 'package:keqdroid/services/windows_tun_service.dart';
import 'package:keqdroid/tunnel/tunnel_backend.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/tunnel/xray_desktop_config.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/off_ui_isolate.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

String _workerIsolateIdentity(int x) => '${Isolate.current.hashCode}:${x * 2}';

class _RecordingMultiPingBackend extends FakeTunnelBackend {
  final recordedConfigs = <String>[];
  TunnelSessionRequest? lastSessionRequest;

  @override
  Future<({String username, String password})> fetchSocksCredentials() async =>
      (username: 'iso_user', password: 'iso_secret_password');

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    lastSessionRequest = request;
  }

  @override
  Future<VpnState> getCurrentState() async =>
      lastSessionRequest != null ? VpnState.connected : VpnState.disconnected;

  @override
  Future<List<ServerUrlTestResult>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    UrlTestProgress? onEach,
  }) async {
    recordedConfigs.add(config);
    final out = <ServerUrlTestResult>[];
    for (var i = 0; i < probes.length; i++) {
      final item = (
        id: probes[i].$1,
        success: true,
        latencyMs: 25 + i,
        error: '',
        httpStatus: 204,
      );
      onEach?.call(item);
      out.add(item);
    }
    return out;
  }
}

class _FixedBodyAdapter implements HttpClientAdapter {
  final String body;
  final Future<void> Function()? onFetch;
  _FixedBodyAdapter(this.body, {this.onFetch});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await onFetch?.call();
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

String _vlessUri(int index, {String host = '198.51.100.10', String? name}) =>
    'vless://11111111-1111-1111-1111-${index.toString().padLeft(12, '0')}'
    '@$host:${443 + (index % 50)}?security=reality&sni=example.com'
    '&pbk=dGVzdHBia2tleXRlc3RwYmtrZXl0ZXN0cGJra2V5MTI&type=tcp'
    '#${Uri.encodeComponent(name ?? '🇩🇪 Node-$index')}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Desktop performance & real Isolate.run safety', () {
    setUp(() {
      OffUiIsolate.forceRealIsolateForTest = true;
    });

    tearDown(() {
      OffUiIsolate.forceRealIsolateForTest = false;
      WindowsTunService.invalidateStateCache();
    });

    test(
      'OffUiIsolate.run executes static function in a real worker isolate',
      () async {
        final mainHash = Isolate.current.hashCode;
        final res = await OffUiIsolate.run(
          _workerIsolateIdentity,
          21,
          debugName: 'testWorker',
        );
        final parts = res.split(':');
        expect(int.parse(parts[0]), isNot(mainHash));
        expect(parts[1], '42');
      },
    );

    test(
      'StorageService caches decoded servers by raw string identity and encodes >= 80 servers in worker isolate',
      () async {
        final storage = await buildStorageService();
        final prefs = await SharedPreferences.getInstance();
        final testedAt = DateTime.utc(2026, 12, 2, 12);

        final servers = [
          for (var i = 0; i < 95; i++)
            ServerItem.fromRaw(_vlessUri(i), subscriptionId: 'sub-1').copyWith(
              pingMs: 30 + i,
              lastTestedAt: testedAt,
              lastPingType: 'url',
              pingSamples: [PingSample(at: testedAt, ms: 30 + i, type: 'url')],
            ),
        ];

        for (final s in servers) {
          expect(s.displayName, isNotEmpty);
          expect(s.flag, isNotNull);
        }

        final saveFuture = storage.saveServers(servers);
        final duringEncode = await storage.getServers();
        expect(duringEncode.length, 95);
        await saveFuture;

        final firstRead = await storage.getServers();
        final secondRead = await storage.getServers();
        expect(firstRead.length, 95);
        expect(secondRead.length, 95);
        expect(identical(firstRead, secondRead), isFalse);
        expect(firstRead.first.id, servers.first.id);
        expect(secondRead.last.pingMs, servers.last.pingMs);

        firstRead.clear();
        expect((await storage.getServers()).length, 95);

        await prefs.setString(
          'keqdis_servers_v2',
          jsonEncode([servers.first.toJson()]),
        );
        final afterExternalWrite = await storage.getServers();
        expect(afterExternalWrite.length, 1);
      },
    );

    test(
      'WindowsPrefsStore coalesces microtask burst writes and offloads >= 64 KB JSON encode to worker isolate',
      () async {
        final dir = Directory.systemTemp.createTempSync('kq_perf_prefs');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final store = WindowsPrefsStore(directory: () async => dir);
        final bigPayload = 'x' * 80000;

        await store.setValue('String', 'flutter.seed', 'init');

        final writes = <Future<bool>>[
          store.setValue('String', 'flutter.big', bigPayload),
          for (var i = 0; i < 20; i++)
            store.setValue('Int', 'flutter.counter', i),
          store.setValue('Bool', 'flutter.done', true),
        ];
        final results = await Future.wait(writes);
        expect(results, everyElement(isTrue));
        await store.flush();

        final file = File(
          '${dir.path}${Platform.pathSeparator}${WindowsPrefsStore.fileName}',
        );
        final tmp = File('${file.path}.tmp');
        expect(tmp.existsSync(), isFalse);
        final decoded = (jsonDecode(file.readAsStringSync()) as Map)
            .cast<String, Object?>();
        expect(decoded['flutter.big'], bigPayload);
        expect(decoded['flutter.counter'], 19);
        expect(decoded['flutter.done'], isTrue);
      },
    );

    test(
      'prepareXrayDesktopSessionAsync and prepareMihomoDesktopSessionAsync cross real isolate and preserve guard rules',
      () async {
        final padding = List.filled(250, 'domain:example-padding-rule.org');
        final rawXray = jsonEncode({
          'log': {
            'loglevel': 'none',
            'access': 'C:/evil/access.log',
            'error': 'C:/evil/error.log',
          },
          'inbounds': [
            {
              'tag': 'tun-in',
              'protocol': 'tun',
              'settings': {'name': 'old-tun'},
            },
          ],
          'outbounds': [
            {'protocol': 'freedom', 'tag': 'direct'},
          ],
          'routing': {
            'rules': [
              {'type': 'field', 'domain': padding, 'outboundTag': 'direct'},
            ],
          },
        });
        expect(rawXray.length, greaterThan(8192));

        final prepared = await prepareXrayDesktopSessionAsync(
          rawXray,
          metricsPort: 54321,
          processLog: true,
          tunName: 'keqtun0',
          sanitizeForElevated: true,
          assertSafeForElevated: true,
        );
        expect(prepared.threshold, 4);
        final elevatedMap =
            jsonDecode(prepared.elevatedConfig) as Map<String, dynamic>;
        final logMap = elevatedMap['log'] as Map<String, dynamic>;
        expect(logMap['loglevel'], 'info');
        expect(logMap['access'], '');
        expect(logMap['error'], '');
        expect(((elevatedMap['inbounds'] as List).first as Map)['settings'], {
          'name': 'keqtun0',
        });
        expect(elevatedMap['metrics'], {'listen': '127.0.0.1:54321'});

        final unsafeXray = jsonEncode({
          'api': {
            'tag': 'api',
            'services': ['HandlerService'],
          },
          'inbounds': const <Object>[],
          'outbounds': [
            {'protocol': 'freedom', 'tag': 'direct'},
          ],
          'routing': {
            'rules': [
              {'type': 'field', 'domain': padding, 'outboundTag': 'direct'},
            ],
          },
        });
        await expectLater(
          prepareXrayDesktopSessionAsync(
            unsafeXray,
            metricsPort: 54321,
            sanitizeForElevated: false,
            assertSafeForElevated: true,
          ),
          throwsA(isA<VpnStartException>()),
        );

        final rawMihomo = jsonEncode({
          'log-level': 'silent',
          'mixed-port': 7890,
          'proxies': const <Object>[],
          'rules': [for (final d in padding) 'DOMAIN-SUFFIX,$d,DIRECT'],
        });
        expect(rawMihomo.length, greaterThan(8192));
        final mihomoPrepared = await prepareMihomoDesktopSessionAsync(
          rawMihomo,
          assertSafeForElevated: true,
        );
        final mihomoMap =
            jsonDecode(mihomoPrepared.config) as Map<String, dynamic>;
        expect(mihomoMap['log-level'], 'info');
      },
    );

    test(
      'SubscriptionService reconciles >= 60 servers in worker isolate preserving pins, overrides, and active server',
      () async {
        final storage = await buildStorageService();
        const sub = Subscription(
          id: 'sub-big',
          name: 'BigSub',
          url: 'https://sub.example.com/list',
        );
        await storage.upsertSubscription(sub);

        final oldServers = [
          for (var i = 0; i < 65; i++)
            ServerItem.fromRaw(
              _vlessUri(i, host: '198.51.100.10', name: 'Server-$i'),
              subscriptionId: sub.id,
            ),
        ];
        oldServers[0] = oldServers[0].copyWith(
          pinnedAt: DateTime.utc(2026, 12, 1),
        );
        oldServers[1] = oldServers[1].copyWith(customName: 'My Favorite');
        oldServers[2] = oldServers[2].copyWith(
          config: _vlessUri(999, host: '203.0.113.99', name: 'ManualOverride'),
          configOverridden: true,
        );
        await storage.saveServers(oldServers);
        await storage.setActiveServerId(oldServers[3].id);

        final updatedLines = [
          for (var i = 0; i < 65; i++)
            if (i == 3)
              _vlessUri(333, host: '198.51.100.77', name: 'Server-3')
            else
              _vlessUri(i, host: '198.51.100.10', name: 'Server-$i'),
        ].join('\n');

        final dio = Dio()..httpClientAdapter = _FixedBodyAdapter(updatedLines);
        final service = SubscriptionService(storage, dio: dio);
        final res = await service.updateSubscription(sub);
        expect(res.success, isTrue);

        final saved = await storage.getServers();
        expect(
          saved.where((s) => s.id == oldServers[0].id).single.isPinned,
          isTrue,
        );
        expect(
          saved.where((s) => s.id == oldServers[1].id).single.customName,
          'My Favorite',
        );
        expect(
          saved.where((s) => s.id == oldServers[2].id).single.configOverridden,
          isTrue,
        );
        final rotatedActive = saved
            .where((s) => s.id == oldServers[3].id)
            .single;
        expect(rotatedActive.config, contains('198.51.100.77'));
        expect(storage.getActiveServerId(), oldServers[3].id);

        final reEditedDio = Dio()
          ..httpClientAdapter = _FixedBodyAdapter(
            updatedLines,
            onFetch: () async {
              await storage.upsertServer(
                oldServers[2].copyWith(
                  config: _vlessUri(
                    999,
                    host: '203.0.113.222',
                    name: 'ManualOverride2',
                  ),
                  configOverridden: true,
                ),
              );
            },
          );
        final reRes = await SubscriptionService(
          storage,
          dio: reEditedDio,
        ).updateSubscription(sub);
        expect(reRes.success, isTrue);
        final afterReEdit = await storage.getServers();
        expect(
          afterReEdit.where((s) => s.id == oldServers[2].id).single.config,
          contains('203.0.113.222'),
        );

        final deletedMidFlightDio = Dio()
          ..httpClientAdapter = _FixedBodyAdapter(
            updatedLines,
            onFetch: () => storage.deleteSubscription(sub.id),
          );
        final delRes = await SubscriptionService(
          storage,
          dio: deletedMidFlightDio,
        ).updateSubscription(sub);
        expect(delRes.success, isFalse);
        expect(await storage.getSubscriptions(), isEmpty);
        expect(await storage.getServers(), isEmpty);
      },
    );

    test(
      'PingService builds multi-ping batches in worker isolate for Xray and Mihomo and reports per-server build errors',
      () async {
        final backend = _RecordingMultiPingBackend();
        PingService.debugEngine = VpnEngine.withBackend(backend);
        PingService.debugMultiPingSupported = true;
        addTearDown(() {
          PingService.debugEngine = null;
          PingService.debugMultiPingSupported = null;
          backend.dispose();
        });
        final servers = [
          for (var i = 0; i < 5; i++) ServerItem.fromRaw(_vlessUri(i)),
          ServerItem.fromRaw('vless://u@198.51.100.10:99999?type=tcp#Broken'),
        ];

        final immediateErrors = <String>[];
        final xrayResults = await PingService.pingUrlBatch(
          servers,
          const AppSettings(vpnCore: 'xray'),
          resolvedIps: const {},
          onResult: (PingResult r) {
            if (!r.success) immediateErrors.add(r.serverId);
          },
        );
        expect(xrayResults.length, 6);
        expect(xrayResults.where((r) => r.success).length, 5);
        expect(immediateErrors, contains(servers.last.id));
        expect(backend.recordedConfigs, isNotEmpty);

        final mihomoResults = await PingService.pingUrlBatch(
          servers.take(5).toList(),
          const AppSettings(vpnCore: 'mihomo'),
          resolvedIps: const {},
        );
        expect(mihomoResults.length, 5);
        expect(mihomoResults.every((r) => r.success), isTrue);
      },
    );

    test(
      'VpnStateNotifier.connect generates session configs in real worker isolate with Socks5Credentials forwarded',
      () async {
        final storage = await buildStorageService();
        final server = ServerItem.fromRaw(_vlessUri(1));
        await storage.saveServers([server]);
        await storage.setActiveServerId(server.id);
        await storage.saveSettings(
          const AppSettings(vpnCore: 'xray', connectionMode: 'tun'),
        );

        final backend = _RecordingMultiPingBackend();
        addTearDown(backend.dispose);
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
          ],
        );
        addTearDown(container.dispose);

        await container.read(vpnStateProvider.future);
        await container.read(serversProvider.notifier).reload();
        await container.read(vpnStateProvider.notifier).connect();

        expect(backend.lastSessionRequest, isNotNull);
        expect(Socks5Credentials().username, 'iso_user');
        final generated =
            jsonDecode(backend.lastSessionRequest!.xrayConfig)
                as Map<String, dynamic>;
        final socksIn = (generated['inbounds'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((i) => i['tag'] == 'socks-in');
        final accounts =
            ((socksIn['settings'] as Map)['accounts'] as List).single as Map;
        expect(accounts['user'], 'iso_user');
        expect(accounts['pass'], 'iso_secret_password');
      },
    );

    test(
      'ServersNotifier.setActive updates UI synchronously, preserves listShape/byId/topology, and coalesces rapid clicks',
      () async {
        final storage = await buildStorageService();
        final servers = [
          for (var i = 1; i <= 10; i++) ServerItem.fromRaw(_vlessUri(i)),
        ];
        await storage.saveServers(servers);
        await storage.setActiveServerId(servers.first.id);

        final container = ProviderContainer(
          overrides: [storageProvider.overrideWithValue(storage)],
        );
        addTearDown(container.dispose);

        await container.read(serversProvider.notifier).reload();
        final initial = container.read(serversProvider);
        var emissions = 0;
        final sub = container.listen<ServersState>(
          serversProvider,
          (_, _) => emissions++,
        );
        addTearDown(sub.close);

        await container.read(serversProvider.notifier).setActive(servers.first);
        expect(emissions, 0);

        final pendingFuture = container
            .read(serversProvider.notifier)
            .setActive(servers[1]);
        final immediate = container.read(serversProvider);
        expect(immediate.activeServerId, servers[1].id);
        expect(immediate.shape, isNot(initial.shape));
        expect(immediate.listShape, initial.listShape);
        expect(immediate.topology, initial.topology);
        expect(identical(immediate.byId, initial.byId), isTrue);
        await pendingFuture;

        final rapid = [
          for (var i = 2; i < servers.length; i++)
            container.read(serversProvider.notifier).setActive(servers[i]),
        ];
        expect(container.read(serversProvider).activeServerId, servers.last.id);
        expect(storage.getActiveServerId(), servers.last.id);
        await Future.wait(rapid);
        expect(storage.getActiveServerId(), servers.last.id);
      },
    );

    test(
      'VpnStateNotifier.connect offloads large TrafficRoutes fold/sanitize and Mihomo config generation in real isolate',
      () async {
        final storage = await buildStorageService();
        final s1 = ServerItem.fromRaw(_vlessUri(1));
        final s2 = ServerItem.fromRaw(_vlessUri(2, host: '198.51.100.20'));
        await storage.saveServers([s1, s2]);
        await storage.setActiveServerId(s1.id);
        await storage.saveRoutes([
          TrafficRoute(
            id: 'r-direct',
            content: RouteContent.sites,
            target: RouteTarget.direct,
            sites: [
              for (var i = 0; i < 60; i++) 'direct-$i.example.org',
            ].join('\n'),
          ),
          TrafficRoute(
            id: 'r-srv',
            content: RouteContent.sites,
            target: RouteTarget.server,
            serverId: s2.id,
            sites: [
              for (var i = 0; i < 40; i++) 'via-s2-$i.example.net',
            ].join('\n'),
          ),
        ]);
        await storage.saveSettings(
          const AppSettings(vpnCore: 'mihomo', connectionMode: 'proxy'),
        );

        final backend = _RecordingMultiPingBackend();
        addTearDown(backend.dispose);
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
          ],
        );
        addTearDown(container.dispose);

        await container.read(vpnStateProvider.future);
        await container.read(serversProvider.notifier).reload();
        await container.read(vpnStateProvider.notifier).connect();

        expect(backend.lastSessionRequest, isNotNull);
        expect(backend.lastSessionRequest!.vpnBackend, VpnBackend.mihomo);
        expect(
          backend.lastSessionRequest!.mihomoConfig,
          contains('direct-0.example.org'),
        );
      },
    );

    test(
      'CoreConfigGuard blocks duplicate JSON keys, BOM bypass, and capitalized Mihomo Secret',
      () {
        const dupLog =
            '{"log":{"access":"/etc/cron.d/pwn","loglevel":"info"},'
            '"log":{"loglevel":"info"},'
            '"inbounds":[],"outbounds":[{"protocol":"freedom"}]}';
        expect(CoreConfigGuard.xrayConfigIsSafe(dupLog), isFalse);
        final clean = CoreConfigGuard.assertSafeXrayForElevated(dupLog);
        expect(clean.contains('/etc/cron.d/pwn'), isFalse);
        final sanitized = CoreConfigGuard.sanitizeXrayForElevated(
          '\uFEFF$dupLog',
        );
        expect(sanitized.contains('/etc/cron.d/pwn'), isFalse);

        const capSecret =
            '{"external-controller":"127.0.0.1:9090","Secret":"dummy"}';
        expect(CoreConfigGuard.mihomoConfigIsSafe(capSecret), isFalse);
        expect(
          () => CoreConfigGuard.assertSafeMihomoForElevated(capSecret),
          throwsA(isA<VpnStartException>()),
        );

        const dupMihomo =
            '{"external-controller":"0.0.0.0:9090",'
            '"external-controller":"127.0.0.1:9090","secret":"ok"}';
        expect(CoreConfigGuard.mihomoConfigIsSafe(dupMihomo), isFalse);
        final canonicalMihomo = CoreConfigGuard.assertSafeMihomoForElevated(
          dupMihomo,
        );
        expect(canonicalMihomo.contains('0.0.0.0'), isFalse);
      },
    );

    test(
      'prepareXrayDesktopSessionAsync strips case-variant Metrics and Log keys',
      () async {
        const raw =
            '{"Log":{"LogLevel":"error"},'
            '"metrics":null,'
            '"Metrics":{"listen":"0.0.0.0:9999"},'
            '"inbounds":[],"outbounds":[{"protocol":"freedom"}]}';
        final prepared = await prepareXrayDesktopSessionAsync(
          raw,
          metricsPort: 51234,
        );
        expect(prepared.threshold, 3);
        expect(prepared.config.contains('0.0.0.0:9999'), isFalse);
        final map = jsonDecode(prepared.config) as Map<String, dynamic>;
        expect(map.containsKey('Metrics'), isFalse);
        expect(map.containsKey('Log'), isFalse);
        expect(map['metrics'], {'listen': '127.0.0.1:51234'});
      },
    );

    test(
      'SubscriptionsNotifier.releaseMainGroup skips Clash template decode when groupChoices is empty',
      () async {
        final storage = await buildStorageService();
        const sub = Subscription(
          id: 'sub-t',
          name: 'Templated',
          url: 'https://sub.example.com/t',
        );
        await storage.upsertSubscription(sub);
        await storage.setClashTemplate(sub.id, '{{NOT_VALID_JSON}}');
        final server = ServerItem.fromRaw(_vlessUri(1), subscriptionId: sub.id);
        await storage.saveServers([server]);
        await storage.saveSettings(
          const AppSettings(vpnCore: 'mihomo', connectionMode: 'proxy'),
        );

        final container = ProviderContainer(
          overrides: [storageProvider.overrideWithValue(storage)],
        );
        addTearDown(container.dispose);

        await container.read(subscriptionsProvider.future);
        await container.read(settingsNotifierProvider.future);
        final released = await container
            .read(subscriptionsProvider.notifier)
            .releaseMainGroup(server);
        expect(released, isFalse);
      },
    );

    test(
      'StorageService.reloadFromDisk keeps pending activeServerId queued behind reload',
      () async {
        final storage = await buildStorageService();
        await storage.setActiveServerId('srv-old');
        final reloadFuture = storage.reloadFromDisk();
        final setFuture = storage.setActiveServerId('srv-new');
        await reloadFuture;
        expect(storage.getActiveServerId(), 'srv-new');
        await setFuture;
        expect(storage.getActiveServerId(), 'srv-new');
      },
    );

    test(
      'WindowsTunService.state caches ready verdict and invalidates across install()',
      () async {
        if (!Platform.isWindows) return;
        const channel = MethodChannel('keqdroid/tun_service');
        var statusCalls = 0;
        var trusted = true;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'status') {
                statusCalls++;
                await Future<void>.delayed(const Duration(milliseconds: 20));
                return <String, Object?>{'installed': true, 'trusted': trusted};
              }
              if (call.method == 'install') {
                trusted = true;
                return <String, Object?>{'ok': true, 'cancelled': false};
              }
              return null;
            });
        addTearDown(() {
          WindowsTunService.forceStateCacheForTest = false;
          WindowsTunService.invalidateStateCache();
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        WindowsTunService.forceStateCacheForTest = true;
        WindowsTunService.invalidateStateCache();
        final results = await Future.wait([
          WindowsTunService.state(),
          WindowsTunService.state(),
          WindowsTunService.state(),
        ]);
        expect(results, everyElement(TunServiceState.ready));
        expect(statusCalls, 1);

        expect(await WindowsTunService.state(), TunServiceState.ready);
        expect(statusCalls, 1);

        await WindowsTunService.install();
        expect(await WindowsTunService.state(), TunServiceState.ready);
        expect(statusCalls, 2);
      },
    );
  });
}
