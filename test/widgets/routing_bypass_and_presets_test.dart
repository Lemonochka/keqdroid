import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/shared/ui/expressive_group.dart';
import 'package:keqdroid/utils/routing_presets.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _FakeSettings extends SettingsNotifier {
  _FakeSettings(this._initial);
  final AppSettings _initial;

  @override
  Future<AppSettings> build() async => _initial;

  @override
  Future<void> save(AppSettings settings) async => state = AsyncData(settings);
}

class _FakeVpn extends VpnStateNotifier {
  @override
  Future<VpnState> build() async => VpnState.disconnected;
}

class _FakeRuleLists extends RuleListsNotifier {
  @override
  Map<String, RuleListStatus> build() => const {};
}

class _FakeSubs extends SubscriptionsNotifier {
  @override
  Future<List<Subscription>> build() async => const [];
}

void main() {
  Future<ProviderContainer> pumpRouting(
    WidgetTester tester, {
    Locale locale = const Locale('ru'),
    AppSettings settings = const AppSettings(),
    Size logicalSize = const Size(412, 915),
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = logicalSize;
    addTearDown(tester.view.reset);

    final storage = await buildStorageService();
    final container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(storage),
        settingsNotifierProvider.overrideWith(() => _FakeSettings(settings)),
        vpnStateProvider.overrideWith(_FakeVpn.new),
        ruleListsProvider.overrideWith(_FakeRuleLists.new),
        subscriptionsProvider.overrideWith(_FakeSubs.new),
        vpnEngineProvider.overrideWithValue(
          VpnEngine.withBackend(FakeTunnelBackend()),
        ),
      ],
    );
    addTearDown(container.dispose);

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
          shortcuts: {
            ...WidgetsApp.defaultShortcuts,
            const SingleActivator(LogicalKeyboardKey.select):
                const ActivateIntent(),
          },
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: routingScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets(
    'переключатель Обходить зависающие сайты сохраняет состояние нажатием и с пульта ТВ',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = false;
      PlatformBootstrap.debugIsTelevisionOverride = true;
      addTearDown(() {
        PlatformBootstrap.debugIsDesktopOverride = null;
        PlatformBootstrap.debugIsTelevisionOverride = null;
      });

      final container = await pumpRouting(tester);
      expect(find.text('Обходить зависающие сайты'), findsOneWidget);
      expect(
        find.text(
          'Переводить прямой сайт в VPN, если провайдер обрывает загрузку',
        ),
        findsOneWidget,
      );
      expect(
        container.read(settingsNotifierProvider).value!.bypassStalledDirect,
        isTrue,
      );

      final tileFinder = find.widgetWithText(
        ExpressiveSwitchTile,
        'Обходить зависающие сайты',
      );
      await tester.tap(tileFinder);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsNotifierProvider).value!.bypassStalledDirect,
        isFalse,
      );

      // Активация клавишей Select на пульте Android TV через фокус InkWell
      final focusNode = Focus.of(
        tester.element(find.text('Обходить зависающие сайты')),
      );
      focusNode.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsNotifierProvider).value!.bypassStalledDirect,
        isTrue,
      );
    },
  );

  testWidgets(
    'все пять новых готовых списков видны в редакторе маршрута и ставят верную цель',
    (tester) async {
      final container = await pumpRouting(tester);

      // Основной профиль раскрыт сразу, переходим в Новый маршрут
      final newRoute = find.text('Новый маршрут');
      await tester.ensureVisible(newRoute);
      await tester.pumpAndSettle();
      await tester.tap(newRoute);
      await tester.pumpAndSettle();

      const cases = <(String, RouteTarget)>[
        ('Торренты', RouteTarget.direct),
        ('Банки и госуслуги', RouteTarget.direct),
        ('Нейросети', RouteTarget.vpn),
        ('Мессенджеры', RouteTarget.vpn),
        ('Видео и музыка', RouteTarget.vpn),
        ('Игры', RouteTarget.vpn),
      ];

      for (final (title, expectedTarget) in cases) {
        await tester.tap(find.text('Что'));
        await tester.pumpAndSettle();

        final item = find.text(title).last;
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        expect(item, findsOneWidget);

        await tester.tap(item);
        await tester.pumpAndSettle();

        final savedRoutes = container.read(routesProvider).value ?? const [];
        expect(savedRoutes, isNotEmpty);
        expect(savedRoutes.last.content, RouteContent.preset);
        expect(savedRoutes.last.target, expectedTarget, reason: title);
      }
    },
  );

  testWidgets(
    'экран маршрутизации и шторка списков не переполняются на 5 языках при узком экране и шрифте 1.3x',
    (tester) async {
      for (final code in const ['ru', 'en', 'de', 'zh', 'fa']) {
        await pumpRouting(
          tester,
          locale: Locale(code),
          logicalSize: const Size(360, 800),
          textScale: 1.3,
        );
        expect(tester.takeException(), isNull, reason: 'routing screen $code');

        final l10n = lookupAppLocalizations(Locale(code));
        expect(find.text(l10n.routingBypassStalledTitle), findsOneWidget);
        expect(RoutingPresets.all.length, 11);
      }
    },
  );
}
