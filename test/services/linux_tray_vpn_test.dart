import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/linux_background_service.dart';
import 'package:keqdroid/services/linux_tray_vpn.dart';
import 'package:keqdroid/services/macos_background_service.dart';
import 'package:keqdroid/services/macos_tray_vpn.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:tray_manager/tray_manager.dart';

class _Servers extends ServersNotifier {
  static final _poland = ServerItem(
    id: 'pl',
    config:
        'vless://00000000-0000-0000-0000-000000000000@pl.example.com:443'
        '#🇵🇱 Poland',
    type: ServerItemType.manual,
  );
  static final _germany = ServerItem(
    id: 'de',
    config:
        'vless://00000000-0000-0000-0000-000000000000@de.example.com:443'
        '#🇩🇪 Германия #1',
    type: ServerItemType.manual,
  );

  static final _flagOnly = ServerItem(
    id: 'flag',
    config:
        'vless://00000000-0000-0000-0000-000000000000@jp.example.com:443'
        '#🇯🇵',
    type: ServerItemType.manual,
  );

  @override
  ServersState build() => ServersState(
    servers: [_poland, _germany, _flagOnly],
    activeServerId: 'pl',
  );

  void choose(String? id) =>
      state = ServersState(servers: state.servers, activeServerId: id);

  void renameActive(String customName) {
    final activeId = state.activeServerId;
    state = ServersState(
      servers: [
        for (final s in state.servers)
          if (s.id == activeId) s.copyWith(customName: customName) else s,
      ],
      activeServerId: activeId,
    );
  }
}

class _Vpn extends VpnStateNotifier {
  final calls = <String>[];

  @override
  Future<VpnState> build() async =>
      const VpnState(status: VpnStatus.disconnected);

  void emit(VpnStatus status) => state = AsyncData(VpnState(status: status));

  @override
  Future<void> connect({bool autostartTunFallback = false}) async =>
      calls.add('connect');

  @override
  Future<void> disconnect() async => calls.add('disconnect');

  @override
  Future<void> cancelConnect() async => calls.add('cancel');
}

// Пункт подключения в трее Linux: экран спрятан в трей, а меню всё равно
// должно знать, подключён ли VPN, и включать его тем же путём, что Windows.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const trayChannel = MethodChannel('tray_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> items;
  late List<List<String>> menus;

  setUp(() {
    items = [];
    menus = [];
    messenger.setMockMethodCallHandler(trayChannel, (call) async {
      if (call.method == 'setContextMenu') {
        final rawItems =
            (((call.arguments as Map)['menu'] as Map)['items'] as List)
                .cast<Map<Object?, Object?>>();
        menus.add([
          for (final m in rawItems)
            if (m['type'] == 'separator')
              '---'
            else
              '${m['label']}${m['disabled'] == true ? ' (off)' : ''}',
        ]);
        final vpnItem = rawItems.firstWhere(
          (m) => m['key'] == 'vpn',
          orElse: () => rawItems.first,
        );
        items.add(
          '${vpnItem['label']}${vpnItem['disabled'] == true ? ' (off)' : ''}',
        );
      }
      return true;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(trayChannel, null));

  Future<(ProviderContainer, LinuxBackgroundService, ProviderSubscription)>
  start() async {
    final tray = LinuxBackgroundService.forTesting();
    await tray.setTrayLabels(
      show: 'Open',
      quit: 'Exit',
      connect: 'Connect',
      disconnect: 'Disconnect',
    );
    items.clear();
    menus.clear();
    final provider = Provider<LinuxTrayVpn>((ref) {
      final vpn = LinuxTrayVpn(ref, tray);
      ref.onDispose(vpn.dispose);
      vpn.init();
      return vpn;
    });
    final container = ProviderContainer(
      overrides: [
        vpnStateProvider.overrideWith(_Vpn.new),
        serversProvider.overrideWith(_Servers.new),
      ],
    );
    addTearDown(container.dispose);
    // VPN к открытию экрана уже прочитан: меню не дождётся смены статуса, состояние нужно сразу
    await container.read(vpnStateProvider.future);
    final sub = container.listen(provider, (_, _) {});
    await pumpEventQueue();
    return (container, tray, sub);
  }

  test('the item is there from the start', () async {
    await start();

    expect(items, ['Connect']);
  });

  test('follows the VPN while the window sits in the tray', () async {
    final (container, _, screen) = await start();
    final vpn = container.read(vpnStateProvider.notifier) as _Vpn;
    // окно в трее: корневой TickerMode(false) ставит на паузу подписку экрана
    screen.pause();

    for (final status in [
      VpnStatus.connecting,
      VpnStatus.connected,
      VpnStatus.disconnecting,
      VpnStatus.disconnected,
    ]) {
      vpn.emit(status);
      await pumpEventQueue();
    }

    expect(items, ['Connect', 'Disconnect', 'Connect (off)', 'Connect']);
  });

  test('greys out with no server to connect to', () async {
    final (container, _, _) = await start();

    (container.read(serversProvider.notifier) as _Servers).choose(null);
    await pumpEventQueue();

    expect(items.last, 'Connect (off)');
  });

  group('a click', () {
    Future<List<String>> clickAt(VpnStatus status, {bool server = true}) async {
      final (container, tray, _) = await start();
      final vpn = container.read(vpnStateProvider.notifier) as _Vpn;
      if (!server) {
        (container.read(serversProvider.notifier) as _Servers).choose(null);
      }
      vpn.emit(status);
      await pumpEventQueue();
      tray.onTrayMenuItemClick(MenuItem(key: 'vpn'));
      await pumpEventQueue();
      return vpn.calls;
    }

    test('connects when off', () async {
      expect(await clickAt(VpnStatus.disconnected), ['connect']);
      expect(await clickAt(VpnStatus.error), ['connect']);
    });

    test('disconnects when on', () async {
      expect(await clickAt(VpnStatus.connected), ['disconnect']);
    });

    test('cancels a connect in progress', () async {
      expect(await clickAt(VpnStatus.connecting), ['cancel']);
    });

    test('does nothing while disconnecting or with no server', () async {
      expect(await clickAt(VpnStatus.disconnecting), isEmpty);
      expect(await clickAt(VpnStatus.disconnected, server: false), isEmpty);
    });
  });

  test('a disposed screen leaves the item inert', () async {
    final (container, tray, _) = await start();
    final vpn = container.read(vpnStateProvider.notifier) as _Vpn;

    container.dispose();
    tray.onTrayMenuItemClick(MenuItem(key: 'vpn'));
    await pumpEventQueue();

    expect(vpn.calls, isEmpty);
  });

  test(
    'shows non-clickable current profile above the three actions and updates on switch, rename, or empty state',
    () async {
      final (container, _, screen) = await start();
      expect(menus.last, [
        'Poland (off)',
        '---',
        'Connect',
        '---',
        'Open',
        '---',
        'Exit',
      ]);

      // окно в трее: смена и переименование профиля обновляют верхнюю строку
      screen.pause();
      final servers = container.read(serversProvider.notifier) as _Servers;
      servers.choose('de');
      await pumpEventQueue();
      expect(menus.last.first, 'Германия #1 (off)');

      servers.renameActive('Дом');
      await pumpEventQueue();
      expect(menus.last.first, 'Дом (off)');

      // если имя состоит только из флага, строка всё равно остаётся видимой
      servers.choose('flag');
      await pumpEventQueue();
      expect(menus.last.first, '🇯🇵 (off)');

      // без выбранного сервера пустая заглушка не висит
      servers.choose(null);
      await pumpEventQueue();
      expect(menus.last, [
        'Connect (off)',
        '---',
        'Open',
        '---',
        'Exit',
      ]);
    },
  );

  test('macOS menu bar tray mirrors the non-clickable current profile header', () async {
    final tray = MacosBackgroundService.forTesting();
    await tray.setTrayLabels(
      show: 'Open',
      quit: 'Exit',
      connect: 'Connect',
      disconnect: 'Disconnect',
    );
    menus.clear();
    final provider = Provider<MacosTrayVpn>((ref) {
      final vpn = MacosTrayVpn(ref, tray);
      ref.onDispose(vpn.dispose);
      vpn.init();
      return vpn;
    });
    final container = ProviderContainer(
      overrides: [
        vpnStateProvider.overrideWith(_Vpn.new),
        serversProvider.overrideWith(_Servers.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(vpnStateProvider.future);
    container.listen(provider, (_, _) {});
    await pumpEventQueue();

    expect(menus.last, [
      'Poland (off)',
      '---',
      'Connect',
      '---',
      'Open',
      '---',
      'Exit',
    ]);

    (container.read(serversProvider.notifier) as _Servers).choose('de');
    await pumpEventQueue();
    expect(menus.last.first, 'Германия #1 (off)');
  });
}
