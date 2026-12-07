import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_internals.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/geo_custom_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/shared/ui/expressive_group.dart';
import 'package:keqdroid/utils/geo_asset_index.dart';

import '../helpers/test_storage.dart';

class _IdleVpn extends VpnStateNotifier {
  @override
  Future<VpnState> build() async =>
      const VpnState(status: VpnStatus.disconnected);
}

class _Settings extends SettingsNotifier {
  _Settings(this.initial);

  final AppSettings initial;

  @override
  Future<AppSettings> build() async => initial;

  @override
  Future<void> save(AppSettings settings) async {
    state = AsyncData(settings);
  }
}

class _InvalidDownload extends GeoCustomService {
  @override
  Future<void> download(
    GeoDatKind kind,
    String url, {
    Dio? client,
    int? httpPort,
    void Function(double?)? onProgress,
  }) async => throw const FormatException('invalid fixture');
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    String language, {
    bool custom = false,
    bool fromRouting = false,
  }) async {
    tester.view.physicalSize = const Size(1024, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = custom
        ? const AppSettings(geoipUrl: 'https://example.com/geoip.dat')
        : const AppSettings();
    final storage = (await tester.runAsync(
      () => buildStorageService(
        initialValues: {'keqdis_settings': settings.toJsonString()},
      ),
    ))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          settingsNotifierProvider.overrideWith(() => _Settings(settings)),
          vpnStateProvider.overrideWith(_IdleVpn.new),
          geoAssetIndexProvider.overrideWith(
            (ref) async => const GeoAssetIndex(
              geoipCodes: {'ru'},
              geositeCodes: {'google'},
            ),
          ),
          geoCustomServiceProvider.overrideWithValue(_InvalidDownload()),
          geoBasesProvider.overrideWith(
            (ref) async => (
              bases: [
                GeoBaseInfo(
                  name: 'geoip.dat',
                  codeCount: 1,
                  sizeBytes: 1200,
                  modified: DateTime(2026, 12, 7),
                ),
                const GeoBaseInfo(
                  name: 'geosite.dat',
                  codeCount: 1,
                  sizeBytes: 3000,
                ),
              ],
              custom: {
                if (custom)
                  GeoDatKind.geoip: GeoCustomInfo(
                    source: GeoCustomSource.url,
                    url: settings.geoipUrl,
                    installedAt: DateTime.utc(2026, 12, 7, 12),
                    size: 1200,
                  ),
              },
            ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: Locale(language),
          home: fromRouting ? routingScreen() : const GeoBasesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('bundled databases disable updates until an HTTPS URL is set', (
    tester,
  ) async {
    await pump(tester, 'en', fromRouting: true);
    final link = find.widgetWithText(ExpressiveActionTile, 'Geo databases');
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.byType(GeoBasesScreen), findsOneWidget);
    expect(find.text('Geo databases'), findsWidgets);
    expect(find.text('Bundled'), findsWidgets);
    expect(find.text('Restore bundled database'), findsNothing);
    final tile = tester.widget<ExpressiveActionTile>(
      find.widgetWithText(ExpressiveActionTile, 'Update now').first,
    );
    expect(tile.enabled, isFalse);

    await tester.tap(find.text('Source URL').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Loyalsoldier'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat',
    );
    await tester.tap(find.text('Save URL'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      tester
          .widget<ExpressiveActionTile>(
            find.widgetWithText(ExpressiveActionTile, 'Update now').first,
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets('Russian UI shows the custom source and a localized error', (
    tester,
  ) async {
    await pump(tester, 'ru', custom: true);
    expect(find.text('Геобазы'), findsWidgets);
    expect(find.textContaining('URL · '), findsOneWidget);
    expect(find.text('Вернуть встроенную'), findsOneWidget);
    expect(find.text('Встроенная'), findsOneWidget);

    await tester.tap(find.text('Обновить сейчас').first);
    await tester.pumpAndSettle();
    expect(
      find.text('Файл повреждён или содержит базу другого типа.'),
      findsOneWidget,
    );
    expect(find.text('Вернуть встроенную'), findsOneWidget);
  });
}
