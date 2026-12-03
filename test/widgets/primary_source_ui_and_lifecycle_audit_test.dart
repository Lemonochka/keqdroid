import 'package:androidx_graphics_shapes/material_shapes.dart';
import 'package:flutter/foundation.dart'
    show
        FlutterMemoryAllocations,
        ObjectCreated,
        ObjectDisposed,
        ObjectEvent;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_internals.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/routing_profile.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/halloween_provider.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/servers_tab.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/screens/subscriptions_tab.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/shared/ui/liquid_toast.dart';
import 'package:keqdroid/shared/ui/liquid_wave.dart';
import 'package:keqdroid/shared/ui/paced_clock.dart';
import 'package:keqdroid/shared/ui/smooth_fade.dart';
import 'package:keqdroid/shared/ui/tv_focus.dart';
import 'package:keqdroid/ui/desktop/connect_rehearsal_host.dart';
import 'package:keqdroid/ui/desktop/sidebar_group_nav.dart';
import 'package:keqtris/keqtris.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _ru = lookupAppLocalizations(const Locale('ru'));

const _waveLevels = LiquidLevels(
  idle: 12,
  busy: 44,
  quiet: 36,
  loud: 44,
  inDp: true,
);

class _FakeServers extends ServersNotifier {
  _FakeServers(this._initial);

  final ServersState _initial;

  @override
  ServersState build() => _initial;

  @override
  Future<void> rename(String id, String? customName) async {}
}

class _FakeSubs extends SubscriptionsNotifier {
  _FakeSubs(this._subs);

  final List<Subscription> _subs;

  @override
  Future<List<Subscription>> build() async => _subs;
}

class _FakeSettings extends SettingsNotifier {
  _FakeSettings([this._settings = const AppSettings()]);

  final AppSettings _settings;

  @override
  Future<AppSettings> build() async => _settings;

  @override
  Future<void> save(AppSettings settings) async => state = AsyncData(settings);
}

class _FakeVpn extends VpnStateNotifier {
  _FakeVpn([this._status = VpnStatus.disconnected]);

  final VpnStatus _status;

  @override
  Future<VpnState> build() async => VpnState(status: _status);
}

class _FakeRuleLists extends RuleListsNotifier {
  @override
  Map<String, RuleListStatus> build() => const <String, RuleListStatus>{};
}

class _NoHalloween extends HalloweenActiveNotifier {
  @override
  bool build() => false;
}

ServerItem _makeServer(String id, {String? subscriptionId}) => ServerItem(
  id: id,
  config:
      'vless://00000000-0000-0000-0000-000000000000@$id.example.com:443'
      '?security=tls&type=tcp#Node-$id',
  type: subscriptionId == null
      ? ServerItemType.manual
      : ServerItemType.subscription,
  subscriptionId: subscriptionId,
  pingMs: 42,
  lastTestedAt: DateTime(2026),
);

Future<void> _expectNoFlutterErrors(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final previousOnError = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = previousOnError;
  }
  expect(tester.takeException(), isNull);
  expect(errors, isEmpty);
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 12]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _mockClipboard(WidgetTester tester, String? text) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => call.method == 'Clipboard.getData'
        ? (text == null ? null : <String, dynamic>{'text': text})
        : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
}

void main() {
  tearDown(() {
    PlatformBootstrap.debugIsDesktopOverride = null;
    PlatformBootstrap.debugIsTelevisionOverride = null;
    LiquidToast.enabled = false;
    LiquidToast.current.value = null;
    LiquidToast.source.value = null;
  });

  group('Size.zero (0x0) layout and paint guards', () {
    testWidgets('LiquidToastHost renders and animates at 0x0 without errors', (
      tester,
    ) async {
      tester.view.physicalSize = Size.zero;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      LiquidToast.enabled = true;

      await _expectNoFlutterErrors(tester, () async {
        await tester.pumpWidget(
          MaterialApp(
            builder: (_, child) => LiquidToastHost(child: child!),
            home: const Scaffold(body: SizedBox.expand()),
          ),
        );
        LiquidToast.show(
          LiquidToast(
            message: const Text('minimized'),
            icon: Icons.check_rounded,
            actionLabel: 'Undo',
            onAction: () {},
          ),
        );
        await _pumpFrames(tester, 10);
        LiquidToast.hide();
        await _pumpFrames(tester, 10);
      });
    });

    testWidgets(
      'SidebarGroupNav renders and handles wheel scroll at 0x0 without NaN',
      (tester) async {
        tester.view.physicalSize = Size.zero;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final servers = [
          _makeServer('a1', subscriptionId: 'sub-a'),
          _makeServer('b1', subscriptionId: 'sub-b'),
          _makeServer('m1'),
        ];
        final subs = [
          const Subscription(
            id: 'sub-a',
            name: 'Alpha',
            url: 'https://a.example/sub',
          ),
          const Subscription(
            id: 'sub-b',
            name: 'Bravo',
            url: 'https://b.example/sub',
          ),
        ];

        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                serversProvider.overrideWith(
                  () => _FakeServers(
                    ServersState(servers: servers, activeServerId: 'a1'),
                  ),
                ),
                subscriptionsProvider.overrideWith(() => _FakeSubs(subs)),
                settingsNotifierProvider.overrideWith(_FakeSettings.new),
                vpnStateProvider.overrideWith(_FakeVpn.new),
              ],
              child: MaterialApp(
                locale: const Locale('en'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: SidebarGroupNav(labels: 1, onOpenServers: () {}),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 6);
          tester.binding.handlePointerEvent(
            const PointerScrollEvent(scrollDelta: Offset(0, 120)),
          );
          await _pumpFrames(tester, 6);
        });
      },
    );

    testWidgets('ConnectRehearsal renders at 0x0 without negative constraints', (
      tester,
    ) async {
      tester.view.physicalSize = Size.zero;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final storage = await tester.runAsync(buildStorageService);
      await _expectNoFlutterErrors(tester, () async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageProvider.overrideWithValue(storage!),
              serversProvider.overrideWith(
                () => _FakeServers(
                  ServersState(
                    servers: [_makeServer('pl')],
                    activeServerId: 'pl',
                  ),
                ),
              ),
              settingsNotifierProvider.overrideWith(
                () => _FakeSettings(
                  const AppSettings().copyWith(modernConnectPanel: true),
                ),
              ),
              vpnStateProvider.overrideWith(_FakeVpn.new),
              halloweenActiveProvider.overrideWith(_NoHalloween.new),
              exitIpProvider.overrideWith((ref) async => null),
              vpnEngineProvider.overrideWithValue(
                VpnEngine.withBackend(FakeTunnelBackend()),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: ConnectRehearsal(onDone: () {})),
            ),
          ),
        );
        await _pumpFrames(tester, 8);
      });
    });

    testWidgets(
      'EdgeFadeMask LinearGradient fallback paints at 0x0 without NaN stops',
      (tester) async {
        tester.view.physicalSize = Size.zero;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: EdgeFadeMask(
                top: 0,
                bottom: 0,
                child: ColoredBox(color: Colors.blue),
              ),
            ),
          );
          await tester.pump();

          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: EdgeFadeMask(
                top: 16,
                bottom: 24,
                bottomHidden: 12,
                child: ColoredBox(color: Colors.blue),
              ),
            ),
          );
          await tester.pump();
        });
      },
    );

    testWidgets('_ThemePresetGrid renders at 0x0 and narrow widths cleanly', (
      tester,
    ) async {
      tester.view.physicalSize = Size.zero;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await _expectNoFlutterErrors(tester, () async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CustomScrollView(
                slivers: [themePresetGridForTest(const AppSettings())],
              ),
            ),
          ),
        );
        await tester.pump();
      });
    });
  });

  group('TickerMode(enabled: false) timer pause', () {
    testWidgets(
      'LiquidWave pauses preset timer while TickerMode is disabled without '
      'calling dependOnInheritedWidgetOfExactType from Timer callback',
      (tester) async {
        final clock = PacedClock();
        addTearDown(clock.dispose);
        final tickerEnabled = ValueNotifier<bool>(false);
        addTearDown(tickerEnabled.dispose);

        final presets = [
          [
            LiquidShapeSpot(
              MaterialShapes.sunny,
              anchor: LiquidShapeAnchor.top,
              x: 0.5,
              y: 10,
              size: 20,
            ),
          ],
          [
            LiquidShapeSpot(
              MaterialShapes.flower,
              anchor: LiquidShapeAnchor.top,
              x: 0.5,
              y: 10,
              size: 20,
            ),
          ],
        ];

        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            MaterialApp(
              home: ValueListenableBuilder<bool>(
                valueListenable: tickerEnabled,
                builder: (_, enabled, child) =>
                    TickerMode(enabled: enabled, child: child!),
                child: SizedBox(
                  width: 300,
                  height: 160,
                  child: LiquidWave(
                    clock: clock,
                    phase: LiquidPhase.active,
                    levels: _waveLevels,
                    load: 0.4,
                    color: Colors.pink,
                    shapePresets: presets,
                    shapeColor: Colors.pink,
                  ),
                ),
              ),
            ),
          );

          final state = tester.state<LiquidWaveState>(
            find.byType(LiquidWave, skipOffstage: false),
          );
          expect(state.shownPreset, 0);

          // два полных интервала таймера в скрытом режиме не листают фигуры и не трогают context
          await tester.pump(const Duration(seconds: 35));
          await tester.pump(const Duration(seconds: 35));
          expect(state.shownPreset, 0);

          tickerEnabled.value = true;
          await tester.pump();
          await tester.pump(const Duration(seconds: 31));
          await tester.pump(const Duration(seconds: 2));
          expect(state.shownPreset, 1);
        });
      },
    );
  });

  group('Controller and OverlayEntry disposal without leaks', () {
    testWidgets(
      'server rename dialog and paste links sheet dispose controllers only '
      'after route exit animation finishes',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = false;
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);
        _mockClipboard(tester, '');

        final disposed = Set<Object>.identity();
        void onObjectEvent(ObjectEvent event) {
          if (event is ObjectDisposed) {
            disposed.add(event.object);
          }
        }

        FlutterMemoryAllocations.instance.addListener(onObjectEvent);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(onObjectEvent),
        );

        final storage = await tester.runAsync(buildStorageService);
        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                storageProvider.overrideWithValue(storage!),
                serversProvider.overrideWith(
                  () => _FakeServers(
                    ServersState(
                      servers: [_makeServer('s1')],
                      activeServerId: 's1',
                    ),
                  ),
                ),
                subscriptionsProvider.overrideWith(
                  () => _FakeSubs(const <Subscription>[]),
                ),
                settingsNotifierProvider.overrideWith(_FakeSettings.new),
                vpnStateProvider.overrideWith(_FakeVpn.new),
                halloweenActiveProvider.overrideWith(_NoHalloween.new),
                exitIpProvider.overrideWith((ref) async => null),
                vpnEngineProvider.overrideWithValue(
                  VpnEngine.withBackend(FakeTunnelBackend()),
                ),
              ],
              child: MaterialApp(
                locale: const Locale('ru'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const Scaffold(body: ServersTab()),
              ),
            ),
          );
          await _pumpFrames(tester);

          // 1. Диалог переименования сервера
          await tester.longPress(find.textContaining('Node-s1').last);
          await _pumpFrames(tester);
          await tester.tap(find.text(_ru.serversRename));
          await _pumpFrames(tester);

          final renameCtrl = tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!;
          expect(disposed.contains(renameCtrl), isFalse);

          await tester.tap(find.text(_ru.subscriptionsCancel));
          // посреди анимации закрытия контроллер ещё жив у уходящего поля
          await tester.pump(const Duration(milliseconds: 50));
          expect(disposed.contains(renameCtrl), isFalse);
          await _pumpFrames(tester);
          expect(disposed.contains(renameCtrl), isTrue);

          // 2. Шторка вставки ссылок
          await tester.tap(find.byType(FloatingActionButton));
          await _pumpFrames(tester);
          await tester.tap(find.text(_ru.serversPasteLinks));
          await _pumpFrames(tester);

          final pasteField = find.byType(TextField).last;
          final pasteCtrl = tester.widget<TextField>(pasteField).controller!;
          expect(disposed.contains(pasteCtrl), isFalse);

          Navigator.of(tester.element(pasteField)).pop();
          await tester.pump(const Duration(milliseconds: 50));
          expect(disposed.contains(pasteCtrl), isFalse);
          await _pumpFrames(tester);
          expect(disposed.contains(pasteCtrl), isTrue);
        });
      },
    );

    testWidgets(
      'subscription add and edit sheets dispose both controllers cleanly',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = false;
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final disposed = Set<Object>.identity();
        void onObjectEvent(ObjectEvent event) {
          if (event is ObjectDisposed) {
            disposed.add(event.object);
          }
        }

        FlutterMemoryAllocations.instance.addListener(onObjectEvent);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(onObjectEvent),
        );

        const sub = Subscription(
          id: 'sub-1',
          name: 'Gaming VPN',
          url: 'https://example.com/sub',
        );
        final storage = await buildStorageService();

        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                storageProvider.overrideWithValue(storage),
                subscriptionsProvider.overrideWith(() => _FakeSubs([sub])),
                settingsNotifierProvider.overrideWith(_FakeSettings.new),
                vpnStateProvider.overrideWith(_FakeVpn.new),
                ruleListsProvider.overrideWith(_FakeRuleLists.new),
                vpnEngineProvider.overrideWithValue(
                  VpnEngine.withBackend(FakeTunnelBackend()),
                ),
              ],
              child: MaterialApp(
                locale: const Locale('en'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const SubscriptionsTab(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Шторка добавления подписки
          await tester.tap(find.text(_en.subscriptionsAddButton));
          await tester.pumpAndSettle();

          final addFields = tester
              .widgetList<TextField>(find.byType(TextField))
              .toList();
          expect(addFields.length, 2);
          final addCtrls = [for (final f in addFields) f.controller!];

          Navigator.of(tester.element(find.byType(TextField).first)).pop();
          await tester.pump(const Duration(milliseconds: 50));
          expect(addCtrls.any(disposed.contains), isFalse);
          await tester.pumpAndSettle();
          expect(addCtrls.every(disposed.contains), isTrue);

          // 2. Шторка редактирования подписки
          await tester.tap(find.byIcon(Icons.more_vert_rounded));
          await tester.pumpAndSettle();
          await tester.tap(find.text(_en.subscriptionsEditSubscription));
          await tester.pumpAndSettle();

          final editFields = tester
              .widgetList<TextField>(find.byType(TextField))
              .toList();
          expect(editFields.length, 2);
          final editCtrls = [for (final f in editFields) f.controller!];

          Navigator.of(tester.element(find.byType(TextField).first)).pop();
          await tester.pump(const Duration(milliseconds: 50));
          expect(editCtrls.any(disposed.contains), isFalse);
          await tester.pumpAndSettle();
          expect(editCtrls.every(disposed.contains), isTrue);
        });
      },
    );

    testWidgets(
      'routing profile rename dialog disposes controller after closing',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final disposed = Set<Object>.identity();
        void onObjectEvent(ObjectEvent event) {
          if (event is ObjectDisposed) {
            disposed.add(event.object);
          }
        }

        FlutterMemoryAllocations.instance.addListener(onObjectEvent);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(onObjectEvent),
        );

        const profile = RoutingProfile(id: 'work', name: 'Work');
        final storage = await buildStorageService();
        await storage.saveRoutingProfiles(const [profile]);
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            settingsNotifierProvider.overrideWith(_FakeSettings.new),
            vpnStateProvider.overrideWith(_FakeVpn.new),
            ruleListsProvider.overrideWith(_FakeRuleLists.new),
            subscriptionsProvider.overrideWith(
              () => _FakeSubs(const <Subscription>[]),
            ),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(FakeTunnelBackend()),
            ),
            installedAppsProvider(false).overrideWith((ref) async => const []),
            installedAppsProvider(true).overrideWith((ref) async => const []),
          ],
        );
        addTearDown(container.dispose);

        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: buildAppTheme(
                  ColorScheme.fromSeed(
                    seedColor: const Color(0xFF6750A4),
                    brightness: Brightness.dark,
                  ),
                ),
                locale: const Locale('ru'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: routingScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final menuBtn = find.descendant(
            of: find.byKey(const ValueKey<String>('routing-profile-work')),
            matching: find.byIcon(Icons.more_vert_rounded),
          );
          await tester.tap(menuBtn);
          await tester.pumpAndSettle();

          await tester.tap(find.text(_ru.serversRename));
          await tester.pumpAndSettle();

          final renameCtrl = tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!;
          expect(disposed.contains(renameCtrl), isFalse);

          await tester.tap(find.text(_ru.subscriptionsCancel));
          await tester.pump(const Duration(milliseconds: 50));
          expect(disposed.contains(renameCtrl), isFalse);
          await tester.pumpAndSettle();
          expect(disposed.contains(renameCtrl), isTrue);
        });
      },
    );

    testWidgets(
      'ConnectRehearsalHost disposes OverlayEntry on unmount without leaks',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final createdEntries = Set<Object>.identity();
        final disposedEntries = Set<Object>.identity();
        void onObjectEvent(ObjectEvent event) {
          if (event is ObjectCreated && event.object is OverlayEntry) {
            createdEntries.add(event.object);
          } else if (event is ObjectDisposed && event.object is OverlayEntry) {
            disposedEntries.add(event.object);
          }
        }

        FlutterMemoryAllocations.instance.addListener(onObjectEvent);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(onObjectEvent),
        );

        final storage = await tester.runAsync(buildStorageService);
        Widget host(Widget child) => ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage!),
            serversProvider.overrideWith(
              () => _FakeServers(
                ServersState(servers: [_makeServer('pl')], activeServerId: 'pl'),
              ),
            ),
            settingsNotifierProvider.overrideWith(_FakeSettings.new),
            vpnStateProvider.overrideWith(_FakeVpn.new),
            halloweenActiveProvider.overrideWith(_NoHalloween.new),
            exitIpProvider.overrideWith((ref) async => null),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(FakeTunnelBackend()),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: child),
          ),
        );

        await _expectNoFlutterErrors(tester, () async {
          // размонтирование до старта таймера репетиции
          await tester.pumpWidget(
            host(
              const ConnectRehearsalHost(
                enabled: true,
                startAfter: Duration(seconds: 5),
                child: ColoredBox(color: Colors.white),
              ),
            ),
          );
          await tester.pumpWidget(host(const SizedBox.shrink()));
          await tester.pump();

          await tester.pumpWidget(
            host(
              const ConnectRehearsalHost(
                enabled: true,
                startAfter: Duration(milliseconds: 200),
                child: ColoredBox(color: Colors.white),
              ),
            ),
          );
          // слушаем после сборки MaterialApp, чтобы не учитывать OverlayEntry самого Navigator
          createdEntries.clear();
          disposedEntries.clear();
          await _pumpFrames(tester, 6);
          expect(
            find.byType(ConnectRehearsal, skipOffstage: false),
            findsOneWidget,
          );
          expect(createdEntries, isNotEmpty);

          await tester.pumpWidget(host(const SizedBox.shrink()));
          await tester.pump();
          expect(disposedEntries.containsAll(createdEntries), isTrue);
        });
      },
    );
  });

  group('Android TV focus and bottom bar setting visibility', () {
    testWidgets(
      'version row responds to 5 D-pad Select presses on TV and opens Keqtris',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = false;
        PlatformBootstrap.debugIsTelevisionOverride = true;
        tester.view.devicePixelRatio = 2.0;
        tester.view.physicalSize = const Size(1920, 1080);
        addTearDown(tester.view.reset);

        const internals = AppInternals(
          cores: [],
          geoBases: [],
          session: SessionInfo(
            status: VpnStatus.disconnected,
            engine: 'xray',
            socksPort: 10808,
            httpPort: 10809,
          ),
          build: BuildInfo(
            appVersion: '0.41.1',
            buildNumber: '411',
            packageName: 'com.keqdroid.keqdroid',
            operatingSystem: 'android',
            osVersion: 'Android 14',
            abi: 'arm64-v8a',
            dartVersion: '3.11.3',
            releaseMode: true,
          ),
        );

        final storage = (await tester.runAsync(buildStorageService))!;
        await _expectNoFlutterErrors(tester, () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                storageProvider.overrideWithValue(storage),
                vpnEngineProvider.overrideWithValue(
                  VpnEngine.withBackend(FakeTunnelBackend()),
                ),
                appInternalsProviderForTest.overrideWith(
                  (ref) async => internals,
                ),
              ],
              child: KeqdroidApp(home: appInternalsScreenForTest()),
            ),
          );
          await tester.pumpAndSettle();

          final versionLabel = find.text(_en.settingsInternalsAppVersion);
          await tester.scrollUntilVisible(
            versionLabel,
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();

          final versionTappable = find.ancestor(
            of: versionLabel,
            matching: find.byType(TvTappable),
          );
          final innerExclude = find
              .descendant(
                of: versionTappable,
                matching: find.byType(ExcludeFocus),
              )
              .first;
          Focus.of(tester.element(innerExclude)).requestFocus();
          await tester.pump();

          for (var i = 0; i < 5; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.select);
            await tester.pump(const Duration(milliseconds: 20));
          }
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(KeqtrisScreen), findsOneWidget);

          Navigator.of(tester.element(find.byType(KeqtrisScreen))).pop();
          await tester.pumpAndSettle();
        });
      },
    );

    testWidgets('bottom navigation bar style setting is hidden on Android TV', (
      tester,
    ) async {
      PlatformBootstrap.debugIsDesktopOverride = false;
      PlatformBootstrap.debugIsTelevisionOverride = true;
      tester.view.devicePixelRatio = 2.0;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.reset);

      final storage = (await tester.runAsync(buildStorageService))!;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storageProvider.overrideWithValue(storage)],
          child: KeqdroidApp(
            home: Scaffold(
              body: appearanceGeneralTabForTest(const AppSettings()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(_en.appearancePartBottom, skipOffstage: false), findsNothing);
    });
  });
}
