import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/hotkey_config.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/platform/home_widget_sync.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/platform/vpn_native_bridge.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/file_dialog_service.dart';
import 'package:keqdroid/services/hotkey_service.dart';
import 'package:keqdroid/services/names_fallback.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/services/windows_desktop_service.dart';
import 'package:keqdroid/tunnel/local_proxy_probe.dart';
import 'package:keqdroid/utils/local_vpn_proxy.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _ControllableBackend extends FakeTunnelBackend {
  final _events = StreamController<VpnState>.broadcast();
  VpnState current = VpnState.disconnected;
  TunnelSessionRequest? lastSession;
  Completer<void>? startBarrier;
  Completer<void>? stopBarrier;
  final List<bool> trafficPollingEvents = [];

  @override
  Stream<VpnState> get stateStream => _events.stream;

  void pushNativeState(VpnState next) {
    current = next;
    _events.add(next);
  }

  @override
  void setTrafficStatsPollingEnabled(bool enabled, {String? reason}) {
    trafficPollingEvents.add(enabled);
  }

  @override
  Future<VpnState> getCurrentState() async => current;

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    lastSession = request;
    if (startBarrier != null) {
      await startBarrier!.future;
    }
    current = VpnState(
      status: VpnStatus.connected,
      activeMode: request.mode,
      activeServerId: request.serverId,
    );
  }

  @override
  Future<void> stopSession() async {
    if (stopBarrier != null) {
      await stopBarrier!.future;
    }
    current = VpnState.disconnected;
  }

  @override
  void dispose() {
    unawaited(_events.close());
    super.dispose();
  }
}

final _serverA = ServerItem(
  id: 'srv-a',
  type: ServerItemType.manual,
  config:
      'vless://00000000-0000-4000-8000-000000000001@198.51.100.10:443'
      '?type=tcp&security=tls&sni=a.example.com#Frankfurt',
);

final _serverB = ServerItem(
  id: 'srv-b',
  type: ServerItemType.manual,
  config:
      'vless://00000000-0000-4000-8000-000000000002@198.51.100.20:443'
      '?type=tcp&security=tls&sni=b.example.com#Amsterdam',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    VpnStateNotifier.debugHostPlatform = null;
    VpnStateNotifier.debugNamesProbe = null;
    VpnStateNotifier.debugNamesFallbackClock = null;
    VpnNativeBridge.debugIsAndroidOverride = null;
    WindowsDesktopService.debugIsWindowsOverride = null;
    PlatformBootstrap.debugIsDesktopOverride = null;
    DesktopWindowVisibleNotifier.initialValue = true;
    DesktopWindowVisibleNotifier.initialSurfaceValue = true;
    debugUseRealEvictTimer = false;
    AppFileDialogs.debugIsAndroidOverride = null;
    AppFileDialogs.debugIsLinuxOverride = null;
    AppFileDialogs.debugPickFileOverride = null;
    AppFileDialogs.debugSaveFileOverride = null;
    HotkeyService.resetForTesting();
    localProxyCredentialsSync = null;
  });

  group('1.1 + 2.13: Android mihomo Proxy mode and activeMode transitions', () {
    test(
      'Android mihomo in Proxy mode omits TUN and fake-ip, while TUN mode keeps both',
      () async {
        VpnStateNotifier.debugHostPlatform = HostPlatform.android;
        final backend = _ControllableBackend();
        final storage = await buildStorageService();
        await storage.saveServers([_serverA]);
        await storage.setActiveServerId(_serverA.id);
        await storage.saveSettings(
          const AppSettings(
            connectionMode: 'proxy',
            connectionModeChosen: true,
            vpnCore: 'mihomo',
            fakeIp: true,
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

        await container.read(vpnStateProvider.notifier).connect();
        final proxyCfg =
            jsonDecode(backend.lastSession!.mihomoConfig!)
                as Map<String, dynamic>;
        expect(backend.lastSession!.mode, ConnectionMode.proxy);
        expect(proxyCfg.containsKey('tun'), isFalse);
        final proxyDns = (proxyCfg['dns'] as Map?)?.cast<String, dynamic>();
        expect(proxyDns?['enhanced-mode'], isNot('fake-ip'));

        await container.read(vpnStateProvider.notifier).disconnect();
        await container
            .read(settingsNotifierProvider.notifier)
            .save(
              const AppSettings(
                connectionMode: 'tun',
                connectionModeChosen: true,
                vpnCore: 'mihomo',
                fakeIp: true,
              ),
            );

        await container.read(vpnStateProvider.notifier).connect();
        final tunCfg =
            jsonDecode(backend.lastSession!.mihomoConfig!)
                as Map<String, dynamic>;
        expect(backend.lastSession!.mode, ConnectionMode.tun);
        expect((tunCfg['tun'] as Map)['enable'], isTrue);
        expect((tunCfg['dns'] as Map)['enhanced-mode'], 'fake-ip');
      },
    );

    test(
      'connecting and disconnecting states carry activeMode instead of null',
      () async {
        VpnStateNotifier.debugHostPlatform = HostPlatform.android;
        final backend = _ControllableBackend()
          ..startBarrier = Completer<void>()
          ..stopBarrier = Completer<void>();
        final storage = await buildStorageService();
        await storage.saveServers([_serverA]);
        await storage.setActiveServerId(_serverA.id);
        await storage.saveSettings(
          const AppSettings(
            connectionMode: 'tun',
            connectionModeChosen: true,
            vpnCore: 'xray',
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

        final seen = <VpnState>[];
        container.listen<AsyncValue<VpnState>>(vpnStateProvider, (_, next) {
          if (next.hasValue) seen.add(next.requireValue);
        });

        final connectFuture = container
            .read(vpnStateProvider.notifier)
            .connect();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          container.read(vpnStateProvider).value?.status,
          VpnStatus.connecting,
        );
        expect(
          container.read(vpnStateProvider).value?.activeMode,
          ConnectionMode.tun,
        );

        backend.startBarrier!.complete();
        await connectFuture;
        expect(
          container.read(vpnStateProvider).value?.status,
          VpnStatus.connected,
        );
        expect(
          container.read(vpnStateProvider).value?.activeMode,
          ConnectionMode.tun,
        );

        final disconnectFuture = container
            .read(vpnStateProvider.notifier)
            .disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(
          container.read(vpnStateProvider).value?.status,
          VpnStatus.disconnecting,
        );
        expect(
          container.read(vpnStateProvider).value?.activeMode,
          ConnectionMode.tun,
        );

        backend.stopBarrier!.complete();
        await disconnectFuture;
        expect(
          seen.where((s) => s.status == VpnStatus.connecting).first.activeMode,
          ConnectionMode.tun,
        );
        expect(
          seen
              .where((s) => s.status == VpnStatus.disconnecting)
              .first
              .activeMode,
          ConnectionMode.tun,
        );
      },
    );
  });

  group('2.15: NamesFallbackMonitor lifecycle and 407 credential retry', () {
    test(
      'NamesFallbackMonitor runs on Android Xray, pauses in background/tray, stops on disconnect and after fallback switch',
      () async {
        VpnStateNotifier.debugHostPlatform = HostPlatform.android;
        VpnStateNotifier.debugNamesProbe = (_) async => NamesVerdict.fine;
        final now = DateTime.utc(2026, 12, 8, 12);
        VpnStateNotifier.debugNamesFallbackClock = () => now;

        final backend = _ControllableBackend();
        final storage = await buildStorageService();
        await storage.saveServers([_serverA]);
        await storage.setActiveServerId(_serverA.id);
        await storage.saveSettings(
          const AppSettings(
            connectionMode: 'tun',
            connectionModeChosen: true,
            vpnCore: 'xray',
            finalOutbound: AppSettings.finalOutboundProxy,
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

        final notifier = container.read(vpnStateProvider.notifier);
        await notifier.connect();
        expect(notifier.debugNamesFallbackRunning, isTrue);

        notifier.debugAppForeground(false);
        expect(notifier.debugNamesFallbackRunning, isFalse);

        notifier.debugAppForeground(true);
        expect(notifier.debugNamesFallbackRunning, isTrue);

        // Hiding desktop window to tray also pauses NamesFallbackMonitor
        container.read(desktopWindowVisibleProvider.notifier).set(false);
        expect(notifier.debugNamesFallbackRunning, isFalse);
        container.read(desktopWindowVisibleProvider.notifier).set(true);
        expect(notifier.debugNamesFallbackRunning, isTrue);

        await notifier.disconnect();
        expect(notifier.debugNamesFallbackRunning, isFalse);

        // Reconnect and trigger 2 consecutive broken-name verdicts -> switches and stops monitor
        await notifier.connect();
        expect(notifier.debugNamesFallbackRunning, isTrue);
        VpnStateNotifier.debugNamesProbe = (_) async =>
            NamesVerdict.namesBroken;
        await notifier.debugNamesFallbackCheck();
        await notifier.debugNamesFallbackCheck();
        expect(
          container.read(serversProvider).activeServer?.namesFallbackAt,
          now,
        );
        expect(notifier.debugNamesFallbackRunning, isFalse);
      },
    );

    test(
      'probeLocalHttpProxy syncs credentials once on 407 and succeeds on retry',
      () async {
        Socks5Credentials().init('staleUser', 'stalePass');
        final expectedAuth =
            'Basic ${base64Encode(utf8.encode('freshUser:freshPass'))}';
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          requests++;
          final auth = req.headers.value(HttpHeaders.proxyAuthorizationHeader);
          if (auth != expectedAuth) {
            req.response.statusCode = HttpStatus.proxyAuthenticationRequired;
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.noContent;
          await req.response.close();
        });

        var syncCalls = 0;
        localProxyCredentialsSync = () async {
          syncCalls++;
          Socks5Credentials().init('freshUser', 'freshPass');
        };

        final res = await HttpOverrides.runWithHttpOverrides(
          () => probeLocalHttpProxy(server.port),
          _RealHttpOverrides(),
        );
        expect(res.status, HttpStatus.noContent);
        expect(syncCalls, 1);
        expect(requests, 2);
      },
    );
  });

  group('2.18: Android SessionSnapshot sync when disconnected', () {
    test(
      'androidSnapshotSyncProvider syncs snapshot on idle server/settings/split change, clears when empty, and ignores while connected',
      () async {
        VpnStateNotifier.debugHostPlatform = HostPlatform.android;
        VpnNativeBridge.debugIsAndroidOverride = true;
        final prevDebounce = androidSnapshotSyncDebounce;
        androidSnapshotSyncDebounce = const Duration(milliseconds: 20);
        addTearDown(() => androidSnapshotSyncDebounce = prevDebounce);

        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(VpnNativeBridge.channel, (call) async {
              calls.add(call);
              if (call.method == 'syncSessionSnapshot' ||
                  call.method == 'clearSessionSnapshot') {
                return true;
              }
              if (call.method == 'getNativeInternals') {
                return <String, Object?>{'sdkInt': 34};
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(VpnNativeBridge.channel, null);
        });

        final backend = _ControllableBackend();
        final storage = await buildStorageService();
        await storage.saveServers([_serverA, _serverB]);
        await storage.setActiveServerId(_serverA.id);

        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
          ],
        );
        addTearDown(container.dispose);
        container.read(serversProvider);
        await container.read(vpnStateProvider.future);
        container.read(androidSnapshotSyncProvider);

        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(calls.where((c) => c.method == 'clearSessionSnapshot'), isEmpty);
        final initialSync = calls
            .where((c) => c.method == 'syncSessionSnapshot')
            .toList();
        expect(initialSync, isNotEmpty);
        expect(
          (initialSync.last.arguments as Map)['serverId'],
          _serverA.id,
        );

        // Switch server while disconnected -> syncs srv-b
        calls.clear();
        await container.read(serversProvider.notifier).setActive(_serverB);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        final serverSync = calls
            .where((c) => c.method == 'syncSessionSnapshot')
            .toList();
        expect(serverSync, isNotEmpty);
        expect((serverSync.last.arguments as Map)['serverId'], _serverB.id);
        expect(
          (serverSync.last.arguments as Map)['serverName'],
          _serverB.displayName,
        );

        // Pin a route while disconnected -> the tile gets the new config
        calls.clear();
        await container
            .read(serversProvider.notifier)
            .setPinnedExitTag(_serverB.id, 'exit-2');
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(calls.where((c) => c.method == 'syncSessionSnapshot'), isNotEmpty);

        // Update split tunneling while disconnected -> syncs excludePackages
        calls.clear();
        await container
            .read(splitTunnelingProvider.notifier)
            .toggleExclude('com.bank.app');
        await Future<void>.delayed(const Duration(milliseconds: 120));
        final splitSync = calls
            .where((c) => c.method == 'syncSessionSnapshot')
            .toList();
        expect(splitSync, isNotEmpty);
        expect(
          (splitSync.last.arguments as Map)['excludePackages'],
          contains('com.bank.app'),
        );

        // While connected -> idle sync does NOT overwrite live session
        await container.read(vpnStateProvider.notifier).connect();
        calls.clear();
        await container
            .read(splitTunnelingProvider.notifier)
            .toggleExclude('com.other.app');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          calls.where((c) => c.method == 'syncSessionSnapshot'),
          isEmpty,
        );

        // Native state arriving from Quick Settings tile updates activeServerId
        await container.read(vpnStateProvider.notifier).disconnect();
        backend.pushNativeState(
          VpnState.fromMap({
            'status': 'connected',
            'connectionMode': 'proxy',
            'serverId': _serverA.id,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          container.read(vpnStateProvider).value?.activeMode,
          ConnectionMode.proxy,
        );
        expect(container.read(serversProvider).activeServerId, _serverA.id);

        // Disconnect and remove all servers -> clears snapshot
        backend.pushNativeState(VpnState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        calls.clear();
        await container.read(serversProvider.notifier).delete(_serverA.id);
        await container.read(serversProvider.notifier).delete(_serverB.id);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(
          calls.where((c) => c.method == 'clearSessionSnapshot'),
          isNotEmpty,
        );
      },
    );
  });

  group('Android snapshot on a cold start', () {
    Future<({ProviderContainer container, List<String> calls})> start(
      List<ServerItem> servers,
    ) async {
      VpnStateNotifier.debugHostPlatform = HostPlatform.android;
      VpnNativeBridge.debugIsAndroidOverride = true;
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(VpnNativeBridge.channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(VpnNativeBridge.channel, null),
      );
      final storage = await buildStorageService();
      await storage.saveServers(servers);
      if (servers.isNotEmpty) await storage.setActiveServerId(servers.first.id);
      final container = ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(
            VpnEngine.withBackend(_ControllableBackend()),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(androidSnapshotSyncProvider);
      return (container: container, calls: calls);
    }

    test('the saved server is not wiped while the list is loading', () async {
      final run = await start([_serverA]);
      expect(run.container.read(serversProvider).isLoading, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(run.container.read(serversProvider).isLoading, isFalse);
      expect(run.calls, isNot(contains('clearSessionSnapshot')));
    });

    test('an empty list still clears the snapshot once it is loaded', () async {
      final run = await start(const []);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(run.calls, contains('clearSessionSnapshot'));
    });
  });

  group('3.3 + 3.4: FileDialogUnavailableException and HotkeyService', () {
    test(
      'AppFileDialogs converts missing picker PlatformExceptions to FileDialogUnavailableException',
      () async {
        AppFileDialogs.debugIsLinuxOverride = false;
        AppFileDialogs.debugIsAndroidOverride = true;

        AppFileDialogs.debugPickFileOverride = ({
          dialogTitle,
          required type,
          allowedExtensions,
        }) async {
          throw PlatformException(
            code: 'explorer_not_found',
            message: 'No Activity found to handle Intent',
          );
        };

        await expectLater(
          () => AppFileDialogs.pickFile(type: FileType.image),
          throwsA(isA<FileDialogUnavailableException>()),
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(VpnNativeBridge.channel, (call) async {
              if (call.method == 'saveDocument') {
                throw PlatformException(
                  code: 'SAVE_UNAVAILABLE',
                  message: 'ActivityNotFoundException',
                );
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(VpnNativeBridge.channel, null);
        });

        await expectLater(
          () => AppFileDialogs.saveFile(
            fileName: 'backup.keqb',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
          throwsA(isA<FileDialogUnavailableException>()),
        );
      },
    );

    testWidgets(
      'HotkeyService.isEditableTextFocused detects editable TextField vs readOnly TextField and buttons, and Windows fallback dispatches failed global hotkeys',
      (tester) async {
        final editFocus = FocusNode();
        final readOnlyFocus = FocusNode();
        final buttonFocus = FocusNode();
        addTearDown(() {
          editFocus.dispose();
          readOnlyFocus.dispose();
          buttonFocus.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  TextField(focusNode: editFocus),
                  TextField(focusNode: readOnlyFocus, readOnly: true),
                  ElevatedButton(
                    focusNode: buttonFocus,
                    onPressed: () {},
                    child: const Text('Btn'),
                  ),
                ],
              ),
            ),
          ),
        );

        editFocus.requestFocus();
        await tester.pump();
        expect(HotkeyService.isEditableTextFocused(), isTrue);

        readOnlyFocus.requestFocus();
        await tester.pump();
        expect(HotkeyService.isEditableTextFocused(), isFalse);

        buttonFocus.requestFocus();
        await tester.pump();
        expect(HotkeyService.isEditableTextFocused(), isFalse);

        if (Platform.isWindows) {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(VpnNativeBridge.channel, (call) async {
                if (call.method == 'setGlobalHotkeys') {
                  return <String>[HotkeyAction.toggleConnection.id];
                }
                return null;
              });
          addTearDown(() {
            HotkeyService.resetForTesting();
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(VpnNativeBridge.channel, null);
          });

          final triggered = <HotkeyAction>[];
          HotkeyService.onPressed = triggered.add;
          final binding = HotkeyBinding.fromToken('ctrl+shift+keyK')!;
          final failed = await HotkeyService.apply({
            HotkeyAction.toggleConnection: binding,
          });
          expect(failed, [HotkeyAction.toggleConnection.id]);

          // While editable TextField is focused, window fallback hotkey must not fire
          editFocus.requestFocus();
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(triggered, isEmpty);

          // When button is focused, window fallback hotkey fires
          buttonFocus.requestFocus();
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(triggered, [HotkeyAction.toggleConnection]);
        }
      },
    );
  });

  group('Windows GPU VRAM caps, surface visibility and display wake self-heal', () {
    test(
      'surface invisibility pauses desktopUiVisibleProvider and NamesFallbackMonitor without altering tray visibility',
      () async {
        final backend = _ControllableBackend();
        final storage = await buildStorageService();
        await storage.saveServers([_serverA]);
        await storage.setActiveServerId(_serverA.id);
        await storage.saveSettings(
          const AppSettings(
            connectionMode: 'proxy',
            connectionModeChosen: true,
            vpnCore: 'xray',
            finalOutbound: AppSettings.finalOutboundProxy,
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
        await container.read(vpnStateProvider.notifier).connect();
        expect(
          container.read(vpnStateProvider.notifier).debugNamesFallbackRunning,
          isTrue,
        );

        final notifier = container.read(desktopWindowVisibleProvider.notifier);
        expect(notifier.isTrayVisible, isTrue);
        expect(notifier.isSurfaceVisible, isTrue);
        expect(container.read(desktopUiVisibleProvider), isTrue);

        // Lock screen / monitor off / 100% occlusion -> pauses UI and foreground monitors, tray status stays visible
        notifier.setSurfaceVisible(false);
        expect(notifier.isTrayVisible, isTrue);
        expect(notifier.isSurfaceVisible, isFalse);
        expect(container.read(desktopWindowVisibleProvider), isFalse);
        expect(container.read(desktopUiVisibleProvider), isFalse);
        expect(
          container.read(vpnStateProvider.notifier).debugNamesFallbackRunning,
          isFalse,
        );

        // Hide to tray while locked, then unlock screen -> stays hidden in tray!
        notifier.set(false);
        notifier.setSurfaceVisible(true);
        expect(notifier.isTrayVisible, isFalse);
        expect(notifier.isSurfaceVisible, isTrue);
        expect(container.read(desktopWindowVisibleProvider), isFalse);
        expect(container.read(desktopUiVisibleProvider), isFalse);
        expect(
          container.read(vpnStateProvider.notifier).debugNamesFallbackRunning,
          isFalse,
        );

        // Restore from tray -> resumes UI and foreground monitors
        notifier.set(true);
        expect(container.read(desktopUiVisibleProvider), isTrue);
        expect(
          container.read(vpnStateProvider.notifier).debugNamesFallbackRunning,
          isTrue,
        );
      },
    );

    testWidgets(
      'KeqdroidApp caps ImageCache and Skia resource cache, purges after 2 min hidden, and restores on wake',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = true;
        WindowsDesktopService.debugIsWindowsOverride = true;
        debugUseRealEvictTimer = true;

        final skiaLimits = <int>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.skia, (call) async {
              if (call.method == 'Skia.setResourceCacheMaxBytes') {
                skiaLimits.add(call.arguments as int);
              }
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              WindowsDesktopService.surfaceChannel,
              (call) async {
                if (call.method == 'getSurfaceState') return true;
                return null;
              },
            );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.skia, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                WindowsDesktopService.surfaceChannel,
                null,
              );
        });

        final storage = await buildStorageService();
        final backend = _ControllableBackend();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageProvider.overrideWithValue(storage),
              vpnEngineProvider.overrideWithValue(
                VpnEngine.withBackend(backend),
              ),
            ],
            child: const KeqdroidApp(home: SizedBox.shrink()),
          ),
        );
        await tester.pump();

        final imageCache = PaintingBinding.instance.imageCache;
        expect(imageCache.maximumSizeBytes, kDesktopImageCacheMaxBytes);
        expect(imageCache.maximumSize, kDesktopImageCacheMaxCount);
        expect(skiaLimits, contains(kDesktopSkiaResourceCacheMaxBytes));

        // Simulate native onSurfaceVisibilityChanged(false) (e.g. Win+L or monitor off)
        skiaLimits.clear();
        final codec = const StandardMethodCodec();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              WindowsDesktopService.surfaceChannel.name,
              codec.encodeMethodCall(
                const MethodCall('onSurfaceVisibilityChanged', {
                  'visible': false,
                }),
              ),
              (_) {},
            );
        await tester.pump();

        final tickerFinder = find.byType(TickerMode);
        expect(tester.widget<TickerMode>(tickerFinder.first).enabled, isFalse);

        // Before 2 minutes, Skia cache is not yet purged
        await tester.pump(const Duration(minutes: 1));
        expect(skiaLimits, isEmpty);

        // At 2 minutes, Skia cache drops to 0
        await tester.pump(const Duration(minutes: 1));
        expect(skiaLimits, [0]);

        // Surface becomes visible again + onDisplayWake arrives -> purges and restores 48 MiB
        skiaLimits.clear();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              WindowsDesktopService.surfaceChannel.name,
              codec.encodeMethodCall(
                const MethodCall('onSurfaceVisibilityChanged', {
                  'visible': true,
                }),
              ),
              (_) {},
            );
        await tester.pump();
        expect(skiaLimits, contains(kDesktopSkiaResourceCacheMaxBytes));

        skiaLimits.clear();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              WindowsDesktopService.surfaceChannel.name,
              codec.encodeMethodCall(const MethodCall('onDisplayWake')),
              (_) {},
            );
        await tester.pump();
        expect(skiaLimits, [0, kDesktopSkiaResourceCacheMaxBytes]);
      },
    );
  });
}
