import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/core/exceptions.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/main.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/subscription_card_theme.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/halloween_provider.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/providers/traffic_split_provider.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/screens/split_tunneling_screen.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/ui/desktop/desktop_home_screen.dart';
import 'package:keqdroid/utils/error_messages.dart';
import 'package:keqdroid/utils/geo_dat_reader.dart';
import 'package:kequi/kequi.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _NoHalloween extends HalloweenActiveNotifier {
  @override
  bool build() => false;
}

class _ConnectedVpn extends VpnStateNotifier {
  @override
  Future<VpnState> build() async => const VpnState(
    status: VpnStatus.connected,
    downloadSpeed: 15728640,
    uploadSpeed: 2097152,
    totalDownload: 3435973836,
    totalUpload: 536870912,
    duration: Duration(hours: 12, minutes: 34, seconds: 56),
    activeMode: ConnectionMode.tun,
  );
}

class _MutableVpn extends VpnStateNotifier {
  _MutableVpn(this._current);
  VpnState _current;

  @override
  Future<VpnState> build() async => _current;

  void emitState(VpnState next) {
    _current = next;
    state = AsyncData(next);
  }
}

Future<void> _frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets(
    '3.6: ExpressiveConnectedButtons resolves outer pill corners correctly in RTL (fa) and LTR',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: ExpressiveConnectedButtons<int>(
                    segments: const [
                      ExpressiveSegment(value: 0, label: 'اول'),
                      ExpressiveSegment(value: 1, label: 'دوم'),
                      ExpressiveSegment(value: 2, label: 'سوم'),
                    ],
                    selected: 1,
                    onChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final materialsFinder = find.descendant(
        of: find.byType(ExpressiveConnectedButtons<int>),
        matching: find.byType(Material),
      );
      final firstRect = tester.getRect(materialsFinder.at(0));
      final lastRect = tester.getRect(materialsFinder.at(2));
      expect(firstRect.left, greaterThan(lastRect.left));

      final firstShape =
          tester.widget<Material>(materialsFinder.at(0)).shape
              as RoundedRectangleBorder;
      final lastShape =
          tester.widget<Material>(materialsFinder.at(2)).shape
              as RoundedRectangleBorder;
      final firstRadius = firstShape.borderRadius as BorderRadius;
      final lastRadius = lastShape.borderRadius as BorderRadius;

      // In RTL, segment 0 is on the right: outer right edge gets pill radius (20), inner left gets 8.
      expect(firstRadius.topRight.x, 20.0);
      expect(firstRadius.bottomRight.x, 20.0);
      expect(firstRadius.topLeft.x, 8.0);
      expect(lastRadius.topLeft.x, 20.0);
      expect(lastRadius.bottomLeft.x, 20.0);
      expect(lastRadius.topRight.x, 8.0);
    },
  );

  for (final modern in [true, false]) {
    for (final lang in ['ru', 'en', 'de', 'zh', 'fa']) {
      testWidgets(
        '3.7a: Desktop 480x580 at uiScale=1.4 has zero overflows (${modern ? "modern" : "legacy"}, $lang)',
        (tester) async {
          PlatformBootstrap.debugIsDesktopOverride = true;
          addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
          tester.view.physicalSize = const Size(480, 580);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final overflows = <String>[];
          final prev = FlutterError.onError;
          FlutterError.onError = (d) {
            if (d.exceptionAsString().contains('RenderFlex overflowed')) {
              overflows.add(d.toString());
            } else {
              prev?.call(d);
            }
          };

          try {
            final sub = Subscription(
              id: 'sub1',
              name: 'European Provider Long Subscription Name',
              url: 'https://sub.example.com/v1',
              autoUpdate: true,
              usedBytes: 68719476736,
              totalBytes: 107374182400,
              expiresAt: DateTime(2027, 1, 20),
              lastUpdatedAt: DateTime.now().subtract(
                const Duration(minutes: 15),
              ),
              serverCount: 1,
            );
            final srv = ServerItem(
              id: 'srv1',
              config:
                  'vless://00000000-0000-4000-8000-000000000001@de.example.com:443'
                  '?type=tcp&security=reality&pbk=k&sni=example.com#DE%20Frankfurt',
              type: ServerItemType.subscription,
              subscriptionId: 'sub1',
              subscriptionName: 'European Provider',
              pingMs: 120,
              lastTestedAt: DateTime.now(),
              addedAt: DateTime(2026, 11, 1),
            );
            final settings = AppSettings(
              appLanguageCode: lang,
              uiScale: 1.4,
              modernConnectPanel: modern,
              showTrafficStats: true,
              showConnectionTime: true,
            );
            final storage = await tester.runAsync(
              () => buildStorageService(
                initialValues: {
                  'keqdis_settings': settings.toJsonString(),
                  'keqdis_subscriptions': jsonEncode([sub.toJson()]),
                  'keqdis_servers_v2': jsonEncode([srv.toJson()]),
                  'keqdis_active_server': 'srv1',
                },
              ),
            );

            await tester.pumpWidget(
              ProviderScope(
                overrides: [
                  storageProvider.overrideWithValue(storage!),
                  halloweenActiveProvider.overrideWith(_NoHalloween.new),
                  exitIpProvider.overrideWith((ref) async => null),
                  updateInfoProvider.overrideWith((ref) async => null),
                  vpnStateProvider.overrideWith(_ConnectedVpn.new),
                  vpnEngineProvider.overrideWithValue(
                    VpnEngine.withBackend(FakeTunnelBackend()),
                  ),
                ],
                child: const KeqdroidApp(home: DesktopHomeScreen()),
              ),
            );
            await _frames(tester, 8);

            await tester.tap(
              find.byIcon(Icons.subscriptions_outlined).first,
              warnIfMissed: false,
            );
            await _frames(tester, 5);
          } finally {
            FlutterError.onError = prev;
          }

          expect(overflows, isEmpty, reason: overflows.join('\n---\n'));
        },
      );
    }
  }

  for (final lang in ['ru', 'de', 'fa']) {
    testWidgets(
      '3.7b: Mobile 320x640 at uiScale=1.4 has zero overflows on Servers and SplitTunneling ($lang)',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = false;
        addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final overflows = <String>[];
        final prev = FlutterError.onError;
        FlutterError.onError = (d) {
          if (d.exceptionAsString().contains('RenderFlex overflowed')) {
            overflows.add(d.toString());
          } else {
            prev?.call(d);
          }
        };

        try {
          final srv = ServerItem(
            id: 'srv1',
            config:
                'vless://00000000-0000-4000-8000-000000000001@de.example.com:443'
                '?type=tcp&security=reality&pbk=k&sni=example.com#DE%20Frankfurt',
            type: ServerItemType.manual,
            pingMs: 85,
            lastTestedAt: DateTime.now(),
            addedAt: DateTime(2026, 11, 1),
          );
          final settings = AppSettings(
            appLanguageCode: lang,
            uiScale: 1.4,
            modernConnectPanel: true,
            showTrafficStats: true,
            showConnectionTime: true,
          );
          final storage = await tester.runAsync(
            () => buildStorageService(
              initialValues: {
                'keqdis_settings': settings.toJsonString(),
                'keqdis_servers_v2': jsonEncode([srv.toJson()]),
                'keqdis_active_server': 'srv1',
              },
            ),
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                storageProvider.overrideWithValue(storage!),
                halloweenActiveProvider.overrideWith(_NoHalloween.new),
                exitIpProvider.overrideWith((ref) async => null),
                updateInfoProvider.overrideWith((ref) async => null),
                vpnStateProvider.overrideWith(_ConnectedVpn.new),
                vpnEngineProvider.overrideWithValue(
                  VpnEngine.withBackend(FakeTunnelBackend()),
                ),
              ],
              child: const KeqdroidApp(home: VpnHomeScreen()),
            ),
          );
          await _frames(tester, 8);

          unawaited(
            rootNavigatorKey.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => const SplitTunnelingScreen(),
              ),
            ),
          );
          await _frames(tester, 5);
        } finally {
          FlutterError.onError = prev;
        }

        expect(overflows, isEmpty, reason: overflows.join('\n---\n'));
      },
    );
  }

  testWidgets(
    '2.3: LanSharing disables all 4 fields while connected and rolls back unfocused edits',
    (tester) async {
      late _MutableVpn vpn;
      const initialSettings = AppSettings(
        lanSharing: true,
        lanSocksPort: 10828,
        lanHttpPort: 10829,
        lanUsername: 'alice',
        lanPassword: 'secret',
      );
      final storage = await tester.runAsync(
        () => buildStorageService(
          initialValues: {'keqdis_settings': initialSettings.toJsonString()},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage!),
            vpnStateProvider.overrideWith(
              () => vpn = _MutableVpn(VpnState.disconnected),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: Consumer(
                builder: (_, ref, _) => SingleChildScrollView(
                  child: lanSharingCardForTest(
                    ref.watch(settingsNotifierProvider),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields.length, 4);
      expect(fields.every((f) => f.enabled != false), isTrue);

      // Start typing a new port without blurring, then VPN transitions to connected.
      await tester.tap(find.byType(TextField).first);
      await tester.enterText(find.byType(TextField).first, '22222');
      await tester.pump();

      vpn.emitState(VpnState.connected);
      await tester.pumpAndSettle();

      fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields.every((f) => f.enabled == false), isTrue);
      expect(fields.first.controller!.text, '10828');

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      final saved = container.read(settingsNotifierProvider).value!;
      expect(saved.lanSocksPort, 10828);
    },
  );

  test(
    '2.3: trafficSplitProvider stops and emits null when active backend switches from Mihomo to Xray',
    () async {
      final tuicSrv = ServerItem(
        id: 'srv_mihomo',
        config: 'tuic://uuid:pass@de.example.com:443?sni=example.com#TUIC',
        type: ServerItemType.manual,
        addedAt: DateTime(2026, 11, 1),
      );
      final xraySrv = ServerItem(
        id: 'srv_xray',
        config:
            'vless://00000000-0000-4000-8000-000000000001@de.example.com:443'
            '?type=tcp&security=reality&pbk=k&sni=example.com#DE',
        type: ServerItemType.manual,
        addedAt: DateTime(2026, 11, 1),
      );
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            vpnCore: AppSettings.vpnCoreXray,
            showTrafficSplit: true,
            showTrafficStats: false,
          ).toJsonString(),
          'keqdis_servers_v2': jsonEncode([tuicSrv.toJson(), xraySrv.toJson()]),
          'keqdis_active_server': 'srv_mihomo',
        },
      );
      final container = ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnStateProvider.overrideWith(_ConnectedVpn.new),
        ],
      );
      addTearDown(container.dispose);

      await container.read(settingsNotifierProvider.future);
      await container.read(vpnStateProvider.future);
      await container.read(serversProvider.notifier).reload();
      final sub = container.listen(trafficSplitProvider, (_, _) {});
      addTearDown(sub.close);

      expect(container.read(activeVpnBackendProvider).name, 'mihomo');
      await container.read(serversProvider.notifier).setActive(xraySrv);
      expect(container.read(activeVpnBackendProvider).name, 'xray');

      final val = await container.read(trafficSplitProvider.future);
      expect(val, isNull);
    },
  );

  test(
    '3.8 & 3.3: routingCheatSheetBody and Android file dialog error are accurate across all 5 locales',
    () async {
      final liteRecords = await GeoDatReader.records(
        File('assets/geo/geoip-lite.dat'),
      );
      final liteCodes = liteRecords.map((r) => r.code).toSet();
      expect(liteCodes, containsAll(['ru', 'ir', 'cn', 'private', 'telegram', 'refilter']));

      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = await AppLocalizations.delegate.load(locale);
        expect(l10n.routingCheatSheetBody, isNot(contains('geoip:google')));
        expect(l10n.routingCheatSheetBody, isNot(contains('keqdroid.exe')));
        expect(l10n.routingCheatSheetBody, contains('geoip:refilter'));

        final androidErr = explainErrorLocalized(
          const FileDialogUnavailableException(),
          l10n,
          isAndroid: true,
        );
        expect(androidErr.message, isNot(contains('XDG')));
        expect(androidErr.action, isNot(contains('xdg-desktop-portal')));
        expect(androidErr.action, isNot(contains('zenity')));

        final linuxErr = explainErrorLocalized(
          const FileDialogUnavailableException(),
          l10n,
          isAndroid: false,
        );
        expect(linuxErr.action, contains('xdg-desktop-portal-gtk'));
      }
    },
  );

  test('2.14 macOS: routeAppIconPath strips /Contents/... down to .app bundle', () {
    expect(
      routeAppIconPath('/Applications/Telegram.app/Contents/MacOS/Telegram'),
      '/Applications/Telegram.app',
    );
    expect(
      routeAppIconPath(
        '/Applications/Google Chrome.app/Contents/Frameworks/'
        'Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper',
      ),
      '/Applications/Google Chrome.app',
    );
    expect(routeAppIconPath('/usr/bin/curl'), '/usr/bin/curl');
    expect(routeAppIconPath('com.telegram.messenger'), isNull);
  });

  testWidgets(
    '3.4: DesktopHomeScreen ignores Ctrl+V when an EditableText is focused or extra modifiers are pressed',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
      tester.view.physicalSize = const Size(1024, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const pastedLink =
          'vless://00000000-0000-4000-8000-000000000002@us.example.com:443'
          '?type=tcp&security=reality&pbk=k&sni=example.com#US';
      var clipboardReads = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            clipboardReads++;
            return <String, dynamic>{'text': pastedLink};
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final srv = ServerItem(
        id: 'srv1',
        config:
            'vless://00000000-0000-4000-8000-000000000001@de.example.com:443'
            '?type=tcp&security=reality&pbk=k&sni=example.com#DE',
        type: ServerItemType.manual,
        addedAt: DateTime(2026, 11, 1),
      );
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_servers_v2': jsonEncode([srv.toJson()]),
          'keqdis_active_server': 'srv1',
        },
      );

      final textCtrl = TextEditingController();
      addTearDown(textCtrl.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            halloweenActiveProvider.overrideWith(_NoHalloween.new),
            exitIpProvider.overrideWith((ref) async => null),
            updateInfoProvider.overrideWith((ref) async => null),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(FakeTunnelBackend()),
            ),
          ],
          child: KeqdroidApp(
            home: Stack(
              children: [
                const DesktopHomeScreen(),
                Positioned(
                  left: 0,
                  top: 0,
                  width: 120,
                  height: 40,
                  child: Material(
                    child: TextField(
                      key: const ValueKey('inline_search_field'),
                      controller: textCtrl,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await _frames(tester, 6);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopHomeScreen)),
      );
      expect(container.read(serversProvider).servers.length, 1);

      // Ctrl+Shift+V must not trigger global paste import.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(clipboardReads, 0);
      expect(container.read(serversProvider).servers.length, 1);

      // Focus an inline editable TextField on the same route (ModalRoute.isCurrent == true)
      // and verify Ctrl+V pastes into the TextField without triggering global server import!
      await tester.tap(find.byKey(const ValueKey('inline_search_field')));
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>(),
        isNotNull,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _frames(tester, 3);
      expect(container.read(serversProvider).servers.length, 1);

      // Unfocus the TextField and verify plain Ctrl+V still triggers global paste import.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _frames(tester, 5);
      expect(container.read(serversProvider).servers.length, 2);
    },
  );

  testWidgets(
    'GPU: SubscriptionCardTheme disables Image TickerMode when scrolled outside desktop viewport',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);

      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('keq_cover_test_'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      File('${dir!.path}/cover.gif').writeAsBytesSync(const [
        0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00,
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x21,
        0xf9, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2c, 0x00, 0x00,
        0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44,
        0x01, 0x00, 0x3b,
      ]);
      final theme = SubscriptionCardTheme.file('cover.gif', dir.path);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 200,
              child: SingleChildScrollView(
                controller: controller,
                child: Column(
                  children: [
                    SizedBox(
                      key: const ValueKey('card_0'),
                      height: 150,
                      child: Builder(
                        builder: (ctx) =>
                            theme.background(ctx, veil: CardVeil.none),
                      ),
                    ),
                    const SizedBox(height: 400),
                    SizedBox(
                      key: const ValueKey('card_far'),
                      height: 150,
                      child: Builder(
                        builder: (ctx) =>
                            theme.background(ctx, veil: CardVeil.none),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final nearImg = find.descendant(
        of: find.byKey(const ValueKey('card_0')),
        matching: find.byType(Image),
      );
      final farImg = find.descendant(
        of: find.byKey(const ValueKey('card_far')),
        matching: find.byType(Image),
      );
      expect(TickerMode.valuesOf(tester.element(nearImg)).enabled, isTrue);
      expect(TickerMode.valuesOf(tester.element(farImg)).enabled, isFalse);
    },
  );
}
