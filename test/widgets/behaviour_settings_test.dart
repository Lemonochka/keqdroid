import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/l10n/app_localizations_ru.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/settings_tab.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/shared/ui/update_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_storage.dart';

final _ru = AppLocalizationsRu();

Future<StorageService> _pump(
  WidgetTester tester,
  Widget home, {
  AppSettings settings = const AppSettings(appLanguageCode: 'ru'),
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  final storage = await tester.runAsync(
    () => buildStorageService(
      initialValues: {'keqdis_settings': settings.toJsonString()},
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageProvider.overrideWithValue(storage!)],
      child: KeqdroidApp(home: Scaffold(body: home)),
    ),
  );
  await tester.pumpAndSettle();
  return storage;
}

void main() {
  setUp(() => PlatformBootstrap.debugIsDesktopOverride = false);
  tearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);

  group('как часто сообщать о новой версии', () {
    test('по умолчанию раз в 3 дня, чужие значения тоже 3', () {
      expect(const AppSettings().updatePromptDays, 3);
      for (final (raw, want) in [
        (1, 1),
        (7, 7),
        (3, 3),
        (2, 3),
        (null, 3),
        ('7', 3),
      ]) {
        final s = AppSettings.fromJson({'updatePromptDays': raw});
        expect(s.updatePromptDays, want, reason: '$raw');
      }
      final back = AppSettings.fromJson(
        const AppSettings().copyWith(updatePromptDays: 7).toJson(),
      );
      expect(back.updatePromptDays, 7);
    });

    test(
      'окно не чаще выбранного срока, а сдвинутые назад часы его не запирают',
      () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        const day = 24 * 60 * 60 * 1000;

        SharedPreferences.setMockInitialValues({});
        expect(await UpdatePrompt.autoPromptDue(3), isTrue);
        await UpdatePrompt.markAutoPrompted();
        expect(await UpdatePrompt.autoPromptDue(1), isFalse);
        expect(await UpdatePrompt.autoPromptDue(3), isFalse);

        SharedPreferences.setMockInitialValues({
          'update_auto_prompted_at': now - 2 * day,
        });
        expect(await UpdatePrompt.autoPromptDue(1), isTrue);
        expect(await UpdatePrompt.autoPromptDue(3), isFalse);

        SharedPreferences.setMockInitialValues({
          'update_auto_prompted_at': now - 8 * day,
        });
        expect(await UpdatePrompt.autoPromptDue(7), isTrue);

        SharedPreferences.setMockInitialValues({
          'update_auto_prompted_at': now + day,
        });
        expect(await UpdatePrompt.autoPromptDue(7), isTrue);
      },
    );
  });

  group('скорость реакции автовыбора', () {
    test('по умолчанию обычная, чужие значения сбрасываются в обычную', () {
      expect(const AppSettings().autoSelectSpeed, 'normal');
      for (final (raw, want) in [
        ('calm', 'calm'),
        ('normal', 'normal'),
        ('fast', 'fast'),
        ('turbo', 'normal'),
        (null, 'normal'),
        (5, 'normal'),
      ]) {
        final s = AppSettings.fromJson({'autoSelectSpeed': raw});
        expect(s.autoSelectSpeed, want, reason: '$raw');
      }
      final fast = const AppSettings().copyWith(autoSelectSpeed: 'fast');
      final back = AppSettings.fromJson(fast.toJson());
      expect(back.autoSelectSpeed, 'fast');
      expect(back, equals(fast));
      expect(back.hashCode, equals(fast.hashCode));
    });

    test('ручные значения автовыбора зажимаются в допустимые пределы', () {
      const defaults = AppSettings();
      expect(defaults.autoSelectCustom, isFalse);
      expect(defaults.autoSelectTimeoutSeconds, 4);
      expect(defaults.autoSelectSilenceSeconds, 2);
      expect(defaults.autoSelectProbeSeconds, 30);
      expect(defaults.autoSelectQuietSeconds, 15);

      final clamped = AppSettings.fromJson({
        'autoSelectCustom': true,
        'autoSelectTimeoutSeconds': 99,
        'autoSelectSilenceSeconds': 0,
        'autoSelectProbeSeconds': 1,
        'autoSelectQuietSeconds': 500,
      });
      expect(clamped.autoSelectCustom, isTrue);
      expect(clamped.autoSelectTimeoutSeconds, 10);
      expect(clamped.autoSelectSilenceSeconds, 1);
      expect(clamped.autoSelectProbeSeconds, 5);
      expect(clamped.autoSelectQuietSeconds, 60);

      final bad = AppSettings.fromJson({
        'autoSelectTimeoutSeconds': '7',
        'autoSelectSilenceSeconds': double.nan,
        'autoSelectProbeSeconds': double.infinity,
        'autoSelectQuietSeconds': null,
      });
      expect(bad.autoSelectCustom, isFalse);
      expect(bad.autoSelectTimeoutSeconds, 4);
      expect(bad.autoSelectSilenceSeconds, 2);
      expect(bad.autoSelectProbeSeconds, 30);
      expect(bad.autoSelectQuietSeconds, 15);

      final custom = defaults.copyWith(
        autoSelectCustom: true,
        autoSelectTimeoutSeconds: 7,
        autoSelectSilenceSeconds: 6,
        autoSelectProbeSeconds: 45,
        autoSelectQuietSeconds: 20,
      );
      final back = AppSettings.fromJson(custom.toJson());
      expect(back, equals(custom));
      expect(back.hashCode, equals(custom.hashCode));
    });
  });

  testWidgets(
    'ручной режим подставляет текущий пресет, сохраняет ползунки и сбрасывается кнопкой сверху',
    (tester) async {
      await _pump(
        tester,
        behaviourSettingsScreenForTest(),
        settings: const AppSettings(
          appLanguageCode: 'ru',
          autoSelectSpeed: AppSettings.autoSelectSpeedCalm,
        ),
      );
      expect(find.text(_ru.behaviourAutoSelectCustom), findsOneWidget);
      expect(find.text(_ru.behaviourAutoSelectTimeout), findsNothing);

      await tester.tap(find.text(_ru.behaviourAutoSelectCustom));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.text(_ru.behaviourAutoSelectCustom)),
      );
      var s = container.read(settingsNotifierProvider).value!;
      expect(s.autoSelectCustom, isTrue);
      expect(s.autoSelectTimeoutSeconds, 5);
      expect(s.autoSelectSilenceSeconds, 4);
      expect(s.autoSelectProbeSeconds, 60);
      expect(s.autoSelectQuietSeconds, 30);
      expect(find.text(_ru.behaviourAutoSelectCustomActive), findsOneWidget);
      expect(find.text(_ru.behaviourAutoSelectCustomHint), findsOneWidget);
      expect(find.byType(Slider), findsNWidgets(4));

      final timeoutSlider = tester.widget<Slider>(find.byType(Slider).at(0));
      timeoutSlider.onChanged!(8);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsNotifierProvider).value?.autoSelectTimeoutSeconds,
        8,
      );

      // нажатие на тот же самый пресет сверху всё равно выключает ручной режим
      await tester.tap(find.text(_ru.behaviourAutoSelectCalm));
      await tester.pumpAndSettle();
      s = container.read(settingsNotifierProvider).value!;
      expect(s.autoSelectCustom, isFalse);
      expect(s.autoSelectSpeed, AppSettings.autoSelectSpeedCalm);
      expect(find.text(_ru.behaviourAutoSelectTimeout), findsNothing);
    },
  );

  testWidgets(
    'на экране «Поведение» выбор срока сохраняется, уведомления переехали сюда',
    (tester) async {
      await _pump(tester, behaviourSettingsScreenForTest());
      expect(find.text(_ru.behaviourUpdatePrompt), findsOneWidget);
      expect(find.text(_ru.behaviourAutoSelectSection), findsOneWidget);
      expect(find.text(_ru.behaviourAutoSelectSpeed), findsOneWidget);
      expect(find.text(_ru.behaviourAutoSelectNormalHint), findsOneWidget);
      expect(find.text(_ru.appearanceNotifSpeedTitle), findsOneWidget);
      expect(find.text(_ru.appearanceNotifUptimeTitle), findsOneWidget);
      expect(find.text(_ru.appearanceNotifSubUpdatesTitle), findsOneWidget);

      await tester.tap(find.text(_ru.behaviourEveryWeek));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_ru.behaviourAutoSelectFast));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.text(_ru.behaviourUpdatePrompt)),
      );
      expect(
        container.read(settingsNotifierProvider).value?.updatePromptDays,
        7,
      );
      expect(
        container.read(settingsNotifierProvider).value?.autoSelectSpeed,
        AppSettings.autoSelectSpeedFast,
      );
      expect(find.text(_ru.behaviourAutoSelectFastHint), findsOneWidget);
    },
  );

  testWidgets('во «Внешнем виде» уведомлений больше нет', (tester) async {
    await _pump(
      tester,
      appearanceGeneralTabForTest(const AppSettings(appLanguageCode: 'ru')),
    );
    expect(
      find.text(_ru.appearanceNotifSpeedTitle, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.text(_ru.appearanceNotifSectionTitle, skipOffstage: false),
      findsNothing,
    );
  });

  testWidgets('на узком телефоне выбор срока помещается', (tester) async {
    tester.view.physicalSize = const Size(720, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final storage = await tester.runAsync(
      () => buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            appLanguageCode: 'ru',
          ).toJsonString(),
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [storageProvider.overrideWithValue(storage!)],
        child: KeqdroidApp(
          home: Scaffold(body: behaviourSettingsScreenForTest()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(_ru.behaviourEveryWeek), findsOneWidget);
    expect(find.text(_ru.behaviourAutoSelectCalm), findsOneWidget);
    expect(find.text(_ru.behaviourAutoSelectNormal), findsOneWidget);
    expect(find.text(_ru.behaviourAutoSelectFast), findsOneWidget);
    await tester.tap(find.text(_ru.behaviourAutoSelectCustom));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(Slider), findsNWidgets(4));
  });

  testWidgets('на ПК Android-переключатели уведомлений скрыты', (tester) async {
    PlatformBootstrap.debugIsDesktopOverride = true;
    await _pump(
      tester,
      behaviourSettingsScreenForTest(),
      settings: const AppSettings(
        appLanguageCode: 'ru',
        autoSelectSpeed: AppSettings.autoSelectSpeedCalm,
      ),
    );
    expect(find.text(_ru.behaviourUpdatesSection), findsOneWidget);
    expect(find.text(_ru.behaviourUpdatePrompt), findsOneWidget);
    expect(find.text(_ru.behaviourAutoSelectSection), findsOneWidget);
    expect(find.text(_ru.behaviourAutoSelectSpeed), findsOneWidget);
    await tester.tap(find.text(_ru.behaviourAutoSelectCustom));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.text(_ru.behaviourAutoSelectCustom)),
    );
    expect(
      container.read(settingsNotifierProvider).value?.autoSelectSilenceSeconds,
      8,
    );
    expect(find.byType(Slider), findsNWidgets(4));
    expect(
      find.text(_ru.appearanceNotifSectionTitle, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.text(_ru.appearanceNotifSpeedTitle, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.text(_ru.appearanceNotifUptimeTitle, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.text(_ru.appearanceNotifSubUpdatesTitle, skipOffstage: false),
      findsNothing,
    );
  });
}
