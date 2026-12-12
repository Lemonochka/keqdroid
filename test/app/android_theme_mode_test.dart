import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/platform/system_theme_source.dart';
import 'package:keqdroid/platform/vpn_native_bridge.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/providers/system_theme_provider.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/utils/gtk_css_colors.dart';
import 'package:keqdroid/utils/system_theme.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _MutableThemeSource implements SystemThemeSource {
  SystemThemeSnapshot? current;
  void Function()? _onChanged;

  _MutableThemeSource(this.current);

  void update(SystemThemeSnapshot? next) {
    current = next;
    _onChanged?.call();
  }

  @override
  bool get shouldRefreshOnVisible => false;

  @override
  Future<SystemThemeSnapshot?> read() async => current;

  @override
  Future<void> startWatch(void Function() onChanged) async {
    _onChanged = onChanged;
  }

  @override
  Future<void> stopWatch() async {
    _onChanged = null;
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<StorageService> _pump(
  WidgetTester tester,
  AppSettings settings, {
  Widget home = const Scaffold(body: SizedBox.expand()),
  StorageService? existingStorage,
}) async {
  tester.view.physicalSize = const Size(900, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  final storage =
      existingStorage ??
      await buildStorageService(
        initialValues: {'keqdis_settings': settings.toJsonString()},
      );
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        storageProvider.overrideWithValue(storage),
        vpnEngineProvider.overrideWithValue(
          VpnEngine.withBackend(FakeTunnelBackend()),
        ),
      ],
      child: KeqdroidApp(home: home),
    ),
  );
  await _frames(tester);
  return storage;
}

// Иконки статус-бара светлые в тёмной теме приложения и тёмные в светлой.
Brightness? _iconBrightness() =>
    SystemChrome.latestStyle?.systemNavigationBarIconBrightness;

void main() {
  tearDown(() {
    PlatformBootstrap.debugIsDesktopOverride = null;
    PlatformBootstrap.debugIsWatchOverride = null;
    VpnNativeBridge.debugIsAndroidOverride = null;
    resetHomeWidgetPaletteCacheForTest();
  });

  for (final isDesktop in [false, true]) {
    final platform = isDesktop ? 'desktop' : 'Android';

    for (final systemColors in [true, false]) {
      testWidgets(
        '$platform follows system brightness with system colors=$systemColors',
        (tester) async {
          PlatformBootstrap.debugIsDesktopOverride = isDesktop;
          tester.platformDispatcher.platformBrightnessTestValue =
              Brightness.dark;
          await _pump(tester, AppSettings(followSystemTheme: systemColors));

          expect(_iconBrightness(), Brightness.light);

          tester.platformDispatcher.platformBrightnessTestValue =
              Brightness.light;
          await _frames(tester);
          expect(_iconBrightness(), Brightness.dark);
        },
      );
    }

    testWidgets(
      'manual choice on $platform survives restart and yields when system brightness changes',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = isDesktop;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        final storage = await _pump(
          tester,
          const AppSettings(appLanguageCode: 'en'),
          home: const SettingsTab(),
        );
        expect(_iconBrightness(), Brightness.dark);

        await tester.tap(find.text('Appearance'));
        await _frames(tester);
        await tester.tap(find.text('Themes'));
        await _frames(tester);

        // Вручную выбираем тёмную тему при светлой системе.
        await tester.tap(find.text('Dark'));
        await _frames(tester);
        expect(_iconBrightness(), Brightness.light);
        expect(
          await storage.getSettings(),
          isA<AppSettings>()
              .having((s) => s.darkTheme, 'darkTheme', isTrue)
              .having(
                (s) => s.followSystemBrightness,
                'followSystemBrightness',
                isFalse,
              )
              .having(
                (s) => s.systemBrightnessAtPin,
                'systemBrightnessAtPin',
                'light',
              ),
        );

        // Перезапуск приложения при той же светлой теме системы сохраняет выбор пользователя.
        await _pump(
          tester,
          await storage.getSettings(),
          home: const SettingsTab(),
          existingStorage: storage,
        );
        expect(_iconBrightness(), Brightness.light);

        // Система меняется со светлой на тёмную, затем обратно на светлую: приложение следует системе.
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await _frames(tester);
        expect(_iconBrightness(), Brightness.light);
        expect((await storage.getSettings()).followSystemBrightness, isTrue);
        expect((await storage.getSettings()).systemBrightnessAtPin, isNull);

        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        await _frames(tester);
        expect(_iconBrightness(), Brightness.dark);
      },
    );
  }

  testWidgets(
    'cold start after OS brightness changed while app was closed resumes following OS',
    (tester) async {
      // Пользователь выбрал светлую тему при тёмной системе и закрыл приложение.
      final savedWhileDark = const AppSettings(
        darkTheme: false,
        followSystemBrightness: false,
        systemBrightnessAtPin: 'dark',
      );
      // Пока приложение было закрыто, телефон переключили в светлую тему, а затем в тёмную.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      final storage = await _pump(tester, savedWhileDark);
      expect(_iconBrightness(), Brightness.dark);
      expect((await storage.getSettings()).followSystemBrightness, isTrue);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);
    },
  );

  testWidgets(
    'OS brightness toggled Light -> Dark -> Light while app is paused in background unlocks override',
    (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      final storage = await _pump(
        tester,
        const AppSettings(
          darkTheme: true,
          followSystemBrightness: false,
          systemBrightnessAtPin: 'light',
        ),
      );
      expect(_iconBrightness(), Brightness.light);

      // Пользователь уходит в системные настройки (приложение на паузе), включает и выключает тёмную тему.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pump();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _frames(tester);

      expect(_iconBrightness(), Brightness.dark);
      expect((await storage.getSettings()).followSystemBrightness, isTrue);
    },
  );

  testWidgets(
    'Android home screen widget palette updates while app is paused in background',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = false;
      VpnNativeBridge.debugIsAndroidOverride = true;
      final widgetUpdates = <Map<Object?, Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(VpnNativeBridge.channel, (call) async {
            if (call.method == 'updateHomeWidget' && call.arguments is Map) {
              final args = call.arguments as Map<Object?, Object?>;
              if (args['lightColors'] != null && args['darkColors'] != null) {
                widgetUpdates.add(args);
              }
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(VpnNativeBridge.channel, null),
      );

      // Телефон в тёмной теме, в приложении вручную выбрана светлая: обе палитры виджета светлые.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await _pump(
        tester,
        const AppSettings(
          followSystemTheme: false,
          darkTheme: false,
          followSystemBrightness: false,
          systemBrightnessAtPin: 'dark',
        ),
      );
      expect(widgetUpdates, isNotEmpty);
      expect(
        widgetUpdates.last['lightColors'],
        equals(widgetUpdates.last['darkColors']),
      );

      // Сворачиваем приложение и на рабочем столе переключаем телефон Dark -> Light -> Dark.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pump();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pump();

      // Даже без отрисовки UI-кадра в HomeWidget ушла раздельная пара (light != dark) и тёмный active.
      expect(
        widgetUpdates.last['lightColors'],
        isNot(equals(widgetUpdates.last['darkColors'])),
      );
      expect(
        widgetUpdates.last['colors'],
        equals(widgetUpdates.last['darkColors']),
      );
    },
  );

  test(
    'legacy dark stays selected and an explicit light setting survives reload',
    () {
      final legacyDark = AppSettings.fromJson({'darkTheme': true});
      final legacyLight = AppSettings.fromJson({'darkTheme': false});
      expect(legacyDark.followSystemBrightness, isFalse);
      expect(legacyLight.followSystemBrightness, isTrue);
      final pickedLight = legacyLight.copyWith(darkTheme: false);
      expect(
        AppSettings.fromJsonString(
          pickedLight.toJsonString(),
        ).followSystemBrightness,
        isFalse,
      );
    },
  );

  testWidgets(
    'legacy 0.43.0 followSystemBrightness=false heals on dark OS and follows next light switch',
    (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      final storage = await _pump(
        tester,
        const AppSettings(darkTheme: true, followSystemBrightness: false),
      );
      expect(_iconBrightness(), Brightness.light);
      expect((await storage.getSettings()).followSystemBrightness, isTrue);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await _frames(tester);
      expect(_iconBrightness(), Brightness.dark);
    },
  );

  testWidgets(
    'desktop pinned dark theme ignores system light brightness until OS brightness changes',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await _pump(
        tester,
        const AppSettings(darkTheme: true, followSystemBrightness: false),
      );
      expect(_iconBrightness(), Brightness.light);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await _frames(tester);
      expect(_iconBrightness(), Brightness.dark);
    },
  );

  testWidgets(
    'Wear OS watch defaults to dark theme even when platformDispatcher reports light, and respects manual light switch',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = false;
      PlatformBootstrap.debugIsWatchOverride = true;
      // На часах Wear OS прошивка часто не выставляет UI_MODE_NIGHT_YES, и FlutterView шлёт light.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;

      final storage = await _pump(
        tester,
        const AppSettings(appLanguageCode: 'en'),
        home: const SettingsTab(),
      );
      expect(_iconBrightness(), Brightness.light);

      await tester.tap(find.text('Appearance'));
      await _frames(tester);
      await tester.tap(find.text('Themes'));
      await _frames(tester);

      await tester.tap(find.text('Light'));
      await _frames(tester);
      expect(_iconBrightness(), Brightness.dark);

      // Выбор светлой темы на часах сохраняется после перезапуска.
      await _pump(
        tester,
        await storage.getSettings(),
        home: const SettingsTab(),
        existingStorage: storage,
      );
      expect(_iconBrightness(), Brightness.dark);
    },
  );

  test('Android values-watch styles use dark window background before first frame', () {
    final xml = File(
      'android/app/src/main/res/values-watch/styles.xml',
    ).readAsStringSync();
    expect(xml, contains('Theme.Black.NoTitleBar'));
    expect(xml.codeUnits.every((c) => c < 0x80), isTrue);
  });

  testWidgets(
    'light GTK CSS snapshot overrides dark system brightness, preserves manual override across preset switch, and follows GTK CSS flip',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      final lightCss = snapshotFromGtkPalette(
        const GtkCssPalette(
          active: GtkColorRoles(
            primary: Color(0xFF6750A4),
            onPrimary: Colors.white,
            surface: Color(0xFFFEF7FF),
            onSurface: Color(0xFF1D1B20),
          ),
        ),
      );
      final darkCss = snapshotFromGtkPalette(
        const GtkCssPalette(
          active: GtkColorRoles(
            primary: Color(0xFFD0BCFF),
            onPrimary: Color(0xFF381E72),
            surface: Color(0xFF141218),
            onSurface: Color(0xFFE6E0E9),
          ),
        ),
      );
      final source = _MutableThemeSource(lightCss);
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            appLanguageCode: 'en',
          ).toJsonString(),
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(FakeTunnelBackend()),
            ),
            systemThemeSourceProvider.overrideWithValue(source),
            initialSystemThemeHolderProvider.overrideWithValue(
              InitialSystemThemeHolder(lightCss),
            ),
          ],
          child: const KeqdroidApp(home: SettingsTab()),
        ),
      );
      await _frames(tester);
      expect(_iconBrightness(), Brightness.dark);

      // Пользователь вручную включает тёмную тему поверх светлого GTK CSS.
      await tester.tap(find.text('Appearance'));
      await _frames(tester);
      await tester.tap(find.text('Themes'));
      await _frames(tester);
      await tester.tap(find.text('Dark'));
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);

      // Переключение на пресет Ocean (followSystemTheme=false) и обратно на System colors
      // не сбрасывает ручную тёмную тему, хотя platformBrightness (dark) != lightCss (light).
      await tester.scrollUntilVisible(
        find.text('Ocean'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Ocean'));
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);
      expect((await storage.getSettings()).followSystemBrightness, isFalse);

      await tester.scrollUntilVisible(
        find.text('Use system accent colors'),
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Use system accent colors'));
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);
      expect((await storage.getSettings()).followSystemBrightness, isFalse);
      expect((await storage.getSettings()).systemBrightnessAtPin, 'light');

      // Смена системного GTK CSS на тёмный и обратно на светлый возвращает следование GTK CSS.
      source.update(darkCss);
      await _frames(tester);
      expect(_iconBrightness(), Brightness.light);
      expect((await storage.getSettings()).followSystemBrightness, isTrue);

      source.update(lightCss);
      await _frames(tester);
      expect(_iconBrightness(), Brightness.dark);
    },
  );
}
