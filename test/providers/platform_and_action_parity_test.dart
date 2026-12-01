import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/app_logger.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/auto_server_select.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/tunnel/tunnel_backend.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _SwitchRaceBackend extends FakeTunnelBackend {
  final calls = <String>[];
  final _states = StreamController<VpnState>.broadcast();
  VpnState current = VpnState.disconnected;
  Completer<void>? stopGate;
  Completer<void> stopEntered = Completer<void>();

  @override
  Stream<VpnState> get stateStream => _states.stream;

  @override
  Future<VpnState> getCurrentState() async => current;

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    calls.add('start ${request.serverName}');
    current = const VpnState(status: VpnStatus.connected);
    _states.add(current);
  }

  @override
  Future<void> stopSession() async {
    calls.add('stop');
    final g = stopGate;
    if (g != null) {
      stopGate = null;
      if (!stopEntered.isCompleted) stopEntered.complete();
      await g.future;
    }
    current = VpnState.disconnected;
    _states.add(current);
  }

  void pushTelemetry({required int up, required int down}) {
    current = VpnState(
      status: VpnStatus.connected,
      totalUpload: up,
      totalDownload: down,
    );
    _states.add(current);
  }

  @override
  void dispose() {
    unawaited(_states.close());
    super.dispose();
  }
}

ServerItem _srv(
  String id,
  String ip, {
  int? pingMs,
  bool autoSkip = false,
  String? subId,
}) => ServerItem(
  id: id,
  type: subId == null ? ServerItemType.manual : ServerItemType.subscription,
  subscriptionId: subId,
  pingMs: pingMs,
  lastPingType: pingMs == null ? null : 'url',
  autoSkip: autoSkip,
  config:
      'vless://00000000-0000-4000-8000-000000000000@$ip:443'
      '?type=tcp&security=tls&sni=$id.example.com#$id',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'disconnect посреди reconnectToActiveServer отменяет переподключение и не поднимает туннель заново',
    () async {
      final backend = _SwitchRaceBackend();
      final storage = await buildStorageService();
      final a = _srv('a', '192.0.2.1');
      final b = _srv('b', '192.0.2.2');
      await storage.saveServers([a, b]);
      await storage.setActiveServerId(a.id);
      await storage.saveSettings(
        const AppSettings(vpnCore: AppSettings.vpnCoreXray),
      );

      final container = ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(vpnStateProvider.future);
      await container.read(serversProvider.notifier).setActive(a);
      await container.read(vpnStateProvider.notifier).connect();
      expect(backend.calls, ['start a']);

      await container.read(serversProvider.notifier).setActive(b);
      final holdStop = Completer<void>();
      backend.stopGate = holdStop;

      final switching = container
          .read(vpnStateProvider.notifier)
          .reconnectToActiveServer();
      await backend.stopEntered.future;

      // пользователь нажимает Отключить, пока старое ядро останавливается
      final disconnecting = container
          .read(vpnStateProvider.notifier)
          .disconnect();
      holdStop.complete();

      await Future.wait([switching, disconnecting]);
      expect(backend.calls.where((c) => c.startsWith('start ')), ['start a']);
      expect(
        container.read(vpnStateProvider).value?.status,
        VpnStatus.disconnected,
      );
    },
  );

  test(
    'профиль Android в AutoSelectMonitor проверяет тишину за 2 с (а не за 5 с десктопа) на любой ОС запуска flutter test',
    () async {
      var now = DateTime(2026, 12, 1, 12);
      VpnStateNotifier.debugAutoSelectClock = () => now;
      VpnStateNotifier.debugHostPlatform = HostPlatform.android;
      VpnStateNotifier.debugDialFailures = () async => 0;
      addTearDown(() {
        VpnStateNotifier.debugAutoSelectClock = null;
        VpnStateNotifier.debugHostPlatform = null;
        VpnStateNotifier.debugDialFailures = null;
        PingService.debugEngine = null;
      });

      final backend = _SwitchRaceBackend();
      var probes = 0;
      final pingBackend = _ProbeBackend(() {
        probes++;
        return 30;
      });
      PingService.debugEngine = VpnEngine.withBackend(pingBackend);

      final storage = await buildStorageService();
      final s1 = _srv('s1', '192.0.2.10', subId: 'sub1', pingMs: 40);
      final s2 = _srv('s2', '192.0.2.11', subId: 'sub1', pingMs: 50);
      await storage.saveSubscriptions([
        const Subscription(
          id: 'sub1',
          name: 'Sub',
          url: 'https://example.com/sub',
          autoSelectVisible: true,
          autoSelect: true,
        ),
      ]);
      await storage.saveServers([s1, s2]);
      await storage.setActiveServerId(s1.id);
      await storage.saveSettings(
        const AppSettings(
          vpnCore: AppSettings.vpnCoreXray,
          connectionMode: 'proxy',
        ),
      );

      final container = ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
        ],
      );
      addTearDown(container.dispose);

      container.read(serversProvider);
      await container.read(vpnStateProvider.future);
      await container.read(subscriptionsProvider.future);
      while (container.read(serversProvider).servers.length < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      await container.read(vpnStateProvider.notifier).connect();

      final notifier = container.read(vpnStateProvider.notifier);
      // базовый снимок счётчиков Android
      backend.pushTelemetry(up: 1000, down: 5000);
      await notifier.debugAutoSelectListen();
      expect(probes, 0);

      // 2 секунды исходящих байт при 0 входящих: на Android порог тишины = 2 тика (на ПК было бы 5)
      now = now.add(const Duration(seconds: 1));
      backend.pushTelemetry(up: 3000, down: 5000);
      await notifier.debugAutoSelectListen();
      expect(probes, 0);

      now = now.add(const Duration(seconds: 1));
      backend.pushTelemetry(up: 5000, down: 5000);
      await notifier.debugAutoSelectListen();
      expect(probes, greaterThan(0));
    },
  );

  test(
    'AutoServerSelect.bestMeasured пропускает серверы с autoSkip и замеры скорости',
    () {
      final skippedFast = _srv('skip', '192.0.2.1', pingMs: 10, autoSkip: true);
      final speedOnly = ServerItem(
        id: 'spd',
        type: ServerItemType.manual,
        pingMs: 5,
        lastPingType: 'speed',
        config: skippedFast.config,
      );
      final honest = _srv('ok', '192.0.2.2', pingMs: 45);

      expect(
        AutoServerSelect.bestMeasured([skippedFast, speedOnly, honest])?.id,
        'ok',
      );
    },
  );

  test(
    'StorageService.getSettings пишет предупреждение в AppLogger при повреждённом JSON настроек',
    () async {
      final dir = await Directory.systemTemp.createTemp('settings_log_test');
      addTearDown(() => dir.delete(recursive: true));
      AppLogger.instance.enableFileLogIn(dir);

      final storage = await buildStorageService(
        initialValues: {'keqdis_settings': '{broken-json'},
      );
      final settings = await storage.getSettings();
      expect(settings.vpnCore, AppSettings.vpnCoreXray);
      final log = await AppLogger.instance.readFileLog();
      expect(log.toLowerCase(), contains('settings'));
    },
  );
}

class _ProbeBackend extends FakeTunnelBackend {
  _ProbeBackend(this._ms);

  final int? Function() _ms;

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
    final latency = _ms();
    return [
      for (final (id, _) in probes)
        (
          id: id,
          success: latency != null,
          latencyMs: latency,
          error: latency == null ? 'timeout' : '',
          httpStatus: latency == null ? null : 204,
        ),
    ];
  }
}
