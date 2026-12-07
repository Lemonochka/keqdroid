import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/providers/system_theme_provider.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/utils/gtk_css_colors.dart';
import 'package:keqdroid/utils/system_theme.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _pump(
  WidgetTester tester,
  AppSettings settings, {
  Widget home = const Scaffold(body: SizedBox.expand()),
}) async {
  tester.view.physicalSize = const Size(900, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  final storage = await buildStorageService(
    initialValues: {'keqdis_settings': settings.toJsonString()},
  );
  await tester.pumpWidget(
    ProviderScope(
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
}

Brightness? _iconBrightness() =>
    SystemChrome.latestStyle?.systemNavigationBarIconBrightness;

void main() {
  setUp(() => PlatformBootstrap.debugIsDesktopOverride = false);
  tearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);

  for (final systemColors in [true, false]) {
    testWidgets(
      'Android follows system brightness with system colors=$systemColors',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await _pump(tester, AppSettings(followSystemTheme: systemColors));

        expect(_iconBrightness(), Brightness.light);

        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        await _frames(tester);
        expect(_iconBrightness(), Brightness.dark);
      },
    );
  }

  testWidgets('tapping the currently selected brightness pins it on Android', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await _pump(
      tester,
      const AppSettings(appLanguageCode: 'en'),
      home: const SettingsTab(),
    );
    await tester.tap(find.text('Appearance'));
    await _frames(tester);
    await tester.tap(find.text('Themes'));
    await _frames(tester);

    await tester.tap(find.text('Dark'));
    await _frames(tester);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await _frames(tester);
    expect(_iconBrightness(), Brightness.light);
    final context = tester.element(find.text('Dark'));
    final storage = ProviderScope.containerOf(context).read(storageProvider);
    expect(
      await storage.getSettings(),
      isA<AppSettings>()
          .having((settings) => settings.darkTheme, 'darkTheme', isTrue)
          .having(
            (settings) => settings.followSystemBrightness,
            'system brightness',
            isFalse,
          ),
    );

    await tester.tap(find.text('Light'));
    await _frames(tester);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await _frames(tester);
    expect(_iconBrightness(), Brightness.dark);
    expect((await storage.getSettings()).darkTheme, isFalse);
  });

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

  testWidgets('desktop follows system brightness until pinned', (tester) async {
    PlatformBootstrap.debugIsDesktopOverride = true;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await _pump(tester, const AppSettings());
    expect(_iconBrightness(), Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await _frames(tester);
    expect(_iconBrightness(), Brightness.dark);
  });

  testWidgets('desktop pinned dark theme ignores system light brightness', (
    tester,
  ) async {
    PlatformBootstrap.debugIsDesktopOverride = true;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await _pump(
      tester,
      const AppSettings(darkTheme: true, followSystemBrightness: false),
    );
    expect(_iconBrightness(), Brightness.light);
  });

  testWidgets('light GTK CSS snapshot overrides dark system brightness', (
    tester,
  ) async {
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
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final storage = await buildStorageService(
      initialValues: {'keqdis_settings': const AppSettings().toJsonString()},
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(
            VpnEngine.withBackend(FakeTunnelBackend()),
          ),
          initialSystemThemeHolderProvider.overrideWithValue(
            InitialSystemThemeHolder(lightCss),
          ),
        ],
        child: const KeqdroidApp(home: Scaffold(body: SizedBox.expand())),
      ),
    );
    await _frames(tester);
    expect(_iconBrightness(), Brightness.dark);
  });
}
