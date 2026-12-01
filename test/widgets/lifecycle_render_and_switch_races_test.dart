import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/platform/windows_cert_trust.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/shared/ui/liquid_wave.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

void main() {
  group('Batch 3: Render NaN guards, Riverpod dispose & CertTrust', () {
    test(
      'LiquidWaveSim.levelAt handles NaN fraction without throwing UnsupportedError',
      () {
        final sim = LiquidWaveSim();
        expect(() => sim.levelAt(double.nan), returnsNormally);
        expect(sim.levelAt(double.nan).isFinite, isTrue);
      },
    );

    testWidgets(
      'unmounting XrayCoreSettingsScreen with dirty DNS field does not touch ref in dispose',
      (tester) async {
        final storage = await buildStorageService();
        await storage.saveSettings(
          const AppSettings(
            xrayCore: XrayCoreSettings(
              dnsUseCustom: true,
              dnsServers: 'https://1.1.1.1/dns-query',
            ),
          ),
        );
        final fakeBackend = FakeTunnelBackend();
        addTearDown(fakeBackend.dispose);
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(fakeBackend),
            ),
          ],
        );

        Widget scope(Widget body) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: body,
          ),
        );

        await tester.pumpWidget(scope(xrayCoreSettingsScreenForTest()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final dnsField = find.widgetWithText(
          TextField,
          'https://1.1.1.1/dns-query',
        );
        expect(dnsField, findsOneWidget);
        await tester.enterText(dnsField, 'https://8.8.8.8/dns-query');
        await tester.pump();

        await tester.pumpWidget(scope(const SizedBox.shrink()));
        expect(tester.takeException(), isNull);
        container.dispose();
      },
    );

    test(
      'windowsTrustsCertificate does not permanently cache transient false verdicts',
      () {
        var allow = false;
        debugVerifyWindowsCert = (_, _) => allow;
        addTearDown(() => debugVerifyWindowsCert = null);

        final der = Uint8List.fromList([0x30, 0x03, 0x02, 0x01, 0x07]);
        expect(windowsTrustsCertificate(der, 'boot-offline.example'), isFalse);

        allow = true;
        expect(windowsTrustsCertificate(der, 'boot-offline.example'), isTrue);
      },
    );
  });
}
