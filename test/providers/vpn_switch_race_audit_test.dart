import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/vpn_engine.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _GatedSwitchBackend extends FakeTunnelBackend {
  final calls = <String>[];
  final sessions = <TunnelSessionRequest>[];
  final _states = StreamController<VpnState>.broadcast();
  VpnState current = VpnState.disconnected;
  Completer<bool>? reloadGate;
  int credsFetched = 0;

  @override
  Future<({String username, String password})> fetchSocksCredentials() async {
    credsFetched++;
    return (username: 'u$credsFetched', password: 'p$credsFetched');
  }

  @override
  Future<bool> reloadMihomoConfig(TunnelSessionRequest request) async {
    calls.add('reload');
    final gate = reloadGate;
    if (gate != null) return gate.future;
    return true;
  }

  @override
  Stream<VpnState> get stateStream => _states.stream;

  @override
  Future<VpnState> getCurrentState() async => current;

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    calls.add('start');
    sessions.add(request);
    current = const VpnState(status: VpnStatus.connected);
  }

  @override
  Future<void> stopSession() async {
    calls.add('stop');
    current = VpnState.disconnected;
    _states.add(VpnState.disconnected);
  }

  @override
  void dispose() {
    unawaited(_states.close());
    super.dispose();
  }
}

ServerItem _srv(String id, String ip) => ServerItem(
  id: id,
  type: ServerItemType.manual,
  config:
      'vless://00000000-0000-4000-8000-000000000000@$ip:443'
      '?type=tcp&security=tls&sni=$id.example.com#$id',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'disconnect + connect waits for in-flight mihomo switch and never resurrects stale _live',
    () async {
      final backend = _GatedSwitchBackend();
      final a = _srv('a', '198.51.100.1');
      final b = _srv('b', '198.51.100.2');
      final c = _srv('c', '198.51.100.3');

      final storage = await buildStorageService();
      await storage.saveServers([a, b, c]);
      await storage.setActiveServerId(a.id);
      await storage.saveSettings(
        const AppSettings(vpnCore: AppSettings.vpnCoreMihomo),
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
      final notifier = container.read(vpnStateProvider.notifier);
      await notifier.connect();
      backend.calls.clear();

      // Start in-place switch to B and pause inside reloadMihomoConfig.
      final gate = backend.reloadGate = Completer<bool>();
      await container.read(serversProvider.notifier).setActive(b);
      final switching = notifier.reconnectToActiveServer();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(backend.calls, ['reload']);

      // User disconnects and starts a fresh connect to C while reload is still in flight.
      await notifier.disconnect();
      await container.read(serversProvider.notifier).setActive(c);
      final reconnecting = notifier.connect();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Fresh connect must NOT start while stale reloadMihomoConfig is still running!
      expect(backend.calls, ['reload', 'stop']);

      backend.reloadGate = null;
      gate.complete(true);
      await switching;
      await reconnecting;

      expect(backend.calls, ['reload', 'stop', 'start']);
      expect(backend.sessions.last.mihomoConfig, contains('198.51.100.3'));
    },
  );
}
