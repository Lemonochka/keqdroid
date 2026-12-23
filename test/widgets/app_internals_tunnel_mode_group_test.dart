import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_internals.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/shared/ui/expressive_group.dart';
import 'package:keqdroid/tunnel/tunnel_state.dart';

import '../helpers/test_storage.dart';

class _TrackingVpnNotifier extends VpnStateNotifier {
  _TrackingVpnNotifier(this._initial);

  final VpnState _initial;
  int reconnectCalls = 0;
  int disconnectCalls = 0;
  int connectCalls = 0;

  @override
  Future<VpnState> build() async => _initial;

  @override
  Future<void> reconnectToActiveServer({bool configChanged = false}) async {
    reconnectCalls++;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    state = const AsyncData(VpnState.disconnected);
  }

  @override
  Future<void> connect({bool autostartTunFallback = false}) async {
    connectCalls++;
    state = const AsyncData(VpnState.connected);
  }
}

const _fakeInternals = AppInternals(
  cores: [
    CoreInfo(name: 'xray.exe', role: CoreRole.core, version: '26.11.9'),
    CoreInfo(name: 'mihomo.exe', role: CoreRole.core, version: '1.19.30'),
  ],
  geoBases: [],
  session: SessionInfo(
    status: VpnStatus.disconnected,
    engine: 'xray',
    socksPort: 10808,
    httpPort: 10809,
  ),
  build: BuildInfo(
    appVersion: '0.42.0',
    buildNumber: '102',
    packageName: 'com.keqdroid.keqdroid',
    operatingSystem: 'test',
    osVersion: '1',
    abi: 'x64',
    dartVersion: '3.12',
    releaseMode: false,
  ),
);

// Блок режима подключения в О приложении (только Android). Строка пароля
// появляется лишь в режиме прокси, и тогда же она последняя в группе: раньше
// в режиме VPN она оставалась пустой последней строкой и срезала углы у Прокси.
const _proxy = 'Proxy';
const _authTitle = 'Proxy password';
const _authOff = 'Any app on the device can use the proxy';

Future<void> _pump(WidgetTester tester, AppSettings settings) async {
  final StorageService storage = (await tester.runAsync(
    () => buildStorageService(
      initialValues: {'keqdis_settings': settings.toJsonString()},
    ),
  ))!;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageProvider.overrideWithValue(storage)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: ListView(children: [tunnelModeGroupForTest()])),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

ExpressiveGroupSegment _segmentOf(WidgetTester tester, String text) =>
    tester.widget<ExpressiveGroupSegment>(
      find.ancestor(
        of: find.text(text),
        matching: find.byType(ExpressiveGroupSegment),
      ),
    );

void main() {
  testWidgets('в режиме VPN группа из двух строк и Прокси закрывает её', (
    tester,
  ) async {
    await _pump(tester, const AppSettings());

    expect(find.text(_authTitle), findsNothing);
    final proxy = _segmentOf(tester, _proxy);
    expect(proxy.count, 2);
    expect(proxy.index, 1);
  });

  testWidgets('режим прокси добавляет строку пароля последней', (
    tester,
  ) async {
    await _pump(
      tester,
      const AppSettings(
        connectionMode: 'proxy',
        connectionModeChosen: true,
        proxyModeUser: 'keq',
        proxyModePass: 'secret',
      ),
    );

    final auth = _segmentOf(tester, _authTitle);
    expect(auth.count, 3);
    expect(auth.index, 2);
    expect(find.text('keq'), findsOneWidget);
    expect(find.text('secret'), findsOneWidget);
    expect(find.text(_authOff), findsNothing);
  });

  testWidgets('без пароля подпись говорит, что прокси открыт всем', (
    tester,
  ) async {
    await _pump(
      tester,
      const AppSettings(
        connectionMode: 'proxy',
        connectionModeChosen: true,
        proxyModeAuth: false,
        proxyModeUser: 'keq',
        proxyModePass: 'secret',
      ),
    );

    expect(find.text(_authOff), findsOneWidget);
    expect(find.text('secret'), findsNothing);
  });

  testWidgets('нажатие на Прокси выбирает режим и показывает пароль', (
    tester,
  ) async {
    await _pump(tester, const AppSettings());

    await tester.tap(find.text(_proxy));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    final saved = container.read(settingsNotifierProvider).value!;
    expect(saved.connectionModeChosen, isTrue);
    expect(saved.connectionMode, 'proxy');
    expect(_segmentOf(tester, _authTitle).index, 2);
  });

  testWidgets(
    'на Android переключение режима при активном подключении перезапускает сессию',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = false;
      addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
      late _TrackingVpnNotifier vpn;
      final storage = await buildStorageService(
        initialValues: {'keqdis_settings': const AppSettings().toJsonString()},
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnStateProvider.overrideWith(
              () => vpn = _TrackingVpnNotifier(VpnState.connected),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(body: ListView(children: [tunnelModeGroupForTest()])),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(_proxy));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      final saved = container.read(settingsNotifierProvider).value!;
      expect(saved.connectionMode, 'proxy');
      expect(vpn.reconnectCalls, 1);
    },
  );

  testWidgets(
    'смена ядра при подключении вызывает reconnectToActiveServer, а settingsCoreHint скрыт без forcedByFormat',
    (tester) async {
      late _TrackingVpnNotifier vpn;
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
          'keqdis_settings': const AppSettings(
            vpnCore: AppSettings.vpnCoreXray,
          ).toJsonString(),
          'keqdis_servers_v2': jsonEncode([srv.toJson()]),
          'keqdis_active_server': 'srv1',
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnStateProvider.overrideWith(
              () => vpn = _TrackingVpnNotifier(VpnState.connected),
            ),
            appInternalsProviderForTest.overrideWith(
              (ref) async => _fakeInternals,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: xrayCoreSettingsScreenForTest(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      const hint =
          'Applies on the next connection, the running session is not restarted.';
      expect(find.text(hint, skipOffstage: false), findsNothing);

      await tester.ensureVisible(find.text('mihomo.exe'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('mihomo.exe'));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      expect(
        container.read(settingsNotifierProvider).value?.vpnCore,
        AppSettings.vpnCoreMihomo,
      );
      expect(vpn.reconnectCalls, 1);
    },
  );

  testWidgets(
    'на сервере с привязанным к формату ядром смена настройки показывает причину и не рвёт текущую сессию вхолостую',
    (tester) async {
      late _TrackingVpnNotifier vpn;
      final tuicSrv = ServerItem(
        id: 'tuic1',
        config: 'tuic://uuid:pass@de.example.com:443?sni=example.com#TUIC',
        type: ServerItemType.manual,
        addedAt: DateTime(2026, 11, 1),
      );
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            vpnCore: AppSettings.vpnCoreMihomo,
          ).toJsonString(),
          'keqdis_servers_v2': jsonEncode([tuicSrv.toJson()]),
          'keqdis_active_server': 'tuic1',
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnStateProvider.overrideWith(
              () => vpn = _TrackingVpnNotifier(VpnState.connected),
            ),
            appInternalsProviderForTest.overrideWith(
              (ref) async => _fakeInternals,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: xrayCoreSettingsScreenForTest(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      const hint =
          'Applies on the next connection, the running session is not restarted.';
      expect(find.text(hint, skipOffstage: false), findsNothing);

      await tester.ensureVisible(find.text('xray.exe'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('xray.exe'));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      expect(
        container.read(settingsNotifierProvider).value?.vpnCore,
        AppSettings.vpnCoreXray,
      );
      expect(vpn.reconnectCalls, 0);
    },
  );
}
